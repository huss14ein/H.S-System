-- Schema only. Owner-attested security deposit cash occurrences; no live data.
-- Contract/asset recognition and independently reviewed forfeiture remain in the
-- existing exceptional review lifecycle, not in this cash posting endpoint.
begin;
create table public.security_deposit_cash_receipts(
 id uuid primary key,user_id uuid not null references auth.users(id),
 case_id uuid not null, account_id uuid not null references public.accounts(id),
 transaction_id uuid not null unique references public.transactions(id),
 event_id uuid not null unique references public.exceptional_movement_evidence(id),
 source_ref text not null,request jsonb not null,result jsonb not null,
 created_at timestamptz not null default clock_timestamp(),
 foreign key(case_id,user_id) references public.exceptional_movement_cases(id,user_id),
 unique(user_id,account_id,source_ref)
);
alter table public.security_deposit_cash_receipts enable row level security;
revoke all on public.security_deposit_cash_receipts from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_security_deposit_receipt before update or delete on public.security_deposit_cash_receipts for each row execute function public.deny_exception_movement_mutation();
create function public.guard_security_deposit_cash_transaction() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.security_deposit_cash_receipts where transaction_id=old.id) then
  raise exception 'Security deposit cash history is immutable; record the actual evidenced return or cash reversal';
 end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
revoke all on function public.guard_security_deposit_cash_transaction() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_security_deposit_cash_transaction before update or delete on public.transactions for each row execute function public.guard_security_deposit_cash_transaction();
create function public.guard_security_deposit_evidence_void() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.security_deposit_cash_receipts where event_id=new.id) then
  raise exception 'Recorded cash occurrence cannot be voided as a memo; use evidenced cash return/reversal';
 end if; return new;
end$$;
revoke all on function public.guard_security_deposit_evidence_void() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_security_deposit_evidence_void before insert on public.exceptional_movement_evidence_voids for each row execute function public.guard_security_deposit_evidence_void();
create function public.guard_security_deposit_budget_mirror() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.security_deposit_cash_receipts where transaction_id=new.source_transaction_id) then raise exception 'Security deposit cash cannot consume shared budget';end if;
 return new;
end$$;
revoke all on function public.guard_security_deposit_budget_mirror() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_security_deposit_budget_mirror before insert or update on public.budget_shared_transactions for each row execute function public.guard_security_deposit_budget_mirror();
create function public.record_my_security_deposit_cash(p_id uuid,p_req jsonb) returns jsonb
 language plpgsql security definer set search_path='' as $$
declare
 u uuid:=auth.uid(); c public.exceptional_movement_cases%rowtype;
 a public.accounts%rowtype; e public.exceptional_movement_evidence%rowtype;
 r public.security_deposit_cash_receipts%rowtype;
 t public.transactions%rowtype;
 aid uuid; cid uuid; rev uuid; k text; dt date; n bigint; delta numeric;
 doc text; ref text; src text; des text; tx uuid; ev uuid; ret jsonb;
 remaining numeric; original_count int;
begin
 if not public.exception_owner(u) or p_id is null or jsonb_typeof(p_req) is distinct from 'object'
  or p_req->'confirmed' is distinct from 'true'::jsonb then raise exception 'Approved owner and explicit cash confirmation required';end if;
 if p_req->>'kind' not in('outlay','return','cash_reversal') or coalesce(p_req->>'kind','')=''
  or coalesce(p_req->>'amount','')!~'^[0-9]{1,12}[.][0-9]{2}$'
  or coalesce(p_req->>'source_date','')!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  or length(trim(coalesce(p_req->>'source_reference',''))) not between 3 and 80
  or length(trim(coalesce(p_req->>'receipt_text',''))) not between 12 and 4000
  or length(trim(coalesce(p_req->>'description',''))) not between 3 and 180
  then raise exception 'Exact receipt, occurrence, description, date and SAR amount required';end if;
 if exists(select 1 from jsonb_object_keys(p_req) as j(key) where key not in('kind','amount','source_date','source_reference','receipt_text','description','account_id','case_id','reverses_id','confirmed')) then raise exception 'Unexpected cash request field';end if;
 k:=p_req->>'kind';dt:=(p_req->>'source_date')::date; n:=((p_req->>'amount')::numeric*100)::bigint;
 if n<=0 then raise exception 'Positive exact SAR amount required';end if;
 aid:=(p_req->>'account_id')::uuid;cid:=(p_req->>'case_id')::uuid;rev:=nullif(p_req->>'reverses_id','')::uuid;
 ref:=lower(trim(p_req->>'source_reference'));des:=trim(p_req->>'description');
 doc:=encode(sha256(convert_to(p_req->>'receipt_text','UTF8')),'hex');
 src:=encode(sha256(convert_to(concat_ws(':',doc,ref,dt,n,k),'UTF8')),'hex');
 perform public.finova_manual_lock(u);
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.exceptional_movement_cases,public.exceptional_movement_evidence,public.exceptional_movement_evidence_voids,public.security_deposit_cash_receipts,public.account_shares in share row exclusive mode;
 select * into r from public.security_deposit_cash_receipts where id=p_id or (user_id=u and account_id=aid and source_ref=ref) order by (id=p_id) desc limit 1;
 if found then
  if r.user_id=u and r.request=p_req then return r.result||jsonb_build_object('idempotent',true);end if;
  raise exception 'Source occurrence already recorded or conflicting';
 end if;
 select * into c from public.exceptional_movement_cases where id=cid and user_id=u and kind='security_deposit';
 if not found then raise exception 'Exact owned security deposit case required';end if;
 a:=public.finova_manual_account(u,aid,dt);
 if a.currency<>'SAR' or a.type not in('Checking','Savings','Cash') or exists(select 1 from public.account_shares where account_id=aid) then raise exception 'Owned unshared SAR cash account required';end if;
 if exists(select 1 from public.budget_shares where (owner_user_id=u or shared_with_user_id=u) and (category is null or lower(trim(category)) in('all','source movement (classification held)'))) then raise exception 'Shared budget scope requires separate source review';end if;
 if exists(select 1 from public.exceptional_movement_evidence z where z.user_id=u and (z.source_hash=src or (z.document_sha=doc and z.ordinal=ref))) or public.exception_economic_other_claim(null,src,doc,ref) then raise exception 'Receipt source already reviewed; do not duplicate';end if;
 if exists(select 1 from public.finova_manual_ledger_receipts m where m.user_id=u and (m.source_key='source:'||ref or lower(coalesce(m.request->>'source_reference',''))=ref)) then raise exception 'Matching ledger receipt exists; link existing source instead';end if;
 if exists(select 1 from public.exceptional_movement_evidence z left join public.transactions x on x.id=z.transaction_id and x.user_id=u
 where z.user_id=u and z.case_id=cid and z.transaction_id is not null and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=z.id)
 and (x.id is null or x.status<>'Approved' or to_jsonb(x) is distinct from z.source_snapshot)) then raise exception 'Prior source changed; independent review required';end if;
 -- One original cash deposit per case. Further distinct deposits use a new case.
 select count(*) filter(where z.kind='outlay'),coalesce(sum(case when z.kind in('outlay','cash_reversal') then z.amount_minor when z.kind in('return','forfeit','noncash_offset') then -z.amount_minor else 0 end),0)
 into original_count,remaining from public.exceptional_movement_evidence z
 where z.user_id=u and z.case_id=cid and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=z.id);
 if k='outlay' and original_count<>0 then raise exception 'Original deposit already evidenced; link or independently review existing source';end if;
 if k<>'outlay' and (original_count<>1 or not exists(select 1 from public.exceptional_movement_evidence z where z.user_id=u and z.case_id=cid and z.kind='outlay' and z.transaction_id is not null and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=z.id))) then raise exception 'Exact recorded original deposit required';end if;
 if k='return' and n>remaining then raise exception 'Return exceeds unresolved deposit principal; independent review required';end if;
 perform public.exception_event_valid(u,cid,k,n,dt,rev);
 if k='cash_reversal' then
  select * into e from public.exceptional_movement_evidence where id=rev and user_id=u and case_id=cid;
  if e.transaction_id is null or not exists(select 1 from public.transactions z where z.id=e.transaction_id and z.user_id=u and z."accountId"=aid and z.status='Approved') then raise exception 'Exact original refund account required';end if;
 end if;
 delta:=case when k='return' then n else -n end::numeric*0.01;
 -- A same-day same-account amount is deliberately held even with different text.
 if exists(select 1 from public.transactions z where z.user_id=u and z."accountId"=aid and z.date=dt and z.amount=delta and z.status is distinct from 'Rejected') then raise exception 'Matching existing cash occurrence; link already booked transaction rather than duplicate';end if;
 tx:=gen_random_uuid();ev:=gen_random_uuid();
 insert into public.transactions(id,user_id,date,description,amount,type,category,"accountId","budgetCategory",budget_category,status,note)
 values(tx,u,dt,des,delta,case when delta>0 then 'income' else 'expense' end,'Source movement (classification held)',aid,null,null,'Approved','Owner-attested security deposit cash; no earned income, expense or asset recognition.') returning * into t;
 perform public.finova_manual_delta(u,aid,delta,dt);
 perform public.exception_link_booked(ev,cid,tx,k,p_req->>'amount',dt,doc,ref,src,rev,true);
 if exists(select 1 from public.budget_shared_transactions where source_transaction_id=tx)
 or not exists(select 1 from public.accounts where id=aid and user_id=u and balance=a.balance+delta)
 or not exists(select 1 from public.exceptional_movement_evidence where id=ev and transaction_id=tx and case_id=cid)
 then raise exception 'Cash/evidence/budget invariant failed';end if;
 ret:=jsonb_build_object('id',p_id,'transaction_id',tx,'event_id',ev,'case_id',cid,'financial_posting',true,'classification_held',true,'recognized_asset',false,'budget_consumption',false,'earned_income',false,'idempotent',false);
 insert into public.security_deposit_cash_receipts(id,user_id,case_id,account_id,transaction_id,event_id,source_ref,request,result) values(p_id,u,cid,aid,tx,ev,ref,p_req,ret);
 return ret;
end$$;
revoke all on function public.record_my_security_deposit_cash(uuid,jsonb) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.record_my_security_deposit_cash(uuid,jsonb) to authenticated;
commit;
