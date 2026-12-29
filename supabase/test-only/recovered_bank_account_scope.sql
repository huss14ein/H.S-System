-- TEST-ONLY RECOVERY CANDIDATE. Recreated from reviewed requirements, not the lost build.
-- No production application. Independently retained issuer bytes and owner attestation when required.
do $$begin if not exists(select 1 from pg_roles where rolname='finova_source_custodian') then create role finova_source_custodian nologin;end if;if not exists(select 1 from pg_roles where rolname='finova_source_reviewer') then create role finova_source_reviewer nologin;end if;end$$;
create table public.recovered_bank_scope_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,created_at timestamptz not null default now(),check(user_id<>intake_actor));
create table public.recovered_bank_scope_confirmations(review_id uuid primary key references public.recovered_bank_scope_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_bank_scope_commits(review_id uuid primary key references public.recovered_bank_scope_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),mode text not null,source_identity_hash text not null unique,opening numeric not null,closing numeric not null,issuer_cutoff date not null,owner_cutoff date,source_count integer not null,committed_at timestamptz not null default now());
create table public.recovered_bank_scope_rows(review_id uuid not null references public.recovered_bank_scope_commits(review_id),source_ordinal integer not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),source_row jsonb not null,book_snapshot jsonb not null,primary key(review_id,source_ordinal));
create table public.recovered_bank_scope_legacy(review_id uuid not null references public.recovered_bank_scope_commits(review_id),transaction_id uuid primary key references public.transactions(id),before_book jsonb not null,rejected_book jsonb not null);
create table public.recovered_bank_scope_holds(review_id uuid primary key references public.recovered_bank_scope_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),reason text not null,source_count integer not null,blocks_account_application boolean not null,created_at timestamptz not null default now());
create function public.reject_recovered_bank_scope_mutation() returns trigger language plpgsql security definer set search_path='' as $$begin raise exception 'Immutable recovered source review';end$$;
revoke all on function public.reject_recovered_bank_scope_mutation() from public,anon,authenticated,service_role;
do $$declare t text;begin foreach t in array array['recovered_bank_scope_reviews','recovered_bank_scope_confirmations','recovered_bank_scope_commits','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_bank_scope_holds'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_recovered_bank_scope before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.recovered_bank_scope_snapshot(u uuid) returns jsonb language sql volatile security definer set search_path='' as $$
 select jsonb_build_object(
 'accounts',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.accounts t where user_id=u),
 'bank',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.transactions t where user_id=u),
 'investment',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.investment_transactions t where user_id=u),
 'portfolios',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.investment_portfolios t where user_id=u),
 'holdings',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.holdings t where user_id=u),
 'lots',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.investment_cost_lots t where user_id=u),
 'anchors',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.reconciliation_adjustments t where user_id=u),
 'period_locks',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.period_locks t where user_id=u),
 'account_shares',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.account_shares t where owner_user_id=u),
 'budget_shares',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.budget_shares t where owner_user_id=u),
 'budget_links',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.budget_shared_transactions t where owner_user_id=u or contributor_user_id=u),
 'reward_links',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.rewards_tx_links t where user_id=u))
$$;
revoke all on function public.recovered_bank_scope_snapshot(uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_bank_scope_validate(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;m text:=p->>'mode';s jsonb;v numeric;running numeric;ending numeric;d date;prior_d date;uid uuid;rowv public.transactions%rowtype;acct public.accounts%rowtype;bankv public.transactions%rowtype;legacy uuid[];ids uuid[]:='{}';hashes text[]:='{}';i integer:=0;owner_rows int:=0;legacy_total numeric:=0;n int;src text;
begin
 if u is null or a is null or jsonb_typeof(p) is distinct from 'object' or p-array['mode','account_id','account_name','source_identity_hash','issuer_sha256','owner_attestation_sha256','opening','closing','issuer_cutoff','owner_cutoff','rows','legacy_ids','reciprocal_bank_id']<>'{}'::jsonb or m not in('new_issuer_checking','existing_issuer_owner_suffix','single_owner_deposit_quarantine','confirmed_missing_bonus','confirmed_external_outlay','source_identity_observation') or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'issuer_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'opening','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(p->>'closing','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(p->>'issuer_cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 200 or jsonb_typeof(p->'legacy_ids') is distinct from 'array' or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Exact owner source scope required';end if;
 if m in('existing_issuer_owner_suffix','single_owner_deposit_quarantine','confirmed_missing_bonus','confirmed_external_outlay') and (coalesce(p->>'owner_attestation_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_cutoff','')!~'^\d{4}-\d{2}-\d{2}$') then raise exception 'Independent owner interval or explicit fact required';end if;
 if m in('new_issuer_checking','source_identity_observation') and (p->>'owner_attestation_sha256' is not null or p->>'owner_cutoff' is not null) then raise exception 'No invented owner attestation';end if;
 if exists(select 1 from public.recovered_bank_scope_commits where source_identity_hash=p->>'source_identity_hash') then raise exception 'Source scope already committed';end if;
 select coalesce(array_agg(value::uuid),'{}'::uuid[]) into legacy from jsonb_array_elements_text(p->'legacy_ids');
 if cardinality(legacy)<>(select count(distinct x) from unnest(legacy)x) then raise exception 'Repeated original row';end if;
 select * into acct from public.accounts where id=a and user_id=u;
 if m='new_issuer_checking' then
  if found or exists(select 1 from public.accounts where user_id=u and lower(trim(name))=lower(trim(p->>'account_name'))) or cardinality(legacy)<>0 or length(trim(coalesce(p->>'account_name','')))<2 then raise exception 'Existing account identity or legacy rows prevent new checking';end if;
 else
  if not found or acct.type<>'Checking' or acct.currency<>'SAR' or coalesce(trim(acct.owner),'')<>'' or acct.balance<>(p->>'closing')::numeric or acct.name is distinct from p->>'account_name' then raise exception 'Existing owned account current anchor differs';end if;
  if m in('existing_issuer_owner_suffix','single_owner_deposit_quarantine') and exists(select 1 from public.account_shares where account_id=a) then raise exception 'Shared source economic reconstruction held';end if;
  if m in('confirmed_missing_bonus','confirmed_external_outlay','source_identity_observation') and exists(select 1 from public.account_shares where account_id=a and (owner_user_id<>u or show_balance is distinct from false)) then raise exception 'Unexpected source audience';end if;
 end if;
 if m='existing_issuer_owner_suffix' and (cardinality(legacy)<>1 or (select count(*) from public.transactions where "accountId"=a)<>1) then raise exception 'Exact sole existing source account history required';end if;
 if m='single_owner_deposit_quarantine' and (cardinality(legacy)<>2 or (select count(*) from public.transactions where "accountId"=a)<>3 or jsonb_array_length(p->'rows')<>1 or (p->>'opening')::numeric<>0) then raise exception 'Exact sole owner deposit and two unsupported original records required';end if;
 if m in('confirmed_missing_bonus','confirmed_external_outlay','source_identity_observation') and cardinality(legacy)<>0 then raise exception 'No unrelated original disposition permitted';end if;
 foreach uid in array legacy loop
  select * into rowv from public.transactions where id=uid and user_id=u;
  if not found or rowv."accountId"<>a or rowv.status<>'Approved' or rowv."transferGroupId" is not null or rowv.transfer_group_id is not null or rowv."statementId" is not null or rowv."recurringId" is not null or rowv.recurring_id is not null or rowv.reconciliation_adjustment_id is not null or rowv.historical_transfer_restoration_id is not null or rowv.historical_false_transfer_reclassification_id is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=uid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=uid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(rowv.date,'YYYY-MM')) then raise exception 'Linked legacy history requires separate review';end if;
  legacy_total:=legacy_total+rowv.amount;
 end loop;
 if m='single_owner_deposit_quarantine' and legacy_total<>0 then raise exception 'Wrong account pair net must be zero';end if;
 running:=(p->>'opening')::numeric;ending:=(p->>'closing')::numeric;
 for s in select value from jsonb_array_elements(p->'rows') loop
  i:=i+1;uid:=(s->>'transaction_id')::uuid;v:=(s->>'amount')::numeric;d:=(s->>'date')::date;src:=s->>'basis';
  if jsonb_typeof(s) is distinct from 'object' or s-array['ordinal','transaction_id','source_hash','date','amount','running_balance','basis','kind','description','existing','physical_page','physical_row','time']<>'{}'::jsonb or uid is null or uid=any(ids) or uid=any(legacy) or coalesce(s->>'source_hash','')!~'^[a-f0-9]{64}$' or s->>'source_hash'=any(hashes) or exists(select 1 from public.recovered_bank_scope_rows where source_hash=s->>'source_hash' or transaction_id=uid) or coalesce(s->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(s->>'amount','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or v=0 or coalesce(s->>'running_balance','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(s->>'ordinal','')!~'^[1-9][0-9]*$' or jsonb_typeof(s->'existing') is distinct from 'boolean' or length(trim(coalesce(s->>'description','')))<1 or length(trim(coalesce(s->>'kind','')))<1 or src not in('issuer','owner_attested','owner_attested_with_reciprocal') then raise exception 'Exact unique native source occurrence required';end if;
  ids:=array_append(ids,uid);hashes:=array_append(hashes,s->>'source_hash');
  if src='issuer' then
   if coalesce(s->>'physical_page','')!~'^[1-9][0-9]*$' or coalesce(s->>'physical_row','')!~'^[1-9][0-9]*$' or d>(p->>'issuer_cutoff')::date then raise exception 'Native issuer date/physical provenance required';end if;
  else
   owner_rows:=owner_rows+1;
   if m='existing_issuer_owner_suffix' and (d<=(p->>'issuer_cutoff')::date or d>(p->>'owner_cutoff')::date) then raise exception 'Owner-attested suffix must be distinct from issuer interval';end if;
  end if;
  if m in('new_issuer_checking','existing_issuer_owner_suffix','single_owner_deposit_quarantine') then
   if (s->>'ordinal')::int<>i or (prior_d is not null and d<prior_d) then raise exception 'Source order differs';end if;running:=running+v;prior_d:=d;if running<>(s->>'running_balance')::numeric then raise exception 'Exact source running balance differs';end if;
  end if;
  if (s->>'existing')::boolean then
   select * into rowv from public.transactions where id=uid and user_id=u;
   if not found or rowv."accountId"<>a or rowv.amount<>v or rowv.date<>d or rowv.status<>'Approved' or rowv.type<>(case when v>0 then 'income' else 'expense' end) or rowv.description is distinct from s->>'description' then raise exception 'Existing source book identity differs';end if;
   if m not in('single_owner_deposit_quarantine','source_identity_observation') then raise exception 'Unexpected existing source row';end if;
   if m='single_owner_deposit_quarantine' then
    select * into bankv from public.transactions where id=(p->>'reciprocal_bank_id')::uuid and user_id=u;
    if not found or src<>'owner_attested_with_reciprocal' or v<=0 or rowv."transferGroupId" is null or bankv."transferGroupId" is distinct from rowv."transferGroupId" or rowv."transferRole"<>'principal_in' or bankv."transferRole"<>'principal_out' or bankv.amount<>-v or bankv.date<>d or bankv.status<>'Approved' or bankv."accountId"=a or (select count(*) from public.transactions where "transferGroupId"=rowv."transferGroupId")<>2 then raise exception 'Exact reciprocal issuer debit and owner deposit required';end if;
   end if;
  else
   if m in('single_owner_deposit_quarantine','source_identity_observation') or exists(select 1 from public.transactions where id=uid) then raise exception 'Unexpected new source transaction';end if;
  end if;
  if m<>'source_identity_observation' and exists(select 1 from public.period_locks where user_id=u and year_month=to_char(d,'YYYY-MM')) then raise exception 'Locked historical source period';end if;
  if m='confirmed_missing_bonus' and (src<>'issuer' or v<=0 or s->>'kind'<>'owner_confirmed_bonus' or jsonb_array_length(p->'rows')<>1 or exists(select 1 from public.transactions where user_id=u and abs(amount)=v) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','bonus'))) or not exists(select 1 from public.reconciliation_adjustments where user_id=u and entity_id=a and entity_type='account' and status='applied' and mechanism='reconcile_balance' and effective_date>d and actual_value=ending and reversed_by_adjustment_id is null)) then raise exception 'Exact unique confirmed bonus and unshared category required';end if;
  if m='confirmed_external_outlay' and (src<>'issuer' or v>=0 or s->>'kind'<>'owner_confirmed_third_party_outlay_receipt_unlinked' or exists(select 1 from public.transactions where user_id=u and amount=v and abs(date-d)<=3) or not exists(select 1 from public.reconciliation_adjustments where user_id=u and entity_id=a and entity_type='account' and status='applied' and mechanism='reconcile_balance' and effective_date>d and actual_value=ending and reversed_by_adjustment_id is null)) then raise exception 'Exact unique confirmed third-party source debit required; reimbursement remains unlinked';end if;

 end loop;
 if m in('new_issuer_checking','existing_issuer_owner_suffix','single_owner_deposit_quarantine') and running<>ending then raise exception 'Source closing balance differs';end if;
 if m in('new_issuer_checking','source_identity_observation','confirmed_missing_bonus','confirmed_external_outlay') and owner_rows<>0 then raise exception 'Unexpected owner source row';end if;
 if m in('existing_issuer_owner_suffix','single_owner_deposit_quarantine') and owner_rows<>1 then raise exception 'Exact owner-attested source interval required';end if;
 if m='existing_issuer_owner_suffix' and not exists(select 1 from public.transactions where id=legacy[1] and amount in(select (x->>'amount')::numeric from jsonb_array_elements(p->'rows')x where x->>'kind'='external_reimbursement' and x->>'basis'='issuer')) then raise exception 'Legacy receipt amount must match source reimbursement';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.recovered_bank_scope_validate(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_bank_scope(p_id uuid,p_owner uuid,p_plan jsonb,p_issuer bytea,p_attestation bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();snap jsonb;h text;
begin
 if actor is null or actor=p_owner or p_id is null or p_issuer is null or encode(sha256(p_issuer),'hex') is distinct from p_plan->>'issuer_sha256' or (case when p_plan->>'owner_attestation_sha256' is null then p_attestation is not null else p_attestation is null or encode(sha256(p_attestation),'hex') is distinct from p_plan->>'owner_attestation_sha256' end) then raise exception 'Independent original source and exact owner attestation bytes required';end if;
 snap:=public.recovered_bank_scope_validate(p_owner,p_plan);h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,snap)::text,'UTF8')),'hex');
 insert into public.recovered_bank_scope_reviews(id,user_id,intake_actor,plan,snapshot,digest) values(p_id,p_owner,actor,p_plan,snap,h);return h;
end$$;
revoke all on function public.retain_recovered_bank_scope(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_bank_scope(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_bank_scope(p_id uuid,p_digest text,p_issuer bytea,p_attestation bytea) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_bank_scope_reviews%rowtype;actor uuid:=auth.uid();
begin
 select * into r from public.recovered_bank_scope_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or p_issuer is null or encode(sha256(p_issuer),'hex') is distinct from r.plan->>'issuer_sha256' or (case when r.plan->>'owner_attestation_sha256' is null then p_attestation is not null else p_attestation is null or encode(sha256(p_attestation),'hex') <> r.plan->>'owner_attestation_sha256' end) or public.recovered_bank_scope_validate(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact reviewed current source scope required';end if;
 insert into public.recovered_bank_scope_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_recovered_bank_scope(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_bank_scope(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.apply_recovered_bank_scope(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_bank_scope_reviews%rowtype;a uuid;m text;before_s jsonb;after_s jsonb;s jsonb;idv uuid;oldrow jsonb;rowv public.transactions%rowtype;changed_ids uuid[]:='{}';n int;amountv numeric;expected int;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner Admin required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_bank_scope_commits,public.recovered_bank_scope_rows,public.recovered_bank_scope_legacy,public.recovered_bank_scope_holds in share row exclusive mode;
 select * into r from public.recovered_bank_scope_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.recovered_bank_scope_confirmations c where review_id=p_id and c.digest=p_digest and c.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent reviewed source required';end if;
 a:=(r.plan->>'account_id')::uuid;m:=r.plan->>'mode';expected:=jsonb_array_length(r.plan->'rows');
 if exists(select 1 from public.recovered_bank_scope_commits where review_id=p_id) then
  if (select count(*) from public.recovered_bank_scope_rows where review_id=p_id)<>expected then raise exception 'Incomplete source scope retry';end if;
  return jsonb_build_object('status','already_applied','source_count',expected,'current_cash_delta','0.00','financial_scope',m);
 end if;
 if exists(select 1 from public.recovered_bank_scope_holds h where review_id=p_id and blocks_account_application) then return jsonb_build_object('status','held_shared_budget_attribution','source_count',expected,'current_cash_delta','0.00','source_closing',r.plan->>'closing','financial_scope',m,'economic_counterpart_claim',false,'whole_account_release',false);end if;
 before_s:=public.recovered_bank_scope_validate(u,r.plan);if before_s is distinct from r.snapshot then raise exception 'Reviewed source graph stale';end if;
 -- The actual historical shared-budget RPC counts owner-approved expense categories even
 -- when no contribution-link row exists. Never alter a shared historical amount merely
 -- because an account attribution was disproved; the household source remains held.
 if m='single_owner_deposit_quarantine' and exists(
  select 1 from public.transactions t join public.budget_shares b on b.owner_user_id=u
  where t.id in(select value::uuid from jsonb_array_elements_text(r.plan->'legacy_ids'))
    and t.type='expense' and t.status='Approved'
    and (b.category is null or lower(trim(b.category))='all' or lower(trim(b.category)) in(lower(trim(coalesce(t.budget_category,t.category,''))),lower(trim(coalesce(t."budgetCategory",t.category,''))))))
 then
  insert into public.recovered_bank_scope_holds(review_id,user_id,account_id,reason,source_count,blocks_account_application) values(p_id,u,a,'shared_historical_household_attribution_unresolved',expected,true);
  if public.recovered_bank_scope_snapshot(u) is distinct from before_s then raise exception 'Held shared source altered financial scope';end if;
  return jsonb_build_object('status','held_shared_budget_attribution','source_count',expected,'current_cash_delta','0.00','new_source_account_value','0.00','source_closing',r.plan->>'closing','financial_scope',m,'economic_counterpart_claim',false,'whole_account_release',false);
 end if;

 if m='new_issuer_checking' then insert into public.accounts(id,user_id,name,type,currency,balance) values(a,u,r.plan->>'account_name','Checking','SAR',(r.plan->>'closing')::numeric);end if;
 insert into public.recovered_bank_scope_commits(review_id,user_id,account_id,mode,source_identity_hash,opening,closing,issuer_cutoff,owner_cutoff,source_count) values(p_id,u,a,m,r.plan->>'source_identity_hash',(r.plan->>'opening')::numeric,(r.plan->>'closing')::numeric,(r.plan->>'issuer_cutoff')::date,(r.plan->>'owner_cutoff')::date,expected);
 for idv in select value::uuid from jsonb_array_elements_text(r.plan->'legacy_ids') loop
  select to_jsonb(t) into oldrow from public.transactions t where id=idv and user_id=u;
  update public.transactions set status='Rejected',rejection_reason='Source attribution held: original account classification superseded; original history retained' where id=idv and user_id=u returning * into rowv;
  if to_jsonb(rowv)-array['status','rejection_reason','updated_at'] is distinct from oldrow-array['status','rejection_reason','updated_at'] then raise exception 'Original unsupported source row changed';end if;
  insert into public.recovered_bank_scope_legacy values(p_id,idv,oldrow,to_jsonb(rowv));changed_ids:=array_append(changed_ids,idv);
 end loop;
 for s in select value from jsonb_array_elements(r.plan->'rows') loop
  idv:=(s->>'transaction_id')::uuid;amountv:=(s->>'amount')::numeric;
  if (s->>'existing')::boolean then select * into rowv from public.transactions where id=idv and user_id=u;
  else
   insert into public.transactions(id,user_id,"accountId",date,amount,type,category,status,description,note) values(idv,u,a,(s->>'date')::date,amountv,case when amountv>0 then 'income' else 'expense' end,case when m='confirmed_missing_bonus' then 'Bonus' else 'Source movement (classification held)' end,'Approved',s->>'description',case when m='confirmed_missing_bonus' then 'Exact issuer receipt, owner-confirmed bonus; already reflected in current source cash' else 'Exact source cash occurrence; economic relationship or category held, not earned income or personal expense' end) returning * into rowv;
   changed_ids:=array_append(changed_ids,idv);
  end if;
  if rowv.amount<>amountv or rowv.date<>(s->>'date')::date or rowv.status<>'Approved' then raise exception 'Source transaction readback differs';end if;
  insert into public.recovered_bank_scope_rows values(p_id,(s->>'ordinal')::int,s->>'source_hash',idv,s,to_jsonb(rowv));
 end loop;
 if m='confirmed_external_outlay' then insert into public.recovered_bank_scope_holds(review_id,user_id,account_id,reason,source_count,blocks_account_application) values(p_id,u,a,'owner_future_third_party_reimbursement_review_nonledger',expected,false);end if;
 after_s:=public.recovered_bank_scope_snapshot(u);
 if before_s-array['accounts','bank'] is distinct from after_s-array['accounts','bank'] or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'accounts')x where m<>'new_issuer_checking' or (x->>'id')::uuid<>a) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'accounts')x where m<>'new_issuer_checking' or (x->>'id')::uuid<>a) or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'bank')x where not (x->>'id')::uuid=any(changed_ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'bank')x where not (x->>'id')::uuid=any(changed_ids)) then raise exception 'Unrelated records, investment or sharing changed; rollback';end if;
 if (select balance from public.accounts where id=a and user_id=u)<>(r.plan->>'closing')::numeric then raise exception 'Current source anchor differs';end if;
 return jsonb_build_object('status','applied','financial_scope',m,'source_count',expected,'current_cash_delta','0.00','current_cash_delta_scope','preexisting_accounts_only','new_source_account_value',case when m='new_issuer_checking' then r.plan->>'closing' else '0.00' end,'source_closing',r.plan->>'closing','economic_counterpart_claim',false,'whole_account_release',false);
end$$;
revoke all on function public.apply_recovered_bank_scope(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_bank_scope(uuid,text) to authenticated;
create function public.read_recovered_bank_scope(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only recovered source scope required';end if;
 return jsonb_build_object('scopes',(select coalesce(jsonb_agg(to_jsonb(c) order by committed_at),'[]') from public.recovered_bank_scope_commits c where user_id=u and account_id=p_account),
 'source_count',(select count(*) from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id where c.user_id=u and c.account_id=p_account),
 'current_identity_count',(select count(*) from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id join public.transactions t on t.id=s.transaction_id and t.user_id=u and t."accountId"=p_account and t.amount=(s.source_row->>'amount')::numeric and t.date=(s.source_row->>'date')::date and t.status='Approved' and t.description=s.source_row->>'description' where c.user_id=u and c.account_id=p_account),
 'holds',(select coalesce(jsonb_agg(jsonb_build_object('reason',h.reason,'source_count',h.source_count,'blocks_account_application',h.blocks_account_application) order by h.created_at),'[]') from public.recovered_bank_scope_holds h where h.user_id=u and h.account_id=p_account),
 'held_source_count',(select coalesce(sum(h.source_count),0) from public.recovered_bank_scope_holds h where h.user_id=u and h.account_id=p_account and h.blocks_account_application),
 'economic_counterpart_claim',false,'whole_account_release',false);
end$$;
revoke all on function public.read_recovered_bank_scope(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_recovered_bank_scope(uuid) to authenticated;

-- Owner-reviewed source ledger cannot be edited/deleted through an ordinary row editor.
-- Pure identity observations remain editable with stale readback, not economic claims.
create function public.guard_recovered_bank_scope_transaction() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=old.id) or exists(select 1 from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id where s.transaction_id=old.id and c.mode<>'source_identity_observation') then raise exception 'Reviewed source ledger requires audited correction';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
revoke all on function public.guard_recovered_bank_scope_transaction() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_recovered_bank_scope_transaction before update or delete on public.transactions for each row execute function public.guard_recovered_bank_scope_transaction();
