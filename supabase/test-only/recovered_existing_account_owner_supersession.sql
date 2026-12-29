-- TEST-ONLY; later explicit owner confirmation supersedes an earlier account-attribution hold.
-- Keep existing three booked rows, no invented original bill, no cash or budget adjustment.
create table public.recovered_bank_scope_supersessions(prior_review_id uuid primary key references public.recovered_bank_scope_holds(review_id),new_review_id uuid unique not null references public.recovered_bank_scope_commits(review_id),before_receipt jsonb not null,after_receipt jsonb not null,created_at timestamptz not null default now());
alter table public.recovered_bank_scope_supersessions enable row level security;
revoke all on public.recovered_bank_scope_supersessions from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_recovered_scope_supersession before update or delete on public.recovered_bank_scope_supersessions for each row execute function public.reject_recovered_bank_scope_mutation();
create function public.validate_existing_account_owner_supersession(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare oldr public.recovered_bank_scope_reviews%rowtype; a public.accounts%rowtype; t public.transactions%rowtype;bankv public.transactions%rowtype; prev jsonb; rr jsonb; rows jsonb:=p->'rows'; old_deposit jsonb; ids uuid[]:='{}'; hs text[]:='{}'; idx integer:=0; run numeric:=0; n numeric; prior_date date; s date; rid uuid;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['prior_review_id','issuer_sha256','owner_attestation_sha256','source_identity_hash','owner_cutoff','rows']<>'{}'::jsonb or coalesce(p->>'issuer_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_attestation_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or jsonb_typeof(rows) is distinct from 'array' or jsonb_array_length(rows)<>3 then raise exception 'Exact existing owner account supersession required';end if;
 select r.* into oldr from public.recovered_bank_scope_reviews r join public.recovered_bank_scope_holds h on h.review_id=r.id where r.id=(p->>'prior_review_id')::uuid and r.user_id=u and h.user_id=u and h.blocks_account_application and h.reason='shared_historical_household_attribution_unresolved' and r.plan->>'mode'='single_owner_deposit_quarantine';
 if not found or oldr.plan->>'issuer_sha256' is distinct from p->>'issuer_sha256' or oldr.plan->>'owner_attestation_sha256'=p->>'owner_attestation_sha256' or (p->>'owner_cutoff')::date<=(oldr.plan->>'owner_cutoff')::date or exists(select 1 from public.recovered_bank_scope_supersessions where prior_review_id=oldr.id) then raise exception 'Distinct later owner evidence for an unresolved prior hold required';end if;
 old_deposit:=oldr.plan->'rows'->0;
 select * into a from public.accounts where id=(oldr.plan->>'account_id')::uuid and user_id=u;
 if not found or a.type<>'Checking' or a.currency<>'SAR' or a.name is distinct from oldr.plan->>'account_name' or a.balance<>(oldr.plan->>'closing')::numeric or coalesce(trim(a.owner),'')<>'' or (select count(*) from public.transactions where "accountId"=a.id)<>3 or exists(select 1 from public.account_shares where account_id=a.id) then raise exception 'Owner account anchor or exact three row scope differs';end if;
 for rr in select value from jsonb_array_elements(rows) loop
  idx:=idx+1;rid:=(rr->>'transaction_id')::uuid;s:=(rr->>'date')::date;n:=(rr->>'amount')::numeric;
  if rr-array['ordinal','transaction_id','source_hash','date','amount','running_balance','basis','kind','description','existing','physical_page','physical_row','time']<>'{}'::jsonb or (rr->>'ordinal')::int<>idx or rr->>'existing' is distinct from 'true' or rid=any(ids) or coalesce(rr->>'source_hash','')!~'^[a-f0-9]{64}$' or rr->>'source_hash'=any(hs) or coalesce(rr->>'amount','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(rr->>'running_balance','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or n=0 or s>(p->>'owner_cutoff')::date or (prior_date is not null and s<prior_date) or exists(select 1 from public.recovered_bank_scope_rows where transaction_id=rid or source_hash=rr->>'source_hash') then raise exception 'Unique ordered existing source rows required';end if;
  ids:=array_append(ids,rid);hs:=array_append(hs,rr->>'source_hash');prior_date:=s;run:=run+n;if run<>(rr->>'running_balance')::numeric then raise exception 'Exact running source balance differs';end if;
  select * into t from public.transactions where id=rid and user_id=u;
  select x into prev from jsonb_array_elements(oldr.snapshot->'bank')x where x->>'id'=rid::text;
  if t.id is null or t."accountId"<>a.id or t.status<>'Approved' or t.amount<>n or t.date<>s or t.description is distinct from rr->>'description' or t.type is distinct from (case when n>0 then 'income' else 'expense' end) or to_jsonb(t) is distinct from prev then raise exception 'Reviewed existing raw row differs';end if;
  if idx=1 then
   if n<=0 or t.category<>'Other Income' or rr->>'kind'<>'owner_confirmed_unmatched_bill_reimbursement' or rr->>'basis'<>'owner_attested' or not (oldr.plan->'legacy_ids' @> jsonb_build_array(rid::text)) or t."transferGroupId" is not null or t.transfer_group_id is not null or t."transferRole" is not null or t.transfer_role is not null or t.reconciliation_adjustment_id is not null or t."statementId" is not null or t."recurringId" is not null or t.recurring_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or coalesce(t.note,'') like '%__FINOVA_SPLITS__%' or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(s,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=rid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=rid::text) then raise exception 'Existing standalone receipt and independent owner purpose required';end if;
  elsif idx=2 then
   if n<>-((rows->0->>'amount')::numeric) or n>=0 or rr->>'kind'<>'owner_confirmed_personal_shared_expense' or rr->>'basis'<>'owner_attested' or not(oldr.plan->'legacy_ids' @> jsonb_build_array(rid::text)) or lower(trim(coalesce(t."budgetCategory",t.budget_category,t.category,'')))<>'dining & entertainment' then raise exception 'Existing personal shared expense must be retained';end if;
  else
   if rid<>(old_deposit->>'transaction_id')::uuid or rr-array['ordinal','kind'] is distinct from old_deposit-array['ordinal','kind'] or rr->>'kind'<>'owner_confirmed_reciprocal_deposit' then raise exception 'Original reciprocal deposit identity must remain exact';end if;
   select * into bankv from public.transactions where id=(oldr.plan->>'reciprocal_bank_id')::uuid and user_id=u;
   if not found or t."transferGroupId" is null or bankv."transferGroupId" is distinct from t."transferGroupId" or t."transferRole"<>'principal_in' or bankv."transferRole"<>'principal_out' or bankv.amount<>-n or bankv.date<>s or bankv.status<>'Approved' or bankv."accountId"=a.id or (select count(*) from public.transactions where "transferGroupId"=t."transferGroupId")<>2 then raise exception 'Actual reciprocal deposit differs';end if;
  end if;
 end loop;
 if run<>a.balance or run<>(oldr.plan->>'closing')::numeric then raise exception 'Whole owner scope not exact';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_existing_account_owner_supersession(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_existing_account_owner_supersession(p_id uuid,p_owner uuid,p_plan jsonb,p_issuer bytea,p_attestation bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();snap jsonb;digestv text;
begin
 if actor is null or actor=p_owner or p_id is null or p_issuer is null or p_attestation is null or encode(sha256(p_issuer),'hex') is distinct from p_plan->>'issuer_sha256' or encode(sha256(p_attestation),'hex') is distinct from p_plan->>'owner_attestation_sha256' then raise exception 'Independent source and latest owner attestation bytes required';end if;
 snap:=public.validate_existing_account_owner_supersession(p_owner,p_plan);digestv:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,snap)::text,'UTF8')),'hex');
 insert into public.recovered_bank_scope_reviews(id,user_id,intake_actor,plan,snapshot,digest) values(p_id,p_owner,actor,p_plan,snap,digestv);return digestv;
end$$;
revoke all on function public.retain_existing_account_owner_supersession(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_existing_account_owner_supersession(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_existing_account_owner_supersession(p_id uuid,p_digest text,p_issuer bytea,p_attestation bytea) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_bank_scope_reviews%rowtype;actor uuid:=auth.uid();
begin
 select * into r from public.recovered_bank_scope_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or p_issuer is null or p_attestation is null or encode(sha256(p_issuer),'hex') is distinct from r.plan->>'issuer_sha256' or encode(sha256(p_attestation),'hex') is distinct from r.plan->>'owner_attestation_sha256' or public.validate_existing_account_owner_supersession(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact supersession review required';end if;
 insert into public.recovered_bank_scope_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_existing_account_owner_supersession(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_existing_account_owner_supersession(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.apply_existing_account_owner_supersession(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); r public.recovered_bank_scope_reviews%rowtype;o public.recovered_bank_scope_reviews%rowtype; before_s jsonb;after_s jsonb;oldrow jsonb;newrow jsonb;rr jsonb;a uuid;receipt uuid; t public.transactions%rowtype;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_bank_scope_commits,public.recovered_bank_scope_rows,public.recovered_bank_scope_holds,public.recovered_bank_scope_supersessions in share row exclusive mode;
 select * into r from public.recovered_bank_scope_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.recovered_bank_scope_confirmations c where review_id=p_id and c.digest=p_digest and c.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent reviewed owner scope required';end if;
 if exists(select 1 from public.recovered_bank_scope_supersessions where new_review_id=p_id) then return jsonb_build_object('status','already_applied','source_count',3,'current_cash_delta','0.00');end if;
 before_s:=public.validate_existing_account_owner_supersession(u,r.plan);if before_s is distinct from r.snapshot then raise exception 'Reviewed owner account graph stale';end if;
 select * into o from public.recovered_bank_scope_reviews where id=(r.plan->>'prior_review_id')::uuid;
 a:=(o.plan->>'account_id')::uuid;receipt:=(r.plan->'rows'->0->>'transaction_id')::uuid;select to_jsonb(x) into oldrow from public.transactions x where id=receipt;

 insert into public.recovered_bank_scope_commits values(p_id,u,a,'existing_owner_confirmed_account_supersession',r.plan->>'source_identity_hash',(o.plan->>'opening')::numeric,(o.plan->>'closing')::numeric,(o.plan->>'issuer_cutoff')::date,(r.plan->>'owner_cutoff')::date,3,now());
 update public.transactions set category='Reimbursement (original bill unmatched)' where id=receipt and user_id=u returning to_jsonb(transactions.*) into newrow;
 if newrow is null or newrow-array['category','updated_at'] is distinct from oldrow-array['category','updated_at'] then raise exception 'Receipt classification unexpectedly changed financial identity';end if;
 for rr in select value from jsonb_array_elements(r.plan->'rows') loop
  select * into t from public.transactions where id=(rr->>'transaction_id')::uuid and user_id=u;
  insert into public.recovered_bank_scope_rows values(p_id,(rr->>'ordinal')::int,rr->>'source_hash',t.id,rr,to_jsonb(t));
 end loop;
 insert into public.recovered_bank_scope_supersessions(prior_review_id,new_review_id,before_receipt,after_receipt) values(o.id,p_id,oldrow,newrow);
 insert into public.recovered_bank_scope_holds(review_id,user_id,account_id,reason,source_count,blocks_account_application) values(p_id,u,a,'owner_reimbursement_original_bill_unlinked',1,false);
 after_s:=public.recovered_bank_scope_snapshot(u);
 if before_s-'bank' is distinct from after_s-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'bank')x where x->>'id'<>receipt::text) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'bank')x where x->>'id'<>receipt::text) then raise exception 'Unexpected unrelated ledger or shared budget change; rollback';end if;
 return jsonb_build_object('status','applied','source_count',3,'current_cash_delta','0.00','source_closing',o.plan->>'closing','whole_account_release',true,'economic_counterpart_claim',false);
end$$;
revoke all on function public.apply_existing_account_owner_supersession(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_existing_account_owner_supersession(uuid,text) to authenticated;

create or replace function public.read_recovered_bank_scope(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only recovered source scope required';end if;
 return jsonb_build_object('scopes',(select coalesce(jsonb_agg(to_jsonb(c) order by committed_at),'[]') from public.recovered_bank_scope_commits c where user_id=u and account_id=p_account),
 'source_count',(select count(*) from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id where c.user_id=u and c.account_id=p_account),
 'current_identity_count',(select count(*) from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id join public.transactions t on t.id=s.transaction_id and t.user_id=u and t."accountId"=p_account and t.amount=(s.source_row->>'amount')::numeric and t.date=(s.source_row->>'date')::date and t.status='Approved' and t.description=s.source_row->>'description' where c.user_id=u and c.account_id=p_account),
 'holds',(select coalesce(jsonb_agg(jsonb_build_object('reason',h.reason,'source_count',h.source_count,'blocks_account_application',h.blocks_account_application) order by h.created_at),'[]') from public.recovered_bank_scope_holds h where h.user_id=u and h.account_id=p_account and not exists(select 1 from public.recovered_bank_scope_supersessions x where x.prior_review_id=h.review_id)),
 'held_source_count',(select coalesce(sum(h.source_count),0) from public.recovered_bank_scope_holds h where h.user_id=u and h.account_id=p_account and h.blocks_account_application and not exists(select 1 from public.recovered_bank_scope_supersessions x where x.prior_review_id=h.review_id)),
 'economic_counterpart_claim',false,'whole_account_release',exists(select 1 from public.recovered_bank_scope_commits c where c.user_id=u and c.account_id=p_account and c.mode='existing_owner_confirmed_account_supersession' and c.source_count=3 and (select count(*) from public.transactions where user_id=u and "accountId"=p_account)=3 and (select sum(amount) from public.transactions where user_id=u and "accountId"=p_account and status='Approved')=c.closing and (select balance from public.accounts where id=p_account and user_id=u)=c.closing and (select count(*) from public.recovered_bank_scope_rows s join public.transactions t on t.id=s.transaction_id where s.review_id=c.review_id and t.user_id=u and t."accountId"=p_account and t.amount=(s.source_row->>'amount')::numeric and t.date=(s.source_row->>'date')::date and t.status='Approved' and t.description=s.source_row->>'description')=3 and exists(select 1 from public.recovered_bank_scope_supersessions x join public.recovered_bank_scope_reviews oldr on oldr.id=x.prior_review_id join public.recovered_bank_scope_rows s on s.review_id=x.new_review_id and s.source_ordinal=3 join public.transactions t on t.id=s.transaction_id join public.transactions b on b.id=(oldr.plan->>'reciprocal_bank_id')::uuid where x.new_review_id=c.review_id and b.user_id=u and b.status='Approved' and b."accountId"<>p_account and t."transferGroupId" is not null and b."transferGroupId"=t."transferGroupId" and b."transferRole"='principal_out' and t."transferRole"='principal_in' and b.amount=-t.amount and b.date=t.date and (select count(*) from public.transactions z where z."transferGroupId"=t."transferGroupId")=2)));
end$$;

create function public.guard_owner_unmatched_bill_reimbursement() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if lower(trim(coalesce(new.category,'')))<>'reimbursement (original bill unmatched)' then return new;end if;
 if tg_op='INSERT' then raise exception 'Unmatched bill reimbursement requires independently reviewed existing source';end if;
 if not exists(select 1 from public.recovered_bank_scope_commits c join public.recovered_bank_scope_reviews r on r.id=c.review_id where c.user_id=new.user_id and c.mode='existing_owner_confirmed_account_supersession' and (r.plan->'rows'->0->>'transaction_id')::uuid=new.id and r.snapshot->'bank' @> jsonb_build_array(to_jsonb(old)) and (to_jsonb(new)-array['category','updated_at'])=(to_jsonb(old)-array['category','updated_at'])) then raise exception 'Unmatched bill reimbursement requires independently reviewed existing source';end if;
 return new;
end$$;
revoke all on function public.guard_owner_unmatched_bill_reimbursement() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_owner_unmatched_bill_reimbursement before insert or update on public.transactions for each row execute function public.guard_owner_unmatched_bill_reimbursement();
