-- TEST-ONLY: append-only source execution evidence, not a cash/ledger repair.
-- No currency conversion is represented as execution FX. No amount discrepancy
-- is inferred to be a fee, external principal, or current cash adjustment.
create function public.exact_numeric_gcd(a numeric,b numeric) returns numeric
language plpgsql immutable strict security invoker set search_path='' as $$
declare x numeric:=abs(a);y numeric:=abs(b);z numeric;
begin
 if x<>trunc(x) or y<>trunc(y) then raise exception 'Integer rational components required.';end if;
 while y<>0 loop z:=mod(x,y);x:=y;y:=z;end loop;
 return case when x=0 then 1 else x end;
end;$$;
revoke execute on function public.exact_numeric_gcd(numeric,numeric) from public,anon,authenticated,service_role;

-- All source decimals are strings at the browser boundary. PostgreSQL NUMERIC
-- multiplication/subtraction is exact; div() used only after proving gcd.
create function public.preview_exact_execution_evidence(p_events jsonb,p_reference_fx text)
returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare e record;l jsonb;lots jsonb:='[]';next_lots jsonb;facts jsonb:='[]';
 q numeric:=0;basis_n numeric:=0;basis_d numeric:=1;g numeric;scale_factor numeric;remaining_q numeric;
 qty numeric;px numeric;cash numeric;gross numeric;ref numeric;ref_fx numeric;
 fn numeric:=0;source_net numeric:=0;reference_net numeric:=0;delta numeric;
 left_q numeric;take_q numeric;lot_qty numeric;factor numeric;avg_n numeric;avg_d numeric;
 ids uuid[]:='{}';hashes text[]:='{}';last_date date;last_time time;last_rank integer;diff_count integer:=0;
begin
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
  facts:=facts||jsonb_build_array(jsonb_build_object('id',e.id::text,'source_hash',e.source_hash,'trade_date',e.trade_date::text,'trade_time',e.trade_time::text,'rank',e.rank,'type',e.type,'quantity',e.quantity,'displayed_price_usd',e.price,'price_basis_gross_usd',gross::text,'source_reported_signed_sar',cash::text,'reference_signed_sar',ref::text,'unclassified_difference_sar',delta::text,'difference_quality',case when delta=0 then 'equal_to_reference' else 'source_difference_unclassified' end));
  if e.type='buy' then
   factor:=('1'||repeat('0',scale(gross)))::numeric;
   basis_n:=basis_n*factor+(gross*factor)*basis_d;basis_d:=basis_d*factor;
   q:=q+qty;
   lots:=lots||jsonb_build_array(jsonb_build_object('execution_id',e.id::text,'quantity',qty::text,'unit_basis_usd',px::text));
  else
   if qty>q or q<=0 then raise exception 'Oversell: complete opening history required.';end if;
   remaining_q:=q-qty;scale_factor:=('1'||repeat('0',greatest(scale(q),scale(remaining_q))))::numeric;
   basis_n:=basis_n*(remaining_q*scale_factor);basis_d:=basis_d*(q*scale_factor);q:=remaining_q;
   left_q:=qty;next_lots:='[]';
   for l in select value from jsonb_array_elements(lots) loop
    lot_qty:=(l->>'quantity')::numeric;take_q:=least(left_q,lot_qty);left_q:=left_q-take_q;
    fn:=fn+take_q*(px-(l->>'unit_basis_usd')::numeric);
    if lot_qty>take_q then next_lots:=next_lots||jsonb_build_array(jsonb_set(l,'{quantity}',to_jsonb((lot_qty-take_q)::text)));end if;
   end loop;
   if left_q<>0 then raise exception 'Incomplete FIFO lots.';end if;lots:=next_lots;
  end if;
  g:=public.exact_numeric_gcd(basis_n,basis_d);basis_n:=div(basis_n,g);basis_d:=div(basis_d,g);
 end loop;
 if (select coalesce(sum((value->>'quantity')::numeric),0) from jsonb_array_elements(lots))<>q then raise exception 'FIFO quantity invariant failed.';end if;
 if q=0 then avg_n:=0;avg_d:=1;
 else factor:=('1'||repeat('0',scale(q)))::numeric;avg_n:=basis_n*factor;avg_d:=basis_d*(q*factor);g:=public.exact_numeric_gcd(avg_n,avg_d);avg_n:=div(avg_n,g);avg_d:=div(avg_d,g);end if;
 return jsonb_build_object('quantity',q::text,'fifo_realized_exact_usd',fn::text,
  'wac_basis',jsonb_build_object('numerator',basis_n::text,'denominator',basis_d::text),
  'wac_average',jsonb_build_object('numerator',avg_n::text,'denominator',avg_d::text),
  'source_reported_net_cash_sar',source_net::text,'reference_net_cash_sar',reference_net::text,
  'unclassified_difference_sar',(source_net-reference_net)::text,'difference_count',diff_count,
  'reference_kind','finova_reference_not_execution_fx','reference_fx',p_reference_fx,'net_realized','unavailable','lots',lots,'facts',facts);
end;$$;
-- Internal preview called only by approved owner writer. No privilege escalation on pure arithmetic.
revoke execute on function public.preview_exact_execution_evidence(jsonb,text) from public,anon,authenticated,service_role;

create table public.exact_execution_evidence_commits(
 id uuid primary key, user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id),symbol text not null,
 anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,
 prior_audit_id uuid references public.verified_trade_history_repairs(id),expected_versions jsonb not null,
 original_rows jsonb not null,source_events jsonb not null,exact_summary jsonb not null,
 ledger_field_difference_count int not null check(ledger_field_difference_count>=0),
 statement_evidence_hash text not null check(statement_evidence_hash ~ '^[a-f0-9]{64}$'),
 created_at timestamptz not null default now(),unique(user_id,portfolio_id,symbol)
);
create table public.exact_execution_evidence_facts(
 commit_id uuid not null references public.exact_execution_evidence_commits(id) on delete restrict,
 user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 source_hash text not null check(source_hash ~ '^[a-f0-9]{64}$'),legacy_transaction_id uuid not null,
 fact jsonb not null,primary key(commit_id,source_hash),unique(user_id,account_id,source_hash),unique(user_id,account_id,legacy_transaction_id)
);
alter table public.exact_execution_evidence_commits enable row level security;
alter table public.exact_execution_evidence_facts enable row level security;
revoke all on public.exact_execution_evidence_commits,public.exact_execution_evidence_facts from public,anon,authenticated,service_role;
grant select on public.exact_execution_evidence_commits,public.exact_execution_evidence_facts to authenticated;
create policy own_exact_execution_commit_read on public.exact_execution_evidence_commits for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=exact_execution_evidence_commits.account_id and p.id=exact_execution_evidence_commits.portfolio_id and a.user_id=(select auth.uid()) and p.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null));
create policy own_exact_execution_fact_read on public.exact_execution_evidence_facts for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_execution_evidence_commits j where j.id=commit_id and j.user_id=(select auth.uid())));
create function public.deny_exact_execution_evidence_mutation() returns trigger language plpgsql security invoker set search_path='' as $$begin raise exception 'Immutable source evidence; audited revision required.';end;$$;
revoke execute on function public.deny_exact_execution_evidence_mutation() from public,anon,authenticated,service_role;
create trigger exact_execution_commit_immutable before update or delete on public.exact_execution_evidence_commits for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger exact_execution_fact_immutable before update or delete on public.exact_execution_evidence_facts for each row execute function public.deny_exact_execution_evidence_mutation();

create table public.exact_execution_evidence_revocations(
 commit_id uuid primary key references public.exact_execution_evidence_commits(id) on delete restrict,batch_id uuid not null,user_id uuid not null references auth.users(id),created_at timestamptz not null default now());
alter table public.exact_execution_evidence_revocations enable row level security;
revoke all on public.exact_execution_evidence_revocations from public,anon,authenticated,service_role;
grant select on public.exact_execution_evidence_revocations to authenticated;
create policy own_exact_execution_revocation_read on public.exact_execution_evidence_revocations for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_execution_evidence_commits c where c.id=commit_id and c.user_id=(select auth.uid())));
create trigger exact_execution_revocation_immutable before update or delete on public.exact_execution_evidence_revocations for each row execute function public.deny_exact_execution_evidence_mutation();

-- Atomic append-only owner-approved evidence commit. It intentionally cannot
-- update accounts, holdings, source trades, legacy cash or capital. Existing
-- active history can be corroborated without counting it again.
create function public.commit_exact_execution_evidence_internal(p jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); today date:=(timezone('Asia/Riyadh',now()))::date;
 idv uuid:=(p->>'id')::uuid; aid uuid:=(p->>'account_id')::uuid; pid uuid:=(p->>'portfolio_id')::uuid;
 anchor uuid:=(p->>'anchor_id')::uuid; sym text:=p->>'symbol'; cash numeric:=(p->>'expected_cash')::numeric;
 prior uuid:=nullif(p->>'prior_audit_id','')::uuid; versions jsonb; original jsonb;summary jsonb;diffs int;
 j public.exact_execution_evidence_commits%rowtype; f jsonb; before_capital numeric;before_holdings jsonb;before_lots jsonb;after_rows jsonb;qty numeric;n int;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if idv is null or aid is null or pid is null or anchor is null or sym is null or sym !~ '^[A-Z0-9.\-]{1,20}$' or cash is null or cash::text in ('NaN','Infinity','-Infinity') or jsonb_typeof(p->'expected_versions') is distinct from 'object' or p->>'statement_evidence_hash' is null or p->>'statement_evidence_hash' !~ '^[a-f0-9]{64}$' or p->>'reference_fx' is distinct from '3.75' or jsonb_typeof(p->'expected_cash') is distinct from 'string' then raise exception 'Exact verified evidence plan required.';end if;
 perform 1 from public.accounts where user_id=uid and id=aid and type='Investment' and currency='SAR' and balance=cash and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned matched SAR broker required.';end if;
 perform 1 from public.investment_portfolios where id=pid and user_id=uid and account_id=aid and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned explicit USD portfolio required.';end if;
 select * into j from public.exact_execution_evidence_commits where id=idv and user_id=uid;
 if found then
  if j.account_id is distinct from aid or j.portfolio_id is distinct from pid or j.symbol is distinct from sym or j.anchor_id is distinct from anchor or j.expected_cash is distinct from cash or j.prior_audit_id is distinct from prior or j.expected_versions is distinct from p->'expected_versions' or j.source_events is distinct from p->'events' or j.statement_evidence_hash is distinct from p->>'statement_evidence_hash' then raise exception 'Conflicting immutable evidence retry.';end if;
  if exists(select 1 from public.exact_execution_evidence_revocations where commit_id=j.id) then raise exception 'Evidence commit revoked; audited revision required.';end if;
  if (select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in('buy','sell')) is distinct from j.original_rows then raise exception 'Evidence retry is stale.';end if;
  return jsonb_build_object('ok',true,'already_recorded',true,'id',idv::text,'ledger_mutated',false,'source_evidence_only',true);
 end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=aid and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current period locked.';end if;
 if exists(select 1 from public.corporate_action_events c where c.user_id=uid and c.portfolio_id=pid and c.status='applied' and (c.symbol=sym or c.linked_symbol=sym) and c.action_type not in('dividend_cash','dividend_drip')) then raise exception 'Corporate action requires separate evidence.';end if;
 if exists(select 1 from public.exact_execution_evidence_commits where user_id=uid and portfolio_id=pid and symbol=sym) then raise exception 'Prior evidence commit exists; no overwrite.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell') order by id for share;
 select jsonb_object_agg(t.id::text,t.updated_at),jsonb_agg(to_jsonb(t) order by t.id) into versions,original from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in('buy','sell');
 if versions is null or versions is distinct from p->'expected_versions' then raise exception 'Complete source ledger versions changed.';end if;
 summary:=public.preview_exact_execution_evidence(p->'events',p->>'reference_fx');
 if jsonb_array_length(original)<>jsonb_array_length(summary->'facts') then raise exception 'Source and ledger identity count differ.';end if;
 -- Same IDs, side, quantity, account/sleeve, explicit source currency and
 -- current row versions. Date/price differences are preserved, never applied.
 if exists(select 1 from jsonb_array_elements(summary->'facts') e left join public.investment_transactions t on t.id=(e->>'id')::uuid and t.user_id=uid and t.account_id=aid and t.portfolio_id=pid where t.id is null or t.symbol is distinct from sym or t.type is distinct from e->>'type' or t.currency is distinct from 'USD' or t.quantity is distinct from (e->>'quantity')::numeric or (e->>'trade_date')::date>today) then raise exception 'Source identity/quantity/side/scope is not one-to-one.';end if;
 if prior is not null or exists(select 1 from public.verified_trade_history_repairs where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and reversed_at is null) then raise exception 'Existing active audit already supplies source evidence; use read projection, never duplicate it.';end if;
 if exists(select 1 from jsonb_array_elements(summary->'facts') e join public.investment_transactions t on t.user_id=uid and t.account_id=aid and t.verified_source_hash=e->>'source_hash' where t.id is distinct from (e->>'id')::uuid or t.verified_trade_history_repair_id is distinct from prior) then raise exception 'Source hash already belongs to another audited event.';end if;
 select count(*) into diffs from jsonb_array_elements(summary->'facts') e join public.investment_transactions t on t.id=(e->>'id')::uuid where t.date is distinct from e->>'trade_date' or t.price is distinct from (e->>'displayed_price_usd')::numeric or t.total is distinct from (e->>'price_basis_gross_usd')::numeric;
 if diffs<>0 then raise exception 'Source date/price/gross mismatch; separate exact correction required.';end if;
 if exists(select 1 from jsonb_array_elements(summary->'facts') e join public.period_locks l on l.user_id=uid and l.year_month=substring(e->>'trade_date',1,7)) then raise exception 'Historical period locked.';end if;
 select count(*),max(h.quantity) into n,qty from public.holdings h where h.user_id=uid and h.portfolio_id=pid and h.symbol=sym;
 if n<>1 or qty is distinct from (summary->>'quantity')::numeric then raise exception 'Current holding quantity differs from verified source.';end if;
 before_capital:=public.verified_bundle_capital(aid,'SAR');
 select jsonb_agg(to_jsonb(h) order by id) into before_holdings from public.holdings h where user_id=uid and portfolio_id=pid;
 select jsonb_agg(to_jsonb(l) order by id) into before_lots from public.investment_cost_lots l where user_id=uid and portfolio_id=pid;
 insert into public.exact_execution_evidence_commits(id,user_id,account_id,portfolio_id,symbol,anchor_id,expected_cash,prior_audit_id,expected_versions,original_rows,source_events,exact_summary,ledger_field_difference_count,statement_evidence_hash) values(idv,uid,aid,pid,sym,anchor,cash,prior,versions,original,p->'events',summary,diffs,p->>'statement_evidence_hash');
 for f in select value from jsonb_array_elements(summary->'facts') loop
  insert into public.exact_execution_evidence_facts(commit_id,user_id,account_id,source_hash,legacy_transaction_id,fact) values(idv,uid,aid,f->>'source_hash',(f->>'id')::uuid,f);
 end loop;
 select jsonb_agg(to_jsonb(t) order by t.id) into after_rows from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in('buy','sell');
 if after_rows is distinct from original or (select jsonb_agg(to_jsonb(h) order by id) from public.holdings h where user_id=uid and portfolio_id=pid) is distinct from before_holdings or (select jsonb_agg(to_jsonb(l) order by id) from public.investment_cost_lots l where user_id=uid and portfolio_id=pid) is distinct from before_lots or public.verified_bundle_capital(aid,'SAR') is distinct from before_capital or (select balance from public.accounts where id=aid and user_id=uid) is distinct from cash then raise exception 'Financial data changed; rollback evidence.';end if;
 return jsonb_build_object('ok',true,'already_recorded',false,'id',idv::text,'ledger_mutated',false,'source_evidence_only',true,'ledger_field_difference_count',diffs,'unclassified_settlement_count',summary->'difference_count');
end;$$;
revoke all on function public.commit_exact_execution_evidence_internal(jsonb) from public,anon,authenticated,service_role;
create function public.commit_exact_execution_evidence_batch(p_plans jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p jsonb;first_plan jsonb;results jsonb:='[]';n int;
begin
 if jsonb_typeof(p_plans) is distinct from 'array' or jsonb_array_length(p_plans) not between 1 and 25 then raise exception 'Verified batch required.';end if;
 n:=jsonb_array_length(p_plans);first_plan:=p_plans->0;
 if (select count(distinct value->>'symbol') from jsonb_array_elements(p_plans))<>n or (select count(distinct value->>'id') from jsonb_array_elements(p_plans))<>n or exists(select 1 from jsonb_array_elements(p_plans) where value->>'account_id' is distinct from first_plan->>'account_id' or value->>'portfolio_id' is distinct from first_plan->>'portfolio_id' or value->>'anchor_id' is distinct from first_plan->>'anchor_id' or value->>'expected_cash' is distinct from first_plan->>'expected_cash') then raise exception 'Batch scope or symbols conflict.';end if;
 for p in select value from jsonb_array_elements(p_plans) order by value->>'symbol' loop results:=results||jsonb_build_array(public.commit_exact_execution_evidence_internal(p));end loop;
 return jsonb_build_object('ok',true,'rows',n,'source_evidence_only',true,'ledger_mutated',false,'results',results);
end;$$;
revoke all on function public.commit_exact_execution_evidence_batch(jsonb) from public,anon,service_role;
grant execute on function public.commit_exact_execution_evidence_batch(jsonb) to authenticated;

-- One authoritative scope. Existing immutable trade audits are consumed
-- directly. New exact source facts enter the economic gross projection only
-- when their actual ledger fields and current holding match. A source/reference
-- difference blocks net/settlement closure, not exact source-price gross. Pending source evidence never masquerades as
-- reconciled actual history and never duplicates an existing audit.
create function public.read_exact_execution_evidence_scope(p_portfolio uuid) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();base jsonb;out_rows jsonb:='[]';r jsonb;j public.exact_execution_evidence_commits%rowtype;
 versions jsonb;current_rows jsonb;events jsonb;reason text;n int;qty numeric;
begin
 base:=public.read_exact_verified_realized_scope(p_portfolio);
 for r in select value from jsonb_array_elements(base->'symbols') loop
  if r->>'state'='verified_gross_basis' then
   out_rows:=out_rows||jsonb_build_array(r||jsonb_build_object('exactBasisSource','existing_immutable_trade_audit'));continue;
  end if;
  select * into j from public.exact_execution_evidence_commits where user_id=uid and portfolio_id=p_portfolio and symbol=r->>'symbol' and not exists(select 1 from public.exact_execution_evidence_revocations v where v.commit_id=exact_execution_evidence_commits.id);
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  reason:=null;
  select jsonb_object_agg(t.id::text,t.updated_at),jsonb_agg(to_jsonb(t) order by t.id) into versions,current_rows from public.investment_transactions t where t.user_id=uid and t.account_id=j.account_id and t.portfolio_id=j.portfolio_id and t.symbol=j.symbol and t.type in('buy','sell');
  if versions is distinct from j.expected_versions or current_rows is distinct from j.original_rows then reason:='Source record exists, but legacy ledger changed; re-verify.';
  elsif j.ledger_field_difference_count<>0 then reason:='Source record exists; actual ledger date/price/amount differs and remains uncorrected.';
  elsif exists(select 1 from public.verified_trade_history_repairs where user_id=uid and account_id=j.account_id and portfolio_id=j.portfolio_id and symbol=j.symbol and reversed_at is null) then reason:='Existing audit superseded source commit but is incomplete; review.';
  elsif exists(select 1 from public.corporate_action_events c where c.user_id=uid and c.portfolio_id=j.portfolio_id and c.status='applied' and (c.symbol=j.symbol or c.linked_symbol=j.symbol) and c.action_type not in('dividend_cash','dividend_drip')) then reason:='Later corporate action; exact replay pending.';
  else
   select count(*),max(h.quantity) into n,qty from public.holdings h where h.user_id=uid and h.portfolio_id=j.portfolio_id and h.symbol=j.symbol;
   if n<>1 or qty is distinct from (j.exact_summary->>'quantity')::numeric then reason:='Current holding quantity differs; no reconciled projection.';
   elsif (select count(*) from public.exact_execution_evidence_facts f where f.commit_id=j.id and f.user_id=uid)<>jsonb_array_length(j.exact_summary->'facts') or exists(select 1 from jsonb_array_elements(j.exact_summary->'facts') x where not exists(select 1 from public.exact_execution_evidence_facts f where f.commit_id=j.id and f.user_id=uid and f.source_hash=x->>'source_hash' and f.legacy_transaction_id=(x->>'id')::uuid and f.fact=x)) then reason:='Immutable source fact set incomplete.';end if;
  end if;
  if reason is not null then
   out_rows:=out_rows||jsonb_build_array(r||jsonb_build_object('state','incomplete','reason',reason,'sourceEvidenceRecorded',true,'actualLedgerClosed',false));continue;
  end if;
  select jsonb_agg(jsonb_build_object('id',x->>'id','sourceHash',x->>'source_hash','date',x->>'trade_date','time',x->>'trade_time','rank',(x->>'rank')::int,'type',x->>'type','quantity',x->>'quantity','displayedPriceUsd',x->>'displayed_price_usd','sourceReportedCashSar',abs((x->>'source_reported_signed_sar')::numeric)::text) order by x->>'trade_date',(x->>'rank')::int) into events from jsonb_array_elements(j.exact_summary->'facts') x;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',j.symbol,'state','verified_gross_basis','auditId',j.id::text,'fifoRealizedExactUsd',j.exact_summary->>'fifo_realized_exact_usd','finalQuantity',j.exact_summary->>'quantity','executionRows',events,'exactBasisSource','exact_committed_source_facts','expectedWacBasis',j.exact_summary->'wac_basis','expectedWacAverage',j.exact_summary->'wac_average','settlementStatus',case when (j.exact_summary->>'difference_count')::int>0 then 'unclassified_source_difference' else 'equals_reference_not_net_verified' end,'actualLedgerClosed',false));
 end loop;
 return jsonb_set(base,'{symbols}',out_rows);
end;$$;
revoke execute on function public.read_exact_execution_evidence_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_execution_evidence_scope(uuid) to authenticated;

-- Explicit append-only revocation; archives remain immutable; no financial edit.
create function public.revoke_exact_execution_evidence_batch(p_batch uuid,p_commits uuid[]) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.exact_execution_evidence_commits%rowtype;r public.exact_execution_evidence_revocations%rowtype;count_done int:=0;aid uuid;pid uuid;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_batch is null or p_commits is null or cardinality(p_commits) not between 1 and 25 or (select count(distinct x) from unnest(p_commits) x)<>cardinality(p_commits) then raise exception 'Exact complete revocation scope required.';end if;
 if exists(select 1 from public.exact_execution_evidence_revocations where batch_id=p_batch and user_id=uid and not(commit_id=any(p_commits))) then raise exception 'Conflicting revocation retry.';end if;
 for j in select * from public.exact_execution_evidence_commits where id=any(p_commits) and user_id=uid order by id for share loop
  if aid is null then aid:=j.account_id;pid:=j.portfolio_id;end if;
  if j.account_id is distinct from aid or j.portfolio_id is distinct from pid then raise exception 'One owned scope required.';end if;
  if not exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=aid and p.id=pid and a.user_id=uid and p.user_id=uid and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null) then raise exception 'Owned personal scope required.';end if;
  select * into r from public.exact_execution_evidence_revocations where commit_id=j.id and user_id=uid;
  if found then if r.batch_id is distinct from p_batch then raise exception 'Source evidence already revoked in another batch.';end if;
  else insert into public.exact_execution_evidence_revocations(commit_id,batch_id,user_id) values(j.id,p_batch,uid);end if;
  count_done:=count_done+1;
 end loop;
 if count_done<>cardinality(p_commits) then raise exception 'Complete owned revocation scope required.';end if;
 return jsonb_build_object('ok',true,'rows',count_done,'source_evidence_only',true,'ledger_mutated',false);
end;$$;
revoke execute on function public.revoke_exact_execution_evidence_batch(uuid,uuid[]) from public,anon,service_role;
grant execute on function public.revoke_exact_execution_evidence_batch(uuid,uuid[]) to authenticated;

-- Read-only preview. Owner and current exact ledger CAS are checked again atomically on commit.
create function public.preview_commit_exact_execution_evidence_batch(p_plans jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid();today date:=(timezone('Asia/Riyadh',now()))::date;p jsonb;first_plan jsonb;results jsonb:='[]';summary jsonb;versions jsonb;n int;cash numeric;aid uuid;pid uuid;anchor uuid;sym text;qty numeric;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if jsonb_typeof(p_plans) is distinct from 'array' or jsonb_array_length(p_plans) not between 1 and 25 then raise exception 'Verified batch required.';end if;
 n:=jsonb_array_length(p_plans);first_plan:=p_plans->0;
 if (select count(distinct value->>'symbol') from jsonb_array_elements(p_plans))<>n or (select count(distinct value->>'id') from jsonb_array_elements(p_plans))<>n or exists(select 1 from jsonb_array_elements(p_plans) where value->>'account_id' is distinct from first_plan->>'account_id' or value->>'portfolio_id' is distinct from first_plan->>'portfolio_id' or value->>'anchor_id' is distinct from first_plan->>'anchor_id' or value->>'expected_cash' is distinct from first_plan->>'expected_cash') then raise exception 'Batch scope or symbols conflict.';end if;
 aid:=(first_plan->>'account_id')::uuid;pid:=(first_plan->>'portfolio_id')::uuid;anchor:=(first_plan->>'anchor_id')::uuid;
 if jsonb_typeof(first_plan->'expected_cash') is distinct from 'string' or first_plan->>'expected_cash' !~ '^-?\d{1,18}(\.\d{1,18})?$' then raise exception 'Exact cash string required.';end if;
 cash:=(first_plan->>'expected_cash')::numeric;
 if not exists(select 1 from public.accounts a join public.investment_portfolios p0 on p0.account_id=a.id where a.id=aid and p0.id=pid and a.user_id=uid and p0.user_id=uid and a.type='Investment' and a.currency='SAR' and p0.currency='USD' and a.balance=cash and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p0.owner,'')),'') is null) then raise exception 'Owned exact broker and portfolio required.';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=aid and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current period locked.';end if;
 for p in select value from jsonb_array_elements(p_plans) order by value->>'symbol' loop
  sym:=p->>'symbol';
  if sym is null or sym !~ '^[A-Z0-9.\-]{1,20}$' or p->>'statement_evidence_hash' is null or p->>'statement_evidence_hash' !~ '^[a-f0-9]{64}$' or p->>'reference_fx' is distinct from '3.75' or p->>'prior_audit_id' is not null then raise exception 'Exact source-only plan required.';end if;
  if exists(select 1 from public.verified_trade_history_repairs where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and reversed_at is null) or exists(select 1 from public.exact_execution_evidence_commits where user_id=uid and portfolio_id=pid and symbol=sym) then raise exception 'Existing evidence; no duplicate.';end if;
  if exists(select 1 from public.corporate_action_events c where c.user_id=uid and c.portfolio_id=pid and c.status='applied' and (c.symbol=sym or c.linked_symbol=sym) and c.action_type not in('dividend_cash','dividend_drip')) then raise exception 'Corporate action requires separate evidence.';end if;
  select jsonb_object_agg(t.id::text,t.updated_at) into versions from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in('buy','sell');
  if versions is null or versions is distinct from p->'expected_versions' then raise exception 'Complete source ledger versions changed.';end if;
  summary:=public.preview_exact_execution_evidence(p->'events',p->>'reference_fx');
  if (select count(*) from jsonb_object_keys(versions))<>jsonb_array_length(summary->'facts') then raise exception 'Complete source row count differs.';end if;
  if exists(select 1 from jsonb_array_elements(summary->'facts') e left join public.investment_transactions t on t.id=(e->>'id')::uuid and t.user_id=uid and t.account_id=aid and t.portfolio_id=pid where t.id is null or t.symbol is distinct from sym or t.type is distinct from e->>'type' or t.currency is distinct from 'USD' or t.quantity is distinct from (e->>'quantity')::numeric or t.date is distinct from e->>'trade_date' or t.price is distinct from (e->>'displayed_price_usd')::numeric or t.total is distinct from (e->>'price_basis_gross_usd')::numeric or (e->>'trade_date')::date>today) then raise exception 'Source date/price/gross or identity mismatch; separate exact correction required.';end if;
  if exists(select 1 from jsonb_array_elements(summary->'facts') e join public.period_locks l on l.user_id=uid and l.year_month=substring(e->>'trade_date',1,7)) then raise exception 'Historical period locked.';end if;
  if exists(select 1 from jsonb_array_elements(summary->'facts') e join public.investment_transactions t on t.user_id=uid and t.account_id=aid and t.verified_source_hash=e->>'source_hash' where t.id is distinct from (e->>'id')::uuid or t.verified_trade_history_repair_id is not null) then raise exception 'Source hash already belongs to another audit.';end if;
  select count(*),max(h.quantity) into n,qty from public.holdings h where h.user_id=uid and h.portfolio_id=pid and h.symbol=sym;
  if n<>1 or qty is distinct from (summary->>'quantity')::numeric then raise exception 'Current holding quantity differs from verified source.';end if;
  results:=results||jsonb_build_array(jsonb_build_object('id',p->>'id','symbol',sym,'quantity',summary->>'quantity','fifo_realized_exact_usd',summary->>'fifo_realized_exact_usd','wac_basis',summary->'wac_basis','wac_average',summary->'wac_average','source_difference_count',summary->'difference_count','unclassified_difference_sar',summary->>'unclassified_difference_sar','row_count',jsonb_array_length(summary->'facts')));
 end loop;
 return jsonb_build_object('ok',true,'rows',jsonb_array_length(results),'expected_cash',cash::text,'source_evidence_only',true,'ledger_mutated',false,'results',results);
end;$$;
revoke execute on function public.preview_commit_exact_execution_evidence_batch(jsonb) from public,anon,service_role;
grant execute on function public.preview_commit_exact_execution_evidence_batch(jsonb) to authenticated;
