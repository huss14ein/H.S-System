begin;
-- Test-only append-only exact source evidence; independent source facts and legacy identities are sets.
create table public.exact_equivalent_group_commits(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id),symbol text not null,anchor_id uuid not null references public.reconciliation_adjustments(id),
 expected_cash numeric not null,expected_versions jsonb not null,original_rows jsonb not null,source_events jsonb not null,groups jsonb not null,exact_summary jsonb not null,
 ledger_field_difference_count integer not null check(ledger_field_difference_count>=0),statement_evidence_hash text not null check(statement_evidence_hash ~ '^[a-f0-9]{64}$'),
 created_at timestamptz not null default now(),unique(user_id,portfolio_id,symbol)
);
create table public.exact_equivalent_group_sources(
 commit_id uuid not null references public.exact_equivalent_group_commits(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 group_id uuid not null,evidence_id uuid not null,source_hash text not null check(source_hash ~ '^[a-f0-9]{64}$'),fact jsonb not null,
 primary key(commit_id,evidence_id),unique(user_id,account_id,source_hash)
);
create table public.exact_equivalent_group_legacy(
 commit_id uuid not null references public.exact_equivalent_group_commits(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 group_id uuid not null,legacy_id uuid not null,primary key(commit_id,legacy_id),unique(user_id,account_id,legacy_id)
);
create table public.exact_equivalent_group_revocations(
 commit_id uuid primary key references public.exact_equivalent_group_commits(id),user_id uuid not null references auth.users(id),
 reason text not null check(length(trim(reason)) between 8 and 500),created_at timestamptz not null default now()
);
alter table public.exact_equivalent_group_revocations enable row level security;
revoke all on public.exact_equivalent_group_revocations from public,anon,authenticated,service_role;
grant select on public.exact_equivalent_group_revocations to authenticated;
create policy equivalent_group_revocation_read on public.exact_equivalent_group_revocations for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_equivalent_group_commits c where c.id=commit_id and c.user_id=(select auth.uid())));
create trigger equivalent_group_revocation_immutable before update or delete on public.exact_equivalent_group_revocations for each row execute function public.deny_exact_execution_evidence_mutation();
alter table public.exact_equivalent_group_commits enable row level security;
alter table public.exact_equivalent_group_sources enable row level security;
alter table public.exact_equivalent_group_legacy enable row level security;
revoke all on public.exact_equivalent_group_commits,public.exact_equivalent_group_sources,public.exact_equivalent_group_legacy from public,anon,authenticated,service_role;
grant select on public.exact_equivalent_group_commits,public.exact_equivalent_group_sources,public.exact_equivalent_group_legacy to authenticated;
create policy equivalent_group_commit_read on public.exact_equivalent_group_commits for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=exact_equivalent_group_commits.account_id and p.id=exact_equivalent_group_commits.portfolio_id and a.user_id=(select auth.uid()) and p.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null));
create policy equivalent_group_source_read on public.exact_equivalent_group_sources for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_equivalent_group_commits c where c.id=commit_id and c.user_id=(select auth.uid())));
create policy equivalent_group_legacy_read on public.exact_equivalent_group_legacy for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_equivalent_group_commits c where c.id=commit_id and c.user_id=(select auth.uid())));
create trigger equivalent_group_commit_immutable before update or delete on public.exact_equivalent_group_commits for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger equivalent_group_source_immutable before update or delete on public.exact_equivalent_group_sources for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger equivalent_group_legacy_immutable before update or delete on public.exact_equivalent_group_legacy for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.guard_equivalent_group_scope_overlap() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_equivalent_group_commits c where c.user_id=new.user_id and c.portfolio_id=new.portfolio_id and c.symbol=new.symbol and not exists(select 1 from public.exact_equivalent_group_revocations r where r.commit_id=c.id)) then raise exception 'Equivalent group source evidence exists; audited revision required.';end if;
 return new;
end;$$;
revoke all on function public.guard_equivalent_group_scope_overlap() from public,anon,authenticated,service_role;
create trigger ordinary_exact_group_overlap before insert on public.exact_execution_evidence_commits for each row execute function public.guard_equivalent_group_scope_overlap();
create function public.guard_equivalent_source_hash_overlap() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_equivalent_group_sources c where c.user_id=new.user_id and c.account_id=new.account_id and c.source_hash=new.source_hash and not exists(select 1 from public.exact_equivalent_group_revocations r where r.commit_id=c.commit_id)) then raise exception 'Equivalent group source hash already committed.';end if;
 return new;
end;$$;
revoke all on function public.guard_equivalent_source_hash_overlap() from public,anon,authenticated,service_role;
create trigger ordinary_exact_group_source_overlap before insert on public.exact_execution_evidence_facts for each row execute function public.guard_equivalent_source_hash_overlap();

create function public.evaluate_exact_equivalent_group_evidence(p jsonb,p_write boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();today date:=(timezone('Asia/Riyadh',now()))::date;
 idv uuid:=(p->>'id')::uuid;aid uuid:=(p->>'account_id')::uuid;pid uuid:=(p->>'portfolio_id')::uuid;
 anchor uuid:=(p->>'anchor_id')::uuid;sym text:=p->>'symbol';cash numeric:=(p->>'expected_cash')::numeric;
 versions jsonb;original jsonb;summary jsonb;j public.exact_equivalent_group_commits%rowtype;
 before_cap numeric;before_h jsonb;before_l jsonb;g jsonb;gid uuid;eid uuid;lid uuid;f jsonb;leg record;first_fact jsonb;first_leg record;
 source_ids uuid[]:='{}';legacy_ids uuid[]:='{}';group_ids uuid[]:='{}';n int;n_src int;n_old int;diffs int:=0;has_group boolean:=false;qty numeric;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if idv is null or aid is null or pid is null or anchor is null or sym is null or sym !~ '^[A-Z][A-Z0-9.\-]{0,19}$' or cash is null or cash::text in ('NaN','Infinity','-Infinity') or jsonb_typeof(p->'expected_cash') is distinct from 'string' or jsonb_typeof(p->'expected_versions') is distinct from 'object' or jsonb_typeof(p->'groups') is distinct from 'array' or p->>'statement_evidence_hash' is null or p->>'statement_evidence_hash' !~ '^[a-f0-9]{64}$' or p->>'reference_fx' is distinct from '3.75' then raise exception 'Verified group plan required.';end if;
 perform 1 from public.accounts where id=aid and user_id=uid and type='Investment' and currency='SAR' and balance=cash and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned matched SAR broker required.';end if;
 perform 1 from public.investment_portfolios where id=pid and account_id=aid and user_id=uid and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned USD portfolio required.';end if;
 select jsonb_object_agg(t.id::text,t.updated_at),jsonb_agg(to_jsonb(t) order by t.id) into versions,original from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in ('buy','sell');
 select * into j from public.exact_equivalent_group_commits where id=idv and user_id=uid;
 if found then
  if exists(select 1 from public.exact_equivalent_group_revocations where commit_id=j.id) then raise exception 'Source group revoked; explicit new review required.';end if;
  if j.account_id<>aid or j.portfolio_id<>pid or j.symbol<>sym or j.anchor_id<>anchor or j.expected_cash<>cash or j.expected_versions is distinct from p->'expected_versions' or j.source_events is distinct from p->'events' or j.groups is distinct from p->'groups' or j.statement_evidence_hash<>p->>'statement_evidence_hash' or original is distinct from j.original_rows then raise exception 'Conflicting or stale replay.';end if;
  return jsonb_build_object('ok',true,'already_recorded',true,'ledger_mutated',false,'id',j.id,'symbol',j.symbol,'row_count',jsonb_array_length(j.original_rows),'ledger_field_difference_count',j.ledger_field_difference_count,'fifo_realized_exact_usd',j.exact_summary->>'fifo_realized_exact_usd','unclassified_difference_sar',j.exact_summary->>'unclassified_difference_sar');
 end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=aid and effective_date=today and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current period locked.';end if;
 if exists(select 1 from public.verified_trade_history_repairs where user_id=uid and portfolio_id=pid and symbol=sym and reversed_at is null) or exists(select 1 from public.exact_execution_evidence_commits where user_id=uid and portfolio_id=pid and symbol=sym) or exists(select 1 from public.exact_equivalent_group_commits where user_id=uid and portfolio_id=pid and symbol=sym) then raise exception 'Existing source evidence; no overlap.';end if;
 if exists(select 1 from public.corporate_action_events where user_id=uid and portfolio_id=pid and status='applied' and (symbol=sym or linked_symbol=sym) and action_type not in ('dividend_cash','dividend_drip')) then raise exception 'Corporate action requires separate source evidence.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell') order by id for share;
 select jsonb_object_agg(t.id::text,t.updated_at),jsonb_agg(to_jsonb(t) order by t.id) into versions,original from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in ('buy','sell');
 if versions is null or versions is distinct from p->'expected_versions' then raise exception 'Complete source ledger versions changed.';end if;
 summary:=public.preview_exact_execution_evidence(p->'events',p->>'reference_fx');
 if to_regclass('public.exact_native_sar_source_evidence') is not null then
  if exists(select 1 from public.exact_native_sar_source_evidence n cross join lateral jsonb_array_elements(n.exact_summary->'facts') nf cross join lateral jsonb_array_elements(summary->'facts') evt where n.user_id=uid and n.account_id=aid and nf->>'source_hash'=evt->>'source_hash') then raise exception 'Source hash already committed to native SAR evidence.';end if;
 end if;
 if jsonb_array_length(original)<>jsonb_array_length(summary->'facts') then raise exception 'Complete source/legacy count required.';end if;
 if exists(select 1 from jsonb_array_elements(summary->'facts') e where (e->>'trade_date')::date>today or exists(select 1 from public.period_locks l where l.user_id=uid and l.year_month=left(e->>'trade_date',7)) or exists(select 1 from public.exact_execution_evidence_facts z where z.user_id=uid and z.account_id=aid and z.source_hash=e->>'source_hash') or exists(select 1 from public.investment_transactions z where z.user_id=uid and z.account_id=aid and z.verified_source_hash=e->>'source_hash')) then raise exception 'Source date, lock or overlap invalid.';end if;
 for g in select value from jsonb_array_elements(p->'groups') loop
  gid:=(g->>'id')::uuid;
  if gid is null or gid=any(group_ids) or jsonb_typeof(g->'source_ids') is distinct from 'array' or jsonb_typeof(g->'legacy_ids') is distinct from 'array' then raise exception 'Invalid group identity.';end if;
  group_ids:=array_append(group_ids,gid);n_src:=jsonb_array_length(g->'source_ids');n_old:=jsonb_array_length(g->'legacy_ids');
  if n_src<1 or n_src<>n_old then raise exception 'Equivalent group multiplicity mismatch.';end if;
  if n_src>1 then has_group:=true;end if;
  first_fact:=null;
  for eid in select value::uuid from jsonb_array_elements_text(g->'source_ids') loop
   if eid=any(source_ids) then raise exception 'Source evidence reused.';end if;source_ids:=array_append(source_ids,eid);
   select value into f from jsonb_array_elements(summary->'facts') where value->>'id'=eid::text;
   if not found then raise exception 'Unknown source evidence id.';end if;
   if first_fact is null then first_fact:=f;
   elsif (f->>'trade_date',f->>'type',(f->>'quantity')::numeric,(f->>'displayed_price_usd')::numeric,(f->>'source_reported_signed_sar')::numeric) is distinct from (first_fact->>'trade_date',first_fact->>'type',(first_fact->>'quantity')::numeric,(first_fact->>'displayed_price_usd')::numeric,(first_fact->>'source_reported_signed_sar')::numeric) then raise exception 'Source group not economically interchangeable.';end if;
  end loop;
  first_leg:=null;
  for lid in select value::uuid from jsonb_array_elements_text(g->'legacy_ids') loop
   if lid=any(legacy_ids) then raise exception 'Legacy evidence reused.';end if;legacy_ids:=array_append(legacy_ids,lid);
   select * into leg from public.investment_transactions where id=lid and user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell');
   if not found or leg.currency is distinct from 'USD' or leg.verified_trade_history_repair_id is not null or leg.type is distinct from first_fact->>'type' or leg.quantity is distinct from (first_fact->>'quantity')::numeric then raise exception 'Legacy group scope or quantity mismatch.';end if;
   if n_src>1 and (leg.date is distinct from first_fact->>'trade_date' or leg.price is distinct from (first_fact->>'displayed_price_usd')::numeric or leg.total is distinct from (first_fact->>'price_basis_gross_usd')::numeric) then raise exception 'Ambiguous group ledger fields differ.';end if;
   if first_leg is null then first_leg:=leg;
   elsif leg.linked_cash_account_id is distinct from first_leg.linked_cash_account_id then raise exception 'Legacy attribution differs within group.';end if;
   if leg.date is distinct from first_fact->>'trade_date' or leg.price is distinct from (first_fact->>'displayed_price_usd')::numeric or leg.total is distinct from (first_fact->>'price_basis_gross_usd')::numeric then diffs:=diffs+1;end if;
  end loop;
 end loop;
 if not has_group or cardinality(source_ids)<>jsonb_array_length(summary->'facts') or cardinality(legacy_ids)<>jsonb_array_length(original) then raise exception 'Complete equivalent group coverage required.';end if;
 select count(*),max(quantity) into n,qty from public.holdings where user_id=uid and portfolio_id=pid and symbol=sym;
 if n<>1 or qty is distinct from (summary->>'quantity')::numeric then raise exception 'Current quantity mismatch.';end if;
 if not p_write then return jsonb_build_object('ok',true,'already_recorded',false,'ledger_mutated',false,'id',idv,'symbol',sym,'row_count',jsonb_array_length(original),'ledger_field_difference_count',diffs,'fifo_realized_exact_usd',summary->>'fifo_realized_exact_usd','unclassified_difference_sar',summary->>'unclassified_difference_sar');end if;
 before_cap:=public.verified_bundle_capital(aid,'SAR');
 select jsonb_agg(to_jsonb(h) order by id) into before_h from public.holdings h where user_id=uid and portfolio_id=pid;
 select jsonb_agg(to_jsonb(l) order by id) into before_l from public.investment_cost_lots l where user_id=uid and portfolio_id=pid;
 insert into public.exact_equivalent_group_commits values(idv,uid,aid,pid,sym,anchor,cash,versions,original,p->'events',p->'groups',summary,diffs,p->>'statement_evidence_hash',now());
 for g in select value from jsonb_array_elements(p->'groups') loop
  gid:=(g->>'id')::uuid;
  for eid in select value::uuid from jsonb_array_elements_text(g->'source_ids') loop
   select value into f from jsonb_array_elements(summary->'facts') where value->>'id'=eid::text;
   insert into public.exact_equivalent_group_sources values(idv,uid,aid,gid,eid,f->>'source_hash',f);
  end loop;
  for lid in select value::uuid from jsonb_array_elements_text(g->'legacy_ids') loop insert into public.exact_equivalent_group_legacy values(idv,uid,aid,gid,lid);end loop;
 end loop;
 if (select jsonb_agg(to_jsonb(t) order by id) from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in ('buy','sell')) is distinct from original
 or (select jsonb_agg(to_jsonb(h) order by id) from public.holdings h where user_id=uid and portfolio_id=pid) is distinct from before_h
 or (select jsonb_agg(to_jsonb(l) order by id) from public.investment_cost_lots l where user_id=uid and portfolio_id=pid) is distinct from before_l
 or public.verified_bundle_capital(aid,'SAR') is distinct from before_cap or (select balance from public.accounts where id=aid and user_id=uid) is distinct from cash then raise exception 'Financial invariant failed; rolled back.';end if;
 return jsonb_build_object('ok',true,'already_recorded',false,'ledger_mutated',false,'id',idv,'symbol',sym,'row_count',jsonb_array_length(original),'ledger_field_difference_count',diffs,'fifo_realized_exact_usd',summary->>'fifo_realized_exact_usd','unclassified_difference_sar',summary->>'unclassified_difference_sar');
end;$$;
revoke all on function public.evaluate_exact_equivalent_group_evidence(jsonb,boolean) from public,anon,authenticated,service_role;
create function public.commit_exact_equivalent_group_evidence(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_exact_equivalent_group_evidence(p,true)$$;
revoke all on function public.commit_exact_equivalent_group_evidence(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.commit_exact_equivalent_group_evidence(jsonb) to authenticated;
create function public.evaluate_exact_equivalent_group_batch(p_plans jsonb,p_write boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();first_plan jsonb;p jsonb;n int;results jsonb:='[]';aid uuid;pid uuid;before_fin jsonb;after_fin jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if jsonb_typeof(p_plans) is distinct from 'array' or jsonb_array_length(p_plans) not between 1 and 25 then raise exception 'Complete reviewed group batch required.';end if;
 n:=jsonb_array_length(p_plans);first_plan:=p_plans->0;aid:=(first_plan->>'account_id')::uuid;pid:=(first_plan->>'portfolio_id')::uuid;
 if (select count(distinct value->>'symbol') from jsonb_array_elements(p_plans))<>n or (select count(distinct value->>'id') from jsonb_array_elements(p_plans))<>n or exists(select 1 from jsonb_array_elements(p_plans) where value->>'account_id' is distinct from first_plan->>'account_id' or value->>'portfolio_id' is distinct from first_plan->>'portfolio_id' or value->>'anchor_id' is distinct from first_plan->>'anchor_id' or value->>'expected_cash' is distinct from first_plan->>'expected_cash') then raise exception 'Batch scope or symbol conflict.';end if;
 if exists(select 1 from jsonb_array_elements(p_plans) x cross join lateral jsonb_array_elements(x->'events') y group by y->>'source_hash' having count(*)>1) or exists(select 1 from jsonb_array_elements(p_plans) x cross join lateral jsonb_array_elements(x->'events') y group by y->>'id' having count(*)>1) then raise exception 'Source evidence reused across batch.';end if;
 -- Single transaction, all owned financial rows fingerprinted. Account lock
 -- serializes same-account source writers; each symbol validates full CAS.
 perform 1 from public.accounts where id=aid and user_id=uid for update;
 if not found then raise exception 'Owned broker required.';end if;
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t where t.user_id=uid),'investment',(select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=uid),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'lots',(select jsonb_agg(to_jsonb(l) order by l.id) from public.investment_cost_lots l where l.user_id=uid),'capital',public.verified_bundle_capital(aid,'SAR')) into before_fin;
 for p in select value from jsonb_array_elements(p_plans) order by value->>'symbol' loop results:=results||jsonb_build_array(public.evaluate_exact_equivalent_group_evidence(p,p_write));end loop;
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t where t.user_id=uid),'investment',(select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=uid),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'lots',(select jsonb_agg(to_jsonb(l) order by l.id) from public.investment_cost_lots l where l.user_id=uid),'capital',public.verified_bundle_capital(aid,'SAR')) into after_fin;
 if after_fin is distinct from before_fin then raise exception 'Complete financial fingerprint changed; rollback.';end if;
 return jsonb_build_object('ok',true,'rows',n,'source_evidence_only',true,'ledger_mutated',false,'financial_fingerprint_unchanged',true,'results',results);
end;$$;
revoke all on function public.evaluate_exact_equivalent_group_batch(jsonb,boolean) from public,anon,authenticated,service_role;
create function public.preview_exact_equivalent_group_batch(p_plans jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_exact_equivalent_group_batch(p_plans,false)$$;
create function public.commit_exact_equivalent_group_batch(p_plans jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_exact_equivalent_group_batch(p_plans,true)$$;
revoke all on function public.preview_exact_equivalent_group_batch(jsonb),public.commit_exact_equivalent_group_batch(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_equivalent_group_batch(jsonb),public.commit_exact_equivalent_group_batch(jsonb) to authenticated;
-- Revoke source claim only. Original immutable evidence is preserved. This does not
-- undo or create any financial operation and permits a fresh ordinary evidence review.
create function public.revoke_exact_equivalent_group_evidence(p_commit uuid,p_reason text) returns boolean
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.exact_equivalent_group_commits%rowtype;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 select * into j from public.exact_equivalent_group_commits where id=p_commit and user_id=uid;
 if not found or p_reason is null or length(trim(p_reason)) not between 8 and 500 then raise exception 'Owned evidence and explicit reason required.';end if;
 perform 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=j.account_id and p.id=j.portfolio_id and a.user_id=uid and p.user_id=uid and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null for update of a;
 if not found then raise exception 'Owned personal scope required.';end if;
 if exists(select 1 from public.exact_equivalent_group_revocations r where r.commit_id=j.id and r.reason<>p_reason) then raise exception 'Conflicting immutable revocation.';end if;
 insert into public.exact_equivalent_group_revocations(commit_id,user_id,reason) values(j.id,uid,p_reason) on conflict(commit_id) do nothing;
 return true;
end;$$;
revoke all on function public.revoke_exact_equivalent_group_evidence(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.revoke_exact_equivalent_group_evidence(uuid,text) to authenticated;
create function public.list_exact_equivalent_group_evidence() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'symbol',c.symbol,'created_at',c.created_at,'revoked',r.commit_id is not null) order by c.created_at desc),'[]'::jsonb)
 from public.exact_equivalent_group_commits c left join public.exact_equivalent_group_revocations r on r.commit_id=c.id where c.user_id=auth.uid();
$$;
revoke all on function public.list_exact_equivalent_group_evidence() from public,anon,authenticated,service_role;
grant execute on function public.list_exact_equivalent_group_evidence() to authenticated;
-- Reader is a source extension, not another aggregate. On uncorrected ledger differences
-- show source evidence separately without promoting canonical coverage.
alter function public.read_exact_execution_evidence_scope(uuid) rename to read_ordinary_exact_execution_evidence_scope;
create function public.read_exact_execution_evidence_scope(p_portfolio uuid) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();base jsonb;out_rows jsonb:='[]';r jsonb;j public.exact_equivalent_group_commits%rowtype;
 current_rows jsonb;events jsonb;qty numeric;n int;reason text;src jsonb;
begin
 base:=public.read_ordinary_exact_execution_evidence_scope(p_portfolio);
 for r in select value from jsonb_array_elements(base->'symbols') loop
  if r->>'state'='verified_gross_basis' then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select * into j from public.exact_equivalent_group_commits where user_id=uid and portfolio_id=p_portfolio and symbol=r->>'symbol' and not exists(select 1 from public.exact_equivalent_group_revocations x where x.commit_id=exact_equivalent_group_commits.id);
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  reason:=null;
  select jsonb_agg(to_jsonb(t) order by id) into current_rows from public.investment_transactions t where t.user_id=uid and t.account_id=j.account_id and t.portfolio_id=j.portfolio_id and t.symbol=j.symbol and t.type in ('buy','sell');
  if current_rows is distinct from j.original_rows then reason:='Legacy trade identity/version changed. Re-verify source group.';
  elsif exists(select 1 from public.verified_trade_history_repairs where user_id=uid and portfolio_id=p_portfolio and symbol=j.symbol and reversed_at is null) then reason:='Later audit supersedes group evidence; review.';
  elsif exists(select 1 from public.corporate_action_events where user_id=uid and portfolio_id=p_portfolio and status='applied' and (symbol=j.symbol or linked_symbol=j.symbol) and action_type not in ('dividend_cash','dividend_drip')) then reason:='Later corporate action; separate proof pending.';
  else select count(*),max(quantity) into n,qty from public.holdings where user_id=uid and portfolio_id=p_portfolio and symbol=j.symbol;
   if n<>1 or qty is distinct from (j.exact_summary->>'quantity')::numeric then reason:='Holding quantity changed.';
   elsif (select count(*) from public.exact_equivalent_group_sources where commit_id=j.id and user_id=uid)<>jsonb_array_length(j.exact_summary->'facts') or (select count(*) from public.exact_equivalent_group_legacy where commit_id=j.id and user_id=uid)<>jsonb_array_length(j.original_rows) then reason:='Immutable group proof incomplete.';end if;
  end if;
  if reason is not null then out_rows:=out_rows||jsonb_build_array(r||jsonb_build_object('state','incomplete','reason',reason,'sourceEvidenceRecorded',true,'actualLedgerClosed',false));continue;end if;
  src:=jsonb_build_object('currency','USD','fifoGross',j.exact_summary->>'fifo_realized_exact_usd','wacAverage',j.exact_summary->'wac_average','quantity',j.exact_summary->>'quantity','settlementSar',j.exact_summary->>'source_reported_net_cash_sar','unclassifiedSar',j.exact_summary->>'unclassified_difference_sar','ledgerFieldDifferenceCount',j.ledger_field_difference_count,'mapping','equivalent_group_unassigned','netRealized','unavailable');
  if j.ledger_field_difference_count<>0 then out_rows:=out_rows||jsonb_build_array(r||jsonb_build_object('state','incomplete','reason','Exact source group recorded; legacy date or monetary field differs. No ledger change or aggregate promotion.','equivalentGroupSource',src,'actualLedgerClosed',false));continue;end if;
  select jsonb_agg(jsonb_build_object('id',x->>'id','sourceHash',x->>'source_hash','date',x->>'trade_date','time',x->>'trade_time','rank',(x->>'rank')::int,'type',x->>'type','quantity',x->>'quantity','displayedPriceUsd',x->>'displayed_price_usd','sourceReportedCashSar',abs((x->>'source_reported_signed_sar')::numeric)::text) order by x->>'trade_date',(x->>'rank')::int) into events from jsonb_array_elements(j.exact_summary->'facts') x;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',j.symbol,'state','verified_gross_basis','auditId',j.id::text,'fifoRealizedExactUsd',j.exact_summary->>'fifo_realized_exact_usd','finalQuantity',j.exact_summary->>'quantity','executionRows',events,'exactBasisSource','verified_equivalent_group_facts','expectedWacBasis',j.exact_summary->'wac_basis','expectedWacAverage',j.exact_summary->'wac_average','equivalentGroupSource',src,'actualLedgerClosed',false));
 end loop;
 return jsonb_set(base,'{symbols}',out_rows);
end;$$;
revoke execute on function public.read_exact_execution_evidence_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_execution_evidence_scope(uuid) to authenticated;
commit;
