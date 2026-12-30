-- One already-posted bank/card movement can settle multiple verified BNPL plans.
-- No financial transaction or account balance is created or modified by this module.
create table public.bnpl_group_settlements (
 id uuid primary key,
 user_id uuid not null,
 provider text not null check (provider in ('TAMARA','TABBY','OTHER')),
 currency text not null check (currency in ('SAR','USD')),
 kind text not null check (kind in ('payment','refund_cash','payment_reversal','cash_refund_reversal')),
 amount_minor bigint not null check (amount_minor>0),
 financial_transaction_id uuid not null unique references public.transactions(id),
 financial_transaction_before jsonb not null,
 provider_reference text not null,
 source_sha text not null check (source_sha~'^[0-9a-f]{64}$'),
 event_date date not null,
 prior_group_id uuid unique references public.bnpl_group_settlements(id),
 request jsonb not null,
 created_at timestamptz not null default now(),
 unique(user_id,provider,provider_reference,kind),
 unique(user_id,source_sha,provider_reference)
);
create index bnpl_group_settlements_user_idx on public.bnpl_group_settlements(user_id,created_at);
alter table public.bnpl_lifecycle_events add column group_id uuid references public.bnpl_group_settlements(id);
create index bnpl_lifecycle_events_group_idx on public.bnpl_lifecycle_events(group_id) where group_id is not null;
alter table public.bnpl_group_settlements enable row level security;
revoke all on public.bnpl_group_settlements from public,anon,authenticated,service_role;
create trigger immutable_bnpl_group_settlements before update or delete on public.bnpl_group_settlements for each row execute function public.deny_exact_execution_evidence_mutation();

-- Preserve the existing individual-receipt rule. Group events are immutable and
-- cannot be reversed through the single-plan noncash reversal path.
create function public.guard_bnpl_group_event() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.financial_transaction_id is not null then
  perform 1 from public.transactions where id=new.financial_transaction_id for update;
  if exists(select 1 from public.bnpl_group_settlements where financial_transaction_id=new.financial_transaction_id) then raise exception 'Financial source already linked to a grouped settlement';end if;
 end if;
 if new.group_id is not null then
  if new.financial_transaction_id is not null or not exists(select 1 from public.bnpl_group_settlements g where g.id=new.group_id and g.user_id=new.user_id and new.kind='group_'||g.kind) then raise exception 'Invalid grouped lifecycle member';end if;
 elsif new.kind like 'group_%' then raise exception 'Grouped event must have a grouped receipt';
 elsif new.prior_event_id is not null and exists(select 1 from public.bnpl_lifecycle_events e where e.id=new.prior_event_id and e.group_id is not null) then raise exception 'Use grouped reversal for this receipt';
 end if;
 return new;
end$$;
revoke all on function public.guard_bnpl_group_event() from public,anon,authenticated,service_role;
create trigger guard_bnpl_group_event before insert on public.bnpl_lifecycle_events for each row execute function public.guard_bnpl_group_event();
create function public.guard_bnpl_group_financial_source() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.bnpl_group_settlements where financial_transaction_id=old.id) then raise exception 'Grouped BNPL source transaction must be preserved; record actual opposite posting';end if;
 if TG_OP='DELETE' then return old;end if;return new;
end$$;
revoke all on function public.guard_bnpl_group_financial_source() from public,anon,authenticated,service_role;
create trigger guard_bnpl_group_financial_source before update or delete on public.transactions for each row execute function public.guard_bnpl_group_financial_source();

create function public.apply_bnpl_group_settlement(p_id uuid,p_req jsonb) returns uuid language plpgsql security definer set search_path='' as $$
<<settle>>
declare
 u uuid:=public.bnpl_admin();g public.bnpl_group_settlements%rowtype;oldg public.bnpl_group_settlements%rowtype;
 kind text:=p_req->>'kind';provider text:=p_req->>'provider';ref text:=trim(p_req->>'provider_reference');sha text:=p_req->>'source_sha';
 event_date date;tx uuid;currency text;txrow jsonb;amount bigint;expected_sign int;is_reversal boolean;
 m jsonb;x jsonb;v jsonb;idx int;plan uuid;a public.bnpl_lifecycle_plans%rowtype;st public.bnpl_lifecycle_states%rowtype;
 origin public.bnpl_lifecycle_events%rowtype;origin_id uuid;before_state jsonb;after_state jsonb;s jsonb;wallet bigint;pending bigint;cases jsonb;case_id text;case_pending bigint;
 alloc bigint;member_amount bigint;remaining bigint;total bigint:=0;ord int;seen text[];seen_ord integer[]:='{}';n int;
begin
 if p_id is null or jsonb_typeof(p_req)<>'object' or p_req->>'confirmed' is distinct from 'true' or kind not in ('payment','refund_cash','payment_reversal','cash_refund_reversal') or provider not in ('TAMARA','TABBY','OTHER') or coalesce(ref,'')='' or length(ref)>200 or coalesce(sha,'')!~'^[0-9a-f]{64}$' or coalesce(p_req->>'event_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(p_req->>'amount_minor','')!~'^[1-9][0-9]{0,11}$' or jsonb_typeof(p_req->'members') is distinct from 'array' or jsonb_array_length(p_req->'members') not between 2 and 48 or p_req->>'financial_transaction_id' is null then raise exception 'Exact grouped settlement, distinct plans and confirmed provider evidence required';end if;
 event_date:=(p_req->>'event_date')::date;if event_date>current_date then raise exception 'Future settlement cannot be recorded';end if;
 amount:=(p_req->>'amount_minor')::bigint;tx:=(p_req->>'financial_transaction_id')::uuid;
 is_reversal:=kind in ('payment_reversal','cash_refund_reversal');
 expected_sign:=case when kind in('payment','cash_refund_reversal') then -1 else 1 end;
 select to_jsonb(t),coalesce(ac.currency,'SAR') into txrow,currency from public.transactions t join public.accounts ac on ac.id=t."accountId" and ac.user_id=t.user_id where t.id=tx and t.user_id=u and t.status='Approved' and ac.type in('Checking','Savings','Cash','Credit') for update of t;
 if txrow is null or currency not in ('SAR','USD') or (txrow->>'amount')::numeric*100<>amount*expected_sign or (txrow->>'date')::date<>event_date or coalesce(txrow->>'transferGroupId',txrow->>'transfer_group_id') is not null or coalesce(txrow->>'recurringId',txrow->>'recurring_id') is not null or txrow->>'reconciliation_adjustment_id' is not null or coalesce(txrow->>'note','') ilike '%[InstallmentPayment:%' or lower(coalesce(txrow->>'category','')) in('source movement (classification held)','third-party outlay','third-party reimbursement','reconciliation adjustment') or (expected_sign=-1 and txrow->>'type'<>'expense') or (expected_sign=1 and txrow->>'type'<>'income') then raise exception 'Exact already-posted account transaction, date, amount, sign and currency required';end if;
 if expected_sign=1 and lower(coalesce(txrow->>'category','')||' '||coalesce(txrow->>'description','')) !~ '(refund|reimburse|استرداد|إرجاع|رد مبلغ|reversal|عكس)' then raise exception 'Positive settlement must already have explicit refund or reversal meaning';end if;
 if kind='payment' and lower(coalesce(txrow->>'category','')||' '||coalesce(txrow->>'description','')) !~ '(tamara|tabby|تمارا|تابي|installment|قسط|أقساط)' then raise exception 'Exact installment payment transaction required';end if;
 select * into g from public.bnpl_group_settlements where id=p_id or financial_transaction_id=tx or (user_id=u and bnpl_group_settlements.provider=settle.provider and provider_reference=ref and bnpl_group_settlements.kind=settle.kind);
 if found then if g.id=p_id and g.user_id=u and g.request=p_req and g.financial_transaction_before=txrow then return p_id;end if;raise exception 'Grouped receipt already linked or conflicting retry';end if;
 if exists(select 1 from public.bnpl_lifecycle_events where financial_transaction_id=tx) then raise exception 'Financial transaction already linked to an individual settlement';end if;
 if is_reversal then
  select * into oldg from public.bnpl_group_settlements where id=(p_req->>'prior_group_id')::uuid and user_id=u for update;
  if not found or oldg.provider<>provider or oldg.currency<>currency or oldg.amount_minor<>amount or (kind='payment_reversal' and oldg.kind<>'payment') or (kind='cash_refund_reversal' and oldg.kind<>'refund_cash') or exists(select 1 from public.bnpl_group_settlements where prior_group_id=oldg.id) then raise exception 'Exact unreversed original grouped settlement required';end if;
 elsif p_req->>'prior_group_id' is not null then raise exception 'Prior receipt required only for reversal';end if;
 select count(distinct value->>'plan_id') into n from jsonb_array_elements(p_req->'members');if n<>jsonb_array_length(p_req->'members') then raise exception 'Each plan must occur exactly once';end if;
 if is_reversal and n<>(select count(*) from public.bnpl_lifecycle_events where group_id=oldg.id) then raise exception 'All original group members required for exact reversal';end if;
 insert into public.bnpl_group_settlements(id,user_id,provider,currency,kind,amount_minor,financial_transaction_id,financial_transaction_before,provider_reference,source_sha,event_date,prior_group_id,request) values(p_id,u,provider,currency,kind,amount,tx,txrow,ref,sha,event_date,case when is_reversal then oldg.id else null end,p_req);
 -- Consistent plan lock order; one failing member rolls back the receipt and every other member.
 for m in select value from jsonb_array_elements(p_req->'members') order by value->>'plan_id' loop
  if coalesce(m->>'version','')!~'^[0-9]{1,12}$' or coalesce(m->>'source_occurrence','')!~'^[1-9][0-9]{0,8}$' then raise exception 'Current plan version and distinct provider receipt occurrence required';end if;
  plan:=(m->>'plan_id')::uuid;ord:=(m->>'source_occurrence')::int;if ord=any(seen_ord) then raise exception 'Duplicate source occurrence';end if;seen_ord:=array_append(seen_ord,ord);
  select * into a from public.bnpl_lifecycle_plans where plan_id=plan and user_id=u;if not found or a.provider<>provider or a.currency<>currency then raise exception 'Every group member must be an owned plan of the same provider and currency';end if;
  select * into st from public.bnpl_lifecycle_states where plan_id=plan for update;if not found or st.version<>(m->>'version')::bigint then raise exception 'Lifecycle state changed; reload';end if;
  perform public.bnpl_assert_cache(plan);before_state:=to_jsonb(st);s:=st.schedule;wallet:=st.wallet_minor;pending:=st.pending_refund_minor;cases:=st.refund_cases;member_amount:=0;origin_id:=null;seen:='{}';
  if kind='payment' then
   if jsonb_typeof(m->'allocations') is distinct from 'array' or jsonb_array_length(m->'allocations')<1 then raise exception 'Explicit payment installment allocations required';end if;
   for x in select value from jsonb_array_elements(m->'allocations') loop
    if coalesce(x->>'id','')='' or x->>'id'=any(seen) or coalesce(x->>'minor','')!~'^[1-9][0-9]{0,11}$' then raise exception 'Distinct exact positive installment allocations required';end if;seen:=array_append(seen,x->>'id');
    select value,(ordinality-1)::int into v,idx from jsonb_array_elements(s) with ordinality where value->>'id'=x->>'id';if v is null then raise exception 'Unknown member installment';end if;
    alloc:=(x->>'minor')::bigint;remaining:=(v->>'remaining_minor')::bigint;if alloc>remaining then raise exception 'Allocation exceeds outstanding';end if;remaining:=remaining-alloc;member_amount:=member_amount+alloc;
    v:=v||jsonb_build_object('remaining_minor',remaining::text,'status',case when remaining=0 then 'PAID' else 'SCHEDULED' end,'paid_at',case when remaining=0 then event_date::text||'T00:00:00Z' else null end);s:=jsonb_set(s,array[idx::text],v);
   end loop;
  elsif kind='refund_cash' then
   case_id:=trim(m->>'refund_case_reference');if coalesce(case_id,'')='' or length(case_id)>200 or coalesce(m->>'amount_minor','')!~'^[1-9][0-9]{0,11}$' then raise exception 'Exact member refund amount and case required';end if;
   member_amount:=(m->>'amount_minor')::bigint;case_pending:=coalesce((cases->>case_id)::bigint,0);if member_amount>case_pending then raise exception 'Cash refund exceeds its own pending case';end if;pending:=pending-member_amount;cases:=jsonb_set(cases,array[case_id],to_jsonb(case_pending-member_amount));
  else
   select * into origin from public.bnpl_lifecycle_events where group_id=oldg.id and plan_id=plan and user_id=u;
   if not found or origin.after_state is distinct from before_state or exists(select 1 from public.bnpl_lifecycle_events where prior_event_id=origin.id) then raise exception 'Only unchanged latest grouped source members may be reversed';end if;
   member_amount:=origin.amount_minor;origin_id:=origin.id;s:=origin.before_state->'schedule';wallet:=(origin.before_state->>'wallet_minor')::bigint;pending:=(origin.before_state->>'pending_refund_minor')::bigint;cases:=origin.before_state->'refund_cases';
  end if;
  if member_amount<=0 or pending<0 or pending<>coalesce((select sum(value::bigint) from jsonb_each_text(cases)),0) or exists(select 1 from jsonb_each_text(cases) where value::bigint<0) then raise exception 'Invalid grouped member totals';end if;
  total:=total+member_amount;
  update public.bnpl_lifecycle_states set schedule=s,wallet_minor=wallet,pending_refund_minor=pending,refund_cases=cases,version=version+1 where plan_id=plan;
  perform public.bnpl_sync_cache(plan,s);perform public.bnpl_assert_cache(plan);after_state:=public.bnpl_state(plan);
  insert into public.bnpl_lifecycle_events(id,plan_id,user_id,provider_reference,source_sha,source_occurrence,kind,amount_minor,prior_event_id,request,before_state,after_state,group_id) values(gen_random_uuid(),plan,u,ref,sha,ord,'group_'||kind,member_amount,origin_id,m||jsonb_build_object('event_date',event_date,'group_id',p_id),before_state,after_state,p_id);
 end loop;
 if total<>amount then raise exception 'Grouped allocations must exactly equal the single posted transaction';end if;
 return p_id;
end$$;
revoke all on function public.apply_bnpl_group_settlement(uuid,jsonb) from public,anon,service_role;
grant execute on function public.apply_bnpl_group_settlement(uuid,jsonb) to authenticated;

create function public.read_my_bnpl_group_settlements() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();r jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then return '[]'::jsonb;end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',g.id,'provider',g.provider,'currency',g.currency,'kind',g.kind,'amount_minor',g.amount_minor::text,'financial_transaction_id',g.financial_transaction_id,'provider_reference',g.provider_reference,'event_date',g.event_date,'prior_group_id',g.prior_group_id,'reversed',exists(select 1 from public.bnpl_group_settlements q where q.prior_group_id=g.id),'source_valid',to_jsonb(t)=g.financial_transaction_before,'members',(select coalesce(jsonb_agg(jsonb_build_object('plan_id',e.plan_id,'amount_minor',e.amount_minor::text,'source_occurrence',e.source_occurrence,'event_id',e.id) order by e.plan_id),'[]') from public.bnpl_lifecycle_events e where e.group_id=g.id)) order by g.created_at,g.id),'[]') into r from public.bnpl_group_settlements g left join public.transactions t on t.id=g.financial_transaction_id where g.user_id=u;
 return r;
end$$;
revoke all on function public.read_my_bnpl_group_settlements() from public,anon,service_role;
grant execute on function public.read_my_bnpl_group_settlements() to authenticated;
