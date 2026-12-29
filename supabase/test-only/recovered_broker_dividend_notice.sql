-- TEST ONLY: owner-sent broker dividend receipt notifications. Observation only, never ledger posting.
-- Notification timing is not issuer settlement time. Prior native amount display overlap is a candidate, not identity.
begin;
create table public.recovered_broker_dividend_notice_reviews(
 id uuid primary key, user_id uuid not null references auth.users(id), account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id), intake_actor uuid not null references auth.users(id),
 document_sha256 text not null check(document_sha256~'^[a-f0-9]{64}$'), plan jsonb not null, result jsonb not null,
 digest text not null unique check(digest~'^[a-f0-9]{64}$'), created_at timestamptz not null default now(),
 unique(user_id,account_id,document_sha256),check(user_id<>intake_actor));
create table public.recovered_broker_dividend_notice_confirmations(
 review_id uuid primary key references public.recovered_broker_dividend_notice_reviews(id),reviewer_actor uuid not null references auth.users(id),
 digest text not null, reviewed_at timestamptz not null default now());
alter table public.recovered_broker_dividend_notice_reviews enable row level security;
alter table public.recovered_broker_dividend_notice_confirmations enable row level security;
revoke all on public.recovered_broker_dividend_notice_reviews,public.recovered_broker_dividend_notice_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_broker_dividend_notice before update or delete on public.recovered_broker_dividend_notice_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_broker_dividend_notice_confirmation before update or delete on public.recovered_broker_dividend_notice_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();

create function public.project_recovered_broker_dividend_notice(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare a record;h record;r jsonb;oid uuid;pid uuid;amt numeric;total numeric:=0;seq int:=0;sym text;seen text[]:='{}';outrows jsonb:='[]';candidates jsonb;obs_date date;prior_cutoff date;native_count int;book_count int;
begin
 if u is null or jsonb_typeof(p)<>'object' or p-array['scope','account_id','portfolio_id','document_sha256','owner_message_id','observation_date','prior_source_cutoff','notices']<>'{}'::jsonb
 or p->>'scope' is distinct from 'owner_sent_dividend_notifications_not_settlement' or coalesce(p->>'document_sha256','')!~'^[0-9a-f]{64}$'
 or coalesce(p->>'owner_message_id','')='' or coalesce(p->>'observation_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(p->>'prior_source_cutoff','')!~'^\d{4}-\d{2}-\d{2}$'
 or jsonb_typeof(p->'notices') is distinct from 'array' or jsonb_array_length(p->'notices') not between 1 and 100 then raise exception 'Exact source notice plan required';end if;
 oid:=(p->>'account_id')::uuid;pid:=(p->>'portfolio_id')::uuid;obs_date:=(p->>'observation_date')::date;prior_cutoff:=(p->>'prior_source_cutoff')::date;
 if obs_date<=prior_cutoff then raise exception 'Notification observation after prior source cutoff required';end if;
 select ac.id,ac.name into a from public.accounts ac join public.investment_portfolios ip on ip.account_id=ac.id and ip.id=pid and ip.user_id=u where ac.id=oid and ac.user_id=u and ac.type='Investment' and ac.currency='SAR' and nullif(trim(coalesce(ac.owner,'')),'') is null and nullif(trim(coalesce(ip.owner,'')),'') is null;
 if not found then raise exception 'Owned native broker account required';end if;
 select count(*) into book_count from public.investment_transactions t where t.user_id=u and t.account_id=oid and t.portfolio_id=pid and t.type='dividend' and t.date<=prior_cutoff::text;
 select count(distinct f.legacy_transaction_id) into native_count from public.verified_native_nontrade_facts f join public.verified_native_nontrade_batches b on b.id=f.batch_id join public.investment_transactions t on t.id=f.legacy_transaction_id and t.account_id=f.account_id and t.portfolio_id=f.portfolio_id and t.user_id=f.user_id and t.type='dividend'
 where f.user_id=u and f.account_id=oid and f.portfolio_id=pid and f.kind='dividend_receipt' and (f.fact->>'source_date')::date<=prior_cutoff and not exists(select 1 from public.verified_native_nontrade_revocations z where z.batch_id=b.id);
 for r in select value from jsonb_array_elements(p->'notices') loop
  seq:=seq+1;sym:=r->>'symbol';
  if jsonb_typeof(r) is distinct from 'object' or r-array['ordinal','symbol','display_amount_sar','relative_notice_text']<>'{}'::jsonb or coalesce(r->>'ordinal','')<>seq::text or coalesce(sym,'')!~'^[A-Z0-9.\-]{1,20}$' or sym=any(seen)
  or jsonb_typeof(r->'display_amount_sar') is distinct from 'string' or coalesce(r->>'display_amount_sar','')!~'^[0-9]{1,12}[.][0-9]{2}$' or (r->>'display_amount_sar')::numeric<=0 or coalesce(r->>'relative_notice_text','')!~'^[0-9]{1,4}[mh] ago$' then raise exception 'Distinct source notice and displayed native amount required';end if;
  seen:=array_append(seen,sym);amt:=(r->>'display_amount_sar')::numeric;total:=total+amt;
  select h0.quantity::text quantity into h from public.holdings h0 where h0.user_id=u and h0.portfolio_id=pid and h0.symbol=sym and h0.quantity>0;
  if not found then raise exception 'Existing held symbol required';end if;
  -- Compare exact source receipts by display overlap only. No claim that prior source used truncation or rounding.
  select coalesce(jsonb_agg(jsonb_build_object('source_date',z.source_date,'exact_native_sar',z.exact_amount,'legacy_id',z.legacy_id,'source_hash',z.source_hash) order by z.source_date,z.legacy_id),'[]'::jsonb) into candidates from (
  select distinct f.fact->>'source_date' source_date,f.fact->>'source_receipt_sar' exact_amount,f.legacy_transaction_id legacy_id,f.source_hash
  from public.verified_native_nontrade_facts f join public.verified_native_nontrade_batches b on b.id=f.batch_id join public.investment_transactions t on t.id=f.legacy_transaction_id and t.user_id=f.user_id and t.account_id=f.account_id and t.portfolio_id=f.portfolio_id and t.type='dividend' and t.symbol=sym
  where f.user_id=u and f.account_id=oid and f.portfolio_id=pid and f.kind='dividend_receipt' and f.fact->>'symbol'=sym and (f.fact->>'source_date')::date<=prior_cutoff
  and abs((f.fact->>'source_receipt_sar')::numeric-amt)<0.01 and not exists(select 1 from public.verified_native_nontrade_revocations v where v.batch_id=b.id))z;
  outrows:=outrows||jsonb_build_array(r||jsonb_build_object('book_quantity_at_review',h.quantity,'prior_display_overlap_candidates',candidates,
    'settlement_identity','unconfirmed','new_receipt_confirmed',false,'financial_posting',false));
 end loop;
 return jsonb_build_object('status','reviewed_owner_dividend_notice_only','account_id',oid,'account_name',a.name,'observation_date',obs_date,'prior_source_cutoff',prior_cutoff,
 'notice_count',seq,'display_total_sar',total::text,'notices',outrows,'historical_book_dividends_through_cutoff',book_count,'historical_native_members_through_cutoff',native_count,
 'historical_coverage_complete',book_count=native_count,'cash_posted',false,'capital_changed',false,'historical_roi_changed',false,'settlement_dates_inferred',false);
end;$$;
revoke all on function public.project_recovered_broker_dividend_notice(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_broker_dividend_notice(p_id uuid,p_owner uuid,p_plan jsonb,p_original bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;d text;prior public.recovered_broker_dividend_notice_reviews%rowtype;
begin
 if actor is null or actor=p_owner or p_original is null or encode(sha256(p_original),'hex') is distinct from p_plan->>'document_sha256' then raise exception 'Original notice image bytes and independent custody required';end if;
 r:=public.project_recovered_broker_dividend_notice(p_owner,p_plan);
 d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,r)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_plan->>'account_id'),257001));
 select * into prior from public.recovered_broker_dividend_notice_reviews where id=p_id or (user_id=p_owner and account_id=(p_plan->>'account_id')::uuid and document_sha256=p_plan->>'document_sha256');
 if found then if prior.id=p_id and prior.intake_actor=actor and prior.digest=d then return d;end if;raise exception 'Conflicting existing source notice';end if;
 if exists(select 1 from public.recovered_broker_dividend_notice_reviews v where v.user_id=p_owner and v.account_id=(p_plan->>'account_id')::uuid and v.plan->>'owner_message_id'=p_plan->>'owner_message_id') then raise exception 'Duplicate owner notice message';end if;
 insert into public.recovered_broker_dividend_notice_reviews(id,user_id,account_id,portfolio_id,intake_actor,document_sha256,plan,result,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,(p_plan->>'portfolio_id')::uuid,actor,p_plan->>'document_sha256',p_plan,r,d);return d;
end;$$;
revoke all on function public.retain_recovered_broker_dividend_notice(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_broker_dividend_notice(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_broker_dividend_notice(p_id uuid,p_digest text,p_original bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();v public.recovered_broker_dividend_notice_reviews%rowtype;prior public.recovered_broker_dividend_notice_confirmations%rowtype;
begin
 select * into v from public.recovered_broker_dividend_notice_reviews where id=p_id for update;
 if not found or actor is null or actor in(v.intake_actor,v.user_id) or p_digest is distinct from v.digest or p_original is null or encode(sha256(p_original),'hex') is distinct from v.document_sha256 or public.project_recovered_broker_dividend_notice(v.user_id,v.plan) is distinct from v.result then raise exception 'Independent same-image confirmation and exact review scope required';end if;
 select * into prior from public.recovered_broker_dividend_notice_confirmations where review_id=p_id;
 if found then if prior.reviewer_actor=actor and prior.digest=v.digest then return v.result;end if;raise exception 'Conflicting exact source confirmation';end if;
 insert into public.recovered_broker_dividend_notice_confirmations(review_id,reviewer_actor,digest) values(p_id,actor,v.digest);return v.result;
end;$$;
revoke all on function public.confirm_recovered_broker_dividend_notice(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_broker_dividend_notice(uuid,text,bytea) to finova_source_reviewer;
create function public.read_my_recovered_broker_dividend_notices() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();v public.recovered_broker_dividend_notice_reviews%rowtype;r jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner-only notice review required';end if;
 for v in select s.* from public.recovered_broker_dividend_notice_reviews s join public.recovered_broker_dividend_notice_confirmations c on c.review_id=s.id and c.digest=s.digest and c.reviewer_actor not in(s.intake_actor,s.user_id) where s.user_id=u order by s.created_at desc loop
  if not exists(select 1 from public.accounts a where a.id=v.account_id and a.user_id=u) then continue;end if;
  r:=r||jsonb_build_array(v.result||jsonb_build_object('observation_id',v.id,'historical_review_only',true));
 end loop;return r;
end;$$;
revoke all on function public.read_my_recovered_broker_dividend_notices() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_broker_dividend_notices() to authenticated;
commit;

