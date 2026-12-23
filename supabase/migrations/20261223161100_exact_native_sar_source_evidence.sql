begin;
-- TEST ONLY. Shared exact source kernel gains an explicit native price currency.
create function public.preview_exact_source_currency_evidence(p_events jsonb,p_reference_fx text,p_price_currency text)
returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare e record;l jsonb;lots jsonb:='[]';next_lots jsonb;facts jsonb:='[]';
 q numeric:=0;basis_n numeric:=0;basis_d numeric:=1;g numeric;scale_factor numeric;remaining_q numeric;
 qty numeric;px numeric;cash numeric;gross numeric;ref numeric;ref_fx numeric;
 fn numeric:=0;source_net numeric:=0;reference_net numeric:=0;delta numeric;
 left_q numeric;take_q numeric;lot_qty numeric;factor numeric;avg_n numeric;avg_d numeric;
 ids uuid[]:='{}';hashes text[]:='{}';last_date date;last_time time;last_rank integer;diff_count integer:=0;
begin
 if p_price_currency not in ('USD','SAR') or p_price_currency is null or (p_price_currency='SAR' and p_reference_fx is distinct from '1') then raise exception 'Explicit native currency basis required.';end if;
 if p_reference_fx is null or p_reference_fx !~ '^\d{1,18}(\.\d{1,18})?$' or p_reference_fx::numeric<=0 then raise exception 'Explicit positive reference rate required.';end if;
 ref_fx:=p_reference_fx::numeric;
 if jsonb_typeof(p_events) is distinct from 'array' or jsonb_array_length(p_events) not between 1 and 5000 then raise exception 'Complete source evidence required.';end if;
 for e in select * from jsonb_to_recordset(p_events) x(id uuid,trade_date date,trade_time time,rank int,type text,quantity text,price text,source_hash text,cash_sar text) order by trade_date,rank loop
  if e.id is null or e.id=any(ids) or e.source_hash is null or e.source_hash !~ '^[a-f0-9]{64}$' or e.source_hash=any(hashes) or e.trade_date is null or e.trade_time is null or e.rank is null or e.rank<0 or e.type is null or e.type not in('buy','sell') or e.quantity is null or e.quantity !~ '^\d{1,18}(\.\d{1,18})?$' or e.price is null or e.price !~ '^\d{1,18}(\.\d{1,18})?$' or e.cash_sar is null or e.cash_sar !~ '^\d{1,18}(\.\d{1,18})?$' then raise exception 'Invalid or duplicate exact source execution.';end if;
  -- Require actual JSON text for raw decimal inputs, not JSON numbers that
  -- may already have suffered JavaScript precision loss.
  if exists(select 1 from jsonb_array_elements(p_events) x where x->>'id'=e.id::text and (jsonb_typeof(x->'quantity') is distinct from 'string' or jsonb_typeof(x->'price') is distinct from 'string' or jsonb_typeof(x->'cash_sar') is distinct from 'string')) then raise exception 'Raw source decimals must be strings.';end if;
  if e.trade_date=last_date and (e.rank<=last_rank or e.trade_time<last_time) then raise exception 'Source order ambiguous.';end if;
  last_date:=e.trade_date;last_rank:=e.rank;last_time:=e.trade_time;ids:=array_append(ids,e.id);hashes:=array_append(hashes,e.source_hash);
  qty:=e.quantity::numeric;px:=e.price::numeric;cash:=e.cash_sar::numeric;gross:=qty*px;
  if qty<=0 or px<=0 or cash<=0 then raise exception 'Positive source quantity, price and reported cash required.';end if;
  ref:=gross*ref_fx;
  if e.type='buy' then cash:=-cash;ref:=-ref;end if;
  delta:=cash-ref;source_net:=source_net+cash;reference_net:=reference_net+ref;
  if delta<>0 then diff_count:=diff_count+1;end if;
  facts:=facts||jsonb_build_array(jsonb_build_object('id',e.id::text,'source_hash',e.source_hash,'trade_date',e.trade_date::text,'trade_time',e.trade_time::text,'rank',e.rank,'type',e.type,'quantity',e.quantity,'displayed_price_'||lower(p_price_currency),e.price,'price_basis_gross_'||lower(p_price_currency),gross::text,'source_reported_signed_sar',cash::text,'reference_signed_sar',ref::text,'unclassified_difference_sar',delta::text,'difference_quality',case when delta=0 then 'equal_to_reference' else 'source_difference_unclassified' end));
  if e.type='buy' then
   factor:=('1'||repeat('0',scale(gross)))::numeric;
   basis_n:=basis_n*factor+(gross*factor)*basis_d;basis_d:=basis_d*factor;
   q:=q+qty;
   lots:=lots||jsonb_build_array(jsonb_build_object('execution_id',e.id::text,'quantity',qty::text,'unit_basis_'||lower(p_price_currency),px::text));
  else
   if qty>q or q<=0 then raise exception 'Oversell: complete opening history required.';end if;
   remaining_q:=q-qty;scale_factor:=('1'||repeat('0',greatest(scale(q),scale(remaining_q))))::numeric;
   basis_n:=basis_n*(remaining_q*scale_factor);basis_d:=basis_d*(q*scale_factor);q:=remaining_q;
   left_q:=qty;next_lots:='[]';
   for l in select value from jsonb_array_elements(lots) loop
    lot_qty:=(l->>'quantity')::numeric;take_q:=least(left_q,lot_qty);left_q:=left_q-take_q;
    fn:=fn+take_q*(px-(l->>('unit_basis_'||lower(p_price_currency)))::numeric);
    if lot_qty>take_q then next_lots:=next_lots||jsonb_build_array(jsonb_set(l,'{quantity}',to_jsonb((lot_qty-take_q)::text)));end if;
   end loop;
   if left_q<>0 then raise exception 'Incomplete FIFO lots.';end if;lots:=next_lots;
  end if;
  g:=public.exact_numeric_gcd(basis_n,basis_d);basis_n:=div(basis_n,g);basis_d:=div(basis_d,g);
 end loop;
 if (select coalesce(sum((value->>'quantity')::numeric),0) from jsonb_array_elements(lots))<>q then raise exception 'FIFO quantity invariant failed.';end if;
 if q=0 then avg_n:=0;avg_d:=1;
 else factor:=('1'||repeat('0',scale(q)))::numeric;avg_n:=basis_n*factor;avg_d:=basis_d*(q*factor);g:=public.exact_numeric_gcd(avg_n,avg_d);avg_n:=div(avg_n,g);avg_d:=div(avg_d,g);end if;
 return jsonb_build_object('quantity',q::text,'fifo_realized_exact_'||lower(p_price_currency),fn::text,
  'wac_basis',jsonb_build_object('numerator',basis_n::text,'denominator',basis_d::text),
  'wac_average',jsonb_build_object('numerator',avg_n::text,'denominator',avg_d::text),
  'source_reported_net_cash_sar',source_net::text,'reference_net_cash_sar',reference_net::text,
  'unclassified_difference_sar',(source_net-reference_net)::text,'difference_count',diff_count,
  'reference_kind',case when p_price_currency='USD' then 'finova_reference_not_execution_fx' else 'same_native_currency_no_fx' end,'price_currency',p_price_currency,'reference_fx',p_reference_fx,'net_realized','unavailable','lots',lots,'facts',facts);
end;$$;

revoke execute on function public.preview_exact_source_currency_evidence(jsonb,text,text) from public,anon,authenticated,service_role;
create or replace function public.preview_exact_execution_evidence(p_events jsonb,p_reference_fx text)
returns jsonb language sql immutable security invoker set search_path='' as $$
 select public.preview_exact_source_currency_evidence(p_events,p_reference_fx,'USD')-'price_currency';
$$;
revoke execute on function public.preview_exact_execution_evidence(jsonb,text) from public,anon,authenticated,service_role;
create table public.exact_native_sar_source_evidence(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 symbol text not null,isin text not null check(isin~'^SA[A-Z0-9]{10}$'),venue text not null check(venue='SAUDI_EXCHANGE'),
 anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,expected_versions jsonb not null,original_rows jsonb not null,
 statement_hash text not null check(statement_hash~'^[a-f0-9]{64}$'),identity_hash text not null check(identity_hash~'^[a-f0-9]{64}$'),
 source_events jsonb not null,legacy_links jsonb not null,exact_summary jsonb not null,created_at timestamptz default now() not null,unique(user_id,portfolio_id,symbol)
);
create table public.exact_native_sar_revocations(commit_id uuid primary key references public.exact_native_sar_source_evidence(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 8 and 500),created_at timestamptz default now() not null);
alter table public.exact_native_sar_revocations enable row level security;
revoke all on public.exact_native_sar_revocations from public,anon,authenticated,service_role;
grant select on public.exact_native_sar_revocations to authenticated;
create policy exact_native_sar_revocation_read on public.exact_native_sar_revocations for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_native_sar_source_evidence c where c.id=commit_id and c.user_id=(select auth.uid())));
create trigger native_sar_revocation_immutable before update or delete on public.exact_native_sar_revocations for each row execute function public.deny_exact_execution_evidence_mutation();
alter table public.exact_native_sar_source_evidence enable row level security;
revoke all on public.exact_native_sar_source_evidence from public,anon,authenticated,service_role;
grant select on public.exact_native_sar_source_evidence to authenticated;
create policy exact_native_sar_source_read on public.exact_native_sar_source_evidence for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=exact_native_sar_source_evidence.account_id and p.id=exact_native_sar_source_evidence.portfolio_id and a.user_id=(select auth.uid()) and p.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null));
create trigger exact_native_sar_source_immutable before update or delete on public.exact_native_sar_source_evidence for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.guard_native_sar_scope_overlap() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_native_sar_source_evidence n where n.user_id=new.user_id and n.portfolio_id=new.portfolio_id and n.symbol=new.symbol and not exists(select 1 from public.exact_native_sar_revocations r where r.commit_id=n.id)) then raise exception 'Native SAR source evidence exists; explicit review required.';end if;
 return new;
end;$$;
revoke all on function public.guard_native_sar_scope_overlap() from public,anon,authenticated,service_role;
create trigger ordinary_exact_native_scope_overlap before insert on public.exact_execution_evidence_commits for each row execute function public.guard_native_sar_scope_overlap();
create function public.guard_native_sar_source_overlap() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_native_sar_source_evidence n cross join lateral jsonb_array_elements(n.exact_summary->'facts') e where n.user_id=new.user_id and n.account_id=new.account_id and e->>'source_hash'=new.source_hash and not exists(select 1 from public.exact_native_sar_revocations r where r.commit_id=n.id)) then raise exception 'Native SAR source hash already recorded.';end if;
 return new;
end;$$;
revoke all on function public.guard_native_sar_source_overlap() from public,anon,authenticated,service_role;
create trigger ordinary_exact_native_source_overlap before insert on public.exact_execution_evidence_facts for each row execute function public.guard_native_sar_source_overlap();
create function public.evaluate_exact_native_sar_source_evidence(p jsonb,p_write boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();idv uuid:=(p->>'id')::uuid;aid uuid:=(p->>'account_id')::uuid;pid uuid:=(p->>'portfolio_id')::uuid;anchor uuid:=(p->>'anchor_id')::uuid;sym text:=p->>'symbol';cash numeric:=(p->>'expected_cash')::numeric;today date:=(timezone('Asia/Riyadh',now()))::date;
original jsonb;versions jsonb;summary jsonb;j public.exact_native_sar_source_evidence%rowtype;f jsonb;g jsonb;lid uuid;eid uuid;leg record;ids uuid[]:='{}';srcs uuid[]:='{}';n int;q numeric;cap numeric;holdings jsonb;lots jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if idv is null or aid is null or pid is null or anchor is null or sym is null or sym !~ '^[0-9]{4,6}$' or p->>'venue' is distinct from 'SAUDI_EXCHANGE' or p->>'isin' is null or p->>'isin' !~ '^SA[A-Z0-9]{10}$' or p->>'price_currency' is distinct from 'SAR' or p->>'cash_currency' is distinct from 'SAR' or p->>'statement_hash' is null or p->>'statement_hash' !~ '^[a-f0-9]{64}$' or p->>'identity_hash' is null or p->>'identity_hash' !~ '^[a-f0-9]{64}$' or jsonb_typeof(p->'expected_cash') is distinct from 'string' or cash is null or cash::text in ('NaN','Infinity','-Infinity') or jsonb_typeof(p->'legacy_links') is distinct from 'array' or jsonb_typeof(p->'expected_versions') is distinct from 'object' then raise exception 'Explicit native SAR scope and provenance required.';end if;
 perform 1 from public.accounts where id=aid and user_id=uid and type='Investment' and currency='SAR' and balance=cash and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned matched SAR account required.';end if;
 perform 1 from public.investment_portfolios where id=pid and account_id=aid and user_id=uid and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned legacy USD portfolio required.';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=aid and effective_date=today and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current period locked.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell') order by id for share;
 select jsonb_object_agg(t.id::text,t.updated_at),jsonb_agg(to_jsonb(t) order by t.id) into versions,original from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in ('buy','sell');
 if versions is null or versions is distinct from p->'expected_versions' then raise exception 'Complete source ledger versions changed.';end if;
 select * into j from public.exact_native_sar_source_evidence where id=idv and user_id=uid;
 if found then
  if exists(select 1 from public.exact_native_sar_revocations where commit_id=j.id) then raise exception 'Native source evidence revoked.';end if;
  if j.account_id<>aid or j.portfolio_id<>pid or j.symbol<>sym or j.isin<>p->>'isin' or j.anchor_id<>anchor or j.expected_cash<>cash or j.expected_versions is distinct from versions or j.original_rows is distinct from original or j.source_events is distinct from p->'events' or j.legacy_links is distinct from p->'legacy_links' or j.statement_hash<>p->>'statement_hash' or j.identity_hash<>p->>'identity_hash' then raise exception 'Conflicting or stale native evidence retry.';end if;
  return jsonb_build_object('ok',true,'already_recorded',true,'ledger_mutated',false,'id',j.id,'symbol',j.symbol,'currency','SAR','row_count',jsonb_array_length(j.original_rows),'gross_fifo_sar',j.exact_summary->>'fifo_realized_exact_sar','source_cash_sar',j.exact_summary->>'source_reported_net_cash_sar','unclassified_sar',j.exact_summary->>'unclassified_difference_sar');
 end if;
 if exists(select 1 from public.verified_trade_history_repairs where user_id=uid and portfolio_id=pid and symbol=sym and reversed_at is null) or exists(select 1 from public.exact_execution_evidence_commits where user_id=uid and portfolio_id=pid and symbol=sym) or exists(select 1 from public.exact_native_sar_source_evidence where user_id=uid and portfolio_id=pid and symbol=sym) then raise exception 'Existing source evidence; no overlap.';end if;
 if exists(select 1 from public.corporate_action_events where user_id=uid and portfolio_id=pid and status='applied' and (symbol=sym or linked_symbol=sym) and action_type not in ('dividend_cash','dividend_drip')) then raise exception 'Corporate action requires separate source evidence.';end if;
 summary:=public.preview_exact_source_currency_evidence(p->'events','1','SAR');
 if to_regclass('public.exact_equivalent_group_sources') is not null then
  if exists(select 1 from public.exact_equivalent_group_sources n cross join lateral jsonb_array_elements(summary->'facts') evt where n.user_id=uid and n.account_id=aid and n.source_hash=evt->>'source_hash') then raise exception 'Source hash already committed to equivalent group.';end if;
 end if;
 if jsonb_array_length(original)<>jsonb_array_length(summary->'facts') or jsonb_array_length(original)<>jsonb_array_length(p->'legacy_links') then raise exception 'Complete native source and legacy coverage required.';end if;
 if exists(select 1 from jsonb_array_elements(summary->'facts') e where (e->>'trade_date')::date>today or exists(select 1 from public.period_locks l where l.user_id=uid and l.year_month=left(e->>'trade_date',7)) or exists(select 1 from public.exact_execution_evidence_facts z where z.user_id=uid and z.account_id=aid and z.source_hash=e->>'source_hash') or exists(select 1 from public.investment_transactions z where z.user_id=uid and z.account_id=aid and z.verified_source_hash=e->>'source_hash') or exists(select 1 from public.exact_native_sar_source_evidence z cross join lateral jsonb_array_elements(z.exact_summary->'facts') y where z.user_id=uid and z.account_id=aid and y->>'source_hash'=e->>'source_hash')) then raise exception 'Source date, lock or overlap invalid.';end if;
 for g in select value from jsonb_array_elements(p->'legacy_links') loop
  eid:=(g->>'source_id')::uuid;lid:=(g->>'legacy_id')::uuid;
  if eid is null or lid is null or eid=any(srcs) or lid=any(ids) then raise exception 'Invalid native identity link.';end if;
  select value into f from jsonb_array_elements(summary->'facts') where value->>'id'=eid::text;
  if not found then raise exception 'Unknown source evidence id.';end if;
  -- Native currency proof NEVER uses the legacy USD price or exchange rate.
  select * into leg from public.investment_transactions where id=lid and user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell');
  if not found or leg.currency is distinct from 'USD' or leg.verified_trade_history_repair_id is not null or leg.date is distinct from f->>'trade_date' or leg.type is distinct from f->>'type' or leg.quantity is distinct from (f->>'quantity')::numeric then raise exception 'Native identity/quantity mismatch.';end if;
  if (select count(*) from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type=leg.type and t.date=leg.date and t.quantity=leg.quantity)<>1 then raise exception 'Native identity ambiguous; equivalent group review required.';end if;
  ids:=array_append(ids,lid);srcs:=array_append(srcs,eid);
 end loop;
 select count(*),max(quantity) into n,q from public.holdings where user_id=uid and portfolio_id=pid and symbol=sym;
 if n<>1 or q is distinct from (summary->>'quantity')::numeric then raise exception 'Native quantity mismatch.';end if;
 if not p_write then return jsonb_build_object('ok',true,'already_recorded',false,'ledger_mutated',false,'id',idv,'symbol',sym,'currency','SAR','row_count',jsonb_array_length(original),'gross_fifo_sar',summary->>'fifo_realized_exact_sar','source_cash_sar',summary->>'source_reported_net_cash_sar','unclassified_sar',summary->>'unclassified_difference_sar');end if;
 cap:=public.verified_bundle_capital(aid,'SAR');select jsonb_agg(to_jsonb(h) order by id) into holdings from public.holdings h where user_id=uid and portfolio_id=pid;select jsonb_agg(to_jsonb(l) order by id) into lots from public.investment_cost_lots l where user_id=uid and portfolio_id=pid;
 insert into public.exact_native_sar_source_evidence values(idv,uid,aid,pid,sym,p->>'isin','SAUDI_EXCHANGE',anchor,cash,versions,original,p->>'statement_hash',p->>'identity_hash',p->'events',p->'legacy_links',summary,now());
 if (select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in('buy','sell')) is distinct from original or (select jsonb_agg(to_jsonb(h) order by id) from public.holdings h where user_id=uid and portfolio_id=pid) is distinct from holdings or (select jsonb_agg(to_jsonb(l) order by id) from public.investment_cost_lots l where user_id=uid and portfolio_id=pid) is distinct from lots or public.verified_bundle_capital(aid,'SAR') is distinct from cap or (select balance from public.accounts where id=aid and user_id=uid) is distinct from cash then raise exception 'Financial invariant failed.';end if;
 return jsonb_build_object('ok',true,'already_recorded',false,'ledger_mutated',false,'id',idv,'symbol',sym,'currency','SAR','row_count',jsonb_array_length(original),'gross_fifo_sar',summary->>'fifo_realized_exact_sar','source_cash_sar',summary->>'source_reported_net_cash_sar','unclassified_sar',summary->>'unclassified_difference_sar');
end;$$;
revoke all on function public.evaluate_exact_native_sar_source_evidence(jsonb,boolean) from public,anon,authenticated,service_role;
create function public.evaluate_native_sar_fingerprint(p jsonb,p_write boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();aid uuid:=(p->>'account_id')::uuid;before_fin jsonb;after_fin jsonb;result jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 perform 1 from public.accounts where id=aid and user_id=uid for update;if not found then raise exception 'Owned broker required.';end if;
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t where t.user_id=uid),'investment',(select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=uid),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'lots',(select jsonb_agg(to_jsonb(l) order by l.id) from public.investment_cost_lots l where l.user_id=uid),'capital',public.verified_bundle_capital(aid,'SAR')) into before_fin;
 result:=public.evaluate_exact_native_sar_source_evidence(p,p_write);
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t where t.user_id=uid),'investment',(select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=uid),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'lots',(select jsonb_agg(to_jsonb(l) order by l.id) from public.investment_cost_lots l where l.user_id=uid),'capital',public.verified_bundle_capital(aid,'SAR')) into after_fin;
 if before_fin is distinct from after_fin then raise exception 'Complete financial fingerprint changed; rollback.';end if;
 return result||jsonb_build_object('financial_fingerprint_unchanged',true,'source_evidence_only',true);
end;$$;
revoke all on function public.evaluate_native_sar_fingerprint(jsonb,boolean) from public,anon,authenticated,service_role;
create function public.preview_exact_native_sar_source_evidence(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_native_sar_fingerprint(p,false)$$;
create function public.commit_exact_native_sar_source_evidence(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_native_sar_fingerprint(p,true)$$;
revoke all on function public.preview_exact_native_sar_source_evidence(jsonb),public.commit_exact_native_sar_source_evidence(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_native_sar_source_evidence(jsonb),public.commit_exact_native_sar_source_evidence(jsonb) to authenticated;
create function public.revoke_exact_native_sar_source_evidence(p_commit uuid,p_reason text) returns boolean language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.exact_native_sar_source_evidence%rowtype;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 select * into j from public.exact_native_sar_source_evidence where id=p_commit and user_id=uid;
 if not found or p_reason is null or length(trim(p_reason)) not between 8 and 500 then raise exception 'Owned evidence and explicit reason required.';end if;
 perform 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=j.account_id and p.id=j.portfolio_id and a.user_id=uid and p.user_id=uid and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null for update of a;
 if not found then raise exception 'Owned personal scope required.';end if;
 if exists(select 1 from public.exact_native_sar_revocations r where r.commit_id=j.id and r.reason<>p_reason) then raise exception 'Conflicting immutable revocation.';end if;
 insert into public.exact_native_sar_revocations(commit_id,user_id,reason) values(j.id,uid,p_reason) on conflict(commit_id) do nothing;
 return true;
end;$$;
revoke all on function public.revoke_exact_native_sar_source_evidence(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.revoke_exact_native_sar_source_evidence(uuid,text) to authenticated;
create function public.list_exact_native_sar_source_evidence() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'symbol',c.symbol,'created_at',c.created_at,'revoked',r.commit_id is not null) order by c.created_at desc),'[]'::jsonb)
 from public.exact_native_sar_source_evidence c left join public.exact_native_sar_revocations r on r.commit_id=c.id where c.user_id=auth.uid();
$$;
revoke all on function public.list_exact_native_sar_source_evidence() from public,anon,authenticated,service_role;
grant execute on function public.list_exact_native_sar_source_evidence() to authenticated;
alter function public.read_exact_execution_evidence_scope(uuid) rename to read_pre_native_exact_execution_evidence_scope;
create function public.read_exact_execution_evidence_scope(p_portfolio uuid) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();base jsonb;out_rows jsonb:='[]';r jsonb;j public.exact_native_sar_source_evidence%rowtype;current_rows jsonb;n int;q numeric;
begin
 base:=public.read_pre_native_exact_execution_evidence_scope(p_portfolio);
 for r in select value from jsonb_array_elements(base->'symbols') loop
  select * into j from public.exact_native_sar_source_evidence where user_id=uid and portfolio_id=p_portfolio and symbol=r->>'symbol' and not exists(select 1 from public.exact_native_sar_revocations x where x.commit_id=exact_native_sar_source_evidence.id);
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select jsonb_agg(to_jsonb(t) order by id) into current_rows from public.investment_transactions t where t.user_id=uid and t.account_id=j.account_id and t.portfolio_id=j.portfolio_id and t.symbol=j.symbol and t.type in('buy','sell');
  select count(*),max(quantity) into n,q from public.holdings where user_id=uid and portfolio_id=p_portfolio and symbol=j.symbol;
  if current_rows is distinct from j.original_rows or n<>1 or q is distinct from (j.exact_summary->>'quantity')::numeric or exists(select 1 from public.corporate_action_events where user_id=uid and portfolio_id=p_portfolio and status='applied' and (symbol=j.symbol or linked_symbol=j.symbol) and action_type not in ('dividend_cash','dividend_drip')) then
   out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',j.symbol,'state','incomplete','reason','Native evidence stale; re-verify source.','actualLedgerClosed',false));continue;
  end if;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',j.symbol,'state','incomplete','reason','Native SAR source evidence: not aggregated in USD. Legacy USD fields unchanged.','nativeSarSource',jsonb_build_object('currency','SAR','isin',j.isin,'grossFifoSar',j.exact_summary->>'fifo_realized_exact_sar','quantity',j.exact_summary->>'quantity','wacAverageSar',j.exact_summary->'wac_average','sourceCashSar',j.exact_summary->>'source_reported_net_cash_sar','unclassifiedSar',j.exact_summary->>'unclassified_difference_sar','netRealized','unavailable'),'actualLedgerClosed',false));
 end loop;
 return jsonb_set(base,'{symbols}',out_rows);
end;$$;
revoke execute on function public.read_exact_execution_evidence_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_execution_evidence_scope(uuid) to authenticated;
commit;
