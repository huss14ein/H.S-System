-- Local-test candidate: exact broker statement native external-capital memberships.
-- No account, ledger, budget, holding, mark or capital mutation. Equal source/book groups are indivisible.
create table public.verified_native_capital_membership_batches(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),anchor_id uuid not null references public.reconciliation_adjustments(id),
 expected_cash numeric not null,manifest_hash text not null check(manifest_hash~'^[a-f0-9]{64}$'),reviewed_plan jsonb not null,groups jsonb not null,summary jsonb not null,created_at timestamptz not null default now()
);
create table public.verified_native_capital_membership_revocations(
 batch_id uuid primary key references public.verified_native_capital_membership_batches(id) on delete restrict,user_id uuid not null references auth.users(id),anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,reason text not null check(length(trim(reason)) between 12 and 500),created_at timestamptz not null default now()
);
alter table public.verified_native_capital_membership_batches enable row level security;
alter table public.verified_native_capital_membership_revocations enable row level security;
revoke all on public.verified_native_capital_membership_batches,public.verified_native_capital_membership_revocations from public,anon,authenticated,service_role;
grant select on public.verified_native_capital_membership_batches,public.verified_native_capital_membership_revocations to authenticated;
create policy own_native_capital_membership on public.verified_native_capital_membership_batches for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a where a.id=account_id and a.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null));
create policy own_native_capital_membership_revocation on public.verified_native_capital_membership_revocations for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.verified_native_capital_membership_batches b where b.id=batch_id and b.user_id=(select auth.uid())));
create trigger native_capital_membership_immutable before update or delete on public.verified_native_capital_membership_batches for each row execute function public.deny_native_nontrade_mutation();
create trigger native_capital_membership_revocation_immutable before update or delete on public.verified_native_capital_membership_revocations for each row execute function public.deny_native_nontrade_mutation();

create function public.assert_native_capital_membership_scope(a uuid,an uuid,cash numeric) returns void language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required';end if;
 if not exists(select 1 from public.accounts ac where ac.id=a and ac.user_id=u and ac.type='Investment' and ac.currency='SAR' and ac.balance=cash and nullif(trim(coalesce(ac.owner,'')),'') is null) then raise exception 'Owned SAR broker exact current cash required';end if;
 if not exists(select 1 from public.reconciliation_adjustments x where x.id=an and x.user_id=u and x.entity_type='account' and x.entity_id=a and x.effective_date=timezone('Asia/Riyadh',now())::date and x.mechanism='reconcile_balance' and x.status in('applied','noop') and x.reversed_by_adjustment_id is null and x.actual_value=cash) then raise exception 'Fresh independently confirmed cash anchor required';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month=to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM')) then raise exception 'Current period locked';end if;
end;$$;
revoke all on function public.assert_native_capital_membership_scope(uuid,uuid,numeric) from public,anon,authenticated,service_role;
create function public.is_native_economic_capital(t public.investment_transactions) returns boolean language sql immutable set search_path='' as $$
select t.type in('deposit','withdrawal') and t.currency='SAR' and t.total>0 and lower(trim(coalesce(to_jsonb(t)->>'note',''))) not like 'reconciliation:%' and lower(trim(coalesce(to_jsonb(t)->>'note',''))) not like 'reconciliation adjustment:%' and coalesce(to_jsonb(t)->>'idempotency_key','') not like '%|reconcile_balance|%' and coalesce(to_jsonb(t)->>'idempotency_key','') not like '%|opening_balance|%'
$$;
revoke all on function public.is_native_economic_capital(public.investment_transactions) from public,anon,authenticated,service_role;

create function public.preview_native_capital_membership(p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();a uuid:=(p->>'account_id')::uuid;an uuid:=(p->>'anchor_id')::uuid; idv uuid:=(p->>'id')::uuid;cash numeric;
 g jsonb; m jsonb; h text; member uuid; gid uuid; dt date; kind text; amount numeric; n integer; t public.investment_transactions%rowtype; snapshots jsonb; groups jsonb:='[]'; used_ids uuid[]:='{}';used_groups uuid[]:='{}';used_hashes text[]:='{}'; dep numeric:=0; wd numeric:=0; cnt integer:=0; ek text[]:='{}'; gk text;
begin
 if jsonb_typeof(p) is distinct from 'object' or exists(select 1 from jsonb_each(p) e where e.key not in('id','account_id','anchor_id','expected_cash','manifest_hash','scope_kind','source_currency','groups','reviewed_preview_hash') or (e.key<>'groups' and jsonb_typeof(e.value)<>'string')) or idv is null or p->>'manifest_hash' is null or p->>'manifest_hash'!~'^[a-f0-9]{64}$' or p->>'scope_kind' is distinct from 'reviewed_exact_same_date_native_capital_membership' or p->>'source_currency' is distinct from 'SAR' or jsonb_typeof(p->'groups') is distinct from 'array' or jsonb_array_length(p->'groups') not between 1 and 5000 then raise exception 'Sanitized exact same-date native capital membership required';end if;
 cash:=public.native_nontrade_decimal(p,'expected_cash',true);perform public.assert_native_capital_membership_scope(a,an,cash);
 for g in select value from jsonb_array_elements(p->'groups') loop
  if jsonb_typeof(g)<>'object' or exists(select 1 from jsonb_each(g) e where e.key not in('id','date','type','amount_sar','source_hashes','legacy_members') or (e.key not in('source_hashes','legacy_members') and jsonb_typeof(e.value)<>'string')) then raise exception 'Exact source membership group required';end if;
  gid:=(g->>'id')::uuid;dt:=(g->>'date')::date;kind:=g->>'type';amount:=public.native_nontrade_decimal(g,'amount_sar',false);gk:=dt::text||'|'||kind||'|'||trim_scale(amount)::text;
  if gid is null or gid=any(used_groups) or gk=any(ek) or dt is null or kind not in('deposit','withdrawal') or amount<=0 or jsonb_typeof(g->'source_hashes') is distinct from 'array' or jsonb_typeof(g->'legacy_members') is distinct from 'array' or jsonb_array_length(g->'source_hashes') not between 1 and 100 or jsonb_array_length(g->'source_hashes')<>jsonb_array_length(g->'legacy_members') then raise exception 'Duplicate or incomplete same-date group';end if;
  used_groups:=array_append(used_groups,gid);ek:=array_append(ek,gk);
  if exists(select 1 from jsonb_array_elements(g->'source_hashes') sh(value) where jsonb_typeof(sh.value)<>'string') then raise exception 'Source hashes must be strings';end if;
  for h in select jsonb_array_elements_text(g->'source_hashes') loop
   if h is null or h!~'^[a-f0-9]{64}$' or h=any(used_hashes) then raise exception 'Duplicate or invalid source identity';end if;
   used_hashes:=array_append(used_hashes,h);
  end loop;
  select count(*) into n from public.investment_transactions x where x.user_id=u and x.account_id=a and x.date=dt::text and x.type=kind and x.total=amount and public.is_native_economic_capital(x);
  if n<>jsonb_array_length(g->'legacy_members') then raise exception 'Incomplete exact equivalent book group';end if;
  snapshots:='[]';
  for m in select value from jsonb_array_elements(g->'legacy_members') loop
   if jsonb_typeof(m)<>'object' or exists(select 1 from jsonb_each(m) e where e.key not in('id','expected_updated_at','expected_portfolio_id') or jsonb_typeof(e.value)<>'string') then raise exception 'Exact original book identity required';end if;
   member:=(m->>'id')::uuid;
   if member is null or member=any(used_ids) then raise exception 'Duplicate book identity';end if;used_ids:=array_append(used_ids,member);
   select * into t from public.investment_transactions x where x.id=member and x.user_id=u and x.account_id=a and x.date=dt::text and x.type=kind and x.total=amount;
   if not found or not public.is_native_economic_capital(t) or t.updated_at is distinct from (m->>'expected_updated_at')::timestamptz or coalesce(t.portfolio_id::text,'') is distinct from m->>'expected_portfolio_id' or (t.portfolio_id is not null and not exists(select 1 from public.investment_portfolios po where po.id=t.portfolio_id and po.user_id=u and po.account_id=a and nullif(trim(coalesce(po.owner,'')),'') is null)) then raise exception 'Stale, unrelated or non-economic book row';end if;
   snapshots:=snapshots||jsonb_build_array(jsonb_build_object('id',member::text,'prior_row',to_jsonb(t)));
  end loop;
  if exists(select 1 from public.verified_native_capital_membership_batches q cross join lateral jsonb_array_elements(q.groups) z where q.user_id=u and q.account_id=a and q.id<>idv and not exists(select 1 from public.verified_native_capital_membership_revocations r where r.batch_id=q.id) and (exists(select 1 from jsonb_array_elements_text(z->'source_hashes') sh where sh=any(used_hashes)) or exists(select 1 from jsonb_array_elements(z->'legacy_rows') mr where (mr->>'id')::uuid=any(used_ids)))) then raise exception 'Active source/book membership already exists';end if;
  groups:=groups||jsonb_build_array((g-'legacy_members')||jsonb_build_object('legacy_rows',snapshots));
  cnt:=cnt+n;if kind='deposit' then dep:=dep+amount*n;else wd:=wd+amount*n;end if;
 end loop;
 return jsonb_build_object('ok',true,'persisted',false,'ledger_mutated',false,'accountId',a::text,'id',idv::text,'groups',groups,'source_count',cnt,'source_deposits_sar',dep::text,'source_withdrawals_sar',wd::text,'source_net_sar',(dep-wd)::text,'currentCash',cash::text,'capital',public.verified_bundle_capital(a,'SAR')::text,'reviewed_preview_hash',encode(sha256(convert_to((p-'reviewed_preview_hash')::text||groups::text,'UTF8')),'hex'),'not_closing_balance',true);
end;$$;
revoke all on function public.preview_native_capital_membership(jsonb) from public,anon,service_role;grant execute on function public.preview_native_capital_membership(jsonb) to authenticated;
create function public.commit_native_capital_membership(p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a uuid:=(p->>'account_id')::uuid;an uuid:=(p->>'anchor_id')::uuid; idv uuid:=(p->>'id')::uuid;cash numeric;x jsonb;before_financial jsonb; prior public.verified_native_capital_membership_batches%rowtype;
begin
 cash:=public.native_nontrade_decimal(p,'expected_cash',true);perform public.assert_native_capital_membership_scope(a,an,cash);
 perform 1 from public.accounts where id=a and user_id=u for update;
 perform 1 from public.investment_transactions where user_id=u and account_id=a order by id for share;
 x:=public.preview_native_capital_membership(p);
 if p->>'reviewed_preview_hash' is distinct from x->>'reviewed_preview_hash' then raise exception 'Reviewed preview changed';end if;
 select * into prior from public.verified_native_capital_membership_batches where id=idv;
 if found then
  if prior.user_id<>u or prior.account_id<>a or prior.reviewed_plan is distinct from p or prior.groups is distinct from x->'groups' or exists(select 1 from public.verified_native_capital_membership_revocations where batch_id=idv) then raise exception 'Conflicting or revoked membership retry';end if;
  return x||jsonb_build_object('persisted',true,'unchanged',true);
 end if;
 before_financial:=public.native_nontrade_financial_snapshot(u);
 insert into public.verified_native_capital_membership_batches(id,user_id,account_id,anchor_id,expected_cash,manifest_hash,reviewed_plan,groups,summary) values(idv,u,a,an,cash,p->>'manifest_hash',p,x->'groups',x-'groups');
 if public.native_nontrade_financial_snapshot(u) is distinct from before_financial or public.verified_bundle_capital(a,'SAR')::text is distinct from x->>'capital' then raise exception 'Financial invariant failed';end if;
 return x||jsonb_build_object('persisted',true,'unchanged',false);
end;$$;
revoke all on function public.commit_native_capital_membership(jsonb) from public,anon,service_role;grant execute on function public.commit_native_capital_membership(jsonb) to authenticated;
create function public.read_native_capital_membership(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();groups jsonb:='[]';q public.verified_native_capital_membership_batches%rowtype; g jsonb; m jsonb; t public.investment_transactions%rowtype;valid boolean; n integer;
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) or not exists(select 1 from public.accounts where id=p_account and user_id=u and type='Investment' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null) then raise exception 'Approved Admin owned broker required';end if;
 for q in select * from public.verified_native_capital_membership_batches b where b.user_id=u and b.account_id=p_account and not exists(select 1 from public.verified_native_capital_membership_revocations r where r.batch_id=b.id) loop
  for g in select value from jsonb_array_elements(q.groups) loop
   valid:=true;
   select count(*) into n from public.investment_transactions x where x.user_id=u and x.account_id=p_account and x.date=g->>'date' and x.type=g->>'type' and x.total=(g->>'amount_sar')::numeric and public.is_native_economic_capital(x);
   if n<>jsonb_array_length(g->'legacy_rows') then valid:=false;end if;
   for m in select value from jsonb_array_elements(g->'legacy_rows') loop
    select * into t from public.investment_transactions x where x.id=(m->>'id')::uuid and x.user_id=u and x.account_id=p_account;
    if not found or to_jsonb(t) is distinct from m->'prior_row' or not public.is_native_economic_capital(t) or (t.portfolio_id is not null and not exists(select 1 from public.investment_portfolios po where po.id=t.portfolio_id and po.user_id=u and po.account_id=p_account and nullif(trim(coalesce(po.owner,'')),'') is null)) then valid:=false;end if;
   end loop;
   if valid then groups:=groups||jsonb_build_array(jsonb_build_object('id',g->>'id','batchId',q.id::text,'accountId',p_account::text,'date',g->>'date','type',g->>'type','amountSar',g->>'amount_sar','sourceHashes',g->'source_hashes','legacyIds',(select jsonb_agg(z->>'id') from jsonb_array_elements(g->'legacy_rows') z),'authority','immutable_same_date_sar_capital_group'));end if;
  end loop;
 end loop;
 return jsonb_build_object('accountId',p_account::text,'groups',groups,'not_closing_balance',true,'ledger_mutated',false);
end;$$;
revoke all on function public.read_native_capital_membership(uuid) from public,anon,service_role;grant execute on function public.read_native_capital_membership(uuid) to authenticated;
create function public.revoke_native_capital_membership(p_id uuid,p_anchor uuid,p_expected_cash text,p_reason text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();x public.verified_native_capital_membership_batches%rowtype;r public.verified_native_capital_membership_revocations%rowtype;cash numeric;before_financial jsonb;
begin
 cash:=public.native_nontrade_decimal(jsonb_build_object('v',p_expected_cash),'v',true);
 select * into x from public.verified_native_capital_membership_batches where id=p_id and user_id=u;
 if not found or length(trim(coalesce(p_reason,''))) not between 12 and 500 then raise exception 'Exact reviewed revocation required';end if;
 perform public.assert_native_capital_membership_scope(x.account_id,p_anchor,cash);
 perform 1 from public.accounts where id=x.account_id and user_id=u for update;
 select * into r from public.verified_native_capital_membership_revocations where batch_id=p_id and user_id=u;
 if found then if r.anchor_id<>p_anchor or r.expected_cash<>cash or r.reason<>trim(p_reason) then raise exception 'Conflicting revocation retry';end if;return jsonb_build_object('ok',true,'already_revoked',true,'ledger_mutated',false);end if;
 before_financial:=public.native_nontrade_financial_snapshot(u);
 insert into public.verified_native_capital_membership_revocations(batch_id,user_id,anchor_id,expected_cash,reason) values(p_id,u,p_anchor,cash,trim(p_reason));
 if public.native_nontrade_financial_snapshot(u) is distinct from before_financial then raise exception 'Financial invariant failed';end if;
 return jsonb_build_object('ok',true,'already_revoked',false,'ledger_mutated',false);
end;$$;
revoke all on function public.revoke_native_capital_membership(uuid,uuid,text,text) from public,anon,service_role;grant execute on function public.revoke_native_capital_membership(uuid,uuid,text,text) to authenticated;
