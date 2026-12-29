-- TEST ONLY. Source-reviewed employer education claims reference existing financial occurrences.
-- No posting, category edit, earned income creation or claim of a liquid receivable.
begin;
create table public.finova_education_invoices(
 user_id uuid not null references auth.users(id), id uuid primary key,
 tx_id uuid not null references public.transactions(id), source_hash text not null check(source_hash~'^[a-f0-9]{64}$'),
 paid_minor bigint not null check(paid_minor>0), eligible_minor bigint not null check(eligible_minor>=0 and eligible_minor<=paid_minor),
 posted_on date not null, review_on date, recorded_at timestamptz not null default now(),
 unique(user_id,tx_id),unique(user_id,source_hash),unique(user_id,id)
);
create table public.finova_education_receipts(
 user_id uuid not null references auth.users(id), id uuid primary key,
 tx_id uuid not null references public.transactions(id), source_hash text not null check(source_hash~'^[a-f0-9]{64}$'),
 received_minor bigint not null check(received_minor>0), confirmed_excess_minor bigint check(confirmed_excess_minor>=0 and confirmed_excess_minor<=received_minor),
 excess_proof_hash text check(excess_proof_hash is null or excess_proof_hash~'^[a-f0-9]{64}$'),
 posted_on date not null, recorded_at timestamptz not null default now(),
 unique(user_id,tx_id),unique(user_id,source_hash),unique(user_id,id),unique(user_id,excess_proof_hash),
 check(coalesce(confirmed_excess_minor,0)=0 or excess_proof_hash is not null)
);
create table public.finova_education_allocations(
 user_id uuid not null references auth.users(id), receipt_id uuid not null, invoice_id uuid not null,
 amount_minor bigint not null check(amount_minor>0), proof_hash text not null check(proof_hash~'^[a-f0-9]{64}$'),
 primary key(receipt_id,invoice_id,proof_hash), unique(user_id,proof_hash),
 foreign key(user_id,receipt_id) references public.finova_education_receipts(user_id,id),
 foreign key(user_id,invoice_id) references public.finova_education_invoices(user_id,id)
);
create table public.finova_education_receipt_followups(
 user_id uuid not null references auth.users(id),id uuid primary key,receipt_id uuid not null,
 payload jsonb not null,recorded_at timestamptz not null default now(),
 foreign key(user_id,receipt_id) references public.finova_education_receipts(user_id,id)
);
alter table public.finova_education_receipt_followups enable row level security;
revoke all on public.finova_education_receipt_followups from public,anon,authenticated,service_role;
alter table public.finova_education_invoices enable row level security;
alter table public.finova_education_receipts enable row level security;
alter table public.finova_education_allocations enable row level security;
revoke all on public.finova_education_invoices,public.finova_education_receipts,public.finova_education_allocations from public,anon,authenticated,service_role;
-- Book-row validation is narrow and source-linked; missing account currency or pending entry fails closed.
create function public.finova_education_book_row(p_user uuid,p_tx uuid,p_amount_minor bigint,p_date date,p_direction text) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.transactions t join public.accounts a on a.id=t."accountId" and a.user_id=p_user
 where t.id=p_tx and t.user_id=p_user and a.currency='SAR' and lower(coalesce(t.status,''))='approved'
 and t.date=p_date and p_date<=timezone('Asia/Riyadh',now())::date and abs(t.amount)*100=p_amount_minor
 and (case p_direction when 'invoice' then lower(t.type)='expense' and t.amount<0
 when 'receipt' then lower(t.type)='income' and t.amount>0 else false end)
 and coalesce(t.transfer_group_id,t."transferGroupId") is null
 and lower(coalesce(t.category,'')) not in('transfer','reconciliation adjustment','third-party outlay','third-party reimbursement'))
$$;
revoke all on function public.finova_education_book_row(uuid,uuid,bigint,date,text) from public,anon,authenticated,service_role;
create function public.record_my_education_invoice(p_id uuid,p_tx uuid,p_source text,p_paid bigint,p_eligible bigint,p_posted date,p_review date,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); old public.finova_education_invoices%rowtype;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true then raise exception 'Approved owner and confirmed invoice evidence required';end if;
 if p_id is null or p_source is null or p_source!~'^[a-f0-9]{64}$' or p_paid<=0 or p_eligible<0 or p_eligible>p_paid or not public.finova_education_book_row(u,p_tx,p_paid,p_posted,'invoice') then raise exception 'Exact booked eligible invoice required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));
 select * into old from public.finova_education_invoices where id=p_id and user_id=u;
 if found then
  if (old.tx_id,old.source_hash,old.paid_minor,old.eligible_minor,old.posted_on,old.review_on) is not distinct from (p_tx,p_source,p_paid,p_eligible,p_posted,p_review) then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;
  raise exception 'Invoice identity conflict';
 end if;
 if exists(select 1 from public.finova_education_receipts r where r.user_id=u and (r.tx_id=p_tx or r.source_hash=p_source or r.excess_proof_hash=p_source))
 or exists(select 1 from public.finova_education_allocations a where a.user_id=u and a.proof_hash=p_source)
 or exists(select 1 from public.third_party_reimbursement_claims c where c.user_id=u and c.transaction_id=p_tx and c.reversed_at is null) then raise exception 'Existing source allocation';end if;
 insert into public.finova_education_invoices(user_id,id,tx_id,source_hash,paid_minor,eligible_minor,posted_on,review_on)
 values(u,p_id,p_tx,p_source,p_paid,p_eligible,p_posted,p_review);
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false);
end $$;
create function public.record_my_education_receipt(p_id uuid,p_tx uuid,p_source text,p_received bigint,p_posted date,p_allocations jsonb,p_excess bigint,p_excess_proof text,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); item jsonb; inv public.finova_education_invoices%rowtype; old public.finova_education_receipts%rowtype; total bigint:=0; amount bigint; applied bigint; ids uuid[]:='{}'; proof text;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true then raise exception 'Approved owner and confirmed receipt evidence required';end if;
 if p_id is null or p_source is null or p_source!~'^[a-f0-9]{64}$' or p_received<=0 or coalesce(p_excess,0)<0 or coalesce(p_excess,0)>p_received or (coalesce(p_excess,0)>0 and (p_excess_proof is null or p_excess_proof!~'^[a-f0-9]{64}$' or p_excess_proof=p_source)) or p_allocations is null or jsonb_typeof(p_allocations)<>'array' or not public.finova_education_book_row(u,p_tx,p_received,p_posted,'receipt') then raise exception 'Exact existing receipt and evidence required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));
 select * into old from public.finova_education_receipts where id=p_id and user_id=u;
 if found then
  if (old.tx_id,old.source_hash,old.received_minor,old.posted_on,old.confirmed_excess_minor,old.excess_proof_hash) is not distinct from (p_tx,p_source,p_received,p_posted,p_excess,p_excess_proof)
   and (select coalesce(jsonb_agg(jsonb_build_object('invoice_id',a.invoice_id,'amount_minor',a.amount_minor,'proof_hash',a.proof_hash) order by a.invoice_id,a.proof_hash),'[]'::jsonb) from public.finova_education_allocations a where a.user_id=u and a.receipt_id=p_id)
    =(select coalesce(jsonb_agg(value order by (value->>'invoice_id')::uuid),'[]'::jsonb) from jsonb_array_elements(p_allocations))
  then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;
  raise exception 'Receipt identity conflict';
 end if;
 if exists(select 1 from public.finova_education_invoices i where i.user_id=u and (i.tx_id=p_tx or i.source_hash in(p_source,p_excess_proof)))
 or exists(select 1 from public.finova_education_receipts r where r.user_id=u and (r.source_hash in(p_source,p_excess_proof) or r.excess_proof_hash in(p_source,p_excess_proof)))
 or exists(select 1 from public.finova_education_allocations a where a.user_id=u and a.proof_hash in(p_source,p_excess_proof))
 or exists(select 1 from public.third_party_reimbursement_claims c where c.user_id=u and c.transaction_id=p_tx and c.reversed_at is null) then raise exception 'Existing source allocation';end if;
 for item in select value from jsonb_array_elements(p_allocations) loop
  if item->>'amount_minor' is null or item->>'amount_minor'!~'^[1-9][0-9]{0,14}$' or item->>'proof_hash' is null or item->>'proof_hash'!~'^[a-f0-9]{64}$' then raise exception 'Exact allocation evidence required';end if;
  amount:=(item->>'amount_minor')::bigint;proof:=item->>'proof_hash';
  select * into inv from public.finova_education_invoices i where i.user_id=u and i.id=(item->>'invoice_id')::uuid for update;
  if not found or inv.id=any(ids) or p_posted<inv.posted_on or not public.finova_education_book_row(u,inv.tx_id,inv.paid_minor,inv.posted_on,'invoice') then raise exception 'Missing or stale eligible owner invoice';end if;
  if proof in(p_source,p_excess_proof) or exists(select 1 from public.finova_education_invoices i where i.user_id=u and i.source_hash=proof) or exists(select 1 from public.finova_education_receipts r where r.user_id=u and (r.source_hash=proof or r.excess_proof_hash=proof)) then raise exception 'Allocation proof duplicated';end if;
  select coalesce(sum(a.amount_minor),0)::bigint into applied from public.finova_education_allocations a where a.user_id=u and a.invoice_id=inv.id;
  if applied+amount>inv.eligible_minor then raise exception 'Allocation exceeds eligible claim';end if;
  ids:=array_append(ids,inv.id);total:=total+amount;
 end loop;
 if total+coalesce(p_excess,0)>p_received then raise exception 'Allocation exceeds receipt amount';end if;
 insert into public.finova_education_receipts(user_id,id,tx_id,source_hash,received_minor,posted_on,confirmed_excess_minor,excess_proof_hash)
 values(u,p_id,p_tx,p_source,p_received,p_posted,p_excess,p_excess_proof);
 for item in select value from jsonb_array_elements(p_allocations) loop
  insert into public.finova_education_allocations values(u,p_id,(item->>'invoice_id')::uuid,(item->>'amount_minor')::bigint,item->>'proof_hash');
 end loop;
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false);
end $$;
-- Later employer proof can allocate a previously unassigned receipt, without adding a new deposit.
create function public.followup_my_education_receipt(p_id uuid,p_receipt uuid,p_allocations jsonb,p_excess bigint,p_excess_proof text,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); r public.finova_education_receipts%rowtype; i public.finova_education_invoices%rowtype; prior public.finova_education_receipt_followups%rowtype;
 item jsonb; payload jsonb; amount bigint; existing bigint; total bigint; proof text; ids uuid[]:='{}';
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true or p_id is null or p_receipt is null or p_allocations is null or jsonb_typeof(p_allocations)<>'array' or (jsonb_array_length(p_allocations)=0 and p_excess is null) then raise exception 'Approved owner and confirmed follow-up evidence required';end if;
 payload:=jsonb_build_object('allocations',p_allocations,'excess',p_excess,'excess_proof',p_excess_proof);
 perform pg_advisory_xact_lock(hashtext(u::text));
 select * into prior from public.finova_education_receipt_followups f where f.user_id=u and f.id=p_id;
 if found then if prior.receipt_id=p_receipt and prior.payload=payload then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;raise exception 'Follow-up identity conflict';end if;
 select * into r from public.finova_education_receipts x where x.user_id=u and x.id=p_receipt for update;
 if not found or not public.finova_education_book_row(u,r.tx_id,r.received_minor,r.posted_on,'receipt') then raise exception 'Receipt is missing or stale';end if;
 if p_excess is not null and (r.confirmed_excess_minor is not null or p_excess<0 or p_excess_proof is null or p_excess_proof!~'^[a-f0-9]{64}$') then raise exception 'New confirmed excess requires previously unconfirmed allowance and exact proof';end if;
 if p_excess_proof is not null and (exists(select 1 from public.finova_education_invoices x where x.user_id=u and x.source_hash=p_excess_proof)
 or exists(select 1 from public.finova_education_receipts x where x.user_id=u and (x.source_hash=p_excess_proof or x.excess_proof_hash=p_excess_proof))
 or exists(select 1 from public.finova_education_allocations x where x.user_id=u and x.proof_hash=p_excess_proof)) then raise exception 'Excess proof already allocated';end if;
 select coalesce(sum(x.amount_minor),0)::bigint into total from public.finova_education_allocations x where x.user_id=u and x.receipt_id=r.id;
 for item in select value from jsonb_array_elements(p_allocations) loop
  if item->>'amount_minor' is null or item->>'amount_minor'!~'^[1-9][0-9]{0,14}$' or item->>'proof_hash' is null or item->>'proof_hash'!~'^[a-f0-9]{64}$' then raise exception 'Exact allocation proof required';end if;
  amount:=(item->>'amount_minor')::bigint;proof:=item->>'proof_hash';
  select * into i from public.finova_education_invoices x where x.user_id=u and x.id=(item->>'invoice_id')::uuid for update;
  if not found or i.id=any(ids) or r.posted_on<i.posted_on or not public.finova_education_book_row(u,i.tx_id,i.paid_minor,i.posted_on,'invoice') then raise exception 'Missing or stale eligible invoice';end if;
  if proof=p_excess_proof or exists(select 1 from public.finova_education_invoices x where x.user_id=u and x.source_hash=proof) or exists(select 1 from public.finova_education_receipts x where x.user_id=u and (x.source_hash=proof or x.excess_proof_hash=proof)) then raise exception 'Allocation proof already used';end if;
  select coalesce(sum(x.amount_minor),0)::bigint into existing from public.finova_education_allocations x where x.user_id=u and x.invoice_id=i.id;
  if existing+amount>i.eligible_minor then raise exception 'Allocation exceeds eligible invoice';end if;
  ids:=array_append(ids,i.id);total:=total+amount;
 end loop;
 if total+coalesce(p_excess,r.confirmed_excess_minor,0)>r.received_minor then raise exception 'Allocation exceeds receipt';end if;
 insert into public.finova_education_receipt_followups values(u,p_id,r.id,payload,now());
 for item in select value from jsonb_array_elements(p_allocations) loop
  insert into public.finova_education_allocations values(u,r.id,(item->>'invoice_id')::uuid,(item->>'amount_minor')::bigint,item->>'proof_hash');
 end loop;
 if p_excess is not null then update public.finova_education_receipts set confirmed_excess_minor=p_excess,excess_proof_hash=p_excess_proof where id=r.id and user_id=u;end if;
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false);
end $$;
-- A booked education source must never become a second third-party memo claim.
create function public.finova_education_guard_third_party() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.transaction_id is not null and new.reversed_at is null and
 (exists(select 1 from public.finova_education_invoices x where x.user_id=new.user_id and x.tx_id=new.transaction_id)
 or exists(select 1 from public.finova_education_receipts x where x.user_id=new.user_id and x.tx_id=new.transaction_id))
 then raise exception 'Source already linked to education reimbursement';end if;
 return new;
end $$;
create trigger finova_education_guard_third_party before insert or update on public.third_party_reimbursement_claims for each row execute function public.finova_education_guard_third_party();
revoke all on function public.finova_education_guard_third_party() from public,anon,authenticated,service_role;
-- Owner-attested service period is separate from the original cash posting date.
-- A prepayment may belong to the next salary cycle without moving cash twice.
create table public.finova_education_service_periods(
 user_id uuid not null references auth.users(id), invoice_id uuid not null references public.finova_education_invoices(id),
 service_start date not null, service_end date not null, evidence_hash text not null check(evidence_hash~'^[a-f0-9]{64}$'),
 reviewed_at timestamptz not null default now(), primary key(user_id,invoice_id),unique(user_id,evidence_hash),
 check(service_start<=service_end and service_end-service_start<=366)
);
alter table public.finova_education_service_periods enable row level security;
revoke all on public.finova_education_service_periods from public,anon,authenticated,service_role;
create function public.record_my_education_service_period(p_invoice uuid,p_start date,p_end date,p_proof text,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();i public.finova_education_invoices%rowtype;prev public.finova_education_service_periods%rowtype;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true or p_start is null or p_end is null or p_start>p_end or p_end-p_start>366 or p_proof is null or p_proof!~'^[a-f0-9]{64}$' then raise exception 'Exact explicitly confirmed education service period required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));select * into i from public.finova_education_invoices x where x.id=p_invoice and x.user_id=u for update;
 if not found or not public.finova_education_book_row(u,i.tx_id,i.paid_minor,i.posted_on,'invoice') then raise exception 'Missing or stale original education payment';end if;
 select * into prev from public.finova_education_service_periods x where x.user_id=u and x.invoice_id=p_invoice;
 if found then if prev.service_start=p_start and prev.service_end=p_end and prev.evidence_hash=p_proof then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;raise exception 'Service period already reviewed; changed evidence requires separate correction';end if;
 if exists(select 1 from public.finova_education_invoices x where x.user_id=u and x.source_hash=p_proof) or exists(select 1 from public.finova_education_receipts x where x.user_id=u and (x.source_hash=p_proof or x.excess_proof_hash=p_proof)) or exists(select 1 from public.finova_education_allocations x where x.user_id=u and x.proof_hash=p_proof) then raise exception 'Independent service-period evidence required';end if;
 insert into public.finova_education_service_periods(user_id,invoice_id,service_start,service_end,evidence_hash) values(u,p_invoice,p_start,p_end,p_proof);
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false);
end$$;
revoke all on function public.record_my_education_service_period(uuid,date,date,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.record_my_education_service_period(uuid,date,date,text,boolean) to authenticated;
create function public.read_my_education_reimbursement_evidence() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 if exists(select 1 from public.finova_education_invoices i where i.user_id=u and not public.finova_education_book_row(u,i.tx_id,i.paid_minor,i.posted_on,'invoice'))
 or exists(select 1 from public.finova_education_receipts r where r.user_id=u and not public.finova_education_book_row(u,r.tx_id,r.received_minor,r.posted_on,'receipt')) then
 return jsonb_build_object('status','held','reason','source_changed','invoices','[]'::jsonb,'receipts','[]'::jsonb,'new_cash_posting',false);end if;
 return jsonb_build_object('status','reviewed_linkage','new_cash_posting',false,
 'invoices',(select coalesce(jsonb_agg(jsonb_build_object('id',i.id,'sourceId',i.source_hash,'postedOn',i.posted_on,'paidMinor',i.paid_minor,'eligibleMinor',i.eligible_minor,'reviewOn',i.review_on,'servicePeriodStart',sp.service_start,'servicePeriodEnd',sp.service_end,'servicePeriodProofId',sp.evidence_hash) order by i.posted_on,i.id),'[]'::jsonb) from public.finova_education_invoices i left join public.finova_education_service_periods sp on sp.user_id=i.user_id and sp.invoice_id=i.id where i.user_id=u),
 'receipts',(select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'sourceId',r.source_hash,'postedOn',r.posted_on,'receivedMinor',r.received_minor,'confirmedExcessMinor',r.confirmed_excess_minor,'excessProofId',r.excess_proof_hash,'allocations',(select coalesce(jsonb_agg(jsonb_build_object('invoiceId',a.invoice_id,'minor',a.amount_minor,'proofId',a.proof_hash) order by a.invoice_id,a.proof_hash),'[]'::jsonb) from public.finova_education_allocations a where a.user_id=u and a.receipt_id=r.id)) order by r.posted_on,r.id),'[]'::jsonb) from public.finova_education_receipts r where r.user_id=u));
end $$;
revoke all on function public.record_my_education_invoice(uuid,uuid,text,bigint,bigint,date,date,boolean),public.record_my_education_receipt(uuid,uuid,text,bigint,date,jsonb,bigint,text,boolean),public.read_my_education_reimbursement_evidence(),public.followup_my_education_receipt(uuid,uuid,jsonb,bigint,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.record_my_education_invoice(uuid,uuid,text,bigint,bigint,date,date,boolean),public.record_my_education_receipt(uuid,uuid,text,bigint,date,jsonb,bigint,text,boolean),public.read_my_education_reimbursement_evidence(),public.followup_my_education_receipt(uuid,uuid,jsonb,bigint,text,boolean) to authenticated;
commit;
