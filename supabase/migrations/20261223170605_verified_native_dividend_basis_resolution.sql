-- Local-test candidate. Accept existing immutable source-native receipt basis only;
-- never modify ledger or assert that the observed cutoff cash difference is a posting.
create table public.verified_native_dividend_basis_resolutions(
 id uuid primary key, user_id uuid not null references auth.users(id),
 account_id uuid not null references public.accounts(id), portfolio_id uuid not null references public.investment_portfolios(id),
 batch_id uuid not null, source_hash text not null, legacy_transaction_id uuid not null,
 anchor_id uuid not null references public.reconciliation_adjustments(id), expected_cash numeric not null,
 reviewed_fact jsonb not null, prior_row jsonb not null, created_at timestamptz not null default now(),
 foreign key(batch_id,source_hash) references public.verified_native_nontrade_facts(batch_id,source_hash) on delete restrict
);
create table public.verified_native_dividend_basis_reversals(
 resolution_id uuid primary key references public.verified_native_dividend_basis_resolutions(id) on delete restrict,
 user_id uuid not null references auth.users(id),anchor_id uuid not null references public.reconciliation_adjustments(id),
 expected_cash numeric not null,reason text not null check(length(trim(reason)) between 12 and 500),created_at timestamptz not null default now()
);
alter table public.verified_native_dividend_basis_resolutions enable row level security;
alter table public.verified_native_dividend_basis_reversals enable row level security;
revoke all on public.verified_native_dividend_basis_resolutions,public.verified_native_dividend_basis_reversals from public,anon,authenticated,service_role;
grant select on public.verified_native_dividend_basis_resolutions,public.verified_native_dividend_basis_reversals to authenticated;
create policy own_dividend_basis_resolution on public.verified_native_dividend_basis_resolutions for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.verified_native_nontrade_batches b where b.id=batch_id and b.user_id=(select auth.uid())));
create policy own_dividend_basis_reversal on public.verified_native_dividend_basis_reversals for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.verified_native_dividend_basis_resolutions b where b.id=resolution_id and b.user_id=(select auth.uid())));
create trigger native_dividend_basis_resolution_immutable before update or delete on public.verified_native_dividend_basis_resolutions for each row execute function public.deny_native_nontrade_mutation();
create trigger native_dividend_basis_reversal_immutable before update or delete on public.verified_native_dividend_basis_reversals for each row execute function public.deny_native_nontrade_mutation();

-- The caller supplies no money/date replacement: exact facts already held in the immutable source journal.
create function public.preview_native_dividend_source_basis(p jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid(); a uuid:=(p->>'account_id')::uuid; pf uuid:=(p->>'portfolio_id')::uuid; b uuid:=(p->>'batch_id')::uuid;
 an uuid:=(p->>'anchor_id')::uuid; idv uuid:=(p->>'id')::uuid; cash numeric; f public.verified_native_nontrade_facts%rowtype;
 t public.investment_transactions%rowtype; h text:=p->>'source_hash'; d numeric;
begin
 if jsonb_typeof(p) is distinct from 'object' or exists(select 1 from jsonb_each(p) e where jsonb_typeof(e.value)<>'string' or e.key not in('id','account_id','portfolio_id','batch_id','anchor_id','source_hash','expected_cash','reviewed_preview_hash')) or idv is null or h is null or h!~'^[a-f0-9]{64}$' then raise exception 'Exact source identity only';end if;
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required';end if;
 cash:=public.native_nontrade_decimal(p,'expected_cash',true);
 if not exists(select 1 from public.accounts ac join public.investment_portfolios po on po.account_id=ac.id where ac.id=a and po.id=pf and ac.user_id=u and po.user_id=u and ac.type='Investment' and ac.currency='SAR' and ac.balance=cash and nullif(trim(coalesce(ac.owner,'')),'') is null and nullif(trim(coalesce(po.owner,'')),'') is null) then raise exception 'Owned exact cash scope required';end if;
 if not exists(select 1 from public.reconciliation_adjustments x where x.id=an and x.user_id=u and x.entity_type='account' and x.entity_id=a and x.effective_date=timezone('Asia/Riyadh',now())::date and x.mechanism='reconcile_balance' and x.status in('applied','noop') and x.reversed_by_adjustment_id is null and x.actual_value=cash) then raise exception 'Fresh independent cash anchor required';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month=to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM')) then raise exception 'Current period locked';end if;
 select * into f from public.verified_native_nontrade_facts q where q.batch_id=b and q.source_hash=h and q.user_id=u and q.account_id=a and q.portfolio_id=pf and q.kind='dividend_receipt' and q.fact->>'quality'='source_receipt_divergence_review' and not exists(select 1 from public.verified_native_nontrade_revocations x where x.batch_id=b);
 if not found then raise exception 'Exact active divergent receipt required';end if;
 select * into t from public.investment_transactions x where x.id=f.legacy_transaction_id and x.user_id=u and x.account_id=a and x.portfolio_id=pf;
 if not found or public.native_nontrade_row_snapshot(t) is distinct from f.prior_row or t.type<>'dividend' then raise exception 'Stale original receipt row';end if;
 d:=public.native_nontrade_decimal(f.fact,'source_receipt_sar',false)-public.native_nontrade_decimal(f.fact,'legacy_reference_sar',false);
 if d<>public.native_nontrade_decimal(f.fact,'source_minus_legacy_reference_sar',true) or (d=0 and f.fact->>'source_date'=f.fact->>'expected_date') then raise exception 'Exact source difference required';end if;
 return jsonb_build_object('ok',true,'persisted',false,'ledger_mutated',false,'id',idv::text,'accountId',a::text,'portfolioId',pf::text,'batchId',b::text,'sourceHash',h,'legacyId',t.id::text,'fact',f.fact,'currentCash',cash::text,'capital',public.verified_bundle_capital(a,'SAR')::text,'reviewed_preview_hash',encode(sha256(convert_to((p-'reviewed_preview_hash')::text||f.fact::text||f.prior_row::text,'UTF8')),'hex'));
end;$$;
revoke all on function public.preview_native_dividend_source_basis(jsonb) from public,anon,service_role;
grant execute on function public.preview_native_dividend_source_basis(jsonb) to authenticated;

create function public.accept_native_dividend_source_basis(p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); a uuid:=(p->>'account_id')::uuid; pf uuid:=(p->>'portfolio_id')::uuid; b uuid:=(p->>'batch_id')::uuid; an uuid:=(p->>'anchor_id')::uuid; idv uuid:=(p->>'id')::uuid;
 cash numeric; h text:=p->>'source_hash'; x jsonb; before_financial jsonb;f public.verified_native_nontrade_facts%rowtype; prior public.verified_native_dividend_basis_resolutions%rowtype;
begin
 cash:=public.native_nontrade_decimal(p,'expected_cash',true);
 perform public.assert_native_nontrade_anchor(a,pf,an,cash);
 perform 1 from public.verified_native_nontrade_batches where id=b and user_id=u and account_id=a and portfolio_id=pf for update;
 perform 1 from public.investment_transactions t join public.verified_native_nontrade_facts q on q.legacy_transaction_id=t.id where q.batch_id=b and q.source_hash=h and q.user_id=u and t.user_id=u for share of t;
 x:=public.preview_native_dividend_source_basis(p);
 if p->>'reviewed_preview_hash' is distinct from x->>'reviewed_preview_hash' then raise exception 'Reviewed preview changed';end if;
 select * into f from public.verified_native_nontrade_facts where batch_id=b and source_hash=h and user_id=u;
 select * into prior from public.verified_native_dividend_basis_resolutions where id=idv;
 if found then
  if prior.user_id<>u or prior.account_id<>a or prior.portfolio_id<>pf or prior.batch_id<>b or prior.source_hash<>h or prior.anchor_id<>an or prior.expected_cash<>cash or prior.reviewed_fact is distinct from f.fact or prior.prior_row is distinct from f.prior_row or exists(select 1 from public.verified_native_dividend_basis_reversals where resolution_id=idv) then raise exception 'Conflicting or reversed review retry';end if;
  return x||jsonb_build_object('persisted',true,'unchanged',true);
 end if;
 if exists(select 1 from public.verified_native_dividend_basis_resolutions q where q.user_id=u and q.account_id=a and q.portfolio_id=pf and (q.legacy_transaction_id=f.legacy_transaction_id or q.source_hash=h) and not exists(select 1 from public.verified_native_dividend_basis_reversals r where r.resolution_id=q.id)) then raise exception 'Active source basis already exists';end if;
 before_financial:=public.native_nontrade_financial_snapshot(u);
 insert into public.verified_native_dividend_basis_resolutions(id,user_id,account_id,portfolio_id,batch_id,source_hash,legacy_transaction_id,anchor_id,expected_cash,reviewed_fact,prior_row) values(idv,u,a,pf,b,h,f.legacy_transaction_id,an,cash,f.fact,f.prior_row);
 if public.native_nontrade_financial_snapshot(u) is distinct from before_financial or public.verified_bundle_capital(a,'SAR')::text is distinct from x->>'capital' then raise exception 'Financial invariant failed';end if;
 return x||jsonb_build_object('persisted',true,'unchanged',false);
end;$$;
revoke all on function public.accept_native_dividend_source_basis(jsonb) from public,anon,service_role;
grant execute on function public.accept_native_dividend_source_basis(jsonb) to authenticated;

create function public.read_native_dividend_source_basis(p_account uuid,p_portfolio uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid(); facts jsonb;
begin
 -- Reuse the original reader's admin and owner boundary.
 perform public.read_verified_native_nontrade(p_account,p_portfolio);
 select coalesce(jsonb_agg(jsonb_build_object('id',x.id::text,'batchId',x.batch_id::text,'sourceHash',x.source_hash,'legacyId',x.legacy_transaction_id::text,'sourceDate',q.fact->>'source_date','bookDate',q.fact->>'expected_date','symbol',q.fact->>'symbol','signedAmount',q.fact->>'source_receipt_sar','authority','accepted_native_statement_receipt_basis') order by x.id),'[]'::jsonb) into facts
 from public.verified_native_dividend_basis_resolutions x join public.verified_native_nontrade_facts q on q.batch_id=x.batch_id and q.source_hash=x.source_hash and q.user_id=u and q.account_id=p_account and q.portfolio_id=p_portfolio
 join public.investment_transactions t on t.id=x.legacy_transaction_id and t.user_id=u and t.account_id=p_account and t.portfolio_id=p_portfolio
 where x.user_id=u and x.account_id=p_account and x.portfolio_id=p_portfolio and x.reviewed_fact=q.fact and x.prior_row=q.prior_row and x.prior_row=public.native_nontrade_row_snapshot(t)
 and not exists(select 1 from public.verified_native_nontrade_revocations r where r.batch_id=x.batch_id) and not exists(select 1 from public.verified_native_dividend_basis_reversals r where r.resolution_id=x.id);
 return jsonb_build_object('accountId',p_account::text,'portfolioId',p_portfolio::text,'facts',facts,'ledger_mutated',false,'not_roi',true);
end;$$;
revoke all on function public.read_native_dividend_source_basis(uuid,uuid) from public,anon,service_role;
grant execute on function public.read_native_dividend_source_basis(uuid,uuid) to authenticated;
create function public.reverse_native_dividend_source_basis(p_id uuid,p_anchor uuid,p_expected_cash text,p_reason text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); x public.verified_native_dividend_basis_resolutions%rowtype; r public.verified_native_dividend_basis_reversals%rowtype; cash numeric; before_financial jsonb;
begin
 cash:=public.native_nontrade_decimal(jsonb_build_object('v',p_expected_cash),'v',true);
 select * into x from public.verified_native_dividend_basis_resolutions where id=p_id and user_id=u;
 if not found or length(trim(coalesce(p_reason,''))) not between 12 and 500 then raise exception 'Exact reviewed reversal required';end if;
 perform public.assert_native_nontrade_anchor(x.account_id,x.portfolio_id,p_anchor,cash);
 select * into r from public.verified_native_dividend_basis_reversals where resolution_id=p_id and user_id=u;
 if found then
  if r.anchor_id<>p_anchor or r.expected_cash<>cash or r.reason<>trim(p_reason) then raise exception 'Conflicting reversal retry';end if;
  return jsonb_build_object('ok',true,'already_reversed',true,'ledger_mutated',false);
 end if;
 before_financial:=public.native_nontrade_financial_snapshot(u);
 insert into public.verified_native_dividend_basis_reversals(resolution_id,user_id,anchor_id,expected_cash,reason) values(p_id,u,p_anchor,cash,trim(p_reason));
 if public.native_nontrade_financial_snapshot(u) is distinct from before_financial then raise exception 'Financial invariant failed';end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'ledger_mutated',false);
end;$$;
revoke all on function public.reverse_native_dividend_source_basis(uuid,uuid,text,text) from public,anon,service_role;
grant execute on function public.reverse_native_dividend_source_basis(uuid,uuid,text,text) to authenticated;
