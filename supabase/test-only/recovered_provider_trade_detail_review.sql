-- TEST ONLY: independently reviewed original order and fund detail screenshots, supplemental to
-- immutable native cash occurrences. No financial posting, invented fill/fee, lot or opening.
create table public.recovered_provider_trade_detail_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,result jsonb not null,digest text not null,created_at timestamptz not null default now(),unique(user_id,digest),check(user_id<>intake_actor));
create table public.recovered_provider_trade_detail_confirmations(
 review_id uuid primary key references public.recovered_provider_trade_detail_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default now());
alter table public.recovered_provider_trade_detail_reviews enable row level security;
alter table public.recovered_provider_trade_detail_confirmations enable row level security;
revoke all on public.recovered_provider_trade_detail_reviews,public.recovered_provider_trade_detail_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_provider_trade_detail_review before update or delete on public.recovered_provider_trade_detail_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_provider_trade_detail_confirmation before update or delete on public.recovered_provider_trade_detail_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.rptdr_verify_bytes(m jsonb,b bytea[]) returns void language plpgsql immutable set search_path='' as $$
declare d jsonb;i int:=0;seen text[]:='{}';s text;
begin
 if jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents') not between 1 and 100 or cardinality(b) is distinct from jsonb_array_length(m->'documents') then raise exception 'Exact supplemental source screenshot bytes required';end if;
 for d in select value from jsonb_array_elements(m->'documents') loop
  i:=i+1;s:=d->>'sha256';if coalesce(s,'')!~'^[0-9a-f]{64}$' or s=any(seen) or coalesce(d->>'library_ref','')='' or coalesce(d->>'kind','') not in('local_order','fund_distribution','fund_purchase') or octet_length(b[i]) is distinct from (d->>'size_bytes')::int or encode(sha256(b[i]),'hex') is distinct from s or (substring(b[i] from 1 for 8) is distinct from decode('89504e470d0a1a0a','hex') and substring(b[i] from 1 for 3) is distinct from decode('ffd8ff','hex')) then raise exception 'Distinct original screenshot bytes required';end if;seen:=array_append(seen,s);
 end loop;
end$$;
revoke all on function public.rptdr_verify_bytes(jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.rptdr_project(u uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare o public.recovered_provider_cash_activity_reviews%rowtype;src jsonb;local_o public.recovered_provider_native_observations%rowtype;fund_o public.recovered_provider_native_observations%rowtype;lc jsonb;fc jsonb;r jsonb;c jsonb;pos jsonb;k text;ds text;ps text;cash_key text;keys text[]:='{}';cash_keys text[]:='{}';symbol text;dt date;cd date;divd date;qty numeric;price numeric;amount numeric;divamount numeric;rate numeric;entitled numeric;notional numeric;residual numeric;year_i int;cut date;local_rows jsonb:='[]';fund_rows jsonb:='[]';active_rows jsonb:='[]';openings jsonb:='[]';orphan_rows jsonb:='[]';local_total numeric:=0;local_notional numeric:=0;local_residual numeric:=0;fund_total numeric:=0;fund_count int:=0;local_count int:=0;active_count int:=0;orphan_exact int:=0;orphan_adjacent int:=0;orphan_none int:=0;orphan_ambiguous int:=0;acct uuid;book_symbol text;found_ids uuid[];candidate_ids uuid[];qty_sum numeric;source_qty numeric;source_cost numeric;
begin
 if u is null or m->>'scope' is distinct from 'supplemental_order_and_distribution_source_review' or jsonb_typeof(m->'rows') is distinct from 'array' or jsonb_array_length(m->'rows') not between 1 and 2000 then raise exception 'Explicit source-only supplemental review scope required';end if;
 select * into o from public.recovered_provider_cash_activity_reviews s where s.id=(m->>'cash_review_id')::uuid and s.user_id=u and exists(select 1 from public.recovered_provider_cash_activity_confirmations q where q.review_id=s.id and q.digest=s.digest and q.reviewer_actor<>s.intake_actor and q.reviewer_actor<>u);
 if not found then raise exception 'Verified monthly cash review required';end if;src:=public.rpcar_project(u,o.manifest);if src is distinct from o.result or src->>'financial_posting'<>'false' then raise exception 'Monthly source review stale';end if;
 year_i:=(src->>'year')::int;cut:=(src->>'observed_date')::date;
 select * into local_o from public.recovered_provider_native_observations where id=(o.manifest->>'local_current_observation_id')::uuid and user_id=u;
 select * into fund_o from public.recovered_provider_native_observations where id=(o.manifest->>'fund_current_observation_id')::uuid and user_id=u;
 lc:=public.rpn_project(u,local_o.manifest,local_o.payload);fc:=public.rpn_project(u,fund_o.manifest,fund_o.payload);if lc is distinct from local_o.result or fc is distinct from fund_o.result then raise exception 'Current provider scope stale';end if;
 acct:=(local_o.manifest->>'book_account_id')::uuid;
 for r in select value from jsonb_array_elements(m->'rows') loop
  symbol:=r->>'symbol';k:=r->>'kind';cash_key:=r->>'cash_occurrence';dt:=(r->>'order_or_purchase_date')::date;
  if coalesce(symbol,'')='' or dt is null or extract(year from dt)<>year_i or dt>cut then raise exception 'Original order/detail date and symbol required';end if;
  ps:=r->>'purchase_or_order_doc_sha';if not exists(select 1 from jsonb_array_elements(m->'documents') z where z->>'sha256'=ps and z->>'kind'=case when k in('local_executed','local_active') then 'local_order' else 'fund_purchase' end) or coalesce(r->>'purchase_or_order_ordinal','')!~'^[1-9][0-9]*$' or (ps||':'||(r->>'purchase_or_order_ordinal'))=any(keys) then raise exception 'Distinct reviewed physical order/detail source required';end if;keys:=array_append(keys,ps||':'||(r->>'purchase_or_order_ordinal'));
  if k='local_active' then
   qty:=public.rpn_amount(r,'displayed_quantity');price:=public.rpn_amount(r,'displayed_limit_price_minor');if cash_key is not null or qty<=0 or qty<>trunc(qty) or price<=0 or price<>trunc(price) then raise exception 'Active order must not claim cash or trade execution';end if;
   active_count:=active_count+1;active_rows:=active_rows||jsonb_build_array(jsonb_build_object('symbol',symbol,'displayed_order_date',dt::text,'displayed_quantity',qty::text,'displayed_limit_price_minor',price::text,'cash_claimed',false,'executed',false,'reservation_link_proven',false));continue;
  end if;
  if cash_key is null or cash_key=any(cash_keys) then raise exception 'Each supplemental source cash occurrence may be linked once';end if;cash_keys:=array_append(cash_keys,cash_key);
  select value into c from jsonb_array_elements(src->'rows') where value->>'source_occurrence'=cash_key;if c is null or c->>'symbol'<>symbol or (c->>'signed_minor')::numeric>=0 then raise exception 'Source cash debit identity mismatch';end if;
  cd:=(c->>'cash_date')::date;amount:=-(c->>'signed_minor')::numeric;if cd<dt or cd-dt>7 then raise exception 'Order/detail vs cash-date source linkage out of bounded interval';end if;
  if k='local_executed' then
   if c->>'scope'<>'local_brokerage' or c->>'kind'<>'purchase' then raise exception 'Local order may only link actual purchase cash source';end if;
   qty:=public.rpn_amount(r,'displayed_quantity');price:=public.rpn_amount(r,'displayed_limit_price_minor');if qty<=0 or qty<>trunc(qty) or price<=0 or price<>trunc(price) then raise exception 'Exact displayed executed order quantity and limit price required';end if;
   notional:=qty*price;residual:=amount-notional;local_count:=local_count+1;local_total:=local_total+amount;local_notional:=local_notional+notional;local_residual:=local_residual+residual;
   local_rows:=local_rows||jsonb_build_array(jsonb_build_object('symbol',symbol,'source_cash_occurrence',cash_key,'displayed_order_date',dt::text,'source_cash_date',cd::text,'source_cash_display_time',c->>'display_time','executed',true,'displayed_quantity',qty::text,'displayed_limit_price_minor',price::text,'displayed_order_notional_minor',notional::text,'cash_debit_minor',amount::text,'unitemized_difference_minor',residual::text,'fill_price_verified',false,'fee_verified',false,'execution_timestamp_verified',false,'settlement_date_verified',false));
  elsif k='fund_reinvest_detail' then
   if c->>'scope'<>'asset_management' or c->>'kind'<>'reinvested_purchase' then raise exception 'Fund details may only link reviewed reinvestment cash source';end if;
   ds:=r->>'distribution_doc_sha';if not exists(select 1 from jsonb_array_elements(m->'documents') z where z->>'sha256'=ds and z->>'kind'='fund_distribution') or coalesce(r->>'distribution_ordinal','')!~'^[1-9][0-9]*$' or (ds||':'||(r->>'distribution_ordinal'))=any(keys) then raise exception 'Distinct reviewed physical distribution source required';end if;keys:=array_append(keys,ds||':'||(r->>'distribution_ordinal'));
   divd:=(r->>'distribution_date')::date;entitled:=public.rpn_amount(r,'displayed_entitled_units');rate:=public.rpn_amount(r,'displayed_rate_sar');price:=public.rpn_amount(r,'purchase_display_price_sar');divamount:=public.rpn_amount(r,'distribution_amount_minor');
   if divd is null or extract(year from divd)<>year_i or divd>dt or extract(month from divd)<>extract(month from dt) or entitled<=0 or rate<=0 or price<=0 or divamount<>amount or public.rpn_amount(r,'purchase_amount_minor')<>amount then raise exception 'Independent distribution amount and purchase cash debit must agree; entitlement is not purchased quantity';end if;
   fund_count:=fund_count+1;fund_total:=fund_total+amount;
   fund_rows:=fund_rows||jsonb_build_array(jsonb_build_object('symbol',symbol,'source_cash_occurrence',cash_key,'distribution_source_date',divd::text,'displayed_entitled_units',entitled::text,'displayed_rate_sar',rate::text,'distribution_amount_minor',divamount::text,'purchase_detail_date',dt::text,'purchase_display_price_sar',price::text,'cash_date',cd::text,'cash_display_time',c->>'display_time','purchase_amount_minor',amount::text,'actual_acquired_units',null,'fee_verified',false,'separate_cash_credit_date',null,'external_capital_minor','0'));
  else raise exception 'Unknown supplemental detail type';end if;
 end loop;
 if local_count<>(src->>'local_purchase_count')::int or fund_count<>(src->>'fund_source_purchase_count')::int or local_total<>(src->>'local_purchase_minor')::numeric or fund_total<>(src->>'fund_reinvested_minor')::numeric then raise exception 'Complete reviewed source purchase scope required';end if;
 for symbol,qty_sum in select x->>'symbol',sum((x->>'displayed_quantity')::numeric) from jsonb_array_elements(local_rows) x group by x->>'symbol' loop
   select value into pos from jsonb_array_elements(lc->'positions') where value->>'source_key'=symbol;
   if pos is null then raise exception 'Current holding source required for conditional quantity bridge';end if;source_qty:=public.rpn_amount(pos,'source_quantity');if source_qty<qty_sum then raise exception 'Conditional quantity bridge cannot imply negative opening';end if;
   openings:=openings||jsonb_build_array(jsonb_build_object('symbol',symbol,'current_source_quantity',source_qty::text,'executed_displayed_purchase_quantity',qty_sum::text,'conditional_derived_opening_quantity',(source_qty-qty_sum)::text,'legacy_book_quantity',pos->>'book_quantity','opening_qty_independently_verified',false,'assumes_no_other_noncash_quantity_changes',true));
 end loop;
 -- Orphaned account-level raw candidates are audit context only; never additional source income or automatic reparent.
 for c in select value from jsonb_array_elements(src->'rows') where value->>'scope'='local_brokerage' and value->>'kind'='dividend' and value->>'book_state'='source_cash_only_not_posted' loop
  cd:=(c->>'cash_date')::date;symbol:=c->>'symbol';amount:=(c->>'signed_minor')::numeric;select x->>'book_symbol' into book_symbol from jsonb_array_elements(local_o.manifest->'book_map') x where x->>'source_key'=symbol;
  select coalesce(array_agg(t.id order by t.id),'{}') into found_ids from public.investment_transactions t where t.user_id=u and t.account_id=acct and t.portfolio_id is null and t.type='dividend' and t.symbol=book_symbol and t.currency='SAR' and t.date=cd::text and t.total=amount/100;
  select coalesce(array_agg(t.id order by t.id),'{}') into candidate_ids from public.investment_transactions t where t.user_id=u and t.account_id=acct and t.portfolio_id is null and t.type='dividend' and t.symbol=book_symbol and t.currency='SAR' and t.date in ((cd-1)::text,(cd+1)::text) and t.total=amount/100;
  if cardinality(found_ids)=1 then k:='exact_unlinked_account_row';orphan_exact:=orphan_exact+1;
  elsif cardinality(found_ids)>1 or cardinality(candidate_ids)>1 then k:='ambiguous_unlinked_candidates';orphan_ambiguous:=orphan_ambiguous+1;
  elsif cardinality(candidate_ids)=1 then k:='adjacent_date_candidate_only';orphan_adjacent:=orphan_adjacent+1;
  else k:='no_exact_or_adjacent_unlinked_candidate';orphan_none:=orphan_none+1;end if;
  orphan_rows:=orphan_rows||jsonb_build_array(jsonb_build_object('symbol',symbol,'source_cash_date',cd::text,'source_dividend_minor',amount::text,'audit_status',k,'exact_unlinked_ids',found_ids,'adjacent_date_candidate_ids',candidate_ids,'financial_posting',false));
 end loop;
 -- Fund source aggregate basis is not lot history; subtraction is only a conditional arithmetic view.
 select value into pos from jsonb_array_elements(fc->'positions') where value->>'source_key'=(fund_rows->0->>'symbol');
 source_cost:=case when pos is not null and not exists(select 1 from jsonb_array_elements(fund_rows) x where x->>'symbol' is distinct from fund_rows->0->>'symbol') then public.rpn_amount(pos,'source_reported_cost_value')*100 else null end;
 return jsonb_build_object('status','reviewed_provider_trade_and_distribution_details','year',year_i,'observed_date',cut::text,'local_executed_count',local_count,'active_unexecuted_count',active_count,'local_displayed_notional_minor',local_notional::text,'local_cash_debit_minor',local_total::text,'local_unitemized_difference_minor',local_residual::text,'fund_distribution_count',fund_count,'fund_distribution_minor',fund_total::text,'fund_purchase_minor',fund_total::text,'fund_external_capital_minor','0','fund_conditional_derived_opening_cost_minor',case when source_cost>=fund_total and source_cost=trunc(source_cost) then trunc(source_cost-fund_total)::text else null end,'fund_opening_basis_independently_verified',false,'fund_opening_basis_assumes_no_other_basis_adjustment',true,'orphan_exact_count',orphan_exact,'orphan_adjacent_candidate_count',orphan_adjacent,'orphan_none_count',orphan_none,'orphan_ambiguous_count',orphan_ambiguous,'local_orders',local_rows,'active_orders',active_rows,'fund_details',fund_rows,'local_conditional_quantity_bridges',openings,'orphan_dividend_audit',orphan_rows,'cost_lot_basis_complete',false,'annual_roi_available',false,'global_aggregation_authority',false,'financial_posting',false);
end$$;
revoke all on function public.rptdr_project(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_provider_trade_detail_review(p_id uuid,p_owner uuid,m jsonb,b bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();r jsonb;dg text;old public.recovered_provider_trade_detail_reviews%rowtype;
begin
 if a is null or a=p_owner then raise exception 'Independent source custodian required';end if;perform public.rptdr_verify_bytes(m,b);r:=public.rptdr_project(p_owner,m);dg:=encode(sha256(convert_to(m::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||'trade_detail',821025));select * into old from public.recovered_provider_trade_detail_reviews where id=p_id or (user_id=p_owner and digest=dg);
 if found then if old.id=p_id and old.user_id=p_owner and old.intake_actor=a and old.result=r and old.digest=dg then return jsonb_build_object('status','already_retained','digest',dg);end if;raise exception 'Conflicting supplemental source identity';end if;
 insert into public.recovered_provider_trade_detail_reviews(id,user_id,intake_actor,manifest,result,digest) values(p_id,p_owner,a,m,r,dg);return jsonb_build_object('status','retained','digest',dg);
end$$;
revoke all on function public.retain_provider_trade_detail_review(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.retain_provider_trade_detail_review(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.confirm_provider_trade_detail_review(p_id uuid,p_digest text,b bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();o public.recovered_provider_trade_detail_reviews%rowtype;r jsonb;c public.recovered_provider_trade_detail_confirmations%rowtype;
begin
 select * into o from public.recovered_provider_trade_detail_reviews where id=p_id for update;if not found or a is null or a in(o.user_id,o.intake_actor) or p_digest is distinct from o.digest or encode(sha256(convert_to(o.manifest::text,'UTF8')),'hex')<>o.digest then raise exception 'Independent exact reviewer required';end if;
 perform public.rptdr_verify_bytes(o.manifest,b);r:=public.rptdr_project(o.user_id,o.manifest);if r is distinct from o.result then raise exception 'Source or book audit preimage changed';end if;
 select * into c from public.recovered_provider_trade_detail_confirmations where review_id=p_id;if found and (c.reviewer_actor<>a or c.digest<>p_digest) then raise exception 'Conflicting review';end if;if not found then insert into public.recovered_provider_trade_detail_confirmations(review_id,reviewer_actor,digest) values(p_id,a,p_digest);end if;return r;
end$$;
revoke all on function public.confirm_provider_trade_detail_review(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.confirm_provider_trade_detail_review(uuid,text,bytea[]) to finova_source_reviewer;
create function public.read_my_provider_trade_detail_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o public.recovered_provider_trade_detail_reviews%rowtype;r jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved owner admin required';end if;
 for o in select distinct on(s.manifest->>'cash_review_id') s.* from public.recovered_provider_trade_detail_reviews s join public.recovered_provider_trade_detail_confirmations c on c.review_id=s.id and c.digest=s.digest and c.reviewer_actor<>s.intake_actor and c.reviewer_actor<>s.user_id where s.user_id=u order by s.manifest->>'cash_review_id',s.created_at desc loop
   begin r:=public.rptdr_project(u,o.manifest);if r is distinct from o.result then raise exception 'Source review stale';end if;outrows:=outrows||jsonb_build_array(r||jsonb_build_object('review_id',o.id));exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',o.id,'status','source_detail_review_stale','financial_posting',false));end;
 end loop;return outrows;
end$$;
revoke all on function public.read_my_provider_trade_detail_reviews() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.read_my_provider_trade_detail_reviews() to authenticated;
