-- TEST ONLY: independently reviewed owner-reported dated broker cash dividends and confirmed current cash.
-- UL-type historical receipt is already included in the dated old cash, not a new cash movement.
-- Later confirmed receipt increases current cash once. Original native statement and marks remain immutable.
begin;
create table public.recovered_broker_owner_dated_dividend_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 notice_resolution_id uuid not null unique references public.recovered_broker_dividend_notice_resolutions(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,result jsonb not null,digest text not null unique,created_at timestamptz not null default now(),check(user_id<>intake_actor));
create table public.recovered_broker_owner_dated_dividend_confirmations(
 review_id uuid primary key references public.recovered_broker_owner_dated_dividend_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_broker_owner_dated_dividend_commits(
 review_id uuid primary key references public.recovered_broker_owner_dated_dividend_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 before_account jsonb not null,after_account jsonb not null,committed_at timestamptz not null default now());
create table public.recovered_broker_owner_dated_dividend_members(
 review_id uuid not null references public.recovered_broker_owner_dated_dividend_commits(review_id),account_id uuid not null references public.accounts(id),user_id uuid not null references auth.users(id),portfolio_id uuid not null references public.investment_portfolios(id),
 source_identity text primary key,transaction_id uuid not null unique references public.investment_transactions(id),source_row jsonb not null,applied_book jsonb not null,
 unique(user_id,account_id,portfolio_id,source_identity));
do $$declare t text;begin foreach t in array array['recovered_broker_owner_dated_dividend_reviews','recovered_broker_owner_dated_dividend_confirmations','recovered_broker_owner_dated_dividend_commits','recovered_broker_owner_dated_dividend_members'] loop
 execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_owner_dated_dividend before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);
end loop;end$$;
create function public.guard_recovered_broker_owner_dividend_book() returns trigger language plpgsql security definer set search_path='' as $$
begin if exists(select 1 from public.recovered_broker_owner_dated_dividend_members m where m.transaction_id=old.id) then raise exception 'Reviewed owner dated dividend immutable; independent supersession required';end if;return case when TG_OP='DELETE' then old else new end;end;$$;
revoke all on function public.guard_recovered_broker_owner_dividend_book() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_recovered_broker_owner_dividend_book before update or delete on public.investment_transactions for each row execute function public.guard_recovered_broker_owner_dividend_book();

create function public.project_recovered_owner_dated_dividends(u uuid,p jsonb,p_check_preimage boolean) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare res record;mark record;b record;ac record;r jsonb;oldr jsonb;members jsonb:='[]';sourceid text;seen text[]:='{}';n int:=0;historic numeric:=0;later numeric:=0;amt numeric;d date;obs date;cash numeric;old_div numeric;old_neutral numeric;old_count int;components numeric:=0;v jsonb;tid uuid;old_notice_historic int:=0;
begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['scope','account_id','portfolio_id','notice_resolution_id','mark_id','native_batch_id','expected_cash_sar','expected_account_version','voice_review_sha256','cash_message_sha256','cash_message_id','cash_observed_at','cash_components_sar','current_cash_sar','receipts']<>'{}'::jsonb
 or p->>'scope' is distinct from 'owner_reported_dated_dividends_and_confirmed_current_cash'
 or coalesce(p->>'voice_review_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'cash_message_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'cash_message_id','')='' or coalesce(p->>'cash_observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?[+\-]\d{2}:\d{2}$'
 or coalesce(p->>'current_cash_sar','')!~'^[0-9]{1,12}[.][0-9]{2}$' or coalesce(p->>'expected_cash_sar','')!~'^[0-9]{1,12}[.][0-9]{2}$'
 or jsonb_typeof(p->'receipts') is distinct from 'array' or jsonb_array_length(p->'receipts') not between 1 and 100 or jsonb_typeof(p->'cash_components_sar') is distinct from 'array' then raise exception 'Exact reviewed owner dated receipts and cash required';end if;
 obs:=timezone('Asia/Riyadh',(p->>'cash_observed_at')::timestamptz)::date;cash:=(p->>'current_cash_sar')::numeric;
 for v in select value from jsonb_array_elements(p->'cash_components_sar') loop if jsonb_typeof(v) is distinct from 'string' or v#>>'{}'!~'^[0-9]{1,12}(\.[0-9]{1,2})?$' then raise exception 'Exact owner supplied cash component required';end if;components:=components+(v#>>'{}')::numeric;end loop;
 if components<>cash then raise exception 'Exact cash component sum differs';end if;
 select x.result,x.review_id,x.user_id into res from public.recovered_broker_dividend_notice_resolutions x join public.recovered_broker_dividend_notice_resolution_confirmations c on c.resolution_id=x.id and c.digest=x.digest and c.reviewer_actor not in(x.user_id,x.intake_actor) where x.id=(p->>'notice_resolution_id')::uuid and x.user_id=u and x.result->>'account_id'=p->>'account_id' and x.result->>'portfolio_id'=p->>'portfolio_id';
 if not found then raise exception 'Prior reviewed dividend notice resolution required';end if;
 select s.* into mark from public.broker_statement_snapshots s where s.id=(p->>'mark_id')::uuid and s.user_id=u and s.account_id=(p->>'account_id')::uuid and s.portfolio_id=(p->>'portfolio_id')::uuid and s.currency='SAR' and not exists(select 1 from public.broker_statement_snapshots z where z.supersedes_id=s.id);
 if not found or mark.id::text<>res.result->>'historical_mark_id' or mark.broker_cash<>(p->>'expected_cash_sar')::numeric or mark.as_of_date>=obs or mark.gain_loss<>mark.equities_value+mark.broker_cash-mark.net_capital then raise exception 'Exact original same-cutoff historical mark required';end if;
 select x.* into b from public.verified_native_nontrade_batches x where x.id=(p->>'native_batch_id')::uuid and x.user_id=u and x.account_id=mark.account_id and x.portfolio_id=mark.portfolio_id and not exists(select 1 from public.verified_native_nontrade_revocations z where z.batch_id=x.id);
 if not found or b.source_end>=mark.as_of_date or b.expected_cash<>mark.broker_cash then raise exception 'Original independent statement cash cutoff required';end if;
 select count(*),sum((f.fact->>'source_receipt_sar')::numeric) into old_count,old_div from public.verified_native_nontrade_facts f join public.investment_transactions i on i.id=f.legacy_transaction_id and i.user_id=u and i.account_id=mark.account_id and i.portfolio_id=mark.portfolio_id and i.type='dividend' where f.batch_id=b.id and f.user_id=u and f.kind='dividend_receipt';
 if old_count<>(b.summary->>'dividend_count')::int or old_div<>(b.summary->>'native_dividend_receipts_sar')::numeric or old_count<>(select count(*) from public.investment_transactions i where i.user_id=u and i.account_id=mark.account_id and i.portfolio_id=mark.portfolio_id and i.type='dividend' and left(i.date,10)::date<=b.source_end) then raise exception 'Original native dividend membership differs';end if;
 old_neutral:=mark.broker_cash-b.source_statement_close;
 if old_neutral<>(b.summary->>'difference_current_available_minus_statement_close_sar')::numeric then raise exception 'Original historical neutral source difference differs';end if;
 if p_check_preimage then
  select * into ac from public.accounts where id=mark.account_id and user_id=u and type='Investment' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null;
  if not found or ac.balance<>mark.broker_cash or ac.updated_at is distinct from (p->>'expected_account_version')::timestamptz or exists(select 1 from public.account_shares s where s.account_id=mark.account_id) then raise exception 'Exact owned current book cash preimage required';end if;
 end if;
 for r in select value from jsonb_array_elements(p->'receipts') loop
  n:=n+1;d:=(r->>'owner_reported_date')::date;amt:=(r->>'amount_sar')::numeric;
  if jsonb_typeof(r) is distinct from 'object' or r-array['ordinal','symbol','amount_sar','owner_reported_date','owner_reported_time','prior_notice_source_identity','transaction_id']<>'{}'::jsonb or r->>'ordinal'<>n::text or coalesce(r->>'symbol','')!~'^[A-Z0-9.\-]{1,20}$'
  or coalesce(r->>'amount_sar','')!~'^[0-9]{1,12}[.][0-9]{2}$' or amt<=0 or coalesce(r->>'owner_reported_time','')!~'^([01][0-9]|2[0-3]):[0-5][0-9]$' or d<=b.source_end or d>obs
  or not exists(select 1 from public.holdings h where h.user_id=u and h.portfolio_id=mark.portfolio_id and h.symbol=r->>'symbol' and h.quantity>0) or (r->>'transaction_id')::uuid is null then raise exception 'Exact owner-reported native receipt date/time and symbol required';end if;
  if r ? 'prior_notice_source_identity' then
   select value into oldr from jsonb_array_elements(res.result->'decisions') where value->>'source_identity'=r->>'prior_notice_source_identity' and value->>'decision'='new_native_receipt_owner_confirmed';
   if not found or oldr->>'symbol'<>r->>'symbol' or (oldr->>'incremental_native_receipt_sar')::numeric<>amt or d>mark.as_of_date then raise exception 'Prior notification receipt correction identity differs';end if;
   sourceid:=r->>'prior_notice_source_identity';old_notice_historic:=old_notice_historic+1;
  else sourceid:=encode(sha256(convert_to((p->>'voice_review_sha256')||':'||n::text,'UTF8')),'hex');end if;
  if sourceid=any(seen) then raise exception 'Duplicate receipt source identity';end if;seen:=array_append(seen,sourceid);
  if p_check_preimage and (exists(select 1 from public.investment_transactions i where i.user_id=u and i.account_id=mark.account_id and i.type='dividend' and i.symbol=r->>'symbol' and left(i.date,10)::date between b.source_end+1 and obs) or exists(select 1 from public.investment_transactions where id=(r->>'transaction_id')::uuid)) then raise exception 'Possible existing dividend must be reviewed first';end if;
  if d<=mark.as_of_date then historic:=historic+amt;else later:=later+amt;end if;
  members:=members||jsonb_build_array(r||jsonb_build_object('source_identity',sourceid,'cash_effect_sar',case when d<=mark.as_of_date then '0.00' else amt::text end,'historical_mark_already_includes_cash',d<=mark.as_of_date,'date_basis','owner_reported_not_issuer_timestamp','native_currency','SAR'));
 end loop;
 if old_notice_historic<>(res.result->>'new_receipt_count')::int or cash<>mark.broker_cash+later then raise exception 'Prior notice corrected once and exact new cash bridge required; unexplained current cash held';end if;
 return jsonb_build_object('status','reviewed_owner_dated_native_dividend_bridge','account_id',mark.account_id,'portfolio_id',mark.portfolio_id,'notice_review_id',res.review_id,'notice_resolution_id',p->>'notice_resolution_id','historical_mark_id',mark.id,'historical_date',mark.as_of_date,'source_statement_end',b.source_end,'source_statement_cash_sar',b.source_statement_close::text,'original_native_dividends_sar',old_div::text,'historic_owner_receipts_sar',historic::text,'revised_historical_dividends_sar',(old_div+historic)::text,'original_neutral_sar',old_neutral::text,'revised_historical_neutral_sar',(old_neutral-historic)::text,'historical_cash_sar',mark.broker_cash::text,'historical_equities_sar',mark.equities_value::text,'historical_capital_sar',mark.net_capital::text,'historical_gain_sar',mark.gain_loss::text,'historical_roi_unchanged',true,'later_receipts_sar',later::text,'current_observed_cash_sar',cash::text,'current_cash_observed_at',p->>'cash_observed_at','current_equity_mark_available',false,'current_roi_available',false,'receipt_rows',members,'original_source_receipts_count',old_count,'qcom_or_other_prior_duplicates_excluded',res.result->'same_receipt_count','no_fake_fee_or_fx',true);
end;$$;
revoke all on function public.project_recovered_owner_dated_dividends(uuid,jsonb,boolean) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.retain_recovered_owner_dated_dividends(p_id uuid,p_owner uuid,p_plan jsonb,p_voice_review bytea,p_cash_message bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;d text;prior public.recovered_broker_owner_dated_dividend_reviews%rowtype;
begin
 if actor is null or actor=p_owner or p_voice_review is null or p_cash_message is null or encode(sha256(p_voice_review),'hex') is distinct from p_plan->>'voice_review_sha256' or encode(sha256(p_cash_message),'hex') is distinct from p_plan->>'cash_message_sha256' then raise exception 'Independent reviewed voice extract and original cash message required';end if;
 r:=public.project_recovered_owner_dated_dividends(p_owner,p_plan,true);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,r)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_plan->>'account_id'),257004));
 select * into prior from public.recovered_broker_owner_dated_dividend_reviews where id=p_id or notice_resolution_id=(p_plan->>'notice_resolution_id')::uuid;
 if found then if prior.id=p_id and prior.intake_actor=actor and prior.digest=d then return d;end if;raise exception 'Conflicting dated receipt review';end if;
 insert into public.recovered_broker_owner_dated_dividend_reviews(id,user_id,account_id,portfolio_id,notice_resolution_id,intake_actor,plan,result,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,(p_plan->>'portfolio_id')::uuid,(p_plan->>'notice_resolution_id')::uuid,actor,p_plan,r,d);return d;
end;$$;
revoke all on function public.retain_recovered_owner_dated_dividends(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_owner_dated_dividends(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_owner_dated_dividends(p_id uuid,p_digest text,p_voice_review bytea,p_cash_message bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();o public.recovered_broker_owner_dated_dividend_reviews%rowtype;pr public.recovered_broker_owner_dated_dividend_confirmations%rowtype;
begin
 select * into o from public.recovered_broker_owner_dated_dividend_reviews where id=p_id for update;
 if not found or actor is null or actor in(o.user_id,o.intake_actor) or p_digest is distinct from o.digest or p_voice_review is null or p_cash_message is null or encode(sha256(p_voice_review),'hex') is distinct from o.plan->>'voice_review_sha256' or encode(sha256(p_cash_message),'hex') is distinct from o.plan->>'cash_message_sha256' or public.project_recovered_owner_dated_dividends(o.user_id,o.plan,true) is distinct from o.result then raise exception 'Independent reviewed dated receipt confirmation required';end if;
 select * into pr from public.recovered_broker_owner_dated_dividend_confirmations where review_id=p_id;
 if found then if pr.reviewer_actor=actor and pr.digest=o.digest then return o.result;end if;raise exception 'Conflicting dated receipt confirmation';end if;
 insert into public.recovered_broker_owner_dated_dividend_confirmations values(p_id,actor,o.digest,now());return o.result;
end;$$;
revoke all on function public.confirm_recovered_owner_dated_dividends(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_owner_dated_dividends(uuid,text,bytea,bytea) to finova_source_reviewer;

create function public.recovered_owner_dated_dividend_anchor_matches(u uuid,a uuid,p uuid,h uuid) returns boolean language plpgsql stable security definer set search_path='' as $$
declare o record;n int;expected int;
begin
 select r.id,r.plan,r.result,c.after_account into o from public.recovered_broker_owner_dated_dividend_reviews r join public.recovered_broker_owner_dated_dividend_commits c on c.review_id=r.id and c.user_id=u join public.recovered_broker_owner_dated_dividend_confirmations k on k.review_id=r.id and k.digest=r.digest and k.reviewer_actor not in(r.user_id,r.intake_actor) where r.user_id=u and r.account_id=a and r.portfolio_id=p and r.result->>'historical_mark_id'=h::text;
 if not found then return null;end if;
 begin if public.project_recovered_owner_dated_dividends(u,o.plan,false) is distinct from o.result then return false;end if;exception when others then return false;end;
 expected:=jsonb_array_length(o.result->'receipt_rows');select count(*) into n from public.recovered_broker_owner_dated_dividend_members m join public.investment_transactions t on t.id=m.transaction_id and to_jsonb(t)=m.applied_book where m.review_id=o.id and m.user_id=u and m.account_id=a and m.portfolio_id=p;
 return n=expected and exists(select 1 from public.accounts x where x.id=a and x.user_id=u and x.balance=(o.result->>'current_observed_cash_sar')::numeric and to_jsonb(x)=o.after_account);
end;$$;
revoke all on function public.recovered_owner_dated_dividend_anchor_matches(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_owner_historical_dividend_member(u uuid,a uuid,p uuid,h uuid,t uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.recovered_broker_owner_dated_dividend_members m join public.investment_transactions i on i.id=m.transaction_id and to_jsonb(i)=m.applied_book join public.recovered_broker_owner_dated_dividend_commits c on c.review_id=m.review_id join public.recovered_broker_owner_dated_dividend_reviews r on r.id=m.review_id join public.recovered_broker_owner_dated_dividend_confirmations k on k.review_id=r.id and k.digest=r.digest and k.reviewer_actor not in(r.user_id,r.intake_actor) where m.user_id=u and m.account_id=a and m.portfolio_id=p and m.transaction_id=t and r.result->>'historical_mark_id'=h::text and m.source_row->'historical_mark_already_includes_cash'='true'::jsonb);
$$;
revoke all on function public.recovered_owner_historical_dividend_member(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.apply_recovered_owner_dated_dividends(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();o public.recovered_broker_owner_dated_dividend_reviews%rowtype;prior public.recovered_broker_owner_dated_dividend_commits%rowtype;r jsonb;before jsonb;after jsonb;book jsonb;tid uuid;actual numeric;mark_id uuid;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner only';end if;
 select * into o from public.recovered_broker_owner_dated_dividend_reviews where id=p_id and user_id=u for update;
 if not found or p_digest is distinct from o.digest or not exists(select 1 from public.recovered_broker_owner_dated_dividend_confirmations c where c.review_id=p_id and c.digest=o.digest and c.reviewer_actor not in(o.user_id,o.intake_actor)) then raise exception 'Independently confirmed receipt bundle required';end if;
 mark_id:=(o.result->>'historical_mark_id')::uuid;
 select * into prior from public.recovered_broker_owner_dated_dividend_commits where review_id=p_id;
 if found then if public.recovered_owner_dated_dividend_anchor_matches(u,o.account_id,o.portfolio_id,mark_id) then return o.result||jsonb_build_object('already_applied',true,'applied',true);end if;raise exception 'Existing receipt bridge now stale';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text||o.account_id::text,257004));
 select to_jsonb(a) into before from public.accounts a where id=o.account_id and user_id=u for update;
 if not found or public.project_recovered_owner_dated_dividends(u,o.plan,true) is distinct from o.result or exists(select 1 from public.period_locks l where l.user_id=u and (l.year_month=substring(o.result->>'current_cash_observed_at',1,7) or l.year_month in(select substring(v->>'owner_reported_date',1,7) from jsonb_array_elements(o.result->'receipt_rows')v))) then raise exception 'Current receipt preimage changed or period locked';end if;
 actual:=(o.result->>'current_observed_cash_sar')::numeric;
 update public.accounts set balance=actual,updated_at=now() where id=o.account_id and user_id=u;
 select to_jsonb(a) into after from public.accounts a where id=o.account_id and user_id=u;
 insert into public.recovered_broker_owner_dated_dividend_commits(review_id,user_id,account_id,before_account,after_account) values(p_id,u,o.account_id,before,after);
 for r in select value from jsonb_array_elements(o.result->'receipt_rows') loop
  tid:=(r->>'transaction_id')::uuid;
  insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,note,idempotency_key) values(tid,u,o.account_id,o.portfolio_id,r->>'owner_reported_date','dividend',r->>'symbol',0,0,(r->>'amount_sar')::numeric,'SAR','Owner-reported native dividend; no issuer timestamp/FX/gross inferred; cash effect '||(r->>'cash_effect_sar'),'owner-dated-dividend:'||(r->>'source_identity'));
  select to_jsonb(i) into book from public.investment_transactions i where i.id=tid and i.user_id=u;
  insert into public.recovered_broker_owner_dated_dividend_members(review_id,account_id,user_id,portfolio_id,source_identity,transaction_id,source_row,applied_book) values(p_id,o.account_id,u,o.portfolio_id,r->>'source_identity',tid,r,book);
 end loop;
 if not public.recovered_owner_dated_dividend_anchor_matches(u,o.account_id,o.portfolio_id,mark_id) then raise exception 'Exact final cash or receipt identity verification failed';end if;
 return o.result||jsonb_build_object('applied',true,'already_applied',false,'current_cash_applied',true,'cash_delta_sar',((after->>'balance')::numeric-(before->>'balance')::numeric)::text);
end;$$;
revoke all on function public.apply_recovered_owner_dated_dividends(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_owner_dated_dividends(uuid,text) to authenticated;

create function public.read_my_recovered_owner_dated_dividends() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o record;r jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner only';end if;
 for o in select x.id,x.result,x.account_id,x.portfolio_id from public.recovered_broker_owner_dated_dividend_reviews x join public.recovered_broker_owner_dated_dividend_commits c on c.review_id=x.id and c.user_id=u where x.user_id=u loop
  if public.recovered_owner_dated_dividend_anchor_matches(u,o.account_id,o.portfolio_id,(o.result->>'historical_mark_id')::uuid) then r:=r||jsonb_build_array(o.result||jsonb_build_object('review_id',o.id,'applied',true,'current_cash_confirmed',true));else r:=r||jsonb_build_array(jsonb_build_object('review_id',o.id,'notice_review_id',o.result->>'notice_review_id','status','owner_dated_dividend_bridge_stale','current_cash_confirmed',false));end if;
 end loop;return r;
end;$$;
revoke all on function public.read_my_recovered_owner_dated_dividends() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_owner_dated_dividends() to authenticated;
commit;

