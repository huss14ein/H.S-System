-- TEST ONLY: resolve an independently reviewed broker notification from the owner's exact reply.
-- Native receipt fact is recorded exactly once, with explicit observation date, no settlement date,
-- no ledger cash, no new capital and no revaluation of previous historical cutoff.
begin;
create table public.recovered_broker_dividend_notice_resolutions(
 id uuid primary key,review_id uuid not null unique references public.recovered_broker_dividend_notice_reviews(id),
 user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),owner_message_id text not null,
 owner_message_sha256 text not null check(owner_message_sha256~'^[0-9a-f]{64}$'),plan jsonb not null,result jsonb not null,
 digest text not null unique check(digest~'^[0-9a-f]{64}$'),created_at timestamptz not null default now(),unique(user_id,owner_message_id),check(user_id<>intake_actor));
create table public.recovered_broker_dividend_notice_resolution_confirmations(
 resolution_id uuid primary key references public.recovered_broker_dividend_notice_resolutions(id),
 reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_broker_observed_native_dividend_receipts(
 resolution_id uuid not null references public.recovered_broker_dividend_notice_resolutions(id),review_id uuid not null references public.recovered_broker_dividend_notice_reviews(id),
 user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 ordinal integer not null check(ordinal>0),source_identity text not null unique check(source_identity~'^[a-f0-9]{64}$'),symbol text not null,
 observed_date date not null,amount_sar numeric not null check(amount_sar>0 and amount_sar=trunc(amount_sar,2)),
 state text not null check(state='owner_confirmed_receipt_ledger_posting_held'),
 primary key(review_id,ordinal),unique(user_id,account_id,portfolio_id,symbol,observed_date,amount_sar));
do $$declare t text;begin foreach t in array array['recovered_broker_dividend_notice_resolutions','recovered_broker_dividend_notice_resolution_confirmations','recovered_broker_observed_native_dividend_receipts'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_notice_resolution before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);
end loop;end$$;
create function public.project_recovered_broker_notice_resolution(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v public.recovered_broker_dividend_notice_reviews%rowtype;oldmark record;r jsonb;n jsonb;c jsonb;s text;seq int:=0;n_new int:=0;n_same int:=0;new_total numeric:=0;amt numeric;outrows jsonb:='[]';cand jsonb;seen int[]:='{}';source_id text;
begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['scope','notice_review_id','owner_message_id','owner_message_sha256','owner_reply_to_message_id','owner_confirmed_at','prior_mark_id','decisions']<>'{}'::jsonb
 or p->>'scope' is distinct from 'owner_confirmed_notice_identity_not_settlement_or_current_cash' or coalesce(p->>'owner_message_id','')='' or coalesce(p->>'owner_reply_to_message_id','')=''
 or coalesce(p->>'owner_message_sha256','')!~'^[0-9a-f]{64}$' or coalesce(p->>'owner_confirmed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?[+\-]\d{2}:\d{2}$' or jsonb_typeof(p->'decisions') is distinct from 'array' then raise exception 'Exact owner reply and full notice resolution required';end if;
 select a.* into v from public.recovered_broker_dividend_notice_reviews a join public.recovered_broker_dividend_notice_confirmations b on b.review_id=a.id and b.digest=a.digest and b.reviewer_actor not in(a.intake_actor,a.user_id) where a.id=(p->>'notice_review_id')::uuid and a.user_id=u;
 if not found or jsonb_array_length(p->'decisions')<>jsonb_array_length(v.result->'notices') or timezone('Asia/Riyadh',(p->>'owner_confirmed_at')::timestamptz)::date<(v.result->>'observation_date')::date then raise exception 'Prior independent notice review and all distinct decisions required';end if;
 select m.id,m.as_of_date,m.broker_cash,m.equities_value,m.net_capital,m.gain_loss,m.mark_hash into oldmark from public.broker_statement_snapshots m where m.id=(p->>'prior_mark_id')::uuid and m.user_id=u and m.account_id=v.account_id and m.portfolio_id=v.portfolio_id and m.currency='SAR' and m.as_of_date<(v.result->>'observation_date')::date and not exists(select 1 from public.broker_statement_snapshots z where z.supersedes_id=m.id);
 if not found then raise exception 'Independent historical dated broker mark required';end if;
 for r in select value from jsonb_array_elements(p->'decisions') loop
  seq:=seq+1;s:=r->>'decision';
  if jsonb_typeof(r) is distinct from 'object' or r-array['ordinal','decision','prior_source_hash']<>'{}'::jsonb or coalesce(r->>'ordinal','')<>seq::text or s not in('same_existing_native_receipt','new_native_receipt_owner_confirmed') then raise exception 'Distinct reviewed notice decision required';end if;
  n:=v.result->'notices'->(seq-1);if n->>'ordinal'<>seq::text then raise exception 'Original notice ordinal differs';end if;
  amt:=(n->>'display_amount_sar')::numeric;
  if s='same_existing_native_receipt' then
   if coalesce(r->>'prior_source_hash','')!~'^[0-9a-f]{64}$' then raise exception 'Exact previously reviewed source identity required';end if;
   select value into cand from jsonb_array_elements(n->'prior_display_overlap_candidates') where value->>'source_hash'=r->>'prior_source_hash';
   if not found or not exists(select 1 from public.verified_native_nontrade_facts f join public.investment_transactions t on t.id=f.legacy_transaction_id and t.type='dividend' and t.symbol=n->>'symbol' where f.user_id=u and f.account_id=v.account_id and f.portfolio_id=v.portfolio_id and f.kind='dividend_receipt' and f.source_hash=cand->>'source_hash' and f.legacy_transaction_id=(cand->>'legacy_id')::uuid and f.fact->>'source_receipt_sar'=cand->>'exact_native_sar' and not exists(select 1 from public.verified_native_nontrade_revocations z where z.batch_id=f.batch_id)) then raise exception 'Reviewed historical dividend source identity differs';end if;
   n_same:=n_same+1;outrows:=outrows||jsonb_build_array(jsonb_build_object('ordinal',seq,'symbol',n->>'symbol','decision',s,'display_amount_sar',n->>'display_amount_sar','prior_exact_native_sar',cand->>'exact_native_sar','prior_source_date',cand->>'source_date','prior_source_hash',cand->>'source_hash','incremental_native_receipt_sar','0.00','financial_posting',false));
  else
   if r ? 'prior_source_hash' then raise exception 'New receipt must not duplicate historical source';end if;
   -- Owner confirms new native receipt. Actual issuer settlement date, tax, gross and current cash remain unknown.
   source_id:=encode(sha256(convert_to(v.document_sha256||':'||seq::text,'UTF8')),'hex');
   n_new:=n_new+1;new_total:=new_total+amt;
   outrows:=outrows||jsonb_build_array(jsonb_build_object('ordinal',seq,'symbol',n->>'symbol','decision',s,'display_amount_sar',n->>'display_amount_sar','source_identity',source_id,'incremental_native_receipt_sar',amt::text,'observed_date',v.result->>'observation_date','settlement_date_known',false,'financial_posting',false));
  end if;
 end loop;
 return jsonb_build_object('status','owner_confirmed_native_receipt_source_resolved','notice_review_id',v.id,'account_id',v.account_id,'portfolio_id',v.portfolio_id,'observation_date',v.result->>'observation_date','decisions',outrows,
 'new_receipt_count',n_new,'same_receipt_count',n_same,'incremental_native_receipts_sar',new_total::text,
 'historical_mark_id',oldmark.id,'historical_as_of_date',oldmark.as_of_date,'historical_broker_cash_sar',oldmark.broker_cash::text,'historical_equities_sar',oldmark.equities_value::text,'historical_net_capital_sar',oldmark.net_capital::text,'historical_gain_sar',oldmark.gain_loss::text,
 'conditional_cash_if_no_other_movements_sar',(oldmark.broker_cash+new_total)::text,'current_cash_confirmed',false,'cash_posted',false,'capital_changed',false,'historical_roi_changed',false,'settlement_dates_inferred',false);
end;$$;
revoke all on function public.project_recovered_broker_notice_resolution(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_broker_notice_resolution(p_id uuid,p_owner uuid,p_plan jsonb,p_owner_text bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;d text;v public.recovered_broker_dividend_notice_resolutions%rowtype;
begin
 if actor is null or actor=p_owner or p_owner_text is null or encode(sha256(p_owner_text),'hex') is distinct from p_plan->>'owner_message_sha256' then raise exception 'Exact owner reply bytes and independent custody required';end if;
 r:=public.project_recovered_broker_notice_resolution(p_owner,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,r)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_plan->>'notice_review_id'),257002));
 select * into v from public.recovered_broker_dividend_notice_resolutions where id=p_id or review_id=(p_plan->>'notice_review_id')::uuid or (user_id=p_owner and owner_message_id=p_plan->>'owner_message_id');
 if found then if v.id=p_id and v.user_id=p_owner and v.intake_actor=actor and v.digest=d then return d;end if;raise exception 'Conflicting or duplicate owner notice resolution';end if;
 insert into public.recovered_broker_dividend_notice_resolutions(id,review_id,user_id,intake_actor,owner_message_id,owner_message_sha256,plan,result,digest) values(p_id,(p_plan->>'notice_review_id')::uuid,p_owner,actor,p_plan->>'owner_message_id',p_plan->>'owner_message_sha256',p_plan,r,d);return d;
end;$$;
revoke all on function public.retain_recovered_broker_notice_resolution(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_broker_notice_resolution(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_broker_notice_resolution(p_id uuid,p_digest text,p_owner_text bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();v public.recovered_broker_dividend_notice_resolutions%rowtype;prior public.recovered_broker_dividend_notice_resolution_confirmations%rowtype;n jsonb;
begin
 select * into v from public.recovered_broker_dividend_notice_resolutions where id=p_id for update;
 if not found or actor is null or actor in(v.user_id,v.intake_actor) or p_digest is distinct from v.digest or p_owner_text is null or encode(sha256(p_owner_text),'hex') is distinct from v.owner_message_sha256 or public.project_recovered_broker_notice_resolution(v.user_id,v.plan) is distinct from v.result then raise exception 'Independent exact owner reply and reviewed notice scope required';end if;
 select * into prior from public.recovered_broker_dividend_notice_resolution_confirmations where resolution_id=p_id;
 if found then if prior.reviewer_actor=actor and prior.digest=v.digest then return v.result;end if;raise exception 'Conflicting notice confirmation';end if;
 insert into public.recovered_broker_dividend_notice_resolution_confirmations(resolution_id,reviewer_actor,digest) values(p_id,actor,v.digest);
 for n in select value from jsonb_array_elements(v.result->'decisions') where value->>'decision'='new_native_receipt_owner_confirmed' loop
  insert into public.recovered_broker_observed_native_dividend_receipts(resolution_id,review_id,user_id,account_id,portfolio_id,ordinal,source_identity,symbol,observed_date,amount_sar,state) values(p_id,v.review_id,v.user_id,(v.result->>'account_id')::uuid,(v.result->>'portfolio_id')::uuid,(n->>'ordinal')::int,n->>'source_identity',n->>'symbol',(n->>'observed_date')::date,(n->>'incremental_native_receipt_sar')::numeric,'owner_confirmed_receipt_ledger_posting_held');
 end loop;return v.result;
end;$$;
revoke all on function public.confirm_recovered_broker_notice_resolution(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_broker_notice_resolution(uuid,text,bytea) to finova_source_reviewer;
create function public.read_my_recovered_broker_notice_resolutions() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();v public.recovered_broker_dividend_notice_resolutions%rowtype;r jsonb:='[]';n int;total numeric;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner-only receipt review required';end if;
 for v in select a.* from public.recovered_broker_dividend_notice_resolutions a join public.recovered_broker_dividend_notice_resolution_confirmations b on b.resolution_id=a.id and b.digest=a.digest and b.reviewer_actor not in(a.user_id,a.intake_actor) where a.user_id=u loop
  if not exists(select 1 from public.accounts a where a.id=(v.result->>'account_id')::uuid and a.user_id=u) then continue;end if;
  select count(*),coalesce(sum(amount_sar),0) into n,total from public.recovered_broker_observed_native_dividend_receipts where resolution_id=v.id and user_id=u;
  if n<>(v.result->>'new_receipt_count')::int or total<>(v.result->>'incremental_native_receipts_sar')::numeric then continue;end if;
  -- The stored prior source is dated; never substitute a derived amount for current balance.
  r:=r||jsonb_build_array(v.result||jsonb_build_object('resolution_id',v.id,'source_receipt_rows',n,'ledger_posting_held',true));
 end loop;return r;
end;$$;
revoke all on function public.read_my_recovered_broker_notice_resolutions() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_broker_notice_resolutions() to authenticated;
commit;

