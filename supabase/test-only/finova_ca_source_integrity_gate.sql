-- TEST ONLY. Close legacy direct corporate split/bonus/fraction mutations before
-- any current exact event exists. Existing historical events are preserved.
begin;
create function public.finova_ca_split_event_gate() returns trigger
language plpgsql security definer set search_path='' as $$
declare row_ jsonb;u uuid;p uuid;s text;old_ jsonb;new_ jsonb;
begin
 old_:=case when tg_op='INSERT' then null else to_jsonb(old) end;
 new_:=case when tg_op='DELETE' then null else to_jsonb(new) end;
 foreach row_ in array array[old_,new_] loop
  if row_ is null or row_->>'action_type' not in('stock_split','reverse_stock_split','stock_dividend','cash_in_lieu') then continue;end if;
  u:=(row_->>'user_id')::uuid;p:=(row_->>'portfolio_id')::uuid;s:=row_->>'symbol';
  if not exists(select 1 from public.finova_current_ca_write_gate g where g.txid=txid_current() and g.user_id=u and g.portfolio_id=p and g.symbol=s) then
   raise exception 'Split/bonus/fraction event requires independent exact source and guarded atomic apply or reversal';
  end if;
 end loop;
 if tg_op='DELETE' then return old;else return new;end if;
end$$;
revoke all on function public.finova_ca_split_event_gate() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger finova_ca_pre_review_split_event_gate before insert or update or delete on public.corporate_action_events
 for each row execute function public.finova_ca_split_event_gate();
-- A per-lot allocation is a distinct source-bound fact, not an arbitrary hash.
-- Source intake requires separately verified receipt bytes and physical ordinal,
-- and exact aggregate native posted receipt already present in ledger. Both
-- source receipt and allocation hashes are retained, no cash posting or FX.
create function public.finova_ca_fraction_allocation_hash(broker_sha text,receipt_hash text,lot_id text,lot_ordinal text,cash text,retained text)
returns text language sql immutable strict set search_path='' as $$
 select public.finova_ca_hash(jsonb_build_array(broker_sha,receipt_hash,lot_id,lot_ordinal,cash,retained))
$$;
revoke all on function public.finova_ca_fraction_allocation_hash(text,text,text,text,text,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.finova_ca_validate_fraction_allocations() returns trigger
language plpgsql security definer set search_path='' as $$
declare m jsonb:=new.manifest;lot jsonb;receipt jsonb;seen text[]:='{}';seen_ord text[]:='{}';h text;
begin
 if m->>'action_type' not in('stock_split','reverse_stock_split','stock_dividend') then return new;end if;
 if m->>'cash_policy'='all_entitlement_retained' and (jsonb_array_length(m->'receipts')<>0 or exists(select 1 from jsonb_array_elements(m->'source_lots') l where l->>'cash' is not null or l->>'receipt_id' is not null or l->>'receipt_hash' is not null)) then
  raise exception 'No-cash entitlement cannot carry receipt evidence';
 end if;
 if m->>'cash_policy'<>'explicit_fractional_disposition' then return new;end if;
 for receipt in select value from jsonb_array_elements(m->'receipts') loop
  if receipt->>'ordinal'=any(seen_ord) or exists(select 1 from jsonb_array_elements(m->'source_lots') l where l->>'ordinal'=receipt->>'ordinal') then raise exception 'Distinct physical receipt versus lot source occurrence required';end if;
  seen_ord:=array_append(seen_ord,receipt->>'ordinal');
 end loop;
 for lot in select value from jsonb_array_elements(m->'source_lots') loop
  if lot->>'retained' is null then raise exception 'Explicit fractional disposition requires exact retained units';end if;
  if (lot->>'retained')::numeric*(m->>'denominator')::numeric=(lot->>'quantity')::numeric*(m->>'numerator')::numeric then
   if lot->>'cash' is not null or lot->>'receipt_id' is not null or lot->>'receipt_hash' is not null then raise exception 'Receipt without fractional disposal';end if;
   continue;
  end if;
  if (lot->>'retained')::numeric<0 or (lot->>'retained')::numeric*(m->>'denominator')::numeric>(lot->>'quantity')::numeric*(m->>'numerator')::numeric or lot->>'cash' is null or lot->>'receipt_id' is null then raise exception 'Exact native fractional disposal and allocation required';end if;
  select value into receipt from jsonb_array_elements(m->'receipts') where value->>'id'=lot->>'receipt_id';
  if not found then raise exception 'Original native receipt allocation absent';end if;
  h:=public.finova_ca_fraction_allocation_hash(m->>'broker_sha',receipt->>'source_hash',lot->>'id',lot->>'ordinal',lot->>'cash',lot->>'retained');
  if h is null or lot->>'receipt_hash' is distinct from h or h=any(seen) then raise exception 'Exact unique fraction allocation hash differs';end if;
  seen:=array_append(seen,h);
 end loop;
 return new;
end$$;
revoke all on function public.finova_ca_validate_fraction_allocations() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger finova_ca_bind_fraction_allocation before insert on public.finova_ca_source_intake
 for each row execute function public.finova_ca_validate_fraction_allocations();
commit;
