-- TEST ONLY. Immutable native statement non-trade evidence; no ledger mutation, no cash posting.
-- Scope: one owned SAR broker account/sleeve, source-native SAR receipts and explicit fees/VAT.
-- Native statement receipt is not gross dividend entitlement; no inferred taxes or FX.
create table public.verified_native_nontrade_batches(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id),anchor_id uuid not null references public.reconciliation_adjustments(id),
 expected_cash numeric not null,source_start date not null,source_end date not null,source_statement_close numeric not null,
 manifest_hash text not null check(manifest_hash ~ '^[a-f0-9]{64}$'),reviewed_plan jsonb not null,summary jsonb not null,
 created_at timestamptz not null default now(),check(source_start<=source_end)
);
create table public.verified_native_nontrade_facts(
 batch_id uuid not null references public.verified_native_nontrade_batches(id) on delete restrict,
 user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id),
 legacy_transaction_id uuid not null,source_hash text not null check(source_hash ~ '^[a-f0-9]{64}$'),
 kind text not null check(kind in('dividend_receipt','trade_fee_vat')),prior_row jsonb not null,fact jsonb not null,
 primary key(batch_id,source_hash),unique(batch_id,legacy_transaction_id,kind)
);
create table public.verified_native_nontrade_revocations(
 batch_id uuid primary key references public.verified_native_nontrade_batches(id) on delete restrict,
 user_id uuid not null references auth.users(id),anchor_id uuid not null references public.reconciliation_adjustments(id),
 expected_cash numeric not null,reason text not null check(length(trim(reason))>=12),created_at timestamptz not null default now()
);
alter table public.verified_native_nontrade_batches enable row level security;
alter table public.verified_native_nontrade_facts enable row level security;
alter table public.verified_native_nontrade_revocations enable row level security;
revoke all on public.verified_native_nontrade_batches,public.verified_native_nontrade_facts,public.verified_native_nontrade_revocations from public,anon,authenticated,service_role;
grant select on public.verified_native_nontrade_batches,public.verified_native_nontrade_facts,public.verified_native_nontrade_revocations to authenticated;
create policy own_native_nontrade_batch on public.verified_native_nontrade_batches for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=verified_native_nontrade_batches.account_id and p.id=verified_native_nontrade_batches.portfolio_id and a.user_id=(select auth.uid()) and p.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null));
create policy own_native_nontrade_fact on public.verified_native_nontrade_facts for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.verified_native_nontrade_batches b where b.id=batch_id and b.user_id=(select auth.uid())));
create policy own_native_nontrade_revocation on public.verified_native_nontrade_revocations for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.verified_native_nontrade_batches b where b.id=batch_id and b.user_id=(select auth.uid())));
create function public.deny_native_nontrade_mutation() returns trigger language plpgsql security invoker set search_path='' as $$begin raise exception 'Immutable native statement evidence; audited revocation required';end;$$;
revoke all on function public.deny_native_nontrade_mutation() from public,anon,authenticated,service_role;
create trigger native_nontrade_batch_immutable before update or delete on public.verified_native_nontrade_batches for each row execute function public.deny_native_nontrade_mutation();
create trigger native_nontrade_fact_immutable before update or delete on public.verified_native_nontrade_facts for each row execute function public.deny_native_nontrade_mutation();
create trigger native_nontrade_revocation_immutable before update or delete on public.verified_native_nontrade_revocations for each row execute function public.deny_native_nontrade_mutation();

create function public.native_nontrade_decimal(p jsonb,p_key text,p_signed boolean default false) returns numeric
language plpgsql immutable set search_path='' as $$
declare v text:=p->>p_key;
begin
 if jsonb_typeof(p->p_key) is distinct from 'string' or v is null or v !~ '^-?[0-9]{1,18}(\.[0-9]{1,18})?$'
  or (not p_signed and v::numeric<0) then raise exception 'Exact decimal string required: %',p_key;end if;
 return v::numeric;
end;$$;
revoke all on function public.native_nontrade_decimal(jsonb,text,boolean) from public,anon,authenticated,service_role;

-- Pure exact source preview; reference conversion is a comparison only, never execution FX.
create function public.preview_verified_native_nontrade(p jsonb) returns jsonb language plpgsql immutable security definer set search_path='' as $$
declare e jsonb;facts jsonb:='[]'; seen_hashes text[]:='{}'; seen_rows uuid[]:='{}'; rid uuid;
 start_d date:=(p->>'source_start')::date; end_d date:=(p->>'source_end')::date;sd date;bd date;
 expected_cash numeric;closing numeric; native_amt numeric; book_amt numeric; reference_amt numeric; fee numeric; vat numeric; gross numeric; reported_trade numeric; net_signed numeric; delta numeric;
 d_source numeric:=0; d_reference numeric:=0; f_total numeric:=0; t_total numeric:=0;
 count_div integer:=0;count_diff integer:=0; count_trade integer:=0; item_quality text;
begin
 if jsonb_typeof(p) is distinct from 'object' or exists(select 1 from jsonb_object_keys(p) k where k not in ('id','account_id','portfolio_id','anchor_id','expected_cash','source_start','source_end','source_statement_close','scope_kind','native_currency','reference_fx','manifest_hash','events','reviewed_preview_hash')) or exists(select 1 from jsonb_each(p) j where j.key<>'events' and jsonb_typeof(j.value) is distinct from 'string') then raise exception 'Sanitized source-only manifest required; extra metadata rejected';end if;
 expected_cash:=public.native_nontrade_decimal(p,'expected_cash',true);closing:=public.native_nontrade_decimal(p,'source_statement_close',true);
 if p->>'scope_kind' is distinct from 'explicit_reviewed_nontrade_event_window_not_statement_header' or p->>'native_currency' is distinct from 'SAR' or p->>'reference_fx' is distinct from '3.75' or start_d is null or end_d is null or start_d>end_d
  or jsonb_typeof(p->'events') is distinct from 'array' or jsonb_array_length(p->'events') not between 1 and 5000 then raise exception 'Complete native SAR reviewed source scope required';end if;
 for e in select value from jsonb_array_elements(p->'events') loop
  if jsonb_typeof(e) is distinct from 'object' or exists(select 1 from jsonb_each(e) j where jsonb_typeof(j.value) is distinct from 'string') or exists(select 1 from jsonb_object_keys(e) k where k not in ('kind','legacy_transaction_id','source_hash','symbol','source_date','expected_date','expected_total','expected_currency','expected_type','expected_updated_at','source_basis') and not ((e->>'kind'='dividend_receipt' and k='source_receipt_sar') or (e->>'kind'='trade_fee_vat' and k in('trade_cash_basis','trade_source_hash','source_quantity','source_price_sar','source_gross_sar','source_reported_trade_cash_sar','source_fee_sar','source_vat_sar','source_net_signed_sar')))) then raise exception 'Sanitized source-only event and decimal string required; extra metadata rejected';end if;
  rid:=(e->>'legacy_transaction_id')::uuid;sd:=(e->>'source_date')::date;bd:=(e->>'expected_date')::date;
  if rid is null or rid=any(seen_rows) or e->>'source_hash' is null or e->>'source_hash' !~ '^[a-f0-9]{64}$' or e->>'source_hash'=any(seen_hashes)
   or e->>'symbol' is null or e->>'symbol' !~ '^[A-Z0-9.\-]{1,20}$' or sd is null or bd is null or sd not between start_d and end_d or bd>end_d
   or e->>'expected_updated_at' is null or (e->>'expected_updated_at')::timestamptz is null
   or e->>'expected_currency' is null or e->>'expected_currency' not in ('SAR','USD') then raise exception 'Invalid or duplicate source event/ledger identity';end if;
  seen_rows:=array_append(seen_rows,rid);seen_hashes:=array_append(seen_hashes,e->>'source_hash');
  book_amt:=public.native_nontrade_decimal(e,'expected_total',false);
  if book_amt<=0 then raise exception 'Positive legacy amount required';end if;
  reference_amt:=book_amt*case when e->>'expected_currency'='USD' then 3.75 else 1 end;
  if e->>'kind'='dividend_receipt' then
   if e->>'expected_type' is distinct from 'dividend' or e->>'source_basis' is distinct from 'native_statement_receipt_not_gross_entitlement' then raise exception 'Dividend receipt source required';end if;
   native_amt:=public.native_nontrade_decimal(e,'source_receipt_sar',false);
   if native_amt<=0 then raise exception 'Positive native receipt required';end if;
   delta:=native_amt-reference_amt;
   item_quality:=case when delta=0 and sd=bd then 'source_receipt_reference_matched' else 'source_receipt_divergence_review' end;
   count_div:=count_div+1; if item_quality='source_receipt_divergence_review' then count_diff:=count_diff+1;end if;
   d_source:=d_source+native_amt;d_reference:=d_reference+reference_amt;
   facts:=facts||jsonb_build_array(e||jsonb_build_object('native_currency','SAR','quality',item_quality,'source_receipt_sar',native_amt::text,'legacy_reference_sar',reference_amt::text,'source_minus_legacy_reference_sar',delta::text,'gross_entitlement','unavailable','withholding_tax','unavailable'));
  elsif e->>'kind'='trade_fee_vat' then
   if e->>'expected_type' not in('buy','sell') or e->>'source_basis' is distinct from 'explicit_separate_fee_vat_statement_lines' or e->>'trade_cash_basis' is distinct from 'gross_excludes_separate_fee_vat'
    or e->>'trade_source_hash' is null or e->>'trade_source_hash' !~ '^[a-f0-9]{64}$' or e->>'trade_source_hash'=e->>'source_hash' or sd<>bd then raise exception 'Explicit separate fee/VAT with gross-only trade identity required';end if;
   gross:=public.native_nontrade_decimal(e,'source_gross_sar',false);
   reported_trade:=public.native_nontrade_decimal(e,'source_reported_trade_cash_sar',false);
   fee:=public.native_nontrade_decimal(e,'source_fee_sar',false);vat:=public.native_nontrade_decimal(e,'source_vat_sar',false);
   net_signed:=public.native_nontrade_decimal(e,'source_net_signed_sar',true);
   if gross<=0 or gross<>reported_trade or gross<>public.native_nontrade_decimal(e,'source_quantity',false)*public.native_nontrade_decimal(e,'source_price_sar',false)
    or fee+vat<=0 or net_signed is distinct from (case when e->>'expected_type'='buy' then -gross else gross end)-fee-vat then raise exception 'Explicit fee/VAT source cash identity does not balance';end if;
   f_total:=f_total+fee;t_total:=t_total+vat;count_trade:=count_trade+1;
   facts:=facts||jsonb_build_array(e||jsonb_build_object('native_currency','SAR','quality','explicit_separate_trade_cost_source','fee_component_identity',encode(sha256(convert_to('native-fee-v1:'||(e->>'source_hash')||':fee','UTF8')),'hex'),'vat_component_identity',encode(sha256(convert_to('native-fee-v1:'||(e->>'source_hash')||':vat','UTF8')),'hex'),'legacy_gross_reference_sar',reference_amt::text,'gross_reference_difference_sar',(gross-reference_amt)::text,'source_net_signed_sar',net_signed::text));
  else raise exception 'Unsupported source event; no inferred fee or adjustment';end if;
 end loop;
 return jsonb_build_object('coverage_kind','explicit_reviewed_nontrade_event_window_not_statement_header','reviewed_preview_hash',encode(sha256(convert_to((p-'reviewed_preview_hash')::text,'UTF8')),'hex'),'facts',facts,'dividend_count',count_div,'dividend_divergence_count',count_diff,'native_dividend_receipts_sar',d_source::text,'legacy_dividend_reference_sar',d_reference::text,'dividend_reference_difference_sar',(d_source-d_reference)::text,'explicit_fee_trade_count',count_trade,'explicit_trade_fees_sar',f_total::text,'explicit_trade_vat_sar',t_total::text,'explicit_trade_cost_sar',(f_total+t_total)::text,'covered_nontrade_net_source_sar',(d_source-f_total-t_total)::text,'net_realized','unavailable_without_complete_execution_and_cost_coverage','source_statement_close_sar',closing::text,'current_available_cash_sar',expected_cash::text,'difference_current_available_minus_statement_close_sar',(expected_cash-closing)::text,'cash_equivalence','unverified_different_cutoff_or_definition','ledger_mutated',false,'source_evidence_only',true);
end;$$;
revoke all on function public.preview_verified_native_nontrade(jsonb) from public,anon,service_role;
grant execute on function public.preview_verified_native_nontrade(jsonb) to authenticated;

create function public.native_nontrade_row_snapshot(t public.investment_transactions) returns jsonb language sql stable set search_path='' as $$
select to_jsonb(t)
$$;
revoke all on function public.native_nontrade_row_snapshot(public.investment_transactions) from public,anon,authenticated,service_role;

create function public.assert_native_nontrade_anchor(p_account uuid,p_portfolio uuid,p_anchor uuid,p_cash numeric) returns void
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); today date:=timezone('Asia/Riyadh',now())::date;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required';end if;
 perform 1 from public.accounts where user_id=uid and id=p_account and type='Investment' and currency='SAR' and balance=p_cash and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned SAR broker exact current cash changed';end if;
 perform 1 from public.investment_portfolios where id=p_portfolio and user_id=uid and account_id=p_account and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned broker portfolio required';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=p_anchor and user_id=uid and entity_type='account' and entity_id=p_account and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=p_cash) then raise exception 'Current independently confirmed cash anchor required';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current period locked';end if;
end;$$;
revoke all on function public.assert_native_nontrade_anchor(uuid,uuid,uuid,numeric) from public,anon,authenticated,service_role;

create function public.native_nontrade_financial_snapshot(p_uid uuid) returns jsonb
language sql volatile security definer set search_path='' as $$
 select jsonb_build_object(
 'accounts',(select jsonb_agg(to_jsonb(x) order by x.id) from public.accounts x where x.user_id=p_uid),
 'bank_transactions',(select jsonb_agg(to_jsonb(x) order by x.id) from public.transactions x where x.user_id=p_uid),
 'portfolios',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_portfolios x where x.user_id=p_uid),
 'all_trades',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_transactions x where x.user_id=p_uid),
 'holdings',(select jsonb_agg(to_jsonb(x) order by x.id) from public.holdings x where x.user_id=p_uid),
 'lots',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_cost_lots x where x.user_id=p_uid),
 'anchors',(select jsonb_agg(to_jsonb(x) order by x.id) from public.reconciliation_adjustments x where x.user_id=p_uid),
 'broker_marks',(select jsonb_agg(to_jsonb(x) order by x.id) from public.broker_statement_snapshots x where x.user_id=p_uid),
 'prior_audits',(select jsonb_agg(to_jsonb(x) order by x.id) from public.verified_trade_history_repairs x where x.user_id=p_uid));
$$;
revoke all on function public.native_nontrade_financial_snapshot(uuid) from public,anon,authenticated,service_role;
create function public.commit_verified_native_nontrade(p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();today date:=timezone('Asia/Riyadh',now())::date; idv uuid:=(p->>'id')::uuid;aid uuid:=(p->>'account_id')::uuid;pid uuid:=(p->>'portfolio_id')::uuid;anchor uuid:=(p->>'anchor_id')::uuid;
 cash numeric; end_d date:=(p->>'source_end')::date;start_d date:=(p->>'source_start')::date; summary jsonb; f jsonb; b public.verified_native_nontrade_batches%rowtype; t public.investment_transactions%rowtype;
 before_capital numeric;before_holdings jsonb;before_lots jsonb;before_rows jsonb;after_rows jsonb;before_financial jsonb;n integer;
begin
 cash:=public.native_nontrade_decimal(p,'expected_cash',true);
 if idv is null or aid is null or pid is null or anchor is null or end_d is null or end_d>today or p->>'manifest_hash' is null or p->>'manifest_hash' !~ '^[a-f0-9]{64}$' then raise exception 'Reviewed source manifest, scope and cutoff required';end if;
 perform public.assert_native_nontrade_anchor(aid,pid,anchor,cash);
 select * into b from public.verified_native_nontrade_batches where id=idv and user_id=uid;
 if found then
  if b.reviewed_plan is distinct from p or exists(select 1 from public.verified_native_nontrade_revocations where batch_id=idv) then raise exception 'Conflicting or revoked native evidence retry';end if;
  if exists(select 1 from public.verified_native_nontrade_facts f left join public.investment_transactions x on x.id=f.legacy_transaction_id and x.user_id=uid and x.account_id=aid and x.portfolio_id=pid where f.batch_id=idv and (x.id is null or public.native_nontrade_row_snapshot(x) is distinct from f.prior_row)) then raise exception 'Native evidence retry is stale';end if;
  return b.summary||jsonb_build_object('ok',true,'already_recorded',true,'id',idv::text);
 end if;
 summary:=public.preview_verified_native_nontrade(p);
 if p->>'reviewed_preview_hash' is distinct from summary->>'reviewed_preview_hash' then raise exception 'Reviewed preview hash missing or changed';end if;
 -- Scope completeness for dividends only. Explicit fee coverage limited to disclosed charge lines.
 perform 1 from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid order by id for share;
 select count(*) into n from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid and type='dividend' and date>=start_d::text and date<=end_d::text;
 if n is distinct from (summary->>'dividend_count')::integer then raise exception 'Incomplete dividend book coverage for reviewed statement interval';end if;
 before_capital:=public.verified_bundle_capital(aid,'SAR');
 before_financial:=public.native_nontrade_financial_snapshot(uid);
 select jsonb_agg(to_jsonb(h) order by id) into before_holdings from public.holdings h where user_id=uid and portfolio_id=pid;
 select jsonb_agg(to_jsonb(l) order by id) into before_lots from public.investment_cost_lots l where user_id=uid and portfolio_id=pid;
 select jsonb_agg(to_jsonb(x) order by x.id) into before_rows from public.investment_transactions x where x.user_id=uid and x.account_id=aid and x.portfolio_id=pid;
 for f in select value from jsonb_array_elements(summary->'facts') loop
  select * into t from public.investment_transactions where id=(f->>'legacy_transaction_id')::uuid and user_id=uid and account_id=aid and portfolio_id=pid;
  if not found or t.symbol is distinct from f->>'symbol' or t.type is distinct from f->>'expected_type' or t.date is distinct from f->>'expected_date' or t.currency is distinct from f->>'expected_currency'
   or t.total is distinct from (f->>'expected_total')::numeric or t.updated_at is distinct from (f->>'expected_updated_at')::timestamptz then raise exception 'Native evidence exact source-to-book CAS mismatch';end if;
  if f->>'kind'='trade_fee_vat' then
   if t.quantity is distinct from (f->>'source_quantity')::numeric or coalesce(nullif(to_jsonb(t)->>'fees','')::numeric,0)<>0
     or exists(select 1 from public.investment_transactions fee_row where fee_row.user_id=uid and fee_row.account_id=aid and fee_row.portfolio_id=pid and fee_row.type in('fee','vat','tax') and fee_row.date>=start_d::text and fee_row.date<=end_d::text)
   then raise exception 'Fee source trade mismatch or existing book costs require exact reviewed linkage; no duplicate fee inference';end if;
  end if;
  if f->>'kind'='dividend_receipt' and (t.date<start_d::text or t.date>end_d::text) then raise exception 'Dividend row outside scope';end if;
  if exists(select 1 from public.verified_native_nontrade_facts q where q.user_id=uid and q.account_id=aid and q.portfolio_id=pid
     and (q.source_hash=f->>'source_hash' or (q.legacy_transaction_id=t.id and q.kind=f->>'kind'))
     and not exists(select 1 from public.verified_native_nontrade_revocations v where v.batch_id=q.batch_id)) then raise exception 'Active source evidence already exists; never double-count';end if;
 end loop;
 insert into public.verified_native_nontrade_batches(id,user_id,account_id,portfolio_id,anchor_id,expected_cash,source_start,source_end,source_statement_close,manifest_hash,reviewed_plan,summary)
 values(idv,uid,aid,pid,anchor,cash,start_d,end_d,public.native_nontrade_decimal(p,'source_statement_close',true),p->>'manifest_hash',p,summary-'facts');
 for f in select value from jsonb_array_elements(summary->'facts') loop
  select * into t from public.investment_transactions where id=(f->>'legacy_transaction_id')::uuid and user_id=uid and account_id=aid and portfolio_id=pid;
  insert into public.verified_native_nontrade_facts values(idv,uid,aid,pid,t.id,f->>'source_hash',f->>'kind',public.native_nontrade_row_snapshot(t),f);
 end loop;
 select jsonb_agg(to_jsonb(x) order by x.id) into after_rows from public.investment_transactions x where x.user_id=uid and x.account_id=aid and x.portfolio_id=pid;
 if after_rows is distinct from before_rows or (select jsonb_agg(to_jsonb(h) order by id) from public.holdings h where user_id=uid and portfolio_id=pid) is distinct from before_holdings
 or (select jsonb_agg(to_jsonb(l) order by id) from public.investment_cost_lots l where user_id=uid and portfolio_id=pid) is distinct from before_lots
 or public.verified_bundle_capital(aid,'SAR') is distinct from before_capital or (select balance from public.accounts where id=aid and user_id=uid) is distinct from cash or public.native_nontrade_financial_snapshot(uid) is distinct from before_financial then raise exception 'Financial invariant failed; rollback evidence';end if;
 return (summary-'facts')||jsonb_build_object('ok',true,'already_recorded',false,'id',idv::text,'economic_capital_sar',before_capital::text);
end;$$;
revoke all on function public.commit_verified_native_nontrade(jsonb) from public,anon,service_role;
grant execute on function public.commit_verified_native_nontrade(jsonb) to authenticated;

create function public.read_verified_native_nontrade(p_account uuid,p_portfolio uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); facts jsonb;batches jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required';end if;
 if not exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=p_account and p.id=p_portfolio and a.user_id=uid and p.user_id=uid and a.type='Investment' and a.currency='SAR' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null) then raise exception 'Owned personal broker scope required';end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',b.id::text,'summary',b.summary,'source_start',b.source_start::text,'source_end',b.source_end::text,'manifest_hash',b.manifest_hash) order by b.created_at),'[]'::jsonb) into batches
 from public.verified_native_nontrade_batches b where b.user_id=uid and b.account_id=p_account and b.portfolio_id=p_portfolio and not exists(select 1 from public.verified_native_nontrade_revocations v where v.batch_id=b.id);
 select coalesce(jsonb_agg(q.fact||jsonb_build_object('batch_id',q.batch_id::text,'row_freshness',case when x.id is not null and public.native_nontrade_row_snapshot(x)=q.prior_row and
 (q.kind<>'trade_fee_vat' or not exists(select 1 from public.investment_transactions cost_row join public.verified_native_nontrade_batches b on b.id=q.batch_id where cost_row.user_id=uid and cost_row.account_id=p_account and cost_row.portfolio_id=p_portfolio and cost_row.type in('fee','vat','tax') and cost_row.date>=b.source_start::text and cost_row.date<=b.source_end::text))
 then 'exact_prior_row' else 'stale_requires_review' end) order by q.fact->>'source_date',q.source_hash),'[]'::jsonb) into facts
 from public.verified_native_nontrade_facts q left join public.investment_transactions x on x.id=q.legacy_transaction_id and x.user_id=uid and x.account_id=p_account and x.portfolio_id=p_portfolio
 where q.user_id=uid and q.account_id=p_account and q.portfolio_id=p_portfolio and not exists(select 1 from public.verified_native_nontrade_revocations v where v.batch_id=q.batch_id);
 return jsonb_build_object('accountId',p_account::text,'portfolioId',p_portfolio::text,'batches',batches,'facts',facts,'settlement_posted',false,'not_roi',true);
end;$$;
revoke all on function public.read_verified_native_nontrade(uuid,uuid) from public,anon,service_role;
grant execute on function public.read_verified_native_nontrade(uuid,uuid) to authenticated;

-- Append-only revocation: no original row or account movement to undo. Require exact batch manifest and fresh available-cash anchor.
create function public.revoke_verified_native_nontrade(p_batch uuid,p_manifest_hash text,p_anchor uuid,p_expected_cash text,p_reason text) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); b public.verified_native_nontrade_batches%rowtype; r public.verified_native_nontrade_revocations%rowtype;cash numeric;before_financial jsonb;
begin
 cash:=public.native_nontrade_decimal(jsonb_build_object('v',p_expected_cash),'v',true);
 if length(trim(coalesce(p_reason,''))) not between 12 and 500 then raise exception 'Reviewed revocation reason required';end if;
 select * into b from public.verified_native_nontrade_batches where id=p_batch and user_id=uid;
 if not found or b.manifest_hash is distinct from p_manifest_hash then raise exception 'Exact native evidence batch manifest required';end if;
 perform public.assert_native_nontrade_anchor(b.account_id,b.portfolio_id,p_anchor,cash);
 select * into r from public.verified_native_nontrade_revocations where batch_id=p_batch and user_id=uid;
 if found then
  if r.anchor_id is distinct from p_anchor or r.expected_cash is distinct from cash or r.reason is distinct from trim(p_reason) then raise exception 'Conflicting evidence revocation retry';end if;
  return jsonb_build_object('ok',true,'already_revoked',true,'ledger_mutated',false);
 end if;
 before_financial:=public.native_nontrade_financial_snapshot(uid);
 insert into public.verified_native_nontrade_revocations values(p_batch,uid,p_anchor,cash,trim(p_reason),now());
 if public.native_nontrade_financial_snapshot(uid) is distinct from before_financial then raise exception 'Financial invariant failed; rollback revocation';end if;
 return jsonb_build_object('ok',true,'already_revoked',false,'ledger_mutated',false);
end;$$;
revoke all on function public.revoke_verified_native_nontrade(uuid,text,uuid,text,text) from public,anon,service_role;
grant execute on function public.revoke_verified_native_nontrade(uuid,text,uuid,text,text) to authenticated;

-- Read-only authenticated scoped preview. Commit always rechecks CAS; preview never persists source rows.
create function public.preview_verified_native_nontrade_scope(p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); today date:=timezone('Asia/Riyadh',now())::date; aid uuid:=(p->>'account_id')::uuid; pid uuid:=(p->>'portfolio_id')::uuid; anchor uuid:=(p->>'anchor_id')::uuid;
 cash numeric; start_d date:=(p->>'source_start')::date;end_d date:=(p->>'source_end')::date; j jsonb; f jsonb; t public.investment_transactions%rowtype;n integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required';end if;
 cash:=public.native_nontrade_decimal(p,'expected_cash',true);
 if aid is null or pid is null or anchor is null or end_d is null or end_d>today or p->>'id' is null or p->>'manifest_hash' is null or p->>'manifest_hash' !~ '^[a-f0-9]{64}$' then raise exception 'Reviewed source scope and manifest required';end if;
 if not exists(select 1 from public.accounts a join public.investment_portfolios v on v.account_id=a.id where a.id=aid and v.id=pid and a.user_id=uid and v.user_id=uid and a.type='Investment' and a.currency='SAR' and a.balance=cash and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(v.owner,'')),'') is null) then raise exception 'Owned SAR broker current cash or portfolio changed';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=aid and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independently confirmed cash anchor required';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current period locked';end if;
 j:=public.preview_verified_native_nontrade(p);
 select count(*) into n from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid and type='dividend' and date>=start_d::text and date<=end_d::text;
 if n is distinct from (j->>'dividend_count')::integer then raise exception 'Incomplete dividend book coverage for reviewed event window';end if;
 for f in select value from jsonb_array_elements(j->'facts') loop
  select * into t from public.investment_transactions where id=(f->>'legacy_transaction_id')::uuid and user_id=uid and account_id=aid and portfolio_id=pid;
  if not found or t.symbol is distinct from f->>'symbol' or t.type is distinct from f->>'expected_type' or t.date is distinct from f->>'expected_date' or t.currency is distinct from f->>'expected_currency' or t.total is distinct from (f->>'expected_total')::numeric or t.updated_at is distinct from (f->>'expected_updated_at')::timestamptz then raise exception 'Native evidence exact source-to-book CAS mismatch';end if;
  if f->>'kind'='dividend_receipt' and (t.date<start_d::text or t.date>end_d::text) then raise exception 'Dividend row outside scope';end if;
  if f->>'kind'='trade_fee_vat' and (t.quantity is distinct from (f->>'source_quantity')::numeric or coalesce(nullif(to_jsonb(t)->>'fees','')::numeric,0)<>0
    or exists(select 1 from public.investment_transactions fee_row where fee_row.user_id=uid and fee_row.account_id=aid and fee_row.portfolio_id=pid and fee_row.type in('fee','vat','tax') and fee_row.date>=start_d::text and fee_row.date<=end_d::text)) then raise exception 'Existing book costs or fee trade mismatch require separate exact linkage';end if;
  if exists(select 1 from public.verified_native_nontrade_facts q where q.user_id=uid and q.account_id=aid and q.portfolio_id=pid and (q.source_hash=f->>'source_hash' or (q.legacy_transaction_id=t.id and q.kind=f->>'kind')) and not exists(select 1 from public.verified_native_nontrade_revocations r where r.batch_id=q.batch_id)) then raise exception 'Active source evidence exists; read committed source evidence instead of previewing a replay';end if;
 end loop;
 return j||jsonb_build_object('accountId',aid::text,'portfolioId',pid::text,'scope_cas_verified_at_preview',true,'persisted',false,'ok',true,'economic_capital_sar',public.verified_bundle_capital(aid,'SAR')::text);
end;$$;
revoke all on function public.preview_verified_native_nontrade_scope(jsonb) from public,anon,service_role;
grant execute on function public.preview_verified_native_nontrade_scope(jsonb) to authenticated;

-- Reviewed append-only reversal preview, separate from source commit. No persistence.
create function public.preview_revoke_verified_native_nontrade(p_batch uuid,p_manifest_hash text,p_anchor uuid,p_expected_cash text,p_reason text) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); b public.verified_native_nontrade_batches%rowtype;cash numeric; today date:=timezone('Asia/Riyadh',now())::date;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required';end if;
 cash:=public.native_nontrade_decimal(jsonb_build_object('v',p_expected_cash),'v',true);
 if length(trim(coalesce(p_reason,''))) not between 12 and 500 then raise exception 'Reviewed revocation reason required';end if;
 select * into b from public.verified_native_nontrade_batches where id=p_batch and user_id=uid;
 if not found or b.manifest_hash is distinct from p_manifest_hash or exists(select 1 from public.verified_native_nontrade_revocations where batch_id=p_batch) then raise exception 'Active exact native evidence batch manifest required';end if;
 if not exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=b.account_id and p.id=b.portfolio_id and a.user_id=uid and p.user_id=uid and a.type='Investment' and a.currency='SAR' and a.balance=cash and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null) then raise exception 'Owned current exact account required';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=p_anchor and user_id=uid and entity_type='account' and entity_id=b.account_id and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) or exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current unlocked cash anchor required';end if;
 return jsonb_build_object('ok',true,'preview',true,'persisted',false,'ledger_mutated',false,'id',p_batch::text,'accountId',b.account_id::text,'portfolioId',b.portfolio_id::text,'manifest_hash',b.manifest_hash,'current_available_cash_sar',cash::text,'economic_capital_sar',public.verified_bundle_capital(b.account_id,'SAR')::text);
end;$$;
revoke all on function public.preview_revoke_verified_native_nontrade(uuid,text,uuid,text,text) from public,anon,service_role;
grant execute on function public.preview_revoke_verified_native_nontrade(uuid,text,uuid,text,text) to authenticated;
