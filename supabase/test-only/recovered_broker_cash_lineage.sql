-- TEST ONLY dated cash observation lineage. No transaction or account mutation; an existing
-- independently reconciled account balance may be certified against a later observed cash source.
-- Historical economic source projection remains anchored to historical mark; current ROI never inferred.
begin;
create table public.recovered_broker_cash_lineage(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 historical_mark_id uuid not null references public.broker_statement_snapshots(id),previous_id uuid unique references public.recovered_broker_cash_lineage(id),
 intake_actor uuid not null references auth.users(id),plan jsonb not null,result jsonb not null,digest text not null unique,
 created_at timestamptz not null default now(),check(user_id<>intake_actor),unique(user_id,account_id,portfolio_id,historical_mark_id,previous_id));
create unique index recovered_broker_cash_lineage_root_unique on public.recovered_broker_cash_lineage(user_id,account_id,portfolio_id,historical_mark_id) where previous_id is null;
create table public.recovered_broker_cash_lineage_confirmations(
 observation_id uuid primary key references public.recovered_broker_cash_lineage(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_broker_cash_lineage_receipts(
 observation_id uuid not null references public.recovered_broker_cash_lineage(id),source_identity text primary key references public.recovered_broker_observed_native_dividend_receipts(source_identity),amount_sar numeric not null);
do $$declare t text;begin foreach t in array array['recovered_broker_cash_lineage','recovered_broker_cash_lineage_confirmations','recovered_broker_cash_lineage_receipts'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_broker_cash_lineage before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);
end loop;end$$;

create function public.project_recovered_broker_cash_lineage(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m record;prev record;ac record;pre numeric;obs numeric;delta numeric;receipt_total numeric:=0;prior_date date;obs_date date;receipt_ids text[];expected_ids text[];root_id uuid;aid uuid;pid uuid;prev_id uuid;
begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['scope','account_id','portfolio_id','historical_mark_id','previous_id','source_sha256','source_message_id','observed_at','observed_cash_sar','expected_account_version','receipt_source_ids']<>'{}'::jsonb
 or p->>'scope' is distinct from 'independent_dated_cash_observation_not_equity_roi_not_transaction'
 or coalesce(p->>'source_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'source_message_id','')='' or coalesce(p->>'observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?[+\-]\d{2}:\d{2}$'
 or jsonb_typeof(p->'observed_cash_sar') is distinct from 'string' or coalesce(p->>'observed_cash_sar','')!~'^-?[0-9]{1,12}[.][0-9]{2}$'
 or jsonb_typeof(p->'receipt_source_ids') is distinct from 'array' or coalesce(p->>'expected_account_version','')='' then raise exception 'Exact independent dated cash source required';end if;
 root_id:=(p->>'historical_mark_id')::uuid;aid:=(p->>'account_id')::uuid;pid:=(p->>'portfolio_id')::uuid;prev_id:=(p->>'previous_id')::uuid;obs:=(p->>'observed_cash_sar')::numeric;obs_date:=timezone('Asia/Riyadh',(p->>'observed_at')::timestamptz)::date;
 select s.id,s.as_of_date,s.broker_cash,s.mark_hash,s.equities_value,s.net_capital,s.gain_loss into m from public.broker_statement_snapshots s where s.id=root_id and s.user_id=u and s.account_id=aid and s.portfolio_id=pid and s.currency='SAR' and not exists(select 1 from public.broker_statement_snapshots z where z.supersedes_id=s.id)
 and exists(select 1 from public.recovered_broker_source_reviews r join public.recovered_broker_source_confirmations c on c.review_id=r.id and c.manifest_hash=r.manifest_hash and c.reviewer_actor not in(r.user_id,r.intake_actor) where r.user_id=u and r.account_id=aid and r.portfolio_id=pid and r.manifest->>'mark_id'=s.id::text and r.manifest->>'mark_hash'=s.mark_hash);
 if not found then raise exception 'Independently reviewed historical root mark required';end if;
 if prev_id is null then pre:=m.broker_cash;prior_date:=m.as_of_date;
 else
  select r.result,r.plan into prev from public.recovered_broker_cash_lineage r join public.recovered_broker_cash_lineage_confirmations c on c.observation_id=r.id and c.digest=r.digest and c.reviewer_actor not in(r.user_id,r.intake_actor) where r.id=prev_id and r.user_id=u and r.account_id=aid and r.portfolio_id=pid and r.historical_mark_id=root_id;
  if not found then raise exception 'Confirmed previous cash observation required';end if;
  pre:=(prev.result->>'observed_cash_sar')::numeric;prior_date:=(prev.result->>'observed_date')::date;
 end if;
 if obs_date<=prior_date then raise exception 'Strict dated lineage; same-day ordering unproven';end if;
 select balance,updated_at into ac from public.accounts where id=aid and user_id=u and type='Investment' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null;
 if not found or ac.balance<>obs or ac.updated_at is distinct from (p->>'expected_account_version')::timestamptz then raise exception 'Current independently reconciled account cash preimage differs';end if;
 select coalesce(array_agg(value order by value),'{}') into receipt_ids from jsonb_array_elements_text(p->'receipt_source_ids');
 select coalesce(array_agg(r.source_identity order by r.source_identity),'{}'),coalesce(sum(r.amount_sar),0) into expected_ids,receipt_total from public.recovered_broker_observed_native_dividend_receipts r join public.recovered_broker_dividend_notice_resolutions z on z.id=r.resolution_id join public.recovered_broker_dividend_notice_resolution_confirmations c on c.resolution_id=z.id and c.digest=z.digest and c.reviewer_actor not in(z.user_id,z.intake_actor) where r.user_id=u and r.account_id=aid and r.portfolio_id=pid and r.observed_date>prior_date and r.observed_date<=obs_date;
 if receipt_ids is distinct from expected_ids then raise exception 'Complete exact post-cutoff source receipt coverage required';end if;
 delta:=obs-pre-receipt_total;
 return jsonb_build_object('status','independent_current_cash_observation','account_id',aid,'portfolio_id',pid,'historical_mark_id',root_id,'historical_mark_hash',m.mark_hash,'historical_mark_date',m.as_of_date,'historical_cash_sar',m.broker_cash::text,'historical_gain_sar',m.gain_loss::text,'historical_equities_sar',m.equities_value::text,'historical_net_capital_sar',m.net_capital::text,
 'previous_cash_sar',pre::text,'previous_observed_date',prior_date,'observed_date',obs_date,'observed_at',p->>'observed_at','observed_cash_sar',obs::text,'source_receipt_ids',to_jsonb(expected_ids),'observed_receipt_total_sar',receipt_total::text,'unclassified_observed_difference_sar',delta::text,'current_cash_confirmed',true,'current_equity_mark_available',false,'current_roi_available',false,'neutral_is_transaction',false,'financial_posting',false);
end;$$;
revoke all on function public.project_recovered_broker_cash_lineage(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_broker_cash_lineage(p_id uuid,p_owner uuid,p_plan jsonb,p_original bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;d text;old public.recovered_broker_cash_lineage%rowtype;
begin
 if actor is null or actor=p_owner or p_original is null or encode(sha256(p_original),'hex') is distinct from p_plan->>'source_sha256' then raise exception 'Original independent cash evidence required';end if;
 r:=public.project_recovered_broker_cash_lineage(p_owner,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,r)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_plan->>'account_id'),257003));
 select * into old from public.recovered_broker_cash_lineage where id=p_id or (user_id=p_owner and (plan->>'source_message_id'=p_plan->>'source_message_id' or plan->>'source_sha256'=p_plan->>'source_sha256'));
 if found then if old.id=p_id and old.intake_actor=actor and old.digest=d then return d;end if;raise exception 'Conflicting or duplicate cash observation';end if;
 insert into public.recovered_broker_cash_lineage(id,user_id,account_id,portfolio_id,historical_mark_id,previous_id,intake_actor,plan,result,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,(p_plan->>'portfolio_id')::uuid,(p_plan->>'historical_mark_id')::uuid,(p_plan->>'previous_id')::uuid,actor,p_plan,r,d);return d;
end;$$;
revoke all on function public.retain_recovered_broker_cash_lineage(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_broker_cash_lineage(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_broker_cash_lineage(p_id uuid,p_digest text,p_original bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();o public.recovered_broker_cash_lineage%rowtype;prior public.recovered_broker_cash_lineage_confirmations%rowtype;rid text;
begin
 select * into o from public.recovered_broker_cash_lineage where id=p_id for update;
 if not found or actor is null or actor in(o.user_id,o.intake_actor) or p_digest is distinct from o.digest or p_original is null or encode(sha256(p_original),'hex') is distinct from o.plan->>'source_sha256' or public.project_recovered_broker_cash_lineage(o.user_id,o.plan) is distinct from o.result then raise exception 'Independent current source confirmation and cash preimage required';end if;
 select * into prior from public.recovered_broker_cash_lineage_confirmations where observation_id=p_id;
 if found then if prior.reviewer_actor=actor and prior.digest=o.digest then return o.result;end if;raise exception 'Conflicting cash confirmation';end if;
 insert into public.recovered_broker_cash_lineage_confirmations values(p_id,actor,o.digest,now());
 for rid in select value from jsonb_array_elements_text(o.result->'source_receipt_ids') loop
  insert into public.recovered_broker_cash_lineage_receipts(observation_id,source_identity,amount_sar) select p_id,r.source_identity,r.amount_sar from public.recovered_broker_observed_native_dividend_receipts r where r.source_identity=rid and r.user_id=o.user_id;
 end loop;return o.result;
end;$$;
revoke all on function public.confirm_recovered_broker_cash_lineage(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_broker_cash_lineage(uuid,text,bytea) to finova_source_reviewer;

-- Return NULL when no lineage exists; false if any confirmed chain is stale. Do not fall
-- back to historical cash merely because a changed account later coincidentally equals it.
create function public.recovered_broker_cash_lineage_matches(u uuid,a uuid,p uuid,h uuid) returns boolean language plpgsql stable security definer set search_path='' as $$
declare o record;last_id uuid;last_result jsonb;last_plan jsonb;n int:=0;prior_date date;prior_amount numeric;i_count int;
begin
 for o in select r.id,r.previous_id,r.result,r.plan from public.recovered_broker_cash_lineage r join public.recovered_broker_cash_lineage_confirmations c on c.observation_id=r.id and c.digest=r.digest and c.reviewer_actor not in(r.user_id,r.intake_actor) where r.user_id=u and r.account_id=a and r.portfolio_id=p and r.historical_mark_id=h order by (r.result->>'observed_at')::timestamptz loop
  if o.previous_id is distinct from last_id or (prior_date is not null and (o.result->>'observed_date')::date<=prior_date) or (prior_amount is not null and (o.result->>'previous_cash_sar')::numeric<>prior_amount) or
    (select count(*) from public.recovered_broker_cash_lineage_receipts rr where rr.observation_id=o.id)<>jsonb_array_length(o.result->'source_receipt_ids')
    or (select coalesce(sum(amount_sar),0) from public.recovered_broker_cash_lineage_receipts rr where rr.observation_id=o.id)<>(o.result->>'observed_receipt_total_sar')::numeric or
    (o.result->>'previous_cash_sar')::numeric+(o.result->>'observed_receipt_total_sar')::numeric+(o.result->>'unclassified_observed_difference_sar')::numeric<>(o.result->>'observed_cash_sar')::numeric then return false;end if;
  last_id:=o.id;last_result:=o.result;last_plan:=o.plan;prior_date:=(o.result->>'observed_date')::date;prior_amount:=(o.result->>'observed_cash_sar')::numeric;n:=n+1;
 end loop;
 if n=0 then return null;end if;
 begin return public.project_recovered_broker_cash_lineage(u,last_plan)=last_result;exception when others then return false;end;
end;$$;
revoke all on function public.recovered_broker_cash_lineage_matches(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.read_my_recovered_broker_cash_lineage() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o record;r jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner-only cash source required';end if;
 for o in select distinct on(s.account_id,s.portfolio_id,s.historical_mark_id) s.* from public.recovered_broker_cash_lineage s join public.recovered_broker_cash_lineage_confirmations c on c.observation_id=s.id and c.digest=s.digest where s.user_id=u order by s.account_id,s.portfolio_id,s.historical_mark_id,(s.result->>'observed_at')::timestamptz desc loop
  if public.recovered_broker_cash_lineage_matches(u,o.account_id,o.portfolio_id,o.historical_mark_id) then r:=r||jsonb_build_array(o.result||jsonb_build_object('observation_id',o.id));else r:=r||jsonb_build_array(jsonb_build_object('status','cash_observation_stale','observation_id',o.id,'current_cash_confirmed',false,'current_roi_available',false));end if;
 end loop;return r;
end;$$;
revoke all on function public.read_my_recovered_broker_cash_lineage() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_broker_cash_lineage() to authenticated;
commit;

