-- Local test candidate. Explicit two-statement native source identity and distinct broker source,
-- bank statement posting and book dates. Never rewrites either legacy row or current cash.
create table public.verified_native_capital_alias_batches(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,manifest_hash text not null check(manifest_hash~'^[a-f0-9]{64}$'),reviewed_plan jsonb not null,events jsonb not null,summary jsonb not null,created_at timestamptz not null default now()
);
create table public.verified_native_capital_alias_revocations(
 batch_id uuid primary key references public.verified_native_capital_alias_batches(id) on delete restrict,user_id uuid not null references auth.users(id),anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,reason text not null check(length(trim(reason)) between 12 and 500),created_at timestamptz not null default now()
);
alter table public.verified_native_capital_alias_batches enable row level security;
alter table public.verified_native_capital_alias_revocations enable row level security;
revoke all on public.verified_native_capital_alias_batches,public.verified_native_capital_alias_revocations from public,anon,authenticated,service_role;
grant select on public.verified_native_capital_alias_batches,public.verified_native_capital_alias_revocations to authenticated;
create policy own_native_capital_alias on public.verified_native_capital_alias_batches for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a where a.id=account_id and a.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null));
create policy own_native_capital_alias_revocation on public.verified_native_capital_alias_revocations for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.verified_native_capital_alias_batches b where b.id=batch_id and b.user_id=(select auth.uid())));
create trigger native_capital_alias_immutable before update or delete on public.verified_native_capital_alias_batches for each row execute function public.deny_native_nontrade_mutation();
create trigger native_capital_alias_revocation_immutable before update or delete on public.verified_native_capital_alias_revocations for each row execute function public.deny_native_nontrade_mutation();

create function public.preview_native_capital_alias(p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();a uuid:=(p->>'account_id')::uuid;an uuid:=(p->>'anchor_id')::uuid;idv uuid:=(p->>'id')::uuid;cash numeric;
 e jsonb; t public.investment_transactions%rowtype;b public.transactions%rowtype; bjson jsonb;sd date;bd date;bs date;st time;bt time;native_amount numeric;bank_a uuid;oldid uuid;bankid uuid;eventid uuid;h text;bh text;events jsonb:='[]';used_ids uuid[]:='{}';used_bank_ids uuid[]:='{}';used_events uuid[]:='{}';used_hashes text[]:='{}'; dep numeric:=0;n integer;clock_delta numeric;
begin
 if jsonb_typeof(p) is distinct from 'object' or exists(select 1 from jsonb_each(p) j where j.key not in('id','account_id','anchor_id','expected_cash','manifest_hash','scope_kind','source_currency','events','reviewed_preview_hash') or (j.key<>'events' and jsonb_typeof(j.value)<>'string')) or idv is null or p->>'manifest_hash' is null or p->>'manifest_hash'!~'^[a-f0-9]{64}$' or p->>'scope_kind' is distinct from 'reviewed_dual_date_native_capital_alias' or p->>'source_currency' is distinct from 'SAR' or jsonb_typeof(p->'events') is distinct from 'array' or jsonb_array_length(p->'events') not between 1 and 100 then raise exception 'Sanitized exact reviewed dual-date source membership required';end if;
 cash:=public.native_nontrade_decimal(p,'expected_cash',true);perform public.assert_native_capital_membership_scope(a,an,cash);
 for e in select value from jsonb_array_elements(p->'events') loop
  if jsonb_typeof(e) is distinct from 'object' or exists(select 1 from jsonb_each(e) j where jsonb_typeof(j.value)<>'string' or j.key not in('id','source_hash','bank_source_hash','source_date','source_time','bank_statement_date','bank_statement_time','book_date','amount_sar','legacy_id','bank_id','expected_portfolio_id','expected_legacy_created_at','expected_legacy_updated_at','expected_bank_updated_at','bank_account_id','bank_transfer_group')) then raise exception 'Exact dual statement source identity required';end if;
  h:=e->>'source_hash';bh:=e->>'bank_source_hash';sd:=(e->>'source_date')::date;bs:=(e->>'bank_statement_date')::date;bd:=(e->>'book_date')::date;st:=(e->>'source_time')::time;bt:=(e->>'bank_statement_time')::time;native_amount:=public.native_nontrade_decimal(e,'amount_sar',false);
  oldid:=(e->>'legacy_id')::uuid;bankid:=(e->>'bank_id')::uuid;eventid:=(e->>'id')::uuid;bank_a:=(e->>'bank_account_id')::uuid;
  clock_delta:=abs(extract(epoch from bt-st));
  -- These are document clock labels, not proof of elapsed time between different posting dates.
  if h is null or bh is null or h!~'^[a-f0-9]{64}$' or bh!~'^[a-f0-9]{64}$' or h=bh or h=any(used_hashes) or bh=any(used_hashes) or oldid is null or bankid is null or eventid is null or oldid=any(used_ids) or bankid=any(used_bank_ids) or eventid=any(used_events) or sd is null or bs is null or bd is null or sd=bd or abs(bd-sd)>7 or abs(bs-sd)>2 or clock_delta>120 or native_amount<=0 or bank_a is null or e->>'bank_transfer_group' is null then raise exception 'Divergent, duplicated or unsupported dual-date source identity';end if;
  used_ids:=array_append(used_ids,oldid);used_bank_ids:=array_append(used_bank_ids,bankid);used_events:=array_append(used_events,eventid);used_hashes:=array_append(array_append(used_hashes,h),bh);
  select * into t from public.investment_transactions x where x.id=oldid and x.user_id=u and x.account_id=a and x.date=bd::text and x.type='deposit' and x.total=native_amount;
  if not found or not public.is_native_economic_capital(t) or t.created_at is distinct from (e->>'expected_legacy_created_at')::timestamptz or t.updated_at is distinct from (e->>'expected_legacy_updated_at')::timestamptz or t.linked_cash_account_id is distinct from bank_a or coalesce(t.portfolio_id::text,'') is distinct from e->>'expected_portfolio_id' or (t.portfolio_id is not null and not exists(select 1 from public.investment_portfolios po where po.id=t.portfolio_id and po.user_id=u and po.account_id=a and nullif(trim(coalesce(po.owner,'')),'') is null)) then raise exception 'Stale original linked broker row';end if;
  select * into b from public.transactions x where x.id=bankid and x.user_id=u and x.date::date=bd and x.amount=-native_amount and x.type='expense' and x.status='Approved';
  if not found then raise exception 'Exact approved bank outflow required';end if;
  bjson:=to_jsonb(b);
  if coalesce(bjson->>'accountId',bjson->>'account_id') is distinct from bank_a::text or coalesce(bjson->>'transferRole',bjson->>'transfer_role') is distinct from 'principal_out' or coalesce(bjson->>'transferGroupId',bjson->>'transfer_group_id') is distinct from e->>'bank_transfer_group' or (bjson->>'updated_at')::timestamptz is distinct from (e->>'expected_bank_updated_at')::timestamptz or (bjson->>'updated_at')::timestamptz is distinct from t.created_at or not exists(select 1 from public.accounts ac where ac.id=bank_a and ac.user_id=u and ac.type='Checking' and ac.currency='SAR' and nullif(trim(coalesce(ac.owner,'')),'') is null) then raise exception 'Linked bank identity or exact timestamp changed';end if;
  -- No nearby competing equal signed personal checking outflow, including an unlinked expense.
  select count(*) into n from public.transactions x join public.accounts ac on ac.id::text=coalesce(to_jsonb(x)->>'accountId',to_jsonb(x)->>'account_id') and ac.user_id=u and ac.type='Checking' and nullif(trim(coalesce(ac.owner,'')),'') is null where x.user_id=u and x.amount=-native_amount and x.date::date between least(sd,bs,bd)-1 and greatest(sd,bs,bd)+1 and x.status='Approved';
  if n<>1 then raise exception 'Competing nearby same-native_amount bank row; source alias unresolved';end if;
  if exists(select 1 from public.verified_native_capital_membership_batches q cross join lateral jsonb_array_elements(q.groups) g where q.user_id=u and q.account_id=a and not exists(select 1 from public.verified_native_capital_membership_revocations r where r.batch_id=q.id) and (exists(select 1 from jsonb_array_elements_text(g->'source_hashes') sh where sh=any(used_hashes)) or exists(select 1 from jsonb_array_elements(g->'legacy_rows') lr where (lr->>'id')::uuid=any(used_ids)))) then raise exception 'Existing same-date capital source membership; no duplicate';end if;
  if exists(select 1 from public.verified_native_capital_alias_batches q cross join lateral jsonb_array_elements(q.events) z where q.user_id=u and q.account_id=a and q.id<>idv and not exists(select 1 from public.verified_native_capital_alias_revocations r where r.batch_id=q.id) and ((z->>'legacy_id')::uuid=any(used_ids) or (z->>'bank_id')::uuid=any(used_bank_ids) or z->>'source_hash'=any(used_hashes) or z->>'bank_source_hash'=any(used_hashes))) then raise exception 'Existing active dual-date membership; no duplicate';end if;
  events:=events||jsonb_build_array(e||jsonb_build_object('original_broker_row',to_jsonb(t),'original_bank_row',bjson,'document_clock_delta_seconds',clock_delta::text));dep:=dep+native_amount;
 end loop;
 return jsonb_build_object('ok',true,'persisted',false,'ledger_mutated',false,'accountId',a::text,'id',idv::text,'events',events,'source_count',jsonb_array_length(events),'source_deposits_sar',dep::text,'currentCash',cash::text,'capital',public.verified_bundle_capital(a,'SAR')::text,'reviewed_preview_hash',encode(sha256(convert_to((p-'reviewed_preview_hash')::text||events::text,'UTF8')),'hex'),'not_closing_balance',true);
end;$$;
revoke all on function public.preview_native_capital_alias(jsonb) from public,anon,service_role;grant execute on function public.preview_native_capital_alias(jsonb) to authenticated;
create function public.commit_native_capital_alias(p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a uuid:=(p->>'account_id')::uuid;an uuid:=(p->>'anchor_id')::uuid;idv uuid:=(p->>'id')::uuid;cash numeric;x jsonb;before_financial jsonb;prior public.verified_native_capital_alias_batches%rowtype;
begin
 cash:=public.native_nontrade_decimal(p,'expected_cash',true);perform public.assert_native_capital_membership_scope(a,an,cash);
 perform 1 from public.accounts where id=a and user_id=u for update;perform 1 from public.investment_transactions where user_id=u and account_id=a order by id for share;
 perform 1 from public.transactions where user_id=u and id in(select (value->>'bank_id')::uuid from jsonb_array_elements(p->'events')) order by id for share;
 x:=public.preview_native_capital_alias(p);if p->>'reviewed_preview_hash' is distinct from x->>'reviewed_preview_hash' then raise exception 'Reviewed preview changed';end if;
 select * into prior from public.verified_native_capital_alias_batches where id=idv;
 if found then if prior.user_id<>u or prior.account_id<>a or prior.reviewed_plan is distinct from p or prior.events is distinct from x->'events' or exists(select 1 from public.verified_native_capital_alias_revocations where batch_id=idv) then raise exception 'Conflicting or revoked alias retry';end if;return x||jsonb_build_object('persisted',true,'unchanged',true);end if;
 before_financial:=public.native_nontrade_financial_snapshot(u);
 insert into public.verified_native_capital_alias_batches(id,user_id,account_id,anchor_id,expected_cash,manifest_hash,reviewed_plan,events,summary) values(idv,u,a,an,cash,p->>'manifest_hash',p,x->'events',x-'events');
 if public.native_nontrade_financial_snapshot(u) is distinct from before_financial or public.verified_bundle_capital(a,'SAR')::text is distinct from x->>'capital' then raise exception 'Financial invariant failed';end if;
 return x||jsonb_build_object('persisted',true,'unchanged',false);
end;$$;
revoke all on function public.commit_native_capital_alias(jsonb) from public,anon,service_role;grant execute on function public.commit_native_capital_alias(jsonb) to authenticated;
create function public.read_native_capital_alias(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();groups jsonb:='[]';q public.verified_native_capital_alias_batches%rowtype;e jsonb;t public.investment_transactions%rowtype;b public.transactions%rowtype;
begin
 perform public.read_native_capital_membership(p_account);
 for q in select * from public.verified_native_capital_alias_batches x where x.user_id=u and x.account_id=p_account and not exists(select 1 from public.verified_native_capital_alias_revocations r where r.batch_id=x.id) loop
  for e in select value from jsonb_array_elements(q.events) loop
   select * into t from public.investment_transactions where id=(e->>'legacy_id')::uuid and user_id=u and account_id=p_account;
   if not found or to_jsonb(t) is distinct from e->'original_broker_row' then continue;end if;
   select * into b from public.transactions where id=(e->>'bank_id')::uuid and user_id=u;
   if not found or to_jsonb(b) is distinct from e->'original_bank_row' then continue;end if;
   if not exists(select 1 from public.accounts ac where ac.id=t.linked_cash_account_id and ac.user_id=u and ac.type='Checking' and ac.currency='SAR' and nullif(trim(coalesce(ac.owner,'')),'') is null) or (t.portfolio_id is not null and not exists(select 1 from public.investment_portfolios po where po.id=t.portfolio_id and po.user_id=u and po.account_id=p_account and nullif(trim(coalesce(po.owner,'')),'') is null)) then continue;end if;
   if (select count(*) from public.transactions x join public.accounts ac on ac.id::text=coalesce(to_jsonb(x)->>'accountId',to_jsonb(x)->>'account_id') and ac.user_id=u and ac.type='Checking' and nullif(trim(coalesce(ac.owner,'')),'') is null where x.user_id=u and x.amount=-(e->>'amount_sar')::numeric and x.date::date between least((e->>'source_date')::date,(e->>'bank_statement_date')::date,(e->>'book_date')::date)-1 and greatest((e->>'source_date')::date,(e->>'bank_statement_date')::date,(e->>'book_date')::date)+1 and x.status='Approved')<>1 then continue;end if;
   groups:=groups||jsonb_build_array(jsonb_build_object('id',e->>'id','batchId',q.id::text,'accountId',p_account::text,'date',e->>'source_date','bookDate',e->>'book_date','bankStatementDate',e->>'bank_statement_date','type','deposit','amountSar',e->>'amount_sar','sourceHashes',jsonb_build_array(e->>'source_hash'),'legacyIds',jsonb_build_array(e->>'legacy_id'),'bankSourceHash',e->>'bank_source_hash','authority','immutable_reviewed_dual_date_sar_capital_alias'));
  end loop;
 end loop;
 return jsonb_build_object('accountId',p_account::text,'groups',groups,'not_closing_balance',true,'ledger_mutated',false);
end;$$;
revoke all on function public.read_native_capital_alias(uuid) from public,anon,service_role;grant execute on function public.read_native_capital_alias(uuid) to authenticated;
create function public.revoke_native_capital_alias(p_id uuid,p_anchor uuid,p_expected_cash text,p_reason text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();x public.verified_native_capital_alias_batches%rowtype;r public.verified_native_capital_alias_revocations%rowtype;cash numeric;before_financial jsonb;
begin
 cash:=public.native_nontrade_decimal(jsonb_build_object('v',p_expected_cash),'v',true);select * into x from public.verified_native_capital_alias_batches where id=p_id and user_id=u;
 if not found or length(trim(coalesce(p_reason,''))) not between 12 and 500 then raise exception 'Exact reviewed alias revocation required';end if;
 perform public.assert_native_capital_membership_scope(x.account_id,p_anchor,cash);
 perform 1 from public.accounts where id=x.account_id and user_id=u for update;
 select * into r from public.verified_native_capital_alias_revocations where batch_id=p_id and user_id=u;
 if found then if r.anchor_id<>p_anchor or r.expected_cash<>cash or r.reason<>trim(p_reason) then raise exception 'Conflicting revocation retry';end if;return jsonb_build_object('ok',true,'already_revoked',true,'ledger_mutated',false);end if;
 before_financial:=public.native_nontrade_financial_snapshot(u);
 insert into public.verified_native_capital_alias_revocations(batch_id,user_id,anchor_id,expected_cash,reason) values(p_id,u,p_anchor,cash,trim(p_reason));
 if public.native_nontrade_financial_snapshot(u) is distinct from before_financial then raise exception 'Financial invariant failed';end if;
 return jsonb_build_object('ok',true,'already_revoked',false,'ledger_mutated',false);
end;$$;
revoke all on function public.revoke_native_capital_alias(uuid,uuid,text,text) from public,anon,service_role;grant execute on function public.revoke_native_capital_alias(uuid,uuid,text,text) to authenticated;
