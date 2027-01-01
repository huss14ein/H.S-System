-- Owner-attested, unlinked legacy payroll exception. No seeded financial data.
-- This does not certify complete issuer coverage or authorize independent-source changes.
begin;
do $$begin
 if to_regclass('public.finova_legacy_payroll_reviews') is not null or to_regclass('public.finova_legacy_payroll_members') is not null then raise exception 'Legacy payroll review already installed';end if;
 if (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('finova_security.assert_approved_rpc_caller()')) is distinct from '5e32f7c51575b665bb2500bfd95ab141'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_job_owner(uuid)')) is distinct from '119e333625ba4e71180b6c1f3ea811c1'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_manual_lock(uuid)')) is distinct from 'fc356a979e26d6b2ef13470997ddc456'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_manual_linked(uuid)')) is distinct from '811f1942615c2c72a0e74766f4dcb8a6'
 then raise exception 'Legacy payroll base routine differs';end if;
end$$;
create table public.finova_legacy_payroll_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 request jsonb not null,review_digest text not null,evidence jsonb not null,created_at timestamptz not null default clock_timestamp(),
 unique(user_id,account_id,review_digest));
create table public.finova_legacy_payroll_members(
 transaction_id uuid primary key references public.transactions(id),review_id uuid not null references public.finova_legacy_payroll_reviews(id),
 disposition text not null check(disposition in('retained','rejected')),before_row jsonb not null,after_row jsonb not null);
alter table public.finova_legacy_payroll_reviews enable row level security;
alter table public.finova_legacy_payroll_members enable row level security;
revoke all on public.finova_legacy_payroll_reviews,public.finova_legacy_payroll_members from public,anon,authenticated,service_role;
create trigger legacy_payroll_review_immutable before update or delete on public.finova_legacy_payroll_reviews for each row execute function public.finova_manual_immutable();
create trigger legacy_payroll_member_immutable before update or delete on public.finova_legacy_payroll_members for each row execute function public.finova_manual_immutable();

create function finova_security.preview_my_legacy_payroll_correction(p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); a public.accounts; t public.transactions; k uuid; ids uuid[]:='{}'; rejects uuid[]:='{}'; bridge uuid[]:='{}'; d date; cutoff date; v numeric; anchor numeric; net numeric; gross numeric:=0; before_rows jsonb:='[]'; late_rows jsonb; proof jsonb; kept uuid; raw jsonb; x jsonb; linked boolean; tbl text;
begin
 if not public.finova_job_owner(u) or jsonb_typeof(p_req) is distinct from 'object' or p_req->'attested' is distinct from 'true'::jsonb then raise exception 'Approved owner and explicit source attestation required';end if;
 if coalesce(p_req->>'source_hash','')!~'^[a-f0-9]{64}$' or coalesce(p_req->>'anchor_hash','')!~'^[a-f0-9]{64}$'
 or length(trim(coalesce(p_req->>'source_ref',''))) not between 8 and 240 or length(trim(coalesce(p_req->>'anchor_ref',''))) not between 8 and 240 or length(trim(coalesce(p_req->>'reason',''))) not between 20 and 500
 or coalesce(p_req->>'source_amount','')!~'^[0-9]{1,14}([.][0-9]{1,2})?$' or coalesce(p_req->>'anchor_amount','')!~'^[0-9]{1,14}([.][0-9]{1,2})?$'
 or jsonb_typeof(p_req->'reject_ids') is distinct from 'array' or jsonb_array_length(p_req->'reject_ids') not between 1 and 5
 or jsonb_typeof(p_req->'same_day_after_cutoff_ids') is distinct from 'array' or jsonb_array_length(p_req->'same_day_after_cutoff_ids')>100 then raise exception 'Exact issuer and later cutoff evidence required';end if;
 d:=(p_req->>'source_date')::date;cutoff:=(p_req->>'anchor_date')::date;v:=(p_req->>'source_amount')::numeric;anchor:=(p_req->>'anchor_amount')::numeric;kept:=(p_req->>'retain_id')::uuid;
 if d is null or cutoff is null or kept is null or v<=0 or cutoff<=d+1 or cutoff>timezone('Asia/Riyadh',now())::date then raise exception 'Historical receipt and later real cutoff required';end if;
 select * into a from public.accounts where id=(p_req->>'account_id')::uuid and user_id=u;
 if not found or a.type<>'Checking' or a.currency<>'SAR' or nullif(trim(coalesce(a.owner,'')),'') is not null or a.balance is null or trunc(a.balance*100)<>a.balance*100
 or exists(select 1 from public.account_shares s where s.account_id=a.id and (s.owner_user_id<>u or s.show_balance is distinct from false))
 or exists(select 1 from public.budget_shares s where s.owner_user_id=u and lower(trim(coalesce(s.category,'all'))) in('','all','salary','other income','savings & investments'))
 then raise exception 'Own personal SAR checking account without exposed shared salary required';end if;
 -- Independent source pathways remain authoritative. The existing guards also remain installed.
 foreach tbl in array array['recovered_bank_scope_commits','recovered_complete_bank_economic_commits','recovered_native_bank_statement_commits','recovered_native_bank_payroll_commits'] loop
  if to_regclass('public.'||tbl) is null then raise exception 'Required independent source registry unavailable';end if;
  execute format('select exists(select 1 from public.%I z where z.user_id=$1 and z.account_id=$2)',tbl) into linked using u,a.id;
  if linked then raise exception 'Independent account source already reviewed; use its audited successor';end if;
 end loop;
 for x in select value from jsonb_array_elements(p_req->'reject_ids') loop
  k:=(x#>>'{}')::uuid;if k is null or k=kept or k=any(rejects) then raise exception 'Distinct rejected rows required';end if;rejects:=array_append(rejects,k);
 end loop;
 ids:=array_prepend(kept,rejects);
 foreach k in array ids loop
  select * into t from public.transactions where id=k and user_id=u and "accountId"=a.id;
  if not found or t.status<>'Approved' or t.type<>'income' or t.amount<=0 or trunc(t.amount*100)<>t.amount*100 or t.date not between d-1 and d+1
  or coalesce(lower(trim(t.description)),'')!~'(^| )salary($| )' or lower(trim(t.category)) not in('salary','savings & investments')
  or t."statementId" is not null or coalesce(t."transferGroupId",t.transfer_group_id) is not null or coalesce(t."transferRole",t.transfer_role) is not null or t.reconciliation_adjustment_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null
  or coalesce(t."budgetCategory",t.budget_category,t.note,t.category_id::text,t.subcategory) is not null or public.finova_manual_linked(t.id)
  or exists(select 1 from public.finova_manual_ledger_members m where m.transaction_id=t.id)
  or exists(select 1 from public.finova_legacy_payroll_members m where m.transaction_id=t.id)
  or exists(select 1 from public.budget_shared_transactions s where s.source_transaction_id=t.id)
  or exists(select 1 from public.period_locks l where l.user_id=u and l.year_month=to_char(t.date,'YYYY-MM'))
  or exists(select 1 from public.finova_fiscal_closes f where f.user_id=u and f.state='closed' and t.date between f.starts_on and f.ends_on)
  then raise exception 'Payroll row is missing, linked, ineligible, or in closed period';end if;
  foreach tbl in array array['recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_native_bank_payroll_components','recovered_native_bank_payroll_legacy','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_native_origin_legacy','recovered_native_standalone_hold_members','finova_recon_source_receipts','recovered_atm_duplicate_members','recovered_atm_duplicate_legacy','recovered_merged_expense_legacy','recovered_merged_expense_new_members'] loop
   if to_regclass('public.'||tbl) is not null then
    execute format('select exists(select 1 from public.%I z where $1::text in(to_jsonb(z)->>''transaction_id'',to_jsonb(z)->>''cash_transaction_id'',to_jsonb(z)->>''bank_transaction_id''))',tbl) into linked using t.id;
    if linked then raise exception 'Payroll row belongs to independent source review';end if;
   end if;
  end loop;
  if k=kept and (t.date<>d or t.amount<>v or coalesce(t."recurringId",t.recurring_id) is not null) then raise exception 'Retained row does not exactly match issuer receipt';end if;
  if k<>kept then gross:=gross+t.amount;end if;
  before_rows:=before_rows||jsonb_build_array(to_jsonb(t));
 end loop;
 -- All nearby approved payroll-like receipts must be reviewed, never silently omitted.
 if exists(select 1 from public.transactions t0 where t0.user_id=u and t0."accountId"=a.id and t0.status='Approved' and t0.type='income' and t0.date between d-1 and d+1 and (lower(trim(t0.description))~'(^| )salary($| )' or lower(trim(t0.category))='salary') and not(t0.id=any(ids))) then raise exception 'Other nearby payroll candidate not reviewed';end if;
 for x in select value from jsonb_array_elements(p_req->'same_day_after_cutoff_ids') loop
  k:=(x#>>'{}')::uuid;if k is null or k=any(bridge) then raise exception 'Distinct same-day cutoff movements required';end if;
  if not exists(select 1 from public.transactions z where z.id=k and z.user_id=u and z."accountId"=a.id and z.status='Approved' and z.date=cutoff) then raise exception 'Same-day bridge row does not match cutoff';end if;
  bridge:=array_append(bridge,k);
 end loop;
 if exists(select 1 from public.transactions z where z.user_id=u and z."accountId"=a.id and z.status='Approved' and (z.date>cutoff or z.id=any(bridge)) and (z.amount is null or z.amount::text in('NaN','Infinity','-Infinity') or trunc(z.amount*100)<>z.amount*100)) then raise exception 'Later movement not exact native currency';end if;
 select coalesce(sum(z.amount),0),coalesce(jsonb_agg(to_jsonb(z) order by z.date,z.id),'[]') into net,late_rows from public.transactions z where z.user_id=u and z."accountId"=a.id and z.status='Approved' and (z.date>cutoff or z.id=any(bridge));
 if anchor+net<>a.balance then raise exception 'Later issuer anchor plus identified movements does not equal live cash';end if;
 proof:=jsonb_build_object('owner_attested',true,'issuer_coverage_certified',false,'account_id',a.id,'source_date',d,'retained_amount',trim_scale(v)::text,'rejected_amount',trim_scale(gross)::text,'anchor_balance',trim_scale(anchor)::text,'post_cutoff_net',trim_scale(net)::text,'current_balance',trim_scale(a.balance)::text,'cash_change','0','before_rows',before_rows,'later_rows',late_rows,'request',p_req);
 return proof||jsonb_build_object('digest',encode(sha256(convert_to(jsonb_build_array(u,proof,to_jsonb(a))::text,'UTF8')),'hex'));
end$$;
create function finova_security.apply_my_legacy_payroll_correction(p_id uuid,p_req jsonb,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); p jsonb; existing public.finova_legacy_payroll_reviews; b jsonb; k uuid; retained boolean; actual jsonb; bal numeric; acc uuid; n int;
begin
 if not public.finova_job_owner(u) or p_id is null then raise exception 'Approved owner required';end if;
 perform public.finova_manual_lock(u);
 lock table public.account_shares,public.finova_fiscal_closes,public.finova_legacy_payroll_reviews,public.finova_legacy_payroll_members,public.recovered_bank_scope_commits,public.recovered_complete_bank_economic_commits,public.recovered_native_bank_statement_commits,public.recovered_native_bank_payroll_commits in share row exclusive mode;
 select * into existing from public.finova_legacy_payroll_reviews where id=p_id;
 if found then
  if existing.user_id<>u or existing.request is distinct from p_req or existing.review_digest is distinct from p_digest then raise exception 'Correction id reused for different request';end if;
  return existing.evidence||jsonb_build_object('review_id',p_id,'idempotent',true);
 end if;
 p:=finova_security.preview_my_legacy_payroll_correction(p_req);
 if p_digest is null or p->>'digest' is distinct from p_digest then raise exception 'Review changed; regenerate exact preview';end if;
 acc:=(p->>'account_id')::uuid;select balance into bal from public.accounts where id=acc and user_id=u;
 insert into public.finova_legacy_payroll_reviews values(p_id,u,acc,p_req,p_digest,p,clock_timestamp());
 for b in select value from jsonb_array_elements(p->'before_rows') loop
  k:=(b->>'id')::uuid;retained:=k=(p_req->>'retain_id')::uuid;
  if retained then update public.transactions set category='Salary',updated_at=clock_timestamp() where id=k and user_id=u and to_jsonb(transactions)=b;
  else update public.transactions set status='Rejected',rejection_reason='Owner-attested legacy payroll: not a separate issuer receipt',updated_at=clock_timestamp() where id=k and user_id=u and to_jsonb(transactions)=b;end if;
  get diagnostics n=row_count;if n<>1 then raise exception 'Payroll preimage changed';end if;
  select to_jsonb(t) into actual from public.transactions t where t.id=k and t.user_id=u;
  if actual-'category'-'status'-'rejection_reason'-'updated_at' is distinct from b-'category'-'status'-'rejection_reason'-'updated_at' or (retained and (actual->>'status'<>'Approved' or actual->>'category'<>'Salary')) or (not retained and actual->>'status'<>'Rejected') then raise exception 'Unexpected ledger change';end if;
  if exists(select 1 from public.budget_shared_transactions z where z.source_transaction_id=k) then raise exception 'Unexpected shared budget mirror';end if;
  insert into public.finova_legacy_payroll_members values(k,p_id,case when retained then 'retained' else 'rejected' end,b,actual);
 end loop;
 if (select balance from public.accounts where id=acc and user_id=u) is distinct from bal then raise exception 'Current bank mark changed; correction rolled back';end if;
 return p||jsonb_build_object('review_id',p_id,'idempotent',false);
end$$;
create function finova_security.read_my_legacy_payroll_corrections() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if not public.finova_job_owner(auth.uid()) then raise exception 'Approved owner required';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('review_id',r.id,'evidence',r.evidence,'rows',(select jsonb_agg(jsonb_build_object('disposition',m.disposition,'before_row',m.before_row,'after_row',m.after_row,'current_match',to_jsonb(t)=m.after_row)) from public.finova_legacy_payroll_members m join public.transactions t on t.id=m.transaction_id where m.review_id=r.id)) order by r.created_at desc) from public.finova_legacy_payroll_reviews r where r.user_id=auth.uid()),'[]'::jsonb);
end$$;
create function finova_security.guard_legacy_payroll_history() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_op in('UPDATE','DELETE') and exists(select 1 from public.finova_legacy_payroll_members m where m.transaction_id=old.id) then raise exception 'Reviewed legacy payroll history requires independently reviewed successor';end if;
 if tg_op<>'DELETE' and new.status='Approved' and new.type='income' and exists(select 1 from public.finova_legacy_payroll_members m join public.finova_legacy_payroll_reviews r on r.id=m.review_id where r.user_id=new.user_id and r.account_id=new."accountId" and m.transaction_id<>new.id and (m.before_row->>'date')::date=new.date and (m.before_row->>'amount')::numeric=new.amount and (lower(trim(m.before_row->>'description'))=lower(trim(new.description)) or (coalesce(new."recurringId",new.recurring_id) is not null and coalesce(m.before_row->>'recurringId',m.before_row->>'recurring_id')=coalesce(new."recurringId",new.recurring_id)::text))) then raise exception 'Previously reviewed payroll instance; replay denied';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger legacy_payroll_history_guard before insert or update or delete on public.transactions for each row execute function finova_security.guard_legacy_payroll_history();
create function public.preview_my_legacy_payroll_correction(p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller();return finova_security.preview_my_legacy_payroll_correction(p_req);end$$;
create function public.apply_my_legacy_payroll_correction(p_id uuid,p_req jsonb,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller();return finova_security.apply_my_legacy_payroll_correction(p_id,p_req,p_digest);end$$;
create function public.read_my_legacy_payroll_corrections() returns jsonb language plpgsql security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller();return finova_security.read_my_legacy_payroll_corrections();end$$;
revoke all on function finova_security.preview_my_legacy_payroll_correction(jsonb),finova_security.apply_my_legacy_payroll_correction(uuid,jsonb,text),finova_security.read_my_legacy_payroll_corrections(),finova_security.guard_legacy_payroll_history() from public,anon,authenticated,service_role;
revoke all on function public.preview_my_legacy_payroll_correction(jsonb),public.apply_my_legacy_payroll_correction(uuid,jsonb,text),public.read_my_legacy_payroll_corrections() from public,anon,authenticated,service_role;
grant execute on function public.preview_my_legacy_payroll_correction(jsonb),public.apply_my_legacy_payroll_correction(uuid,jsonb,text),public.read_my_legacy_payroll_corrections() to authenticated;
insert into finova_security.guarded_rpc_inventory(original_signature,original_schema,original_name,result_type,input_arguments,was_service_executable)
 select format('public.%I(%s)',p.proname,pg_get_function_identity_arguments(p.oid)),'public',p.proname,pg_get_function_result(p.oid),pg_get_function_arguments(p.oid),false
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname in('preview_my_legacy_payroll_correction','apply_my_legacy_payroll_correction','read_my_legacy_payroll_corrections');
notify pgrst,'reload schema';
commit;
