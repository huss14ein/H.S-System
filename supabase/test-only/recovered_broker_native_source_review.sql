-- TEST ONLY rebuilt independent source authority from original broker document and opening image.
-- A new reviewed identity, not restoration of lost UAT IDs or financial ledger activation.
do $$begin if not exists(select 1 from pg_roles where rolname='finova_source_custodian') then create role finova_source_custodian nologin;end if;if not exists(select 1 from pg_roles where rolname='finova_source_reviewer') then create role finova_source_reviewer nologin;end if;end$$;
grant usage on schema auth to finova_source_custodian,finova_source_reviewer;
grant execute on function auth.uid() to finova_source_custodian,finova_source_reviewer;
create table public.recovered_broker_source_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 manifest jsonb not null,source_rows jsonb not null,manifest_hash text not null,result jsonb not null,intake_actor uuid not null references auth.users(id),
 created_at timestamptz not null default now(),unique(user_id,portfolio_id,manifest_hash),check(user_id<>intake_actor));
create table public.recovered_broker_source_confirmations(
 review_id uuid primary key references public.recovered_broker_source_reviews(id),reviewer_actor uuid not null references auth.users(id),manifest_hash text not null,reviewed_at timestamptz not null default now());
alter table public.recovered_broker_source_reviews enable row level security;
alter table public.recovered_broker_source_confirmations enable row level security;
revoke all on public.recovered_broker_source_reviews,public.recovered_broker_source_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_recovered_broker_review before update or delete on public.recovered_broker_source_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_recovered_broker_confirmation before update or delete on public.recovered_broker_source_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();

-- Exact integer rational arithmetic. No intermediate numeric division or rounding.
create function public.rbr_rat(n numeric,d numeric default 1) returns jsonb language plpgsql immutable strict set search_path='' as $$
declare g numeric;begin if d=0 or n<>trunc(n) or d<>trunc(d) then raise exception 'Exact integer rational required';end if;if d<0 then n:=-n;d:=-d;end if;g:=public.exact_numeric_gcd(abs(n),d);if n=0 then return '{"n":"0","d":"1"}'::jsonb;end if;return jsonb_build_object('n',div(n,g)::text,'d',div(d,g)::text);end$$;
create function public.rbr_decimal(v text) returns jsonb language plpgsql immutable strict set search_path='' as $$
declare x numeric;m numeric;begin if v!~'^-?[0-9]{1,18}(\.[0-9]{1,18})?$' then raise exception 'Exact finite input decimal required';end if;x:=v::numeric;m:=('1'||repeat('0',scale(x)))::numeric;return public.rbr_rat(x*m,m);end$$;
create function public.rbr_op(a jsonb,b jsonb,op text) returns jsonb language plpgsql immutable strict set search_path='' as $$
declare an numeric:=(a->>'n')::numeric;ad numeric:=(a->>'d')::numeric;bn numeric:=(b->>'n')::numeric;bd numeric:=(b->>'d')::numeric;
begin case op when '+' then return public.rbr_rat(an*bd+bn*ad,ad*bd);when '-' then return public.rbr_rat(an*bd-bn*ad,ad*bd);when '*' then return public.rbr_rat(an*bn,ad*bd);when '/' then return public.rbr_rat(an*bd,ad*bn);else raise exception 'Unknown rational operation';end case;end$$;
create function public.rbr_cmp(a jsonb,b jsonb) returns integer language sql immutable strict set search_path='' as $$select sign((a->>'n')::numeric*(b->>'d')::numeric-(b->>'n')::numeric*(a->>'d')::numeric)::int$$;
revoke all on function public.rbr_rat(numeric,numeric),public.rbr_decimal(text),public.rbr_op(jsonb,jsonb,text),public.rbr_cmp(jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

-- Source-native cash FIFO, separate from gross execution-currency accounting. Normalize
-- verified pre-split unit phases, preserving all original economic settlement cash.
create function public.rbr_replay(p_rows jsonb,p_actions jsonb,p_alias jsonb,p_disposition jsonb) returns jsonb language plpgsql immutable set search_path='' as $$
declare r jsonb;ac jsonb;rev jsonb;z jsonb:='{"n":"0","d":"1"}';q jsonb;basis jsonb;take jsonb;remaining jsonb;cost jsonb;used jsonb;arr jsonb;lot jsonb;lots jsonb:='{}';newlots jsonb;sym text;item record;current jsonb:='{}';realized jsonb:=z;openbasis jsonb:=z;before_qty jsonb;trades int:=0;reversals int:=0;qty_total jsonb;seen text[]:='{}';
begin
 for r in select value from jsonb_array_elements(p_rows) order by (value->>'sequence')::int loop
  if r->>'kind'='reversal' then if (r->>'sequence')::int is distinct from (p_disposition->>'reversal_sequence')::int then raise exception 'Unreviewed cash reversal';end if;reversals:=reversals+1;continue;end if;
  if r->>'kind' not in('buy','sell') then continue;end if;trades:=trades+1;
  sym:=coalesce(p_alias->>(r->>'symbol'),r->>'symbol');q:=public.rbr_decimal(r->>'quantity');basis:=public.rbr_decimal(abs((r->>'amount_sar')::numeric)::text);
  if sym is null or public.rbr_cmp(q,z)<=0 or public.rbr_cmp(basis,z)<=0 then raise exception 'Strict positive source quantity and settlement required';end if;
  for ac in select value from jsonb_array_elements(p_actions) where value->>'symbol'=sym loop
   if left(r->>'datetime',10)::date<(ac->>'adjusted_date')::date then q:=public.rbr_op(q,public.rbr_rat((ac->>'numerator')::numeric,(ac->>'denominator')::numeric),'*');end if;
  end loop;
  arr:=coalesce(lots->sym,'[]'::jsonb);
  if not sym=any(seen) then seen:=array_append(seen,sym);end if;
  if p_disposition is not null and sym=p_disposition->>'symbol' and (r->>'sequence')::int=(p_disposition->>'sale_sequence')::int then
   if r->>'kind'<>'sell' then raise exception 'Reviewed disposal must be sale source';end if;
   select value into rev from jsonb_array_elements(p_rows) where (value->>'sequence')::int=(p_disposition->>'reversal_sequence')::int;
   if not found or rev->>'kind'<>'reversal' or rev->>'symbol' is distinct from r->>'symbol' or rev->>'quantity' is not null or rev->>'price' is not null or (rev->>'amount_sar')::numeric>=0 or (rev->>'sequence')::int<=(r->>'sequence')::int then raise exception 'Exact separate cash-only reversal required';end if;
   before_qty:=z;for lot in select value from jsonb_array_elements(arr) loop before_qty:=public.rbr_op(before_qty,lot->'q','+');end loop;
   if public.rbr_cmp(before_qty,public.rbr_decimal(p_disposition->>'economic_quantity'))<>0 or public.rbr_cmp(q,before_qty)<=0 then raise exception 'Reviewed economic disposition must equal complete post-split open position; original excess preserved';end if;
   q:=before_qty;basis:=public.rbr_op(basis,public.rbr_decimal(rev->>'amount_sar'),'+');if public.rbr_cmp(basis,z)<=0 then raise exception 'Invalid reviewed economic cash proceeds';end if;
  end if;
  if r->>'kind'='buy' then lots:=jsonb_set(lots,array[sym],arr||jsonb_build_array(jsonb_build_object('q',q,'b',basis)),true);continue;end if;
  remaining:=q;cost:=z;newlots:='[]'::jsonb;
  for lot in select value from jsonb_array_elements(arr) loop
   if public.rbr_cmp(remaining,z)=0 then newlots:=newlots||jsonb_build_array(lot);continue;end if;
   take:=case when public.rbr_cmp(remaining,lot->'q')<0 then remaining else lot->'q' end;
   used:=public.rbr_op(lot->'b',public.rbr_op(take,lot->'q','/'),'*');
   cost:=public.rbr_op(cost,used,'+');remaining:=public.rbr_op(remaining,take,'-');
   if public.rbr_cmp(take,lot->'q')<>0 then newlots:=newlots||jsonb_build_array(jsonb_build_object('q',public.rbr_op(lot->'q',take,'-'),'b',public.rbr_op(lot->'b',used,'-')));end if;
  end loop;
  if public.rbr_cmp(remaining,z)<>0 then raise exception 'Incomplete source FIFO inventory';end if;
  lots:=jsonb_set(lots,array[sym],newlots,true);realized:=public.rbr_op(realized,public.rbr_op(basis,cost,'-'),'+');
 end loop;
 if p_disposition is not null and reversals<>1 then raise exception 'Expected exactly one reviewed reversal';elsif p_disposition is null and reversals<>0 then raise exception 'Unclassified reversal';end if;
 for item in select * from jsonb_each(lots) loop
  qty_total:=z;for lot in select value from jsonb_array_elements(item.value) loop qty_total:=public.rbr_op(qty_total,lot->'q','+');openbasis:=public.rbr_op(openbasis,lot->'b','+');end loop;
  current:=jsonb_set(current,array[item.key],qty_total,true);
 end loop;
 return jsonb_build_object('realized_settled_before_explicit_charges',realized,'open_settled_basis',openbasis,'quantities',current,'trade_count',trades,'historical_symbol_count',cardinality(seen),'reversal_count',reversals);
end$$;
revoke all on function public.rbr_replay(jsonb,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Existing historical mark remains exact when later independently observed current cash
-- has a verified lineage. If lineage is absent, preserve original cash equality guard.
create function public.rbr_cash_basis_matches(u uuid,a uuid,p uuid,h uuid,cash numeric)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare verified boolean;
begin
 if to_regprocedure('public.recovered_broker_cash_lineage_matches(uuid,uuid,uuid,uuid)') is not null then
  execute 'select public.recovered_broker_cash_lineage_matches($1,$2,$3,$4)' into verified using u,a,p,h;
  if verified is not null then return verified;end if;
 end if;
 if to_regprocedure('public.recovered_owner_dated_dividend_anchor_matches(uuid,uuid,uuid,uuid)') is not null then
  execute 'select public.recovered_owner_dated_dividend_anchor_matches($1,$2,$3,$4)' into verified using u,a,p,h;
  if verified is not null then return verified;end if;
 end if;
 return exists(select 1 from public.accounts x where x.user_id=u and x.id=a and x.balance=cash);
end;$$;
revoke all on function public.rbr_cash_basis_matches(uuid,uuid,uuid,uuid,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Only exclude a separately confirmed immutable historical extension from the
-- original source cutoff check; the original reviewed source result itself remains unchanged.
create function public.rbr_is_reviewed_historical_dividend_extension(u uuid,a uuid,p uuid,h uuid,t uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare v boolean;
begin
 if to_regprocedure('public.recovered_owner_historical_dividend_member(uuid,uuid,uuid,uuid,uuid)') is null then return false;end if;
 execute 'select public.recovered_owner_historical_dividend_member($1,$2,$3,$4,$5)' into v using u,a,p,h,t;
 return coalesce(v,false);
end;$$;
revoke all on function public.rbr_is_reviewed_historical_dividend_extension(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.rbr_project(p_owner uuid,p_account uuid,p_portfolio uuid,p_manifest jsonb,p_rows jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare r jsonb;g jsonb;m jsonb;x jsonb;sr jsonb;f record;t record;ac record;mark record;orig jsonb;rows_count int:=0;seq int;src_date date;running numeric;amount numeric;kind text;seen_hash text[]:='{}';capital_used int[]:='{}';capital_book uuid[]:='{}';nontrade_used int[]:='{}';n int;dep numeric:=0;wd numeric:=0;divd numeric:=0;fee numeric:=0;vat numeric:=0;reversal numeric:=0;counts jsonb:='{}';action_list jsonb:='[]';aliases jsonb:='{}';dispose jsonb:=p_manifest->'disposition';rr jsonb;h record;zero jsonb:='{"n":"0","d":"1"}';unreal jsonb;netreal jsonb;gain jsonb;roi jsonb;neutral numeric;cur_n int:=0;
begin
 if not exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=p_account and p.id=p_portfolio and a.user_id=p_owner and p.user_id=p_owner and a.type='Investment' and a.currency='SAR' and coalesce(trim(a.owner),'')='' and coalesce(trim(p.owner),'')='' and not exists(select 1 from public.account_shares s where s.account_id=a.id)) then raise exception 'Owned unmatched broker scope';end if;
 if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 10000 or p_manifest->>'scope' is distinct from 'reviewed_complete_original_broker_source_recovery' or coalesce(p_manifest->>'document_pdf_sha','')!~'^[0-9a-f]{64}$' or coalesce(p_manifest->>'document_opening_sha','')!~'^[0-9a-f]{64}$' or p_manifest->>'document_pdf_sha'=p_manifest->>'document_opening_sha' or coalesce(p_manifest->>'neutral_owner_confirmation_hash','')!~'^[0-9a-f]{64}$' or coalesce(p_manifest->>'mark_hold_confirmation_hash','')!~'^[0-9a-f]{64}$' then raise exception 'Complete reviewed original source manifest required';end if;
 running:=(p_manifest->>'opening_sar')::numeric;
 for r in select value from jsonb_array_elements(p_rows) loop
  rows_count:=rows_count+1;kind:=r->>'kind';
  if (r->>'sequence')::int is distinct from rows_count or coalesce(r->>'extraction_hash','')!~'^[0-9a-f]{64}$' or r->>'extraction_hash'=any(seen_hash)
  or coalesce(r->>'source_document','') not in(p_manifest->>'document_pdf_sha',p_manifest->>'document_opening_sha') or coalesce(r->>'printed_page','')!~'^[1-9][0-9]{0,8}$' or coalesce(r->>'source_row','')!~'^[1-9][0-9]{0,8}$'
  or (r->>'source_document'=p_manifest->>'document_opening_sha' and (r->>'printed_page')::int not in (1,2))
  or (r->>'source_document'=p_manifest->>'document_pdf_sha' and (r->>'printed_page')::int<3)
  or coalesce(r->>'datetime','')!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$' or left(r->>'datetime',10)::date not between (p_manifest->>'source_start')::date and (p_manifest->>'source_end')::date
  or coalesce(kind,'') not in('initial','deposit','withdrawal','buy','sell','dividend','fee','vat','reversal') or jsonb_typeof(r->'amount_sar') is distinct from 'string' or coalesce(r->>'amount_sar','')!~'^-?[0-9]{1,13}\.[0-9]{5}$'
  or jsonb_typeof(r->'running_sar') is distinct from 'string' or coalesce(r->>'running_sar','')!~'^-?[0-9]{1,13}\.[0-9]{5}$' then raise exception 'Exact complete physical source row required';end if;
  seen_hash:=array_append(seen_hash,r->>'extraction_hash');amount:=(r->>'amount_sar')::numeric;running:=running+amount;
  if running<>(r->>'running_sar')::numeric or not ((kind='initial' and amount=0) or (kind in('deposit','sell','dividend') and amount>0) or (kind in('withdrawal','buy','fee','vat','reversal') and amount<0)) then raise exception 'Exact source running cash or sign differs';end if;
  if kind in('buy','sell') and (coalesce(r->>'currency','') not in('USD','SAR') or coalesce(r->>'symbol','')!~'^[A-Z0-9.]{1,20}$' or jsonb_typeof(r->'quantity') is distinct from 'string' or jsonb_typeof(r->'price') is distinct from 'string' or public.rbr_cmp(public.rbr_decimal(r->>'quantity'),zero)<=0 or public.rbr_cmp(public.rbr_decimal(r->>'price'),zero)<=0) then raise exception 'Original exact trade fields required';end if;
  if kind='reversal' and (r->>'quantity' is not null or r->>'price' is not null) then raise exception 'Reversal source cannot acquire invented quantity or price';end if;
  counts:=jsonb_set(counts,array[kind],to_jsonb(coalesce((counts->>kind)::int,0)+1),true);
  case kind when 'deposit' then dep:=dep+amount;when 'withdrawal' then wd:=wd-amount;when 'dividend' then divd:=divd+amount;when 'fee' then fee:=fee+amount;when 'vat' then vat:=vat+amount;when 'reversal' then reversal:=reversal+amount;else null;end case;
 end loop;
 if running<>(p_manifest->>'closing_sar')::numeric or counts is distinct from p_manifest->'source_counts' or rows_count<>(p_manifest->>'expected_rows')::int or (select count(distinct (row_source->>'source_document',row_source->>'printed_page',row_source->>'source_row')) from jsonb_array_elements(p_rows) row_source)<>rows_count then raise exception 'Source completeness/closing or physical identity differs';end if;
 -- Revalidate original live immutable canonical memberships and their actual preimages.
 for g in select value from jsonb_array_elements(p_manifest->'capital_groups') loop
  select j into orig from public.verified_native_capital_membership_batches b cross join lateral jsonb_array_elements(b.groups) j where b.id=(g->>'batch_id')::uuid and b.user_id=p_owner and b.account_id=p_account and j->>'id'=g->>'group_id' and not exists(select 1 from public.verified_native_capital_membership_revocations v where v.batch_id=b.id);
  if not found or jsonb_array_length(orig->'source_hashes')<>jsonb_array_length(g->'sequences') or not((orig->'source_hashes') @> (g->'prior_source_hashes') and (orig->'source_hashes') <@ (g->'prior_source_hashes')) then raise exception 'Existing original immutable capital group differs';end if;
  for m in select value from jsonb_array_elements(orig->'legacy_rows') loop
   select to_jsonb(i) actual into t from public.investment_transactions i where i.id=(m->>'id')::uuid and i.user_id=p_owner and i.account_id=p_account and public.is_native_economic_capital(i);
   if not found or t.actual is distinct from m->'prior_row' or (m->>'id')::uuid=any(capital_book) then raise exception 'Capital group book source changed or duplicated';end if;capital_book:=array_append(capital_book,(m->>'id')::uuid);
  end loop;
  for seq in select value::int from jsonb_array_elements_text(g->'sequences') loop
   select value into sr from jsonb_array_elements(p_rows) where (value->>'sequence')::int=seq;
   if not found or seq=any(capital_used) or sr->>'kind' is distinct from orig->>'type' or left(sr->>'datetime',10) is distinct from orig->>'date' or abs((sr->>'amount_sar')::numeric) is distinct from (orig->>'amount_sar')::numeric then raise exception 'Original source capital occurrence differs';end if;capital_used:=array_append(capital_used,seq);
  end loop;
 end loop;
 for m in select value from jsonb_array_elements(p_manifest->'supplemental_capital') loop
  seq:=(m->>'sequence')::int;select value into sr from jsonb_array_elements(p_rows) where (value->>'sequence')::int=seq;
  if not found or seq=any(capital_used) or sr->>'kind' not in('deposit','withdrawal') or (m->>'legacy_id')::uuid=any(capital_book) or m->>'review_basis' is distinct from 'recovered_source_occurrence_existing_book_no_new_cash' then raise exception 'Exact supplemental occurrence review required';end if;
  select i.id,i.date,i.type,i.total,i.updated_at into t from public.investment_transactions i where i.id=(m->>'legacy_id')::uuid and i.user_id=p_owner and i.account_id=p_account and public.is_native_economic_capital(i);
  if not found or t.date is distinct from m->>'expected_book_date' or t.updated_at is distinct from (m->>'expected_book_version')::timestamptz or t.type is distinct from sr->>'kind' or t.total is distinct from abs((sr->>'amount_sar')::numeric) then raise exception 'Supplemental existing capital row changed';end if;
  capital_book:=array_append(capital_book,t.id);capital_used:=array_append(capital_used,seq);
 end loop;
 if cardinality(capital_used)<>(select count(*) from jsonb_array_elements(p_rows) z where z->>'kind' in('deposit','withdrawal')) or cardinality(capital_book)<>cardinality(capital_used) or (select count(*) from public.investment_transactions i where i.user_id=p_owner and i.account_id=p_account and public.is_native_economic_capital(i))<>cardinality(capital_book) or (select coalesce(sum(case when i.type='deposit' then i.total else -i.total end),0) from public.investment_transactions i where i.user_id=p_owner and i.account_id=p_account and public.is_native_economic_capital(i))<>dep-wd then raise exception 'Complete source/economic capital membership required';end if;
 -- Every previously independently reviewed dividend and fee/VAT fact must match recovered
 -- native cash and exact original book preimage. No fee inferred from USD conversion.
 for m in select value from jsonb_array_elements(p_manifest->'nontrade_map') loop
  select ft.fact,ft.prior_row,ft.legacy_transaction_id,ft.kind into f from public.verified_native_nontrade_facts ft join public.verified_native_nontrade_batches b on b.id=ft.batch_id where ft.batch_id=(m->>'batch_id')::uuid and ft.source_hash=m->>'prior_source_hash' and ft.user_id=p_owner and ft.account_id=p_account and not exists(select 1 from public.verified_native_nontrade_revocations v where v.batch_id=b.id);
  if not found or not exists(select 1 from public.investment_transactions i where i.id=f.legacy_transaction_id and i.user_id=p_owner and to_jsonb(i)=f.prior_row) then raise exception 'Original nontrade source fact or book snapshot changed';end if;
  if f.kind='dividend_receipt' and jsonb_array_length(m->'sequences')<>1 or f.kind='trade_fee_vat' and jsonb_array_length(m->'sequences')<>2 or f.kind not in ('dividend_receipt','trade_fee_vat') then raise exception 'Exact source cost/dividend group required';end if;
  for seq in select value::int from jsonb_array_elements_text(m->'sequences') loop
   select value into sr from jsonb_array_elements(p_rows) where (value->>'sequence')::int=seq;
   if not found or seq=any(nontrade_used) or left(sr->>'datetime',10) is distinct from f.fact->>'source_date' or sr->>'symbol' is distinct from f.fact->>'symbol'
   or not coalesce((f.kind='dividend_receipt' and sr->>'kind'='dividend' and (sr->>'amount_sar')::numeric=(f.fact->>'source_receipt_sar')::numeric) or (f.kind='trade_fee_vat' and ((sr->>'kind'='fee' and -(sr->>'amount_sar')::numeric=(f.fact->>'source_fee_sar')::numeric) or (sr->>'kind'='vat' and -(sr->>'amount_sar')::numeric=(f.fact->>'source_vat_sar')::numeric))),false) then raise exception 'Original nontrade native occurrence differs';end if;nontrade_used:=array_append(nontrade_used,seq);
  end loop;
 end loop;
 if cardinality(nontrade_used)<>(select count(*) from jsonb_array_elements(p_rows) z where z->>'kind' in('dividend','fee','vat')) then raise exception 'Complete native distribution and cost evidence required';end if;
 -- Source split action facts independently persisted in old active source authority.
 for m in select value from jsonb_array_elements(p_manifest->'split_commits') loop
  select e.symbol,e.action,e.source_events into ac from public.exact_split_source_evidence e where e.id=(m->>'id')::uuid and e.user_id=p_owner and e.portfolio_id=p_portfolio and e.account_id=p_account and not exists(select 1 from public.exact_split_source_revocations v where v.commit_id=e.id);
  if not found or ac.action is distinct from m->'action' or ac.action->>'cash_in_lieu' is distinct from 'none_proven' or (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=ac.symbol and z->>'kind' in('buy','sell'))<>jsonb_array_length(ac.source_events) then raise exception 'Existing exact split source scope differs';end if;
  for x in select value from jsonb_array_elements(ac.source_events) loop
   if (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=ac.symbol and left(z->>'datetime',10)=x->>'trade_date' and substring(z->>'datetime',12)=x->>'trade_time' and z->>'kind'=x->>'type' and (z->>'quantity')::numeric=(x->>'quantity')::numeric and (z->>'price')::numeric=(x->>'price')::numeric and abs((z->>'amount_sar')::numeric)=(x->>'cash_sar')::numeric)<>1 then raise exception 'Original exact split execution mismatch';end if;
  end loop;
  action_list:=action_list||jsonb_build_array(jsonb_build_object('symbol',ac.symbol,'adjusted_date',ac.action->>'adjusted_trading_date','numerator',ac.action->>'numerator','denominator',ac.action->>'denominator'));
 end loop;
 for m in select value from jsonb_array_elements(p_manifest->'aliases') loop
  select c.symbol,c.source_events into ac from public.exact_execution_evidence_commits c where c.id=(m->>'commit_id')::uuid and c.user_id=p_owner and c.account_id=p_account and c.portfolio_id=p_portfolio and c.symbol=m->>'canonical_symbol' and not exists(select 1 from public.exact_execution_evidence_revocations v where v.commit_id=c.id);
  if not found or aliases ? (m->>'raw_symbol') or (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=m->>'raw_symbol' and z->>'kind' in('buy','sell'))<>jsonb_array_length(ac.source_events) then raise exception 'Existing reviewed listing alias source scope differs';end if;
  for x in select value from jsonb_array_elements(ac.source_events) loop
   if (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=m->>'raw_symbol' and left(z->>'datetime',10)=x->>'trade_date' and substring(z->>'datetime',12)=x->>'trade_time' and z->>'kind'=x->>'type' and (z->>'quantity')::numeric=(x->>'quantity')::numeric and (z->>'price')::numeric=(x->>'price')::numeric and abs((z->>'amount_sar')::numeric)=(x->>'cash_sar')::numeric)<>1 then raise exception 'Original exact alias execution mismatch';end if;
  end loop;
  aliases:=jsonb_set(aliases,array[m->>'raw_symbol'],to_jsonb(m->>'canonical_symbol'),true);
 end loop;
 if dispose is not null and jsonb_typeof(dispose)='object' then
  select e.source_events,e.symbol into ac from public.exact_corporate_cash_source_evidence e where e.id=(dispose->>'cash_evidence_id')::uuid and e.user_id=p_owner and e.account_id=p_account and e.portfolio_id=p_portfolio and e.symbol=dispose->>'symbol' and not exists(select 1 from public.exact_corporate_cash_source_revocations v where v.commit_id=e.id);
  if not found or coalesce(dispose->>'official_fact_sha','')!~'^[0-9a-f]{64}$' or dispose->>'official_fact_sha' is distinct from encode(sha256(convert_to(
   '{"symbol":'||to_json(dispose->>'symbol')::text||',"numerator":'||to_json(dispose->>'numerator')::text||',"denominator":'||to_json(dispose->>'denominator')::text||',"effective_at":'||to_json(dispose->>'effective_at')::text||',"adjusted_trading_date":'||to_json(dispose->>'adjusted_date')::text||',"exchange_url":'||to_json(dispose->>'exchange_url')::text||',"issuer_url":'||to_json(dispose->>'issuer_url')::text||'}','UTF8')),'hex')
   or coalesce(dispose->>'exchange_url','')!~'^https://' or coalesce(dispose->>'issuer_url','')!~'^https://' or not exists(select 1 from public.holdings where user_id=p_owner and portfolio_id=p_portfolio and symbol=ac.symbol and quantity=0) or (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=ac.symbol and z->>'kind' in('buy','sell','reversal'))<>jsonb_array_length(ac.source_events) then raise exception 'Independent split action, complete original reversal cash and owner zero required';end if;
  for x in select value from jsonb_array_elements(ac.source_events) loop
   if (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=ac.symbol and left(z->>'datetime',10)=x->>'source_date' and substring(z->>'datetime',12)=x->>'source_time' and (z->>'amount_sar')::numeric=(x->>'signed_sar')::numeric and z->>'kind'=case when x->>'kind'='corporate_reversal_cash' then 'reversal' else x->>'kind' end)<>1 then raise exception 'Original corporate source occurrence mismatch';end if;
  end loop;
  action_list:=action_list||jsonb_build_array(jsonb_build_object('symbol',ac.symbol,'adjusted_date',dispose->>'adjusted_date','numerator',dispose->>'numerator','denominator',dispose->>'denominator'));
 else dispose:=null;end if;
 rr:=public.rbr_replay(p_rows,action_list,aliases,dispose);
 for h in select symbol,quantity from public.holdings where user_id=p_owner and portfolio_id=p_portfolio loop
  if rr->'quantities'->h.symbol is null or public.rbr_cmp(rr->'quantities'->h.symbol,public.rbr_decimal(h.quantity::text))<>0 then raise exception 'All actual holdings must match source quantities';end if;if h.quantity<>0 then cur_n:=cur_n+1;end if;
 end loop;
 if (select count(*) from public.holdings where user_id=p_owner and portfolio_id=p_portfolio)<>(select count(*) from jsonb_object_keys(rr->'quantities')) then raise exception 'Actual history symbol scope incomplete';end if;
 select s.* into mark from public.broker_statement_snapshots s where s.id=(p_manifest->>'mark_id')::uuid and s.user_id=p_owner and s.account_id=p_account and s.portfolio_id=p_portfolio and s.currency='SAR' and not exists(select 1 from public.broker_statement_snapshots n where n.supersedes_id=s.id);
 if not found or mark.gross_deposits<>dep or mark.gross_withdrawals<>wd or mark.as_of_date<(p_manifest->>'source_end')::date or mark.mark_hash is distinct from p_manifest->>'mark_hash' or not public.rbr_cash_basis_matches(p_owner,p_account,p_portfolio,mark.id,mark.broker_cash) or exists(select 1 from public.investment_transactions i where i.user_id=p_owner and i.account_id=p_account and i.date>(p_manifest->>'source_end') and i.date<=mark.as_of_date::text and (i.type in('buy','sell','dividend') or public.is_native_economic_capital(i)) and not (i.type='dividend' and public.rbr_is_reviewed_historical_dividend_extension(p_owner,p_account,p_portfolio,mark.id,i.id))) then raise exception 'Historical independently confirmed owner mark/capital/cutoff differs';end if;
 neutral:=mark.broker_cash-running;unreal:=public.rbr_op(public.rbr_decimal(mark.equities_value::text),rr->'open_settled_basis','-');
 netreal:=public.rbr_op(rr->'realized_settled_before_explicit_charges',public.rbr_decimal((fee+vat)::text),'+');
 gain:=public.rbr_op(public.rbr_op(public.rbr_op(netreal,public.rbr_decimal(divd::text),'+'),unreal,'+'),public.rbr_decimal(neutral::text),'+');
 if public.rbr_cmp(gain,public.rbr_decimal((mark.equities_value+mark.broker_cash-dep+wd)::text))<>0 or dep<=wd then raise exception 'Exact dated native economic decomposition differs';end if;
 roi:=public.rbr_op(public.rbr_op(gain,public.rbr_rat(100),'*'),public.rbr_decimal((dep-wd)::text),'/');
 return rr||jsonb_build_object('status','reviewed_recovered_dated_source_economics','historical_only',true,'financial_posting',false,'original_identity_restored',false,'source_count',rows_count,'source_counts',counts,'capital_members',cardinality(capital_used),'nontrade_occurrences',cardinality(nontrade_used),'current_position_count',cur_n,'source_end',p_manifest->>'source_end','as_of_date',mark.as_of_date,'gross_deposits',dep::text,'gross_withdrawals',wd::text,'net_capital',(dep-wd)::text,'source_cash',running::text,'owner_cash',mark.broker_cash::text,'equities',mark.equities_value::text,'fee',fee::text,'vat',vat::text,'dividends',divd::text,'neutral_cutoff_difference',neutral::text,'realized_after_known_charges',netreal,'unrealized_source_basis',unreal,'gain',gain,'roi_percent',roi,'bank_routing_closed',false,'per_symbol_fee_allocation',false);
end$$;
revoke all on function public.rbr_project(uuid,uuid,uuid,jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_broker_source_review(p_id uuid,p_owner uuid,p_account uuid,p_portfolio uuid,p_manifest jsonb,p_rows jsonb,p_pdf bytea,p_opening bytea,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;old public.recovered_broker_source_reviews%rowtype;digest text;
begin
 digest:=encode(sha256(convert_to(jsonb_build_array(p_manifest,p_rows)::text,'UTF8')),'hex');
 if actor is null or actor=p_owner or p_id is null or p_pdf is null or p_opening is null or octet_length(p_pdf) not between 1 and 20000000 or octet_length(p_opening) not between 1 and 20000000 or encode(sha256(p_pdf),'hex') is distinct from p_manifest->>'document_pdf_sha' or encode(sha256(p_opening),'hex') is distinct from p_manifest->>'document_opening_sha' or digest is distinct from p_digest then raise exception 'Independent exact original bytes and row manifest required';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||p_portfolio::text,213280));
 r:=public.rbr_project(p_owner,p_account,p_portfolio,p_manifest,p_rows);
 select * into old from public.recovered_broker_source_reviews where id=p_id or (user_id=p_owner and portfolio_id=p_portfolio and manifest_hash=digest);
 if found then if old.id=p_id and old.user_id=p_owner and old.account_id=p_account and old.portfolio_id=p_portfolio and old.manifest=p_manifest and old.source_rows=p_rows and old.result=r and old.intake_actor=actor then return jsonb_build_object('status','already_retained','financial_posting',false);end if;raise exception 'Conflicting recovered source review';end if;
 if exists(select 1 from public.recovered_broker_source_reviews where user_id=p_owner and portfolio_id=p_portfolio) then raise exception 'Existing recovered scope requires independent supersession review';end if;
 insert into public.recovered_broker_source_reviews(id,user_id,account_id,portfolio_id,manifest,source_rows,manifest_hash,result,intake_actor) values(p_id,p_owner,p_account,p_portfolio,p_manifest,p_rows,digest,r,actor);
 return jsonb_build_object('status','retained_original_bytes_source_recovery','financial_posting',false);
end$$;
revoke all on function public.retain_recovered_broker_source_review(uuid,uuid,uuid,uuid,jsonb,jsonb,bytea,bytea,text) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_broker_source_review(uuid,uuid,uuid,uuid,jsonb,jsonb,bytea,bytea,text) to finova_source_custodian;

create function public.confirm_recovered_broker_source_review(p_id uuid,p_manifest jsonb,p_rows jsonb,p_pdf bytea,p_opening bytea,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();o public.recovered_broker_source_reviews%rowtype;prior public.recovered_broker_source_confirmations%rowtype;r jsonb;
begin
 select * into o from public.recovered_broker_source_reviews where id=p_id for update;
 if not found or actor is null or actor in(o.user_id,o.intake_actor) or p_pdf is null or p_opening is null or encode(sha256(p_pdf),'hex') is distinct from o.manifest->>'document_pdf_sha' or encode(sha256(p_opening),'hex') is distinct from o.manifest->>'document_opening_sha' or p_manifest is distinct from o.manifest or p_rows is distinct from o.source_rows or p_digest is distinct from o.manifest_hash or encode(sha256(convert_to(jsonb_build_array(p_manifest,p_rows)::text,'UTF8')),'hex') is distinct from o.manifest_hash then raise exception 'Separate independent original-byte source confirmation required';end if;
 r:=public.rbr_project(o.user_id,o.account_id,o.portfolio_id,p_manifest,p_rows);if r is distinct from o.result then raise exception 'Recovered financial source scope changed';end if;
 select * into prior from public.recovered_broker_source_confirmations where review_id=p_id;
 if found and (prior.reviewer_actor<>actor or prior.manifest_hash<>o.manifest_hash) then raise exception 'Conflicting source confirmation';end if;
 if not found then insert into public.recovered_broker_source_confirmations values(p_id,actor,o.manifest_hash,now());end if;
 return r||jsonb_build_object('persisted',true,'review_id',p_id);
end$$;
revoke all on function public.confirm_recovered_broker_source_review(uuid,jsonb,jsonb,bytea,bytea,text) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_broker_source_review(uuid,jsonb,jsonb,bytea,bytea,text) to finova_source_reviewer;

create function public.read_my_recovered_broker_source_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid();o public.recovered_broker_source_reviews%rowtype;r jsonb;outrows jsonb:='[]';
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved owner admin required';end if;
 for o in select s.* from public.recovered_broker_source_reviews s join public.recovered_broker_source_confirmations c on c.review_id=s.id and c.manifest_hash=s.manifest_hash and c.reviewer_actor<>s.intake_actor and c.reviewer_actor<>s.user_id where s.user_id=uid loop
  begin
   r:=public.rbr_project(o.user_id,o.account_id,o.portfolio_id,o.manifest,o.source_rows);if r is distinct from o.result then raise exception 'Stale reviewed scope';end if;
   outrows:=outrows||jsonb_build_array((r-'quantities')||jsonb_build_object('review_id',o.id,'portfolio_id',o.portfolio_id,'account_id',o.account_id));
  exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',o.id,'status','recovery_scope_stale','financial_posting',false));end;
 end loop;return outrows;
end$$;
revoke all on function public.read_my_recovered_broker_source_reviews() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_broker_source_reviews() to authenticated;
