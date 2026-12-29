-- TEST ONLY. Effective economic bank↔broker source route supersedes a wrong raw link,
-- while preserving the full immutable prior broker membership and source-bank book rows.
create table public.recovered_bank_broker_route_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,created_at timestamptz not null default now(),check(user_id<>intake_actor));
create table public.recovered_bank_broker_route_confirmations(
 review_id uuid primary key references public.recovered_bank_broker_route_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_bank_broker_economic_routes(
 id uuid primary key references public.recovered_bank_broker_route_reviews(id),user_id uuid not null references auth.users(id),bank_transaction_id uuid not null unique references public.transactions(id),broker_transaction_id uuid not null unique references public.investment_transactions(id),broker_source_group uuid not null unique,
 prior_cash_account_id uuid not null references public.accounts(id),effective_cash_account_id uuid not null references public.accounts(id),broker_account_id uuid not null references public.accounts(id),amount_sar numeric not null check(amount_sar>0),source_date date not null,identity_snapshot jsonb not null,applied_at timestamptz not null default now(),check(prior_cash_account_id<>effective_cash_account_id));
do $$declare t text;begin foreach t in array array['recovered_bank_broker_route_reviews','recovered_bank_broker_route_confirmations','recovered_bank_broker_economic_routes'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_recovered_bank_broker_route before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.validate_recovered_bank_broker_route(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare olda uuid:=(p->>'prior_cash_account_id')::uuid;newa uuid:=(p->>'effective_cash_account_id')::uuid;ba uuid:=(p->>'broker_account_id')::uuid;bid uuid:=(p->>'broker_transaction_id')::uuid;tid uuid:=(p->>'bank_transaction_id')::uuid;groupid uuid:=(p->>'broker_source_group')::uuid;route_amount numeric:=(p->>'amount_sar')::numeric;d date:=(p->>'source_date')::date;
 br public.recovered_broker_source_reviews%rowtype;bc public.recovered_bank_scope_commits%rowtype;bs public.recovered_bank_scope_rows%rowtype;bank public.transactions%rowtype;inv public.investment_transactions%rowtype;source jsonb;mapv jsonb;orig jsonb;legacy jsonb;res jsonb;oldr jsonb;running numeric;n integer:=0;seen text[]:='{}';identity jsonb;third_party_conflict boolean:=false;
begin
 if u is null or olda is null or newa is null or ba is null or bid is null or tid is null or groupid is null or olda=newa or olda=ba or newa=ba or jsonb_typeof(p) is distinct from 'object' or p-array['scope','prior_cash_account_id','effective_cash_account_id','broker_account_id','broker_transaction_id','bank_transaction_id','broker_source_group','amount_sar','source_date','broker_review_id','bank_review_id','broker_sequence','bank_ordinal','prior_statement_sha256','prior_opening','prior_closing','prior_source_rows','prior_expected_rows','prior_cutoff']<>'{}'::jsonb or p->>'scope' is distinct from 'effective_reviewed_native_bank_broker_funding_route_no_financial_row_mutation' or coalesce(p->>'amount_sar','')!~'^[1-9][0-9]*[.][0-9]{2}$' or coalesce(p->>'source_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(p->>'prior_statement_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'prior_opening','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(p->>'prior_closing','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or jsonb_typeof(p->'prior_source_rows') is distinct from 'array' or jsonb_array_length(p->'prior_source_rows')<>(p->>'prior_expected_rows')::int or jsonb_array_length(p->'prior_source_rows') not between 1 and 5000 or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Exact independent economic route scope required';end if;
 if (select count(*) from public.accounts where id in(olda,newa) and user_id=u and type='Checking' and currency='SAR' and coalesce(trim(owner),'')='')<>2 or not exists(select 1 from public.accounts where id=ba and user_id=u and type='Investment' and currency='SAR' and coalesce(trim(owner),'')='') or exists(select 1 from public.account_shares where account_id in(newa,ba)) or exists(select 1 from public.account_shares where account_id=olda and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','transfer','source movement (classification held)'))) then raise exception 'Owned unshared effective accounts and hidden prior-bank audience required';end if;
 select * into br from public.recovered_broker_source_reviews where id=(p->>'broker_review_id')::uuid and user_id=u and account_id=ba;
 if not found or not exists(select 1 from public.recovered_broker_source_confirmations c where c.review_id=br.id and c.manifest_hash=br.manifest_hash and c.reviewer_actor not in(u,br.intake_actor)) then raise exception 'Independent active broker source review required';end if;
 res:=public.rbr_project(br.user_id,br.account_id,br.portfolio_id,br.manifest,br.source_rows);
 if res is distinct from br.result then raise exception 'Broker source review or original preimage stale';end if;
 select value into mapv from jsonb_array_elements(br.manifest->'capital_groups') where value->>'group_id'=groupid::text;
 if not found or jsonb_array_length(mapv->'sequences')<>1 or (mapv->'sequences'->>0)::int<>(p->>'broker_sequence')::int then raise exception 'Exact singleton canonical capital occurrence required';end if;
 select value into source from jsonb_array_elements(br.source_rows) where (value->>'sequence')::int=(p->>'broker_sequence')::int;
 if not found or source->>'kind'<>'deposit' or (source->>'amount_sar')::numeric<>route_amount or left(source->>'datetime',10)::date<>d then raise exception 'Exact recovered broker deposit occurrence differs';end if;
 select j into orig from public.verified_native_capital_membership_batches b cross join lateral jsonb_array_elements(b.groups) j where b.id=(mapv->>'batch_id')::uuid and b.user_id=u and b.account_id=ba and j->>'id'=groupid::text and not exists(select 1 from public.verified_native_capital_membership_revocations v where v.batch_id=b.id);
 if not found or jsonb_array_length(orig->'legacy_rows')<>1 or orig->'legacy_rows'->0->>'id'<>bid::text or (orig->>'amount_sar')::numeric<>route_amount or orig->>'date'<>d::text or orig->>'type'<>'deposit' then raise exception 'Original independent immutable singleton capital membership differs';end if;
 legacy:=orig->'legacy_rows'->0->'prior_row';select * into inv from public.investment_transactions where id=bid and user_id=u and account_id=ba;
 if not found or to_jsonb(inv) is distinct from legacy or inv.linked_cash_account_id<>olda or inv.type<>'deposit' or inv.total<>route_amount or inv.currency<>'SAR' or left(inv.date,10)<>d::text then raise exception 'Immutable original broker funding link preimage differs';end if;
 select * into bc from public.recovered_bank_scope_commits where review_id=(p->>'bank_review_id')::uuid and user_id=u and account_id=newa and mode='existing_issuer_owner_suffix';
 select * into bs from public.recovered_bank_scope_rows where review_id=bc.review_id and source_ordinal=(p->>'bank_ordinal')::int and transaction_id=tid;
 if bc.review_id is null or not found or bs.source_row->>'basis'<>'issuer' or bs.source_row->>'kind'<>'outbound_awaed_counterpart_held' or (bs.source_row->>'amount')::numeric<>-route_amount or (bs.source_row->>'date')::date<>d or (select count(*) from public.recovered_bank_scope_rows where review_id=bc.review_id)<>bc.source_count then raise exception 'Exact covered bank debit source required';end if;
 select * into bank from public.transactions where id=tid and user_id=u and "accountId"=newa;
 if not found or to_jsonb(bank) is distinct from bs.book_snapshot or bank.amount<>-route_amount or bank.date<>d or bank.status<>'Approved' or bank.type<>'expense' or bank.category<>'Source movement (classification held)' or bank."transferGroupId" is not null or bank.transfer_group_id is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Exact canonical bank source debit preimage differs';end if;
 -- Existing reciprocal source conflict trigger prevents later third-party reuse; also
 -- reject an older overlapping claim when that optional workflow is installed.
 if to_regclass('public.third_party_reimbursement_claims') is not null then
  execute 'select exists(select 1 from public.third_party_reimbursement_claims where transaction_id=$1 or source_hash=$2 or obligation_hash=$2)' into third_party_conflict using tid,bs.source_hash;
  if third_party_conflict then raise exception 'Existing third-party source claim conflicts with bank-broker route';end if;
 end if;
 running:=(p->>'prior_opening')::numeric;
 for oldr in select value from jsonb_array_elements(p->'prior_source_rows') loop
  n:=n+1;
  if (oldr->>'ordinal')::int<>n or coalesce(oldr->>'source_hash','')!~'^[a-f0-9]{64}$' or oldr->>'source_hash'=any(seen) or coalesce(oldr->>'amount','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(oldr->>'running_balance','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(oldr->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(oldr->>'physical_page','')!~'^[1-9][0-9]*$' or coalesce(oldr->>'physical_row','')!~'^[1-9][0-9]*$' or abs((oldr->>'amount')::numeric)=route_amount or (oldr->>'date')::date>(p->>'prior_cutoff')::date then raise exception 'Prior-bank native absence or physical source differs';end if;
  running:=running+(oldr->>'amount')::numeric;seen:=array_append(seen,oldr->>'source_hash');if running<>(oldr->>'running_balance')::numeric then raise exception 'Prior-bank complete native running chain differs';end if;
 end loop;
 if running<>(p->>'prior_closing')::numeric or (p->>'prior_cutoff')::date<d or not exists(select 1 from jsonb_array_elements(p->'prior_source_rows')r where (r->>'date')::date<=d) or exists(select 1 from public.transactions t where t.user_id=u and t.id<>tid and abs(t.amount)=route_amount) then raise exception 'Prior-bank absence or competing book debit/credit not proven';end if;
 identity:=jsonb_build_object('broker_review_id',br.id,'bank_review_id',bc.review_id,'broker_group',orig,'legacy_book',legacy,'broker_source',source,'bank_source',bs.source_row,'bank_book',bs.book_snapshot,'broker_result',res,'prior_statement_sha256',p->>'prior_statement_sha256','prior_source_count',n,'prior_source_has_matching_amount',false,'effective_cash_account_id',newa,'prior_cash_account_id',olda,'broker_account_id',ba);
 return jsonb_build_object('identity',identity,'financial',public.recovered_bank_scope_snapshot(u));
end$$;
revoke all on function public.validate_recovered_bank_broker_route(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_bank_broker_route(p_id uuid,p_owner uuid,p_plan jsonb,p_old_statement bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();s jsonb;h text;
begin
 if actor is null or actor=p_owner or p_id is null or p_old_statement is null or encode(sha256(p_old_statement),'hex') is distinct from p_plan->>'prior_statement_sha256' then raise exception 'Independent original prior-bank statement bytes required';end if;
 s:=public.validate_recovered_bank_broker_route(p_owner,p_plan);h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,s)::text,'UTF8')),'hex');
 insert into public.recovered_bank_broker_route_reviews(id,user_id,intake_actor,plan,snapshot,digest) values(p_id,p_owner,actor,p_plan,s,h);return h;
end$$;
revoke all on function public.retain_recovered_bank_broker_route(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_bank_broker_route(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_bank_broker_route(p_id uuid,p_digest text,p_old_statement bytea) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_bank_broker_route_reviews%rowtype;actor uuid:=auth.uid();
begin
 select * into r from public.recovered_bank_broker_route_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or p_old_statement is null or encode(sha256(p_old_statement),'hex') is distinct from r.plan->>'prior_statement_sha256' or public.validate_recovered_bank_broker_route(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent complete source route review changed';end if;
 insert into public.recovered_bank_broker_route_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_recovered_bank_broker_route(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_bank_broker_route(uuid,text,bytea) to finova_source_reviewer;
create function public.apply_recovered_bank_broker_route(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_bank_broker_route_reviews%rowtype;s jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner admin required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_bank_broker_economic_routes,public.recovered_bank_scope_rows,public.recovered_broker_source_reviews,public.verified_native_capital_membership_batches in share row exclusive mode;
 select * into r from public.recovered_bank_broker_route_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.recovered_bank_broker_route_confirmations c where review_id=p_id and c.digest=p_digest and c.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent complete route review required';end if;
 s:=public.validate_recovered_bank_broker_route(u,r.plan);
 if exists(select 1 from public.recovered_bank_broker_economic_routes where id=p_id) then
  if not exists(select 1 from public.recovered_bank_broker_economic_routes where id=p_id and identity_snapshot=s->'identity') then raise exception 'Stale effective route retry';end if;return jsonb_build_object('status','already_effective','current_cash_delta','0.00','capital_delta','0.00','raw_legacy_mutated',false);
 end if;
 if s is distinct from r.snapshot or exists(select 1 from public.recovered_bank_broker_economic_routes e where e.bank_transaction_id=(r.plan->>'bank_transaction_id')::uuid or e.broker_transaction_id=(r.plan->>'broker_transaction_id')::uuid or e.broker_source_group=(r.plan->>'broker_source_group')::uuid) then raise exception 'Reviewed route changed or duplicate economic source claim';end if;
 insert into public.recovered_bank_broker_economic_routes(id,user_id,bank_transaction_id,broker_transaction_id,broker_source_group,prior_cash_account_id,effective_cash_account_id,broker_account_id,amount_sar,source_date,identity_snapshot) values(p_id,u,(r.plan->>'bank_transaction_id')::uuid,(r.plan->>'broker_transaction_id')::uuid,(r.plan->>'broker_source_group')::uuid,(r.plan->>'prior_cash_account_id')::uuid,(r.plan->>'effective_cash_account_id')::uuid,(r.plan->>'broker_account_id')::uuid,(r.plan->>'amount_sar')::numeric,(r.plan->>'source_date')::date,s->'identity');
 if public.recovered_bank_scope_snapshot(u) is distinct from s->'financial' or public.validate_recovered_bank_broker_route(u,r.plan)->'identity' is distinct from s->'identity' then raise exception 'Raw immutable source, balance or capital changed; rollback';end if;
 return jsonb_build_object('status','effective_economic_route','current_cash_delta','0.00','capital_delta','0.00','raw_legacy_mutated',false);
end$$;
revoke all on function public.apply_recovered_bank_broker_route(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_bank_broker_route(uuid,text) to authenticated;
create function public.read_my_recovered_bank_broker_routes() returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r record;s jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only recovered economic routes required';end if;
 for r in select e.*,v.plan from public.recovered_bank_broker_economic_routes e join public.recovered_bank_broker_route_reviews v on v.id=e.id where e.user_id=u loop
  begin
   s:=public.validate_recovered_bank_broker_route(u,r.plan);
   if s->'identity' is distinct from r.identity_snapshot then raise exception 'Stale economic route';end if;
   outrows:=outrows||jsonb_build_array(jsonb_build_object('status','effective_economic_route','id',r.id,'bank_transaction_id',r.bank_transaction_id,'broker_transaction_id',r.broker_transaction_id,'broker_source_group',r.broker_source_group,'prior_cash_account_id',r.prior_cash_account_id,'effective_cash_account_id',r.effective_cash_account_id,'broker_account_id',r.broker_account_id,'amount_sar',r.amount_sar::text,'source_date',r.source_date::text,'raw_legacy_mutated',false,'current_cash_delta','0.00','capital_delta','0.00'));
  exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('id',r.id,'status','source_route_stale'));end;
 end loop;return outrows;
end$$;
revoke all on function public.read_my_recovered_bank_broker_routes() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_bank_broker_routes() to authenticated;
-- A later edit to the raw reviewed broker row requires explicit supersession; never
-- let a normal edit silently invalidate the full historical source proof.
create function public.guard_recovered_broker_route_raw() returns trigger language plpgsql security definer set search_path='' as $$
begin if exists(select 1 from public.recovered_bank_broker_economic_routes where broker_transaction_id=old.id) then raise exception 'Effective recovered bank source route requires audited correction';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
revoke all on function public.guard_recovered_broker_route_raw() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_recovered_broker_route_raw before update or delete on public.investment_transactions for each row execute function public.guard_recovered_broker_route_raw();
