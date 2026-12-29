begin;set local lock_timeout='5s';set local statement_timeout='120s';

-- 034 finova_riyad_portfolio_snapshot
-- TEST ONLY. A current provider snapshot, not a broker transaction or opening capital certificate.
create table public.finova_riyad_snapshot_reviews (
 id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),
 manifest jsonb not null,source_payload jsonb not null,projection jsonb not null,digest text not null,created_at timestamptz not null default clock_timestamp(),
 unique(user_id,digest),check(user_id<>intake_actor));
create table public.finova_riyad_snapshot_confirmations(id uuid primary key references public.finova_riyad_snapshot_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
alter table public.finova_riyad_snapshot_reviews enable row level security;
alter table public.finova_riyad_snapshot_confirmations enable row level security;
revoke all on public.finova_riyad_snapshot_reviews,public.finova_riyad_snapshot_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger deny_riyad_snapshot_review_mutation before update or delete on public.finova_riyad_snapshot_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger deny_riyad_snapshot_confirmation_mutation before update or delete on public.finova_riyad_snapshot_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.finova_riyad_snapshot_book_hash(u uuid,a uuid) returns text language sql stable security definer set search_path='' as $$
 select encode(sha256(convert_to(jsonb_build_array(to_jsonb(x),(select coalesce(jsonb_agg(to_jsonb(p) order by p.id),'[]') from public.investment_portfolios p where p.user_id=u and p.account_id=a),(select coalesce(jsonb_agg(to_jsonb(h) order by h.id),'[]') from public.holdings h join public.investment_portfolios p on p.id=h.portfolio_id and p.user_id=h.user_id where h.user_id=u and p.account_id=a))::text,'UTF8')),'hex') from public.accounts x where x.id=a and x.user_id=u;
$$;
create function public.finova_riyad_snapshot_project(u uuid,m jsonb,s jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare a public.accounts%rowtype;ep public.investment_portfolios%rowtype;fp public.investment_portfolios%rowtype;h public.holdings%rowtype;k text;cash numeric;buying numeric;eq_mark numeric;eq_cost numeric;eq_gain numeric;fund_mark numeric;fund_cost numeric;fund_gain numeric;units numeric;nav numeric;total numeric;prev jsonb;prior_cost numeric;prior_mark numeric;prior_count int;reference_count int;v_uncovered jsonb:='[]';seen uuid[]:='{}';x jsonb;hrow record;disposition text;hash_check text;
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(role)='admin' and approved=true and coalesce(signup_rejected,false)=false) or m->>'scope' is distinct from 'riyad_capital_current_snapshot_only' or s->>'currency' is distinct from 'SAR' or (m->>'observed_at') !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+]03:00$' or (m->>'observed_at')::timestamptz>clock_timestamp()+interval '5 minutes' or jsonb_typeof(m->'document_shas') is distinct from 'array' or jsonb_array_length(m->'document_shas')<>4 or jsonb_typeof(m->'uncovered_dispositions') is distinct from 'array' then raise exception 'Approved owner and exact dated screenshot scope required';end if;
 if (select count(distinct value) from jsonb_array_elements_text(m->'document_shas'))<>4 or exists(select 1 from jsonb_array_elements_text(m->'document_shas') z where z.value!~'^[a-f0-9]{64}$') then raise exception 'Four distinct original source document hashes required';end if;
 if s-array['currency','cash','buying_power','equity_market','equity_cost','equity_open_gl','fund_symbol','fund_units','fund_nav','fund_market','fund_cost','fund_open_gl','covered_total','fund_pending_orders','equity_workbook_cost','equity_workbook_market','equity_workbook_count','equity_workbook_observed_at']<>'{}'::jsonb then raise exception 'Only reviewed current source fields permitted';end if;
 select * into a from public.accounts where id=(m->>'account_id')::uuid and user_id=u and type='Investment' and nullif(trim(coalesce(owner,'')),'') is null;
 select * into ep from public.investment_portfolios where id=(m->>'equity_portfolio_id')::uuid and account_id=a.id and user_id=u and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null;
 select * into fp from public.investment_portfolios where id=(m->>'fund_portfolio_id')::uuid and account_id=a.id and user_id=u and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null;
 select * into h from public.holdings where id=(m->>'fund_holding_id')::uuid and portfolio_id=fp.id and user_id=u and symbol=(s->>'fund_symbol')||'.SR';
 if a.id is null or ep.id is null or fp.id is null or ep.id=fp.id or h.id is null then raise exception 'Exact own broker account and distinct equity and fund identities required';end if;
 hash_check:=public.finova_riyad_snapshot_book_hash(u,a.id);if hash_check is distinct from m->>'expected_book_hash' then raise exception 'Source book scope changed';end if;
 foreach k in array array['cash','buying_power','equity_market','equity_cost','equity_open_gl','fund_units','fund_nav','fund_market','fund_cost','fund_open_gl','covered_total','equity_workbook_cost','equity_workbook_market'] loop if coalesce(s->>k,'') !~ '^-?\d{1,18}(\.\d{1,10})?$' then raise exception 'Exact source decimal required';end if;end loop;
 cash:=(s->>'cash')::numeric;buying:=(s->>'buying_power')::numeric;eq_mark:=(s->>'equity_market')::numeric;eq_cost:=(s->>'equity_cost')::numeric;eq_gain:=(s->>'equity_open_gl')::numeric;fund_mark:=(s->>'fund_market')::numeric;fund_cost:=(s->>'fund_cost')::numeric;fund_gain:=(s->>'fund_open_gl')::numeric;units:=(s->>'fund_units')::numeric;nav:=(s->>'fund_nav')::numeric;total:=(s->>'covered_total')::numeric;prior_cost:=(s->>'equity_workbook_cost')::numeric;prior_mark:=(s->>'equity_workbook_market')::numeric;prior_count:=(s->>'equity_workbook_count')::int;
 if cash<0 or buying<>cash or eq_cost<0 or eq_mark<0 or eq_gain<>eq_mark-eq_cost or fund_cost<0 or fund_mark<0 or units<=0 or nav<0 or round(units*nav,2)<>fund_mark or fund_gain<>fund_mark-fund_cost or total<>cash+eq_mark+fund_mark or prior_count<1 or round(prior_cost,2)<>eq_cost or s->'fund_pending_orders' is distinct from 'false'::jsonb then raise exception 'Source cash overlap, displayed precision, gain or aggregate mismatched';end if;
 select r.result into prev from public.finova_issuer_equity_workbook_reviews r join public.finova_issuer_equity_workbook_confirmations c on c.id=r.id and c.digest=r.digest where r.user_id=u and r.manifest->>'account_id'=a.id::text and r.manifest->>'portfolio_id'=ep.id::text and r.result->>'status'='verified_equity_workbook_observation' order by r.created_at desc limit 1;
 if prev is null or (prev->>'position_count')::int<>prior_count or (prev->>'total_cost')::numeric<>prior_cost or (prev->>'total_market')::numeric<>prior_mark or prev->>'observed_at' is distinct from s->>'equity_workbook_observed_at' then raise exception 'Prior independently confirmed exact equity workbook required';end if;
 -- Compare the prior equity workbook coverage without fabricating the later individual prices.
 for hrow in select t.id,t.symbol,t.quantity from public.holdings t join public.investment_portfolios z on z.id=t.portfolio_id and z.user_id=t.user_id where z.user_id=u and z.account_id=a.id and t.id<>h.id and not exists(select 1 from jsonb_array_elements(prev->'positions') jrow where t.portfolio_id=ep.id and t.symbol=(jrow.value->>'symbol')||'.SR') loop
   select value into x from jsonb_array_elements(m->'uncovered_dispositions') where value->>'holding_id'=hrow.id::text;
   if x is null or hrow.id=any(seen) then raise exception 'Uncovered existing book position requires explicit disposition';end if;
   disposition:=x->>'status';if disposition is null or disposition not in ('source_unverified','owner_confirmed_not_currently_held') or (disposition='owner_confirmed_not_currently_held' and coalesce(x->>'owner_attestation_sha','')!~'^[a-f0-9]{64}$') then raise exception 'Do not infer a sale or zero position';end if;
   seen:=array_append(seen,hrow.id);v_uncovered:=v_uncovered||jsonb_build_array(jsonb_build_object('symbol',hrow.symbol,'book_quantity',hrow.quantity::text,'status',disposition,'historical_trade_reconstructed',false));
 end loop;
 if cardinality(seen)<>jsonb_array_length(m->'uncovered_dispositions') then raise exception 'Unexpected uncovered position disposition';end if;
 return jsonb_build_object('status','verified_current_source_snapshot','observed_at',m->>'observed_at','cash',cash::text,'buying_power',buying::text,'cash_counted_once',true,'book_cash',a.balance::text,'source_cash_difference',(cash-a.balance)::text,'equity_market',eq_mark::text,'equity_cost',eq_cost::text,'equity_open_gl',eq_gain::text,'prior_workbook_count',prior_count,'prior_workbook_market',prior_mark::text,'prior_workbook_observed_at',s->>'equity_workbook_observed_at','per_position_current_prices_verified',false,'fund_symbol',s->>'fund_symbol','fund_units',units::text,'fund_nav',nav::text,'fund_exact_units_times_nav',(units*nav)::text,'fund_market',fund_mark::text,'fund_cost',fund_cost::text,'fund_open_gl',fund_gain::text,'fund_book_units',h.quantity::text,'covered_total',total::text,'uncovered_book_positions',v_uncovered,'current_coverage_confirmed',not exists(select 1 from jsonb_array_elements(v_uncovered) z where z->>'status'='source_unverified'),'annual_roi',null,'annual_flow_complete',false,'financial_posting',false,'global_aggregation_authority',false);
end$$;
create function public.retain_finova_riyad_snapshot(i uuid,u uuid,m jsonb,s jsonb,docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();v jsonb;d text;j int;begin
 if actor is null or actor=u or i is null or cardinality(docs)<>4 then raise exception 'Distinct source custodian and four screenshots required';end if;
 for j in 1..4 loop if docs[j] is null or octet_length(docs[j]) not between 8 and 20000000 or substring(docs[j] from 1 for 8)<>decode('89504e470d0a1a0a','hex') or encode(sha256(docs[j]),'hex') is distinct from m->'document_shas'->>(j-1) then raise exception 'Exact original PNG evidence required';end if;end loop;
 v:=public.finova_riyad_snapshot_project(u,m,s);d:=encode(sha256(convert_to(jsonb_build_array(m,s,v)::text,'UTF8')),'hex');
 if exists(select 1 from public.finova_riyad_snapshot_reviews r where r.id=i and r.user_id=u and r.intake_actor=actor and r.digest=d and r.projection=v) then return d;end if;
 insert into public.finova_riyad_snapshot_reviews values(i,u,actor,m,s,v,d,clock_timestamp());return d;
end$$;
create function public.confirm_finova_riyad_snapshot(i uuid,d text,docs bytea[],independent_s jsonb) returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.finova_riyad_snapshot_reviews%rowtype;j int;begin
 select * into r from public.finova_riyad_snapshot_reviews where id=i;if r.id is null or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from d or r.source_payload is distinct from independent_s or cardinality(docs)<>4 or public.finova_riyad_snapshot_project(r.user_id,r.manifest,r.source_payload) is distinct from r.projection then raise exception 'Distinct independent screenshot reviewer and unchanged book required';end if;
 for j in 1..4 loop if docs[j] is null or encode(sha256(docs[j]),'hex') is distinct from r.manifest->'document_shas'->>(j-1) then raise exception 'Independent exact PNG source required';end if;end loop;
 insert into public.finova_riyad_snapshot_confirmations values(i,actor,d) on conflict(id) do nothing;
 if not exists(select 1 from public.finova_riyad_snapshot_confirmations where id=i and reviewer_actor=actor and digest=d) then raise exception 'Confirmation identity conflict';end if;
 return jsonb_build_object('confirmed',true,'financial_posting',false);
end$$;
create function public.read_my_finova_riyad_snapshots() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;out jsonb:='[]';v jsonb;begin
 if u is null or not exists(select 1 from public.users where id=u and lower(role)='admin' and approved=true and coalesce(signup_rejected,false)=false) then return out;end if;
 for r in select distinct on (x.manifest->>'account_id') x.* from public.finova_riyad_snapshot_reviews x join public.finova_riyad_snapshot_confirmations c on c.id=x.id and c.digest=x.digest where x.user_id=u order by x.manifest->>'account_id',(x.manifest->>'observed_at')::timestamptz desc,x.created_at desc loop begin v:=public.finova_riyad_snapshot_project(u,r.manifest,r.source_payload);if v is distinct from r.projection then raise exception 'stale';end if;out:=out||jsonb_build_array(v||jsonb_build_object('review_id',r.id));exception when others then out:=out||jsonb_build_array(jsonb_build_object('review_id',r.id,'status','source_book_changed_held','financial_posting',false,'global_aggregation_authority',false));end;end loop;return out;
end$$;
revoke all on function public.finova_riyad_snapshot_book_hash(uuid,uuid),public.finova_riyad_snapshot_project(uuid,jsonb,jsonb),public.retain_finova_riyad_snapshot(uuid,uuid,jsonb,jsonb,bytea[]),public.confirm_finova_riyad_snapshot(uuid,text,bytea[],jsonb),public.read_my_finova_riyad_snapshots() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_riyad_snapshot(uuid,uuid,jsonb,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_riyad_snapshot(uuid,text,bytea[],jsonb) to finova_source_reviewer;
grant execute on function public.read_my_finova_riyad_snapshots() to authenticated;


-- 035 recovered_distribution_current_cash
-- TEST ONLY. Separate current-cash recognition after independently reviewed source.
-- Historical cash/lot/FIFO/canonical-source scopes remain held; no generic direct write.
create table public.distribution_current_cash_postings(id uuid primary key references public.distribution_source_commits(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),transaction_id uuid not null unique references public.investment_transactions(id),before_account jsonb not null,after_account jsonb not null,book_snapshot jsonb not null,created_at timestamptz not null default clock_timestamp());
alter table public.distribution_current_cash_postings enable row level security;
revoke all on public.distribution_current_cash_postings from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_distribution_cash before update or delete on public.distribution_current_cash_postings for each row execute function public.deny_exception_movement_mutation();
create function public.distribution_cash_book_digest(a uuid) returns text language sql stable security definer set search_path='' as $$select encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t)-'updated_at' order by id),'[]')::text,'UTF8')),'hex') from public.investment_transactions t where account_id=a$$;
create function public.distribution_cash_authority_held(a uuid) returns boolean language plpgsql stable security definer set search_path='' as $$declare tab text;hit boolean;begin
 foreach tab in array array['recovered_effective_broker_ledger_reviews','recovered_quarterly_broker_reviews','recovered_broker_source_reviews','verified_native_nontrade_batches','broker_statement_snapshots','reconciliation_adjustments','recovered_provider_native_observations'] loop
  if to_regclass('public.'||tab) is not null then execute format('select exists(select 1 from public.%I x where to_jsonb(x)->>''account_id''=$1::text or to_jsonb(x)->>''accountId''=$1::text or to_jsonb(x)->''manifest''->>''account_id''=$1::text)',tab) into hit using a;if hit then return true;end if;end if;
 end loop;return false;end$$;
create function public.distribution_cash_preflight(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare a public.accounts%rowtype;pid uuid:=(p->>'portfolio_id')::uuid;v numeric;cb numeric;ca numeric;dt date;begin
 if p->>'posting_mode' is distinct from 'new_current_cash' or p->>'kind' is distinct from 'cash' or p->>'cash_transaction_id' is not null or p->>'buy_transaction_id' is not null or p->>'supersedes_id' is not null or p->>'posted_date' is null then raise exception 'Current standalone native cash receipt only';end if;
 if not public.distribution_owner_portfolio(u,pid) then raise exception 'Private owned portfolio required';end if;
 select x.* into a from public.accounts x join public.investment_portfolios f on f.account_id=x.id where f.id=pid and x.user_id=u;
 if a.id is null or a.type<>'Investment' or a.currency<>p->>'credited_currency' or public.distribution_cash_authority_held(a.id) or (select count(*) from public.investment_portfolios where account_id=a.id)<>1 then raise exception 'Existing cash authority/sleeve or unsupported native currency requires its own canonical route';end if;
 dt:=(p->>'posted_date')::date;if dt<>timezone('Asia/Riyadh',now())::date or p->>'observed_date'<>dt::text then raise exception 'No historical or future cash recognition';end if;
 if to_regclass('public.period_locks') is null then raise exception 'Period lock registry required';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(dt,'YYYY-MM'),to_char(dt+case when extract(day from dt)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM'))) then raise exception 'Locked period';end if;
 v:=public.distribution_decimal(p,'credited');cb:=public.distribution_decimal(p,'source_before_cash');ca:=public.distribution_decimal(p,'source_after_cash');
 if ca<>cb+v or a.balance<>cb or p->'cash_account_snapshot' is distinct from to_jsonb(a)-'updated_at' or p->>'cash_book_digest' is distinct from public.distribution_cash_book_digest(a.id) then raise exception 'Independent cash before/after and complete unchanged book preimage required';end if;
 if exists(select 1 from public.investment_transactions t where t.account_id=a.id and t.type='dividend' and upper(t.symbol)=upper(p->>'instrument') and t.total=v and abs(t.date::text::date-dt)<=7) or exists(select 1 from public.investment_transactions t where t.account_id=a.id and t.date::text::date>dt) then raise exception 'Possible duplicate or later book receipt; review instead of post';end if;
 return jsonb_build_object('account_id',a.id,'before_cash',trim_scale(cb)::text,'after_cash',trim_scale(ca)::text,'credited',trim_scale(v)::text);end$$;
create function public.distribution_post_current_cash(p_id uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.distribution_source_reviews%rowtype;c public.distribution_source_commits%rowtype;v jsonb;aid uuid;tid uuid;before_ jsonb;after_ jsonb;book_ jsonb;amt numeric;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.investment_portfolios,public.investment_transactions,public.account_shares,public.period_locks,public.distribution_source_commits,public.distribution_source_book_members,public.distribution_current_cash_postings in share row exclusive mode;
 select * into c from public.distribution_source_commits where id=p_id and user_id=u;if not found or exists(select 1 from public.distribution_source_reversals z where z.id=p_id) then raise exception 'Active independently reviewed source required';end if;
 if exists(select 1 from public.distribution_current_cash_postings where id=p_id) then return jsonb_build_object('status','already_posted','financial_posting',false);end if;
 select * into r from public.distribution_source_reviews where id=p_id and user_id=u;if not found or not exists(select 1 from public.distribution_source_confirmations k where k.id=r.id and k.digest=r.digest and k.reviewer not in(r.user_id,r.intake_actor)) then raise exception 'Independent original source required';end if;
 v:=public.distribution_cash_preflight(u,r.manifest);aid:=(v->>'account_id')::uuid;amt:=(v->>'credited')::numeric;tid:=(r.manifest->>'cash_new_transaction_id')::uuid; if tid is null then raise exception 'Explicit reviewed immutable transaction identity required';end if;
 select to_jsonb(a)-'updated_at' into before_ from public.accounts a where id=aid;
 insert into public.investment_transactions(id,user_id,account_id,portfolio_id,type,symbol,date,currency,total,quantity,price,fees,note,idempotency_key) values(tid,u,aid,c.portfolio_id,'dividend',r.manifest->>'instrument',r.manifest->>'posted_date',r.manifest->>'credited_currency',amt,0,0,0,'Independently reviewed native current distribution; source withholding and fee in separate reviewed native record','reviewed-distribution-current:'||p_id);
 update public.accounts set balance=(v->>'after_cash')::numeric where id=aid and user_id=u and balance=(v->>'before_cash')::numeric;if not found then raise exception 'Cash compare-and-swap failed';end if;
 select to_jsonb(a)-'updated_at' into after_ from public.accounts a where id=aid;
 select to_jsonb(t)-'updated_at' into book_ from public.investment_transactions t where id=tid;
 if (after_->>'balance')::numeric<>(v->>'after_cash')::numeric or (book_->>'total')::numeric<>amt or (after_-'balance') is distinct from (before_-'balance') then raise exception 'Exact posted cash verification failed';end if;
 insert into public.distribution_current_cash_postings(id,user_id,account_id,transaction_id,before_account,after_account,book_snapshot) values(p_id,u,aid,tid,before_,after_,book_);
 insert into public.distribution_source_book_members(id,commit_id,snapshot,kind) values(tid,p_id,book_,'cash_credit');
 return jsonb_build_object('status','posted_exact_current_cash','financial_posting',true,'credited',v->>'credited','before_cash',v->>'before_cash','after_cash',v->>'after_cash','external_capital','0');end$$;
create function public.guard_distribution_posted_review_reversal() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.distribution_current_cash_postings where id=new.id) then raise exception 'Posted receipt needs independent source reversal and cash review; no attribution-only undo';end if;return new;end$$;
create trigger guard_distribution_posted_review_reversal before insert on public.distribution_source_reversals for each row execute function public.guard_distribution_posted_review_reversal();
create function public.read_my_distribution_current_cash() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;v jsonb;out jsonb:='[]';begin if not public.exception_owner(u) then return out;end if;
 for r in select c.id,c.portfolio_id,s.manifest from public.distribution_source_commits c join public.distribution_source_reviews s on s.id=c.id where c.user_id=u and s.manifest->>'posting_mode'='new_current_cash' and not exists(select 1 from public.distribution_source_reversals z where z.id=c.id) and public.distribution_owner_portfolio(u,c.portfolio_id) loop
  if exists(select 1 from public.distribution_current_cash_postings where id=r.id) then out:=out||jsonb_build_array(jsonb_build_object('id',r.id,'status','posted','financial_posting',false));else begin v:=public.distribution_cash_preflight(u,r.manifest);out:=out||jsonb_build_array(v||jsonb_build_object('id',r.id,'status','ready','financial_posting',false));exception when others then out:=out||jsonb_build_array(jsonb_build_object('id',r.id,'status','held_stale_or_unsupported','financial_posting',false));end;end if;
 end loop;return out;end$$;
revoke all on function public.distribution_cash_book_digest(uuid),public.distribution_cash_authority_held(uuid),public.distribution_cash_preflight(uuid,jsonb),public.guard_distribution_posted_review_reversal() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.distribution_post_current_cash(uuid,boolean),public.read_my_distribution_current_cash() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.distribution_post_current_cash(uuid,boolean),public.read_my_distribution_current_cash() to authenticated;


-- 036 finova_native_fund_economic_activation
-- TEST ONLY. Current source-authorized private nonmarket fund economic activation.
-- No external provider order, no bank capital without reciprocal source, no old raw deletion.
create table public.finova_fund_economic_postings(id uuid primary key references public.finova_fund_source_commits(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),holding_id uuid,before_state jsonb not null,after_state jsonb not null,result jsonb not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_fund_economic_members(id uuid primary key default gen_random_uuid(),posting_id uuid not null references public.finova_fund_economic_postings(id),user_id uuid not null references auth.users(id),source_hash text not null unique,source_occurrence text not null unique,source_event jsonb not null,transaction_id uuid unique,lot_id uuid unique,book_snapshot jsonb,disposition text not null check(disposition in('active_generated','source_only','reversed_before_activation','source_reversal_archive','linked_existing_funding','new_external_funding')));
create table public.finova_fund_economic_archives(member_id uuid primary key references public.finova_fund_economic_members(id),reversal_posting_id uuid not null references public.finova_fund_economic_postings(id),source_event jsonb not null,archived_book jsonb not null,archived_lot jsonb,created_at timestamptz not null default clock_timestamp());
create table public.finova_fund_existing_funding(
 posting_id uuid not null references public.finova_fund_economic_postings(id),user_id uuid not null references auth.users(id),source_occurrence text primary key,
 bank_document_sha text not null,bank_ordinal text not null,bank_transaction_id uuid not null unique,provider_transaction_id uuid not null unique,
 bank_snapshot jsonb not null,provider_snapshot jsonb not null,source_evidence jsonb not null,unique(user_id,bank_document_sha,bank_ordinal));
create table public.finova_fund_external_cash_members(
 posting_id uuid not null references public.finova_fund_economic_postings(id),user_id uuid not null references auth.users(id),source_occurrence text primary key,
 bank_document_sha text not null,bank_ordinal text not null,bank_account_id uuid not null,bank_transaction_id uuid not null unique,provider_transaction_id uuid not null unique,transfer_group_id uuid not null unique,
 bank_snapshot jsonb not null,provider_snapshot jsonb not null,source_evidence jsonb not null,unique(user_id,bank_document_sha,bank_ordinal));
create table public.finova_fund_economic_gate(tx bigint primary key,user_id uuid not null,account_id uuid not null,portfolio_id uuid not null);
do $$declare t text;begin foreach t in array array['finova_fund_economic_postings','finova_fund_economic_members','finova_fund_economic_archives','finova_fund_existing_funding','finova_fund_external_cash_members','finova_fund_economic_gate'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);if t<>'finova_fund_economic_gate' then execute format('create trigger immutable_fund_economic before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end if;end loop;end$$;
create function public.finova_fund_economic_guard() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb;oldj jsonb;aid uuid;pid uuid;hit boolean;begin
 j:=case when tg_op='DELETE' then to_jsonb(old) else to_jsonb(new) end;oldj:=case when tg_op='INSERT' then j else to_jsonb(old) end;
 if tg_table_name='accounts' then aid:=(oldj->>'id')::uuid;
 elsif tg_table_name='investment_portfolios' then aid:=(oldj->>'account_id')::uuid;pid:=(oldj->>'id')::uuid;
 elsif tg_table_name='account_shares' then aid:=(oldj->>'account_id')::uuid;
 elsif tg_table_name='investment_transactions' then aid:=(oldj->>'account_id')::uuid;pid:=(oldj->>'portfolio_id')::uuid;
 else pid:=(oldj->>'portfolio_id')::uuid;end if;
 if exists(select 1 from public.finova_fund_economic_postings p where p.account_id=aid or p.portfolio_id=pid or (tg_table_name='investment_transactions' and (p.account_id::text=j->>'account_id' or p.portfolio_id::text=j->>'portfolio_id')) or (tg_table_name<>'accounts' and p.portfolio_id::text=j->>'portfolio_id')) then
  select exists(select 1 from public.finova_fund_economic_gate g where g.tx=txid_current() and g.user_id=auth.uid() and (g.account_id=aid or g.portfolio_id=pid)) into hit;
  if not hit then raise exception 'Source-authorized fund book requires exact reviewed economic route';end if;
 end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger guard_fund_economic_account before update or delete on public.accounts for each row execute function public.finova_fund_economic_guard();
create trigger guard_fund_economic_portfolio before update or delete on public.investment_portfolios for each row execute function public.finova_fund_economic_guard();
create trigger guard_fund_economic_shares before insert or update or delete on public.account_shares for each row execute function public.finova_fund_economic_guard();
create trigger guard_fund_economic_trade before insert or update or delete on public.investment_transactions for each row execute function public.finova_fund_economic_guard();
create trigger guard_fund_economic_holding before insert or update or delete on public.holdings for each row execute function public.finova_fund_economic_guard();
create trigger guard_fund_economic_lot before insert or update or delete on public.investment_cost_lots for each row execute function public.finova_fund_economic_guard();
-- Original reciprocal bank transaction remains source-proven; no legacy edits can
-- silently invalidate the funding membership on which the fund book depends.
create function public.finova_fund_funding_bank_guard() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.finova_fund_existing_funding f where f.bank_transaction_id=old.id) or exists(select 1 from public.finova_fund_external_cash_members f where f.bank_transaction_id=old.id) then raise exception 'Independently reviewed source funding bank occurrence requires separate exact source correction';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger guard_fund_initial_bank_funding before update or delete on public.transactions for each row execute function public.finova_fund_funding_bank_guard();
create function public.finova_fund_money2(v numeric) returns numeric language plpgsql immutable strict set search_path='' as $$begin if v<>trunc(v,2) then raise exception 'Exact native cash/mark/P&L not representable in legacy cents';end if;return v;end$$;
create function public.finova_fund_finite_frac(r jsonb,places int) returns numeric language plpgsql immutable set search_path='' as $$declare n numeric:=(r->>'n')::numeric;d numeric:=(r->>'d')::numeric;f numeric:=('1'||repeat('0',places))::numeric;begin if n is null or d is null or d<=0 or mod(n*f,d)<>0 then raise exception 'Exact rational basis not representable in native raw scale';end if;return div(n*f,d)/f;end$$;
create function public.finova_fund_initial_linked_funding(u uuid,a uuid,p uuid,cur text,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare z jsonb;e jsonb;b jsonb;v jsonb;ba uuid;bt uuid;pt uuid;src text;amt numeric;net numeric:=0;out jsonb:='[]';f jsonb:=coalesce(m->'economic_activation'->'initial_funding_links','[]'::jsonb);seen text[]:='{}';
begin
 if jsonb_typeof(f) is distinct from 'array' then raise exception 'Explicit initial funding membership array required';end if;
 for e in select value from jsonb_array_elements(m->'events') where value->>'kind'='contribution' loop
  src:=(e->>'document_sha')||':'||(e->>'ordinal');amt:=(e->>'amount')::numeric;
  select value into z from jsonb_array_elements(f) where value->>'source_occurrence'=src;
  if not found or (select count(*) from jsonb_array_elements(f) where value->>'source_occurrence'=src)<>1 or src=any(seen) or amt<=0 or e->>'currency'<>cur or z->>'bank_document_sha'=e->>'document_sha' or not exists(select 1 from jsonb_array_elements(m->'documents') d where d->>'sha'=z->>'bank_document_sha')
  or coalesce(z->>'bank_ordinal','')!~'^[1-9][0-9]*$' or z->>'bank_source_date' is distinct from e->>'date' or (z->>'bank_signed_native')::numeric is distinct from -amt or z->>'bank_currency' is distinct from cur then raise exception 'Independent original bank/recipient funding identity required';end if;
  -- All linked opening funding must have occurred before the first non-funding source event.
  if exists(select 1 from jsonb_array_elements(m->'events') x where (x->>'seq')::int<(e->>'seq')::int and x->>'kind'<>'contribution') then raise exception 'Interleaved external funding needs independent later transfer economic workflow';end if;
  ba:=(z->>'bank_account_id')::uuid;bt:=(z->>'bank_transaction_id')::uuid;pt:=(z->>'provider_transaction_id')::uuid;
  if ba is null or bt is null or pt is null or ba=a or not exists(select 1 from public.accounts x where x.id=ba and x.user_id=u and x.type in('Checking','Savings') and x.currency=cur and nullif(trim(coalesce(x.owner,'')),'') is null and not exists(select 1 from public.account_shares s where s.account_id=x.id)) then raise exception 'Exclusive same-native own bank source account required';end if;
  select to_jsonb(t) into b from public.transactions t where t.id=bt and t.user_id=u;
  select to_jsonb(t) into v from public.investment_transactions t where t.id=pt and t.user_id=u;
  if b is null or v is null or b is distinct from z->'bank_snapshot' or v is distinct from z->'provider_snapshot' or coalesce(b->>'account_id',b->>'accountId') is distinct from ba::text or b->>'date' is distinct from e->>'date' or (b->>'amount')::numeric is distinct from -amt or b->>'type' is distinct from 'expense' or b->>'category' is distinct from 'Transfer' or b->>'status' is distinct from 'Approved'
   or coalesce(b->>'transfer_role',b->>'transferRole') is distinct from 'principal_out' or coalesce(b->>'transfer_group_id',b->>'transferGroupId') is null
   or v->>'account_id' is distinct from a::text or (v->>'portfolio_id' is not null and v->>'portfolio_id'<>p::text) or v->>'linked_cash_account_id' is distinct from ba::text or v->>'type' is distinct from 'deposit' or v->>'symbol' is distinct from 'CASH' or v->>'currency' is distinct from cur or v->>'date' is distinct from e->>'date' or (v->>'total')::numeric is distinct from amt
   or exists(select 1 from public.finova_fund_existing_funding x where x.source_occurrence=src or x.bank_transaction_id=bt or x.provider_transaction_id=pt or (x.user_id=u and x.bank_document_sha=z->>'bank_document_sha' and x.bank_ordinal=z->>'bank_ordinal'))
   or exists(select 1 from jsonb_array_elements(out) x where x->>'bank_transaction_id'=bt::text or x->>'provider_transaction_id'=pt::text or (x->>'bank_document_sha'=z->>'bank_document_sha' and x->>'bank_ordinal'=z->>'bank_ordinal')) then raise exception 'Exact independently reviewed reciprocal funding raw counterpart differs or already claimed';end if;
  out:=out||jsonb_build_array(z||jsonb_build_object('bank_account_preflight',(select to_jsonb(x) from public.accounts x where x.id=ba and x.user_id=u)));net:=net+amt;seen:=array_append(seen,src);
 end loop;
 if jsonb_array_length(out)<>jsonb_array_length(f) then raise exception 'All initial linked funding occurrences require one exact reciprocal source pair';end if;
 return jsonb_build_object('net',net::text,'members',out);
end$$;
-- Current source bank transfer acceptance does not override a separate complete
-- bank/relationship authority. Its independently reviewed successor is required.
create function public.finova_fund_bank_book_digest(u uuid,a uuid) returns text language sql stable security definer set search_path='' as $$
select encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) order by t.id),'[]')::text,'UTF8')),'hex')
from public.transactions t where t.user_id=u and coalesce(to_jsonb(t)->>'accountId',to_jsonb(t)->>'account_id')=a::text$$;
create function public.finova_fund_bank_authority_held(u uuid,a uuid) returns boolean language plpgsql stable security definer set search_path='' as $$declare tab text;hit boolean;begin
 foreach tab in array array['recovered_complete_bank_economic_commits','recovered_native_bank_statement_commits','recovered_bank_scope_commits','recovered_native_bank_composite_commits','recovered_existing_account_owner_supersession_commits','reconciliation_adjustments'] loop
  if to_regclass('public.'||tab) is not null then execute format('select exists(select 1 from public.%I x where (to_jsonb(x)->>''user_id'' is null or to_jsonb(x)->>''user_id''=$1::text) and (to_jsonb(x)->>''account_id''=$2::text or to_jsonb(x)->>''accountId''=$2::text))',tab) into hit using u,a;if hit then return true;end if;end if;
 end loop;return false;
end$$;
create function public.finova_fund_external_cash_preflight(u uuid,a uuid,cur text,m jsonb,v jsonb,ne jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare f jsonb:=coalesce(m->'economic_activation'->'new_external_cash_links','[]');e jsonb;z jsonb;x jsonb;prev jsonb;bank jsonb;bank_pre jsonb;ba uuid;bt uuid;pt uuid;g uuid;src text;native numeric;signed numeric;b0 numeric;b1 numeric;pb numeric;pa numeric;net numeric:=0;banknet numeric:=0;startcash numeric;expectedcash numeric;out jsonb:='[]';d date;at_ timestamptz;tab text;hit boolean;lastat timestamptz;
begin
 if jsonb_typeof(f) is distinct from 'array' then raise exception 'Explicit external cash link array required';end if;
 for e in select value from jsonb_array_elements(ne) where value->>'kind' in('contribution','withdrawal','funding_return') loop
  src:=(e->>'document_sha')||':'||(e->>'ordinal');select value into z from jsonb_array_elements(f) where value->>'source_occurrence'=src;if not found then continue;end if;
  native:=public.finova_fund_money2((e->>'amount')::numeric);signed:=case when e->>'kind'='contribution' then native else -native end;d:=(e->>'date')::date;
  ba:=(z->>'bank_account_id')::uuid;bt:=(z->>'bank_transaction_id')::uuid;pt:=(z->>'provider_transaction_id')::uuid;g:=(z->>'transfer_group_id')::uuid;
  if (select count(*) from jsonb_array_elements(f) j where j->>'source_occurrence'=src)<>1 or ba is null or ba=a or bt is null or pt is null or g is null or bt=pt or native<=0 or z->>'bank_currency' is distinct from cur or z->>'bank_source_date' is distinct from e->>'date'
   or (z->>'bank_signed_native')::numeric is distinct from -signed or (z->>'provider_signed_native')::numeric is distinct from signed or z->>'bank_document_sha' is not distinct from e->>'document_sha'
   or not exists(select 1 from jsonb_array_elements(m->'documents') d0 where d0->>'sha'=z->>'bank_document_sha') or coalesce(z->>'bank_ordinal','')!~'^[1-9][0-9]*$' or coalesce(e->>'ordinal','')!~'^[1-9][0-9]*$'
   or z->>'bank_source_time' is null or z->>'bank_source_time'!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' or e->>'source_at' is null or z->>'fee_authority' is distinct from 'independent_zero_fee' or z->>'transfer_reference_confirmed' is distinct from 'true' then raise exception 'Exact two native source occurrences, current cash dates, explicit no-fee and reciprocal identity required';end if;
  at_:=(z->>'bank_source_time')::timestamptz;if timezone('Asia/Riyadh',at_)::date<>d or at_>clock_timestamp() or (lastat is not null and at_<=lastat) then raise exception 'Bank source occurrence chronology differs';end if;lastat:=at_;
  select to_jsonb(x0) into bank from public.accounts x0 where x0.id=ba and x0.user_id=u and x0.type in('Checking','Savings') and x0.currency=cur and nullif(trim(coalesce(x0.owner,'')),'') is null and not exists(select 1 from public.account_shares sh where sh.account_id=x0.id);
  if bank is null or public.finova_fund_bank_authority_held(u,ba) then raise exception 'Bank account private native source successor required';end if;
  b0:=public.finova_fund_money2((z->>'bank_before')::numeric);b1:=public.finova_fund_money2((z->>'bank_after')::numeric);pb:=public.finova_fund_money2((z->>'provider_before')::numeric);pa:=public.finova_fund_money2((z->>'provider_after')::numeric);
  if b0 is null or b1 is null or pb is null or pa is null or b1<>b0-signed or pa<>pb+signed or least(b0,b1,pb,pa)<0 then raise exception 'Independent exact two-sided source cash bridge differs';end if;
  select value into x from jsonb_array_elements(v->'events') where value->>'reference'=e->>'reference';
  if not found or (x->>'settled_cash_after')::numeric is distinct from pa then raise exception 'Native provider running source cash differs';end if;
  select value into prev from jsonb_array_elements(v->'events') where (value->>'seq')::int=(e->>'seq')::int-1;
  if coalesce((prev->>'settled_cash_after')::numeric,(m->'opening'->>'cash')::numeric) is distinct from pb then raise exception 'Native provider before cash differs';end if;
  if jsonb_array_length(out)=0 then
   bank_pre:=bank;startcash:=b0;expectedcash:=b1;
   if bank is distinct from z->'bank_account_snapshot' or (bank->>'balance')::numeric is distinct from b0 or z->>'bank_book_digest' is distinct from public.finova_fund_bank_book_digest(u,ba) then raise exception 'Bank source reviewed current account/book CAS differs';end if;
  else
   if ba::text is distinct from out->0->>'bank_account_id' or b0 is distinct from expectedcash or z->'bank_account_snapshot' is distinct from bank_pre or z->>'bank_book_digest' is distinct from out->0->>'bank_book_digest' then raise exception 'One contiguous reviewed same-bank source cash sequence required';end if;
   expectedcash:=b1;
  end if;
  if exists(select 1 from public.transactions t where t.id=bt or coalesce(to_jsonb(t)->>'transferGroupId',to_jsonb(t)->>'transfer_group_id')=g::text or (t.user_id=u and coalesce(to_jsonb(t)->>'accountId',to_jsonb(t)->>'account_id')=ba::text and to_jsonb(t)->>'date'=d::text and t.amount=-signed and t.category='Transfer'))
   or exists(select 1 from public.investment_transactions t where t.id=pt or (t.user_id=u and t.account_id=a and t.date::date=d and t.type=case when signed>0 then 'deposit' else 'withdrawal' end and t.total=native))
   or exists(select 1 from public.finova_fund_existing_funding t where t.source_occurrence=src or t.bank_transaction_id=bt or t.provider_transaction_id=pt or (t.user_id=u and t.bank_document_sha=z->>'bank_document_sha' and t.bank_ordinal=z->>'bank_ordinal'))
   or exists(select 1 from public.finova_fund_external_cash_members t where t.source_occurrence=src or t.bank_transaction_id=bt or t.provider_transaction_id=pt or t.transfer_group_id=g or (t.user_id=u and t.bank_document_sha=z->>'bank_document_sha' and t.bank_ordinal=z->>'bank_ordinal'))
   or exists(select 1 from jsonb_array_elements(out) t where t->>'bank_transaction_id'=bt::text or t->>'provider_transaction_id'=pt::text or t->>'transfer_group_id'=g::text or (t->>'bank_document_sha'=z->>'bank_document_sha' and t->>'bank_ordinal'=z->>'bank_ordinal')) then raise exception 'Existing or overlapping source transfer requires linked existing source review; no duplicate posting';end if;
  foreach tab in array array['recovered_complete_bank_economic_members','recovered_rajhi_card_peer_members'] loop
   if to_regclass('public.'||tab) is not null then execute format('select exists(select 1 from public.%I x where to_jsonb(x)->>''document_sha256''=$1 and to_jsonb(x)->>''source_ordinal''=$2)',tab) into hit using z->>'bank_document_sha',z->>'bank_ordinal';if hit then raise exception 'Bank physical source occurrence already claimed in separate source registry';end if;end if;
  end loop;
  out:=out||jsonb_build_array(z||jsonb_build_object('provider_source_event',e,'signed_native',signed::text));net:=net+signed;banknet:=banknet-signed;
 end loop;
 if jsonb_array_length(out)<>jsonb_array_length(f) then raise exception 'Every new external cash link needs one new source occurrence';end if;
 return jsonb_build_object('net',net::text,'members',out,'bank_before',startcash,'bank_after',expectedcash,'bank_preimage',bank_pre,'bank_net',banknet::text);
end$$;
create function public.finova_fund_external_members_intact(u uuid,a uuid) returns boolean language sql stable security definer set search_path='' as $$select not exists(
 select 1 from public.finova_fund_external_cash_members f join public.finova_fund_economic_postings p on p.id=f.posting_id
 left join public.transactions t on t.id=f.bank_transaction_id left join public.investment_transactions i on i.id=f.provider_transaction_id
 where p.user_id=u and p.account_id=a and (to_jsonb(t) is distinct from f.bank_snapshot or to_jsonb(i) is distinct from f.provider_snapshot))$$;
create function public.finova_fund_economic_preflight(u uuid,p_id uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare c public.finova_fund_source_commits%rowtype;r public.finova_fund_source_reviews%rowtype;oldc public.finova_fund_source_commits%rowtype;oldp public.finova_fund_economic_postings%rowtype;a public.accounts%rowtype;h public.holdings%rowtype;
 m jsonb;v jsonb;cfg jsonb;st jsonb;base_lots jsonb:='[]';final_lots jsonb;el jsonb;l jsonb;sl jsonb;link jsonb;rows jsonb:='[]';new_events jsonb:='[]';funding jsonb:=jsonb_build_object('net','0','members','[]'::jsonb);external jsonb:=jsonb_build_object('net','0','members','[]'::jsonb);x jsonb;ord jsonb;kind text;id_ text;src text;
 oldqty numeric;newqty numeric;oldbasis jsonb:=public.rbr_rat(0);newbasis jsonb;basisn numeric;avg numeric;mark numeric;markprice numeric;markat timestamptz;rd numeric;unrealized numeric;today date:=timezone('Asia/Riyadh',now())::date;fromday date;startidx int:=0;idx int:=0;effective_trades int:=0;expected_lots int:=0;lotupdates jsonb:='[]';newlot jsonb:=null;newlots jsonb:='[]';trade_dates date[]:='{}';new_holding boolean:=false;keep_absent_holding boolean:=false;pending_prior boolean:=false;delayed boolean;cross_period boolean;period_boundary date;recognition_date date;execday date;settledday date;execsource jsonb;execat timestamptz;textnote text;collision boolean;archive_holding boolean:=false;eventday date;eventat timestamptz;lastat timestamptz;mode_ text:='settle';allrev boolean:=true;rawrow public.investment_transactions%rowtype;member record;special_acquisition boolean:=false;partial_replace boolean:=false;related jsonb;prior_event jsonb;active_lot jsonb;replacement_tx uuid;replacement_lot uuid;reversed_units numeric;refund_net numeric;remain_units numeric;remain_net numeric;remain_fee numeric;remain_gross numeric;unitcost numeric;priorreal jsonb:=public.rbr_rat(0);q numeric;net numeric;fee numeric;price numeric;gross numeric;txid uuid;lid uuid;aftercash numeric;beforecash numeric;
begin
 if not public.exception_owner(u) then raise exception 'Approved owner required';end if;
 select * into c from public.finova_fund_source_commits where id=p_id and user_id=u and not exists(select 1 from public.finova_fund_source_commits k where k.predecessor=p_id);
 select * into r from public.finova_fund_source_reviews where id=p_id and user_id=u;
 if c.id is null or r.id is null or not exists(select 1 from public.finova_fund_source_confirmations k where k.id=r.id and k.digest=r.digest and k.reviewer not in(r.user_id,r.custodian)) or not public.distribution_owner_portfolio(u,c.portfolio_id) then raise exception 'Active independently reviewed private fund source required';end if;
 m:=r.manifest;cfg:=m->'economic_activation';v:=public.finova_fund_project(m);
 if coalesce(cfg->>'mode','') not in('current_native_fund','dated_native_fund') or c.cutoff<>today or v->'coverage_complete' is distinct from 'true'::jsonb or v->>'currency' not in('SAR','USD') or jsonb_typeof(cfg->'lot_links') is distinct from 'array' then raise exception 'Explicit current same-native reviewed economic activation required';end if;
 select z.* into a from public.accounts z join public.investment_portfolios p on p.account_id=z.id where p.id=c.portfolio_id and z.user_id=u;
 if a.id is null or a.type<>'Investment' or a.currency<>v->>'currency' or (select count(*) from public.investment_portfolios where account_id=a.id)<>1 or public.distribution_cash_authority_held(a.id) or exists(select 1 from public.distribution_source_commits d where d.user_id=u and d.portfolio_id=c.portfolio_id) then raise exception 'Other native source, shared cash or multi-portfolio custody held';end if;
 if c.predecessor is not null and not exists(select 1 from public.finova_fund_economic_postings where id=c.predecessor and user_id=u) then
  select * into oldc from public.finova_fund_source_commits where id=c.predecessor and user_id=u and portfolio_id=c.portfolio_id;
  pending_prior:=oldc.id is not null and not exists(select 1 from jsonb_array_elements(oldc.result->'events') z where z->>'kind' not in('order_requested','order_execution','execution_void_before_settlement','order_rejected','order_canceled'))
   and (oldc.result->>'closing_cash')::numeric=(oldc.result->>'opening_cash')::numeric and (oldc.result->>'closing_units')::numeric=(oldc.result->>'opening_units')::numeric
   and public.rbr_cmp(oldc.result->'closing_fifo_basis',oldc.result->'opening_fifo_basis')=0 and public.rbr_cmp(oldc.result->'realized_net',public.rbr_rat(0))=0;
 end if;
 select * into h from public.holdings where user_id=u and portfolio_id=c.portfolio_id and symbol=c.instrument and holding_type='manual_fund';
 new_holding:=h.id is null;
 if new_holding then
  if cfg->>'mode'<>'dated_native_fund' or (c.predecessor is not null and not pending_prior and not exists(select 1 from public.finova_fund_economic_postings p where p.id=c.predecessor and p.user_id=u and p.after_state->'holding'='null'::jsonb)) or (select count(*) from public.holdings where portfolio_id=c.portfolio_id)<>0 or (cfg->>'new_holding_id' is not null and (cfg->>'new_holding_asset_class' is distinct from 'Mutual Fund' or coalesce(cfg->>'new_holding_zakah_class','') not in('Zakatable','Non-Zakatable'))) or exists(select 1 from public.investment_transactions where portfolio_id=c.portfolio_id and symbol=c.instrument) or exists(select 1 from public.investment_cost_lots where portfolio_id=c.portfolio_id and symbol=c.instrument) or exists(select 1 from public.holdings where id=(cfg->>'new_holding_id')::uuid) or exists(select 1 from public.finova_fund_economic_postings p where p.holding_id=(cfg->>'new_holding_id')::uuid) or public.finova_fund_decimal(m->'opening','units')<>0 or public.finova_fund_decimal(m->'opening','mark')<>0 or jsonb_array_length(m->'opening'->'lots')<>0 then raise exception 'Independent zero opening source and unique new holding required';end if;
  h.id:=(cfg->>'new_holding_id')::uuid;h.symbol:=c.instrument;h.quantity:=0;h.avg_cost:=0;h.realized_pnl:=0;
 elsif (select count(*) from public.holdings where portfolio_id=c.portfolio_id)<>1 then raise exception 'Sole fund holding required';end if;
 if exists(select 1 from public.corporate_action_events where user_id=u and portfolio_id=c.portfolio_id) then raise exception 'Sole nonmarket fund holding and no corporate action conflicts required';end if;
 if not public.finova_fund_external_members_intact(u,a.id) then raise exception 'Prior exact reciprocal source cash member changed';end if;
 if exists(select 1 from public.finova_fund_existing_funding f join public.finova_fund_economic_postings fp on fp.id=f.posting_id left join public.transactions bt on bt.id=f.bank_transaction_id left join public.investment_transactions pt on pt.id=f.provider_transaction_id where fp.user_id=u and fp.account_id=a.id and (to_jsonb(bt) is distinct from f.bank_snapshot or to_jsonb(pt) is distinct from f.provider_snapshot)) then raise exception 'Previously linked exact original funding source changed; reviewed correction required';end if;
 st:=public.finova_ca_state(u,c.portfolio_id,a.id,h.symbol);
 if st is distinct from cfg->'exact_before_state' or cfg->>'cash_book_digest' is distinct from public.distribution_cash_book_digest(a.id) then raise exception 'Exact source-reviewed raw account/holding/lot/cash book CAS preimage required';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(today,'YYYY-MM'),to_char(today+case when extract(day from today)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM'))) then raise exception 'Locked source period';end if;
 if c.predecessor is null or pending_prior then
  if cfg->>'mode'='dated_native_fund' and cfg ? 'initial_funding_links' then funding:=public.finova_fund_initial_linked_funding(u,a.id,c.portfolio_id,a.currency,m);end if;
  if exists(select 1 from public.finova_fund_economic_postings p where p.account_id=a.id) or exists(select 1 from public.investment_transactions t where t.account_id=a.id and t.date::date>=c.period_start and not exists(select 1 from jsonb_array_elements(funding->'members') f where f->>'provider_transaction_id'=t.id::text)) then raise exception 'Existing economic period entries require independent source counterpart';end if;
  beforecash:=public.finova_fund_decimal(m->'opening','cash')+(funding->>'net')::numeric;oldqty:=public.finova_fund_decimal(m->'opening','units');fromday:=c.period_start;
  for l in select value from jsonb_array_elements(m->'opening'->'lots') loop base_lots:=base_lots||jsonb_build_array(jsonb_build_object('id',(l->>'document_sha')||':'||(l->>'ordinal'),'date',l->>'date','units',l->>'units','basis',public.rbr_decimal(l->>'basis')));end loop;
 else
  select * into oldp from public.finova_fund_economic_postings where id=c.predecessor and user_id=u and account_id=a.id and portfolio_id=c.portfolio_id;
  select * into oldc from public.finova_fund_source_commits where id=c.predecessor;
  if oldp.id is null or oldc.id is null or st is distinct from oldp.after_state then raise exception 'Exact preceding economic activation state, no intervening book mutation';end if;
  startidx:=jsonb_array_length(oldc.result->'events');base_lots:=oldc.result->'open_lots';beforecash:=(oldc.result->>'closing_cash')::numeric;oldqty:=(oldc.result->>'closing_units')::numeric;priorreal:=oldc.result->'realized_net';fromday:=oldc.cutoff;
 end if;
 for el in select value from jsonb_array_elements(v->'events') loop idx:=idx+1;if idx<=startidx then continue;end if;eventday:=(el->>'date')::date;
  if cfg->>'mode'='current_native_fund' and eventday<>today then raise exception 'Historical economic recognition held';end if;
  if cfg->>'mode'='dated_native_fund' then
   if eventday<today-30 or eventday>today or coalesce(el->>'source_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' then raise exception 'Bounded exact dated source occurrence required';end if;
   eventat:=(el->>'source_at')::timestamptz;
   if timezone('Asia/Riyadh',eventat)::date<>eventday or eventat>(m->'closing'->>'observed_at')::timestamptz or (lastat is not null and eventat<=lastat) then raise exception 'Exact chronological source occurrence required';end if;lastat:=eventat;
   if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(eventday,'YYYY-MM'),to_char(eventday+case when extract(day from eventday)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM'))) then raise exception 'Locked historical source period';end if;
  end if;new_events:=new_events||jsonb_build_array(el);if el->>'kind' not in('order_settlement_reversal','order_settlement_partial_reversal','distribution_reversal','execution_void_before_settlement','order_canceled','order_rejected') then allrev:=false;end if;

 end loop;
 -- Same original physical source occurrence cannot be economically claimed
 -- by the ordinary market writer or its source journal. Never compare by amount/date.
 for el in select value from jsonb_array_elements(new_events) loop
  if el->>'ordinal'~'^[0-9]+$' then
   if el->>'ordinal'!~'^[1-9][0-9]*$' then raise exception 'Canonical positive physical source ordinal required';end if;
   if to_regclass('public.finova_market_order_occurrences') is not null then
    execute 'select exists(select 1 from public.finova_market_order_occurrences where user_id=$1 and document_sha=$2 and ordinal::text=$3)' into collision using u,el->>'document_sha',coalesce(nullif(trim(leading '0' from el->>'ordinal'),''),'0');
    if collision then raise exception 'Original source occurrence already claimed by separate market order journal';end if;
   end if;
   if to_regclass('public.finova_market_execution_source_claims') is not null then
    execute 'select exists(select 1 from public.finova_market_execution_source_claims where user_id=$1 and document_sha=$2 and ordinal::text=$3)' into collision using u,el->>'document_sha',coalesce(nullif(trim(leading '0' from el->>'ordinal'),''),'0');
    if collision then raise exception 'Original source occurrence already claimed by separate market execution';end if;
   end if;
  end if;
 end loop;
 if cfg->>'mode'='dated_native_fund' and cfg ? 'new_external_cash_links' then external:=public.finova_fund_external_cash_preflight(u,a.id,a.currency,m,v,new_events);end if;
 for el in select value from jsonb_array_elements(new_events) where value->>'kind' in('contribution','withdrawal','funding_return') loop
  if not ((el->>'kind'='contribution' and exists(select 1 from jsonb_array_elements(funding->'members') f where f->>'source_occurrence'=(el->>'document_sha')||':'||(el->>'ordinal'))) or exists(select 1 from jsonb_array_elements(external->'members') f where f->>'source_occurrence'=(el->>'document_sha')||':'||(el->>'ordinal'))) then raise exception 'External native funding needs exact reciprocal bank source; no isolated cash posting';end if;
 end loop;
 if jsonb_array_length(new_events)=0 then raise exception 'No new current source occurrences';end if;
 if a.balance<>beforecash or h.quantity<>oldqty then raise exception 'Independent before cash and units differ from raw book';end if;
 -- Match every positive raw lot to the independently reviewed opening/predecessor lot.
 for l in select value from jsonb_array_elements(base_lots) loop
  select value into link from jsonb_array_elements(cfg->'lot_links') where value->>'source_id'=l->>'id';
  if not found or (select count(*) from jsonb_array_elements(cfg->'lot_links') z where z->>'source_id'=l->>'id')<>1 then raise exception 'Exact source-to-book opening lot membership required';end if;
  select value into sl from jsonb_array_elements(st->'lots') where value->>'id'=link->>'book_id';
  if not found or (sl->>'quantity_remaining')::numeric<>(l->>'units')::numeric or sl->>'book_currency'<>a.currency or sl->>'acquisition_date'<>l->>'date' or public.rbr_cmp(public.rbr_decimal(((sl->>'quantity_remaining')::numeric*(sl->>'cost_per_share')::numeric)::text),l->'basis')<>0 then raise exception 'Exact raw lot source units/basis/date mismatch';end if;
  expected_lots:=expected_lots+1;oldbasis:=public.rbr_op(oldbasis,l->'basis','+');
 end loop;
 if expected_lots<>(select count(*) from jsonb_array_elements(st->'lots') where (value->>'quantity_remaining')::numeric>0) or expected_lots<>jsonb_array_length(cfg->'lot_links') or expected_lots<>(select count(distinct value->>'book_id') from jsonb_array_elements(cfg->'lot_links')) or public.rbr_cmp(public.rbr_decimal((h.avg_cost*h.quantity)::text),oldbasis)<>0 then raise exception 'Full opening lot quantity and carrying basis required';end if;
 final_lots:=v->'open_lots';newbasis:=v->'closing_fifo_basis';newqty:=(v->>'closing_units')::numeric;aftercash:=public.finova_fund_money2((v->>'closing_cash')::numeric);mark:=public.finova_fund_money2((v->>'closing_mark')::numeric);markprice:=public.finova_fund_decimal(cfg,'closing_mark_price');markat:=(cfg->>'mark_observed_at')::timestamptz;
 if newqty<>trunc(newqty,6) or markprice<>trunc(markprice,4) or markprice*newqty<>mark or markat is null or timezone('Asia/Riyadh',markat)::date<>today or markat>clock_timestamp() or (h.price_updated_at is not null and markat<h.price_updated_at) or cfg->>'mark_observed_at' is distinct from m->'closing'->>'observed_at' then raise exception 'Exact finite separately reviewed closing unit price, total and provider observation required';end if;
 basisn:=public.finova_fund_finite_frac(newbasis,2);avg:=case when newqty=0 then 0 else public.finova_fund_finite_frac(public.rbr_op(newbasis,public.rbr_decimal(newqty::text),'/'),4) end;rd:=public.finova_fund_finite_frac(public.rbr_op(v->'realized_net',priorreal,'-'),2);unrealized:=public.finova_fund_money2(mark-basisn);
 -- A separately confirmed partial acquisition reversal or a later full remainder
 -- can archive only the exact active source-generated acquisition, never legacy raw.
 -- Source cash event dates remain explicit; active replacement is same-period only.
 if oldp.id is not null and allrev and (select count(*) from jsonb_array_elements(new_events) z where z->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal','distribution_reversal'))=1 then
  select value into related from jsonb_array_elements(new_events) where value->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal');
  if related is not null then
   select me.*,po.holding_id as posted_holding_id into member from public.finova_fund_economic_members me join public.finova_fund_economic_postings po on po.id=me.posting_id
   where po.user_id=u and po.account_id=a.id and po.portfolio_id=c.portfolio_id and me.disposition='active_generated' and me.source_event->>'execution_ref'=related->>'execution_ref' and me.book_snapshot->>'type'='buy' and not exists(select 1 from public.finova_fund_economic_archives ar where ar.member_id=me.id);
   if found then special_acquisition:=related->>'kind'='order_settlement_partial_reversal' or member.posting_id<>oldp.id or member.source_event->>'kind'='order_settlement_partial_reversal';end if;
  end if;
 end if;
 if special_acquisition then
  partial_replace:=related->>'kind'='order_settlement_partial_reversal';mode_:=case when partial_replace then 'acquisition_partial_replace' else 'acquisition_remainder_archive' end;
  x:=v->'execution_states'->(related->>'execution_ref');ord:=v->'order_states'->(related->>'order_ref');
  select * into rawrow from public.investment_transactions t where t.id=member.transaction_id and t.user_id=u and t.account_id=a.id and t.portfolio_id=c.portfolio_id;
  select value into active_lot from jsonb_array_elements(st->'lots') where value->>'id'=member.lot_id::text;
  if rawrow.id is null or active_lot is null or to_jsonb(rawrow)-'updated_at' is distinct from member.book_snapshot or member.posted_holding_id is distinct from h.id or rawrow.type<>'buy' or (active_lot->>'quantity_remaining')::numeric<>rawrow.quantity or (active_lot->>'quantity_remaining')::numeric*(active_lot->>'cost_per_share')::numeric<>rawrow.total
   or rawrow.date::date<>(x->>'settlement_date')::date or to_char(rawrow.date::date,'YYYY-MM')<>to_char((related->>'date')::date,'YYYY-MM') or (extract(day from rawrow.date::date)>=28)<>(extract(day from (related->>'date')::date)>=28) or ord->>'direction' not in('subscription','reinvestment')
   or exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(rawrow.date::date,'YYYY-MM'),to_char(rawrow.date::date+case when extract(day from rawrow.date::date)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM')))
   then raise exception 'Exact active generated acquisition and same original cash reporting period required';end if;
  reversed_units:=public.finova_fund_decimal(related,'units');refund_net:=public.finova_fund_money2(public.finova_fund_decimal(related,'net'));
  remain_units:=rawrow.quantity-reversed_units;remain_net:=rawrow.total-refund_net;remain_fee:=rawrow.fees-public.finova_fund_money2(public.finova_fund_decimal(related,'fee'));remain_gross:=remain_net-remain_fee;
  if remain_units<0 or remain_net<0 or remain_fee<0 or newqty<>oldqty-reversed_units or aftercash<>beforecash+refund_net or remain_units is distinct from (x->>'remaining_settled_units')::numeric or remain_net is distinct from (x->>'remaining_settled_net')::numeric or remain_fee is distinct from (x->>'remaining_settled_fee')::numeric or remain_gross is distinct from (x->>'remaining_settled_gross')::numeric then raise exception 'Exact active acquisition remaining economics differ';end if;
  select value into link from jsonb_array_elements(cfg->'lot_links') where value->>'book_id'=member.lot_id::text;
  if not found then raise exception 'Exact current source lot link required';end if;
  select value into sl from jsonb_array_elements(final_lots) where value->>'id'=link->>'source_id';
  if partial_replace then
   replacement_tx:=(related->>'economic_replacement_transaction_id')::uuid;replacement_lot:=(related->>'economic_replacement_lot_id')::uuid;
   if replacement_tx is null or replacement_lot is null or replacement_tx=member.transaction_id or replacement_lot=member.lot_id or remain_units<=0 or remain_units<>trunc(remain_units,6) or remain_net<>trunc(remain_net,2) or remain_fee<>trunc(remain_fee,2) or remain_units*rawrow.price<>remain_gross or remain_units*(active_lot->>'cost_per_share')::numeric<>remain_net or sl is null or (sl->>'units')::numeric<>remain_units or public.rbr_cmp(sl->'basis',public.rbr_decimal(remain_net::text))<>0 or exists(select 1 from public.investment_transactions where id=replacement_tx) or exists(select 1 from public.investment_cost_lots where id=replacement_lot) or exists(select 1 from public.finova_fund_economic_members where transaction_id=replacement_tx or lot_id=replacement_lot)
    then raise exception 'Exact finite remaining active acquisition and new reviewed supersession IDs required';end if;
  elsif remain_units<>0 or remain_net<>0 or remain_fee<>0 or sl is not null then raise exception 'Exact source full remainder reversal required';end if;
  for link in select value from jsonb_array_elements(cfg->'lot_links') where value->>'book_id'<>member.lot_id::text loop
   select value into l from jsonb_array_elements(st->'lots') where value->>'id'=link->>'book_id';
   select value into sl from jsonb_array_elements(final_lots) where value->>'id'=link->>'source_id';
   if l is null or sl is null or (sl->>'units')::numeric<>(l->>'quantity_remaining')::numeric or public.rbr_cmp(sl->'basis',public.rbr_decimal(((l->>'quantity_remaining')::numeric*(l->>'cost_per_share')::numeric)::text))<>0 then raise exception 'Unrelated original lot must remain unchanged';end if;
  end loop;
  archive_holding:=not partial_replace and newqty=0 and jsonb_array_length(st->'trades')=1 and jsonb_array_length(st->'lots')=1 and exists(select 1 from public.finova_fund_economic_postings po where po.user_id=u and po.portfolio_id=c.portfolio_id and po.holding_id=h.id and po.before_state->'holding'='null'::jsonb);
  if archive_holding and (mark<>0 or avg<>0 or h.realized_pnl+rd<>0) then raise exception 'Original generated acquisition holding absence must restore exactly';end if;
  rows:=jsonb_build_array(jsonb_build_object('member_id',member.id,'transaction_id',member.transaction_id,'lot_id',member.lot_id,'source_event',related,'book_snapshot',member.book_snapshot,'replacement_transaction_id',replacement_tx,'replacement_lot_id',replacement_lot,'remaining_quantity',trim_scale(remain_units)::text,'remaining_net',trim_scale(remain_net)::text,'remaining_fee',trim_scale(remain_fee)::text,'remaining_price',trim_scale(rawrow.price)::text,'remaining_cost_per_share',active_lot->>'cost_per_share','original_settlement_date',rawrow.date::text,'original_acquisition_date',active_lot->>'acquisition_date','actual_refund_date',related->>'date','actual_refund_net',trim_scale(refund_net)::text));
 elsif oldp.id is not null and allrev and exists(select 1 from jsonb_array_elements(new_events) z where z->>'kind' in('order_settlement_reversal','distribution_reversal')) then
  -- Latest full source-generated batch archive only; never inverse trades or pre-existing deletion.
  mode_:='archive_latest';archive_holding:=oldp.before_state->'holding'='null'::jsonb;
  if exists(select 1 from public.finova_fund_economic_archives ar join public.finova_fund_economic_members me on me.id=ar.member_id where me.posting_id=oldp.id) then raise exception 'Prior generated batch already archived';end if;
  for member in select * from public.finova_fund_economic_members where posting_id=oldp.id and disposition='active_generated' loop
   prior_event:=member.source_event;
   select value into related from jsonb_array_elements(new_events) where (prior_event->>'kind'='order_settlement' and value->>'kind'='order_settlement_reversal' and value->>'execution_ref'=prior_event->>'execution_ref') or (prior_event->>'kind'='distribution' and value->>'kind'='distribution_reversal' and value->>'distribution_ref'=prior_event->>'reference');
   if not found or exists(select 1 from public.period_locks where user_id=u and year_month in(to_char((prior_event->>'date')::date,'YYYY-MM'),to_char((prior_event->>'date')::date+case when extract(day from (prior_event->>'date')::date)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM'))) then raise exception 'All latest generated members need independent full reversal and unlocked prior period';end if;
   select * into rawrow from public.investment_transactions where id=member.transaction_id and user_id=u and account_id=a.id;
   if not found or to_jsonb(rawrow)-'updated_at' is distinct from member.book_snapshot then raise exception 'Generated original book preimage changed';end if;
   rows:=rows||jsonb_build_array(jsonb_build_object('member_id',member.id,'transaction_id',member.transaction_id,'lot_id',member.lot_id,'source_event',related,'book_snapshot',member.book_snapshot));
  end loop;
  if archive_holding and (newqty<>0 or mark<>0 or avg<>0 or h.realized_pnl+rd<>0) then raise exception 'Generated new holding absence must be exactly restored';end if;
  if jsonb_array_length(rows)=0 or (select count(*) from jsonb_array_elements(new_events) z where z->>'kind' in('order_settlement_reversal','distribution_reversal'))<>jsonb_array_length(rows) or aftercash<>(oldp.before_state->'account'->>'balance')::numeric or newqty<>coalesce((oldp.before_state->'holding'->>'quantity')::numeric,0) or avg<>coalesce((oldp.before_state->'holding'->>'avg_cost')::numeric,0) or h.realized_pnl+rd<>coalesce((oldp.before_state->'holding'->>'realized_pnl')::numeric,0) then raise exception 'Full latest source-generated batch economics do not reverse exactly';end if;
 else
  for el in select value from jsonb_array_elements(new_events) loop
   kind:=el->>'kind';src:=(el->>'document_sha')||':'||(el->>'ordinal');x:=null;ord:=null;id_:=el->>'reference';
   if kind='order_settlement' then
    x:=v->'execution_states'->(el->>'execution_ref');ord:=v->'order_states'->(el->>'order_ref');
    if x is null or ord is null or x->'settled' is distinct from 'true'::jsonb then raise exception 'Missing exact source settled execution';end if;
    if x->'reversed'='true'::jsonb then
      if not exists(select 1 from jsonb_array_elements(new_events) z where z->>'kind'='order_settlement_reversal' and z->>'execution_ref'=el->>'execution_ref') then raise exception 'Older posted economic reversal requires latest exact archive';end if;continue;
    end if;
    effective_trades:=effective_trades+1;
    if (el->>'date')::date=any(trade_dates) or exists(select 1 from public.investment_transactions t where t.account_id=a.id and t.type in('buy','sell') and t.date::date=(el->>'date')::date) then raise exception 'Multiple same-day effective trades require exact canonical chronology, not legacy date order';end if;
    trade_dates:=array_append(trade_dates,(el->>'date')::date);
    q:=(x->>'units')::numeric;net:=public.finova_fund_money2((x->>'net')::numeric);fee:=public.finova_fund_money2((x->>'fee')::numeric);gross:=public.finova_fund_money2((x->>'gross')::numeric);
    execday:=(x->>'date')::date;settledday:=(el->>'date')::date;delayed:=execday<>settledday;cross_period:=to_char(execday,'YYYY-MM')<>to_char(settledday,'YYYY-MM') or (extract(day from execday)>=28)<>(extract(day from settledday)>=28);recognition_date:=null;
    if x->>'price_authority'<>'executed_exact' or q<>trunc(q,6) or (x->>'price')::numeric<>trunc((x->>'price')::numeric,4) then raise exception 'Rounded or nonrepresentable source execution stays source-only';end if;price:=(x->>'price')::numeric;
    if delayed then
     select value into execsource from jsonb_array_elements(v->'events') where value->>'kind'='order_execution' and value->>'reference'=el->>'execution_ref';
     if cfg->>'mode'<>'dated_native_fund' or cfg->'allow_delayed_native_settlement' is distinct from 'true'::jsonb or execsource is null or execday>=settledday or settledday-execday>(case when cross_period then 30 else 7 end) or execday<today-30
      or coalesce(execsource->>'source_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' or coalesce(el->>'source_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$'
      or exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(execday,'YYYY-MM'),to_char(execday+case when extract(day from execday)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM')))
      or exists(select 1 from public.investment_transactions t where t.account_id=a.id and t.symbol=h.symbol and t.type in('buy','sell') and t.date::date between execday and settledday)
      or exists(select 1 from jsonb_each(v->'execution_states') ex where ex.key<>el->>'execution_ref' and ex.value->'settled'='true'::jsonb and ex.value->'reversed' is distinct from 'true'::jsonb and ((ex.value->>'date')::date between execday and settledday or (ex.value->>'settlement_date')::date between execday and settledday))
      then raise exception 'Delayed settlement requires independently reviewed dates and no overlapping executed trades';end if;
     execat:=(execsource->>'source_at')::timestamptz;if timezone('Asia/Riyadh',execat)::date<>execday or execat>=(el->>'source_at')::timestamptz then raise exception 'Exact execution timestamp precedes settlement required';end if;
     if cross_period then
      period_boundary:=greatest((date_trunc('month',settledday)-interval '1 day')::date,case when extract(day from settledday)>=28 then make_date(extract(year from settledday)::int,extract(month from settledday)::int,27) else (date_trunc('month',settledday)-interval '1 month'+interval '26 day')::date end);
      if cfg->'allow_cross_period_settlement' is distinct from 'true'::jsonb or el->>'cross_period_cash_authority' is distinct from 'provider_settled_cash' or el->>'cash_settlement_date' is distinct from settledday::text or oldc.id is null or oldc.cutoff<period_boundary or oldc.cutoff>=settledday or oldc.cutoff<execday
        or oldc.result->'coverage_complete' is distinct from 'true'::jsonb or oldc.result->'execution_states'->(el->>'execution_ref')->'settled' is distinct from 'false'::jsonb or oldc.result->'execution_states'->(el->>'execution_ref')->'voided' is distinct from 'false'::jsonb then raise exception 'Cross-period delayed settlement requires exact prior boundary pending source and independent cash date';end if;
      if ord->>'direction'='redemption' then
       if el->>'earned_recognition_authority' is distinct from 'provider_realized_recognition' or el->>'earned_recognition_date' is distinct from settledday::text then raise exception 'Cross-period redemption earned recognition differs or missing; source-only until exact consumer mapping';end if;
       recognition_date:=settledday;
      end if;
     end if;
    end if;
    textnote:=case when delayed then 'Independent native fund source; executed '||execday::text||'; cash settled '||settledday::text||' (book date is settlement)' else 'Independent native fund settled source' end;
    txid:=(el->>'economic_transaction_id')::uuid;if txid is null then raise exception 'Independently reviewed new settlement transaction id required';end if;lid:=null;
    if ord->>'direction'<>'redemption' then
      lid:=(el->>'economic_lot_id')::uuid;unitcost:=public.finova_fund_finite_frac(public.rbr_op(public.rbr_decimal(net::text),public.rbr_decimal(q::text),'/'),4);if lid is null then raise exception 'Independently reviewed new exact lot id required';end if;
      select value into sl from jsonb_array_elements(final_lots) where value->>'id'=src;
      if sl is null then q:=0;else q:=(sl->>'units')::numeric;if q<>trunc(q,6) or q>(x->>'units')::numeric or public.rbr_cmp(sl->'basis',public.rbr_decimal((q*unitcost)::text))<>0 then raise exception 'Exact new settled lot source discrepancy';end if;end if;
      newlot:=jsonb_build_object('id',lid,'source_id',src,'date',x->>'date','quantity',q::text,'unit_cost',unitcost::text,'transaction_id',txid);newlots:=newlots||jsonb_build_array(newlot);q:=(x->>'units')::numeric;
    end if;
    rows:=rows||jsonb_build_array(jsonb_build_object('source_event',el,'transaction_id',txid,'lot_id',lid,'type',case when ord->>'direction'='redemption' then 'sell' else 'buy' end,'date',el->>'date','execution_date',execday,'settlement_date',settledday,'delayed_settlement',delayed,'cross_period_settlement',cross_period,'earned_recognition_date',recognition_date,'note',textnote,'quantity',q::text,'price',price::text,'net',net::text,'fee',fee::text));
   elsif kind='distribution' then
    if exists(select 1 from jsonb_array_elements(new_events) z where z->>'kind'='distribution_reversal' and z->>'distribution_ref'=id_) then continue;end if;
    net:=public.finova_fund_money2(public.finova_fund_decimal(el,'net'));txid:=(el->>'economic_transaction_id')::uuid;if txid is null then raise exception 'Independent source dividend id required';end if;
    rows:=rows||jsonb_build_array(jsonb_build_object('source_event',el,'transaction_id',txid,'lot_id',null,'type','dividend','date',el->>'date','quantity','0','price','0','net',net::text,'fee','0'));
   elsif kind='order_settlement_partial_reversal' then raise exception 'Partial reversal requires an exact existing active generated acquisition';
   elsif kind in('order_settlement_reversal','distribution_reversal') then
    if not exists(select 1 from jsonb_array_elements(new_events) z where (kind='order_settlement_reversal' and z->>'kind'='order_settlement' and z->>'execution_ref'=el->>'execution_ref') or (kind='distribution_reversal' and z->>'kind'='distribution' and z->>'reference'=el->>'distribution_ref')) then raise exception 'Older reversal requires exact latest generated book archive';end if;
   end if;
  end loop;
  for link in select value from jsonb_array_elements(cfg->'lot_links') loop
   select value into sl from jsonb_array_elements(final_lots) where value->>'id'=link->>'source_id';
   select value into l from jsonb_array_elements(st->'lots') where value->>'id'=link->>'book_id';
   q:=case when sl is null then 0 else (sl->>'units')::numeric end;
   if q<>trunc(q,6) or q>(l->>'quantity_remaining')::numeric or (q>0 and public.rbr_cmp(sl->'basis',public.rbr_decimal((q*(l->>'cost_per_share')::numeric)::text))<>0) then raise exception 'Exact resulting source lot allocation differs';end if;
   lotupdates:=lotupdates||jsonb_build_array(jsonb_build_object('id',link->>'book_id','before_quantity',l->>'quantity_remaining','after_quantity',q::text));
  end loop;
  if jsonb_array_length(final_lots)<>(select count(*) from jsonb_array_elements(lotupdates) z where (z->>'after_quantity')::numeric>0)+(select count(*) from jsonb_array_elements(newlots) z where (z->>'quantity')::numeric>0) then raise exception 'Final source lot membership incomplete';end if;
  if beforecash+(external->>'net')::numeric+(select coalesce(sum(case when z->>'type'='buy' then -(z->>'net')::numeric else (z->>'net')::numeric end),0) from jsonb_array_elements(rows) z)<>aftercash then raise exception 'Exact effective cash posting bridge differs';end if;
 end if;
 if new_holding and h.id is null then
  if newqty<>0 or mark<>0 or avg<>0 or rd<>0 or jsonb_array_length(rows)<>0 or jsonb_array_length(external->'members')=0 then raise exception 'No holding is allowed only for exact external cash-only source scope';end if;new_holding:=false;keep_absent_holding:=true;
 end if;
 return jsonb_build_object('mode',mode_,'account_id',a.id,'portfolio_id',c.portfolio_id,'holding_id',h.id,'symbol',h.symbol,'currency',a.currency,'before_state',st,'before_cash',trim_scale(beforecash)::text,'after_cash',trim_scale(aftercash)::text,'after_quantity',trim_scale(newqty)::text,'after_average',trim_scale(avg)::text,'after_mark',trim_scale(mark)::text,'after_mark_price',trim_scale(markprice)::text,'after_mark_at',markat,'after_unrealized',trim_scale(unrealized)::text,'after_realized',trim_scale(public.finova_fund_money2(h.realized_pnl+rd))::text,'basis',trim_scale(basisn)::text,'effective_rows',rows,'lot_updates',lotupdates,'new_lot',newlot,'new_lots',newlots,'new_holding',new_holding,'new_holding_asset_class',cfg->>'new_holding_asset_class','new_holding_zakah_class',cfg->>'new_holding_zakah_class','archive_holding',archive_holding,'keep_absent_holding',keep_absent_holding,'source_only_pending_predecessor',pending_prior,'external_cash',external,'external_cash_count',jsonb_array_length(external->'members'),'external_cash_summary',case when jsonb_array_length(external->'members')>0 then jsonb_build_object('bank_before',(external->>'bank_before'),'bank_after',(external->>'bank_after'),'native_provider_net',external->>'net','occurrences',(select jsonb_agg(jsonb_build_object('kind',x0->'provider_source_event'->>'kind','date',x0->>'bank_source_date','signed_native',x0->>'signed_native')) from jsonb_array_elements(external->'members') x0)) else null end,'source_events',new_events,'initial_linked_funding',funding->'members','predecessor',c.predecessor,'prior_before_state',case when mode_='archive_latest' then oldp.before_state else null end,'financial_posting',false,'provider_order_sent',false);
end$$;
create function public.apply_my_finova_fund_economic(p_id uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();v jsonb;st jsonb;after_ jsonb;prior jsonb;aid uuid;pid uuid;hid uuid;x jsonb;l jsonb;el jsonb;member jsonb;src text;hash_ text;tx_id uuid;lot_id uuid;book jsonb;lotbook jsonb;disposition text;rawlot public.investment_cost_lots%rowtype;orig_tx uuid;rows jsonb;delta int:=0;oldid uuid;oldbook jsonb;before_qty numeric;after_qty numeric;
begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit owner economic approval required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.investment_portfolios,public.transactions,public.investment_transactions,public.holdings,public.investment_cost_lots,public.corporate_action_events,public.account_shares,public.period_locks,public.finova_fund_source_commits,public.finova_fund_economic_postings,public.finova_fund_economic_members,public.finova_fund_economic_archives,public.finova_fund_existing_funding,public.finova_fund_external_cash_members in share row exclusive mode;
 if exists(select 1 from public.finova_fund_economic_postings where id=p_id and user_id=u) then return jsonb_build_object('status','already_posted','financial_posting',false);end if;
 v:=public.finova_fund_economic_preflight(u,p_id);st:=v->'before_state';aid:=(v->>'account_id')::uuid;pid:=(v->>'portfolio_id')::uuid;hid:=(v->>'holding_id')::uuid;rows:=v->'effective_rows';
 insert into public.finova_fund_economic_gate values(txid_current(),u,aid,pid);
 if v->>'mode' in('acquisition_partial_replace','acquisition_remainder_archive') then
  x:=rows->0;tx_id:=(x->>'transaction_id')::uuid;lot_id:=(x->>'lot_id')::uuid;
  select * into rawlot from public.investment_cost_lots where id=lot_id and user_id=u and portfolio_id=pid and source_transaction_id=tx_id;
  if not found or not st->'lots' @>jsonb_build_array(to_jsonb(rawlot)) then raise exception 'Generated acquisition supersession exact lot preimage differs';end if;
  delete from public.investment_cost_lots where id=lot_id and user_id=u and portfolio_id=pid;if not found then raise exception 'Acquisition lot archive CAS failed';end if;
  delete from public.investment_transactions t where id=tx_id and user_id=u and account_id=aid and to_jsonb(t)-'updated_at'=x->'book_snapshot';if not found then raise exception 'Acquisition original settlement archive CAS failed';end if;delta:=-1;
  if v->>'mode'='acquisition_partial_replace' then
   tx_id:=(x->>'replacement_transaction_id')::uuid;lot_id:=(x->>'replacement_lot_id')::uuid;hash_:=encode(sha256(convert_to((x->'source_event')::text,'UTF8')),'hex');
   insert into public.investment_transactions(id,user_id,account_id,portfolio_id,type,symbol,date,currency,total,quantity,price,fees,note,idempotency_key)
   values(tx_id,u,aid,pid,'buy',v->>'symbol',x->>'original_settlement_date',v->>'currency',(x->>'remaining_net')::numeric,(x->>'remaining_quantity')::numeric,(x->>'remaining_price')::numeric,(x->>'remaining_fee')::numeric,'Source acquisition partial refund '||(x->>'actual_refund_date')||'; original cash settlement '||(x->>'original_settlement_date')||'; remaining active economics; original retained','reviewed-native-fund-partial:'||hash_);
   insert into public.investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id)
   values(lot_id,u,pid,v->>'symbol',rawlot.market,(x->>'original_acquisition_date')::date,(x->>'remaining_quantity')::numeric,(x->>'remaining_cost_per_share')::numeric,v->>'currency',tx_id);delta:=0;
  end if;
 elsif v->>'mode'='archive_latest' then
  prior:=v->'prior_before_state';
  for x in select value from jsonb_array_elements(rows) loop
   tx_id:=(x->>'transaction_id')::uuid;lot_id:=(x->>'lot_id')::uuid;
   if lot_id is not null then
    select * into rawlot from public.investment_cost_lots where id=lot_id and user_id=u and portfolio_id=pid and source_transaction_id=tx_id;
    if not found or not st->'lots' @>jsonb_build_array(to_jsonb(rawlot)) then raise exception 'Generated lot archive preimage differs';end if;
    delete from public.investment_cost_lots where id=lot_id and user_id=u and portfolio_id=pid;if not found then raise exception 'Generated lot archive CAS failed';end if;
   end if;
   delete from public.investment_transactions t where id=tx_id and user_id=u and account_id=aid and to_jsonb(t)-'updated_at'=x->'book_snapshot';if not found then raise exception 'Generated settlement archive CAS failed';end if;
   delta:=delta-1;
  end loop;
  for l in select value from jsonb_array_elements(prior->'lots') loop
   oldid:=(l->>'id')::uuid;select value into oldbook from jsonb_array_elements(st->'lots') where value->>'id'=l->>'id';
   if not found or (oldbook-'quantity_remaining') is distinct from (l-'quantity_remaining') then raise exception 'Prior original lot metadata differs';end if;
   update public.investment_cost_lots set quantity_remaining=(l->>'quantity_remaining')::numeric where id=oldid and user_id=u and portfolio_id=pid and quantity_remaining=(oldbook->>'quantity_remaining')::numeric;if not found then raise exception 'Restore exact original lot allocation failed';end if;
  end loop;
 else
  for x in select value from jsonb_array_elements(rows) loop
   tx_id:=(x->>'transaction_id')::uuid;hash_:=encode(sha256(convert_to((x->'source_event')::text,'UTF8')),'hex');
   insert into public.investment_transactions(id,user_id,account_id,portfolio_id,type,symbol,date,currency,total,quantity,price,fees,note,idempotency_key) values(tx_id,u,aid,pid,x->>'type',v->>'symbol',x->>'date',v->>'currency',(x->>'net')::numeric,(x->>'quantity')::numeric,(x->>'price')::numeric,(x->>'fee')::numeric,coalesce(x->>'note','Independent native fund settled source'),'reviewed-native-fund-settlement:'||hash_);
   delta:=delta+1;
  end loop;
  for l in select value from jsonb_array_elements(v->'lot_updates') loop
   before_qty:=(l->>'before_quantity')::numeric;after_qty:=(l->>'after_quantity')::numeric;if before_qty=after_qty then continue;end if;
   update public.investment_cost_lots set quantity_remaining=after_qty where id=(l->>'id')::uuid and user_id=u and portfolio_id=pid and quantity_remaining=before_qty;if not found then raise exception 'Exact source lot CAS failed';end if;
  end loop;
  for l in select value from jsonb_array_elements(v->'new_lots') loop
   insert into public.investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values((l->>'id')::uuid,u,pid,v->>'symbol','Other',(l->>'date')::date,(l->>'quantity')::numeric,(l->>'unit_cost')::numeric,v->>'currency',(l->>'transaction_id')::uuid);
  end loop;
 end if;
 update public.accounts set balance=(v->>'after_cash')::numeric where id=aid and user_id=u and balance=(v->>'before_cash')::numeric;if not found then raise exception 'Fund source cash CAS failed';end if;
 -- External transfer pair is posted once, atomically with the fund source ledger.
 if jsonb_array_length(v->'external_cash'->'members')>0 then
  for x in select value from jsonb_array_elements(v->'external_cash'->'members') loop
   tx_id:=(x->>'bank_transaction_id')::uuid;lot_id:=(x->>'provider_transaction_id')::uuid;
   insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,"budgetCategory",budget_category,status,"transferGroupId",transfer_group_id,"transferRole",transfer_role,note,created_at,updated_at)
   values(tx_id,u,(x->>'bank_account_id')::uuid,(x->>'bank_source_date')::date,'Independently reviewed native fund transfer',-(x->>'signed_native')::numeric,case when (x->>'signed_native')::numeric>0 then 'expense' else 'income' end,'Transfer',null,null,'Approved',(x->>'transfer_group_id')::uuid,(x->>'transfer_group_id')::uuid,case when (x->>'signed_native')::numeric>0 then 'principal_out' else 'principal_in' end,case when (x->>'signed_native')::numeric>0 then 'principal_out' else 'principal_in' end,'Exact reciprocal native fund source transfer',now(),now());
   insert into public.investment_transactions(id,user_id,account_id,date,type,symbol,quantity,price,total,currency,linked_cash_account_id,fees,note,idempotency_key)
   values(lot_id,u,aid,x->>'bank_source_date',case when (x->>'signed_native')::numeric>0 then 'deposit' else 'withdrawal' end,'CASH',0,0,abs((x->>'signed_native')::numeric),v->>'currency',(x->>'bank_account_id')::uuid,0,'Exact reciprocal native fund source transfer','reviewed-native-fund-external:'||(x->>'source_occurrence'));
  end loop;
  update public.accounts set balance=(v->'external_cash'->>'bank_after')::numeric where id=(v->'external_cash'->'members'->0->>'bank_account_id')::uuid and user_id=u and balance=(v->'external_cash'->>'bank_before')::numeric;if not found then raise exception 'Exact reciprocal bank cash CAS failed';end if;
 end if;
 if (v->>'keep_absent_holding')::boolean then null;
 elsif (v->>'archive_holding')::boolean then
  delete from public.holdings where id=hid and user_id=u and portfolio_id=pid;if not found then raise exception 'Generated holding archive CAS failed';end if;
 elsif (v->>'new_holding')::boolean then
  if (v->>'after_quantity')::numeric<=0 then raise exception 'First fund acquisition must leave positive source units';end if;
  insert into public.holdings(id,user_id,portfolio_id,symbol,name,holding_type,asset_class,zakah_class,acquisition_date,quantity,avg_cost,current_value,current_price,price_updated_at,unrealized_pnl,realized_pnl) values(hid,u,pid,v->>'symbol',v->>'symbol','manual_fund',v->>'new_holding_asset_class',v->>'new_holding_zakah_class',(select min((x0->>'date')::date) from jsonb_array_elements(v->'new_lots') x0),(v->>'after_quantity')::numeric,(v->>'after_average')::numeric,(v->>'after_mark')::numeric,(v->>'after_mark_price')::numeric,(v->>'after_mark_at')::timestamptz,(v->>'after_unrealized')::numeric,(v->>'after_realized')::numeric);
 else update public.holdings set quantity=(v->>'after_quantity')::numeric,avg_cost=(v->>'after_average')::numeric,current_value=(v->>'after_mark')::numeric,current_price=(v->>'after_mark_price')::numeric,price_updated_at=(v->>'after_mark_at')::timestamptz,unrealized_pnl=(v->>'after_unrealized')::numeric,realized_pnl=(v->>'after_realized')::numeric where id=hid and user_id=u;end if;
 after_:=public.finova_ca_state(u,pid,aid,v->>'symbol');
 if (after_->'account'->>'balance')::numeric<>(v->>'after_cash')::numeric or (after_->'holding'->>'quantity')::numeric<>(v->>'after_quantity')::numeric or (after_->'holding'->>'avg_cost')::numeric<>(v->>'after_average')::numeric or (after_->'holding'->>'current_value')::numeric<>(v->>'after_mark')::numeric or (after_->'holding'->>'current_price')::numeric<>(v->>'after_mark_price')::numeric or (after_->'holding'->>'price_updated_at')::timestamptz<>(v->>'after_mark_at')::timestamptz or (after_->'holding'->>'unrealized_pnl')::numeric<>(v->>'after_unrealized')::numeric or (after_->'holding'->>'realized_pnl')::numeric<>(v->>'after_realized')::numeric or ((after_->'account')-'balance'-'updated_at') is distinct from ((st->'account')-'balance'-'updated_at') or (not (v->>'new_holding')::boolean and not (v->>'archive_holding')::boolean and not (v->>'keep_absent_holding')::boolean and ((after_->'holding')-array['quantity','avg_cost','current_value','current_price','price_updated_at','unrealized_pnl','realized_pnl','updated_at']) is distinct from ((st->'holding')-array['quantity','avg_cost','current_value','current_price','price_updated_at','unrealized_pnl','realized_pnl','updated_at'])) or ((v->>'new_holding')::boolean and (after_->'holding'->>'asset_class' is distinct from v->>'new_holding_asset_class' or after_->'holding'->>'zakah_class' is distinct from v->>'new_holding_zakah_class' or after_->'holding'->>'id' is distinct from hid::text or after_->'holding'->>'holding_type' is distinct from 'manual_fund')) or (( (v->>'archive_holding')::boolean or (v->>'keep_absent_holding')::boolean) and after_->'holding'<>'null'::jsonb) or after_->'events' is distinct from st->'events' or after_->'portfolio' is distinct from st->'portfolio' or jsonb_array_length(after_->'trades')<>jsonb_array_length(st->'trades')+delta or (select coalesce(sum((z->>'quantity_remaining')::numeric),0) from jsonb_array_elements(after_->'lots') z)<>(v->>'after_quantity')::numeric or (select coalesce(sum((z->>'quantity_remaining')::numeric*(z->>'cost_per_share')::numeric),0) from jsonb_array_elements(after_->'lots') z)<>(v->>'basis')::numeric then raise exception 'Exact native fund raw readback mismatch';end if;
 if v->>'mode' in('acquisition_partial_replace','acquisition_remainder_archive') then
  x:=rows->0;
  if exists(select 1 from jsonb_array_elements(st->'trades') z where z->>'id'<>x->>'transaction_id' and not after_->'trades' @>jsonb_build_array(z)) or exists(select 1 from jsonb_array_elements(st->'lots') z where z->>'id'<>x->>'lot_id' and not after_->'lots' @>jsonb_build_array(z)) or exists(select 1 from jsonb_array_elements(after_->'trades') z where z->>'id'=x->>'transaction_id') or exists(select 1 from jsonb_array_elements(after_->'lots') z where z->>'id'=x->>'lot_id') then raise exception 'Acquisition supersession changed unrelated source raw state';end if;
  if v->>'mode'='acquisition_partial_replace' then
   select to_jsonb(t)-'updated_at' into book from public.investment_transactions t where id=(x->>'replacement_transaction_id')::uuid;
   select to_jsonb(t) into lotbook from public.investment_cost_lots t where id=(x->>'replacement_lot_id')::uuid;
   if book is null or lotbook is null or (book->>'total')::numeric is distinct from (x->>'remaining_net')::numeric or (book->>'quantity')::numeric is distinct from (x->>'remaining_quantity')::numeric or book->>'date' is distinct from x->>'original_settlement_date' or (book->>'fees')::numeric is distinct from (x->>'remaining_fee')::numeric or (lotbook->>'quantity_remaining')::numeric is distinct from (x->>'remaining_quantity')::numeric or (lotbook->>'cost_per_share')::numeric is distinct from (x->>'remaining_cost_per_share')::numeric or lotbook->>'acquisition_date' is distinct from x->>'original_acquisition_date' then raise exception 'Exact remaining active acquisition readback differs';end if;
  end if;
 elsif v->>'mode'='archive_latest' then
  if after_->'lots' is distinct from prior->'lots' or exists(select 1 from jsonb_array_elements(st->'trades') z where not exists(select 1 from jsonb_array_elements(rows) x0 where x0->>'transaction_id'=z->>'id') and not after_->'trades' @> jsonb_build_array(z)) then raise exception 'Archived generated book and original lot restoration differ';end if;
 else
  if exists(select 1 from jsonb_array_elements(st->'trades') z where not after_->'trades' @>jsonb_build_array(z)) then raise exception 'Existing original trade mutated';end if;
  for x in select value from jsonb_array_elements(rows) loop
   select to_jsonb(t)-'updated_at' into book from public.investment_transactions t where id=(x->>'transaction_id')::uuid;
   if book is null or (book->>'total')::numeric<>(x->>'net')::numeric or (book->>'quantity')::numeric<>(x->>'quantity')::numeric or (book->>'price')::numeric<>(x->>'price')::numeric or (book->>'fees')::numeric<>(x->>'fee')::numeric or book->>'type'<>x->>'type' or book->>'date' is distinct from x->>'date' or (x->>'note' is not null and book->>'note' is distinct from x->>'note') then raise exception 'Generated native settlement raw readback differs';end if;
  end loop;
 end if;
 insert into public.finova_fund_economic_postings(id,user_id,account_id,portfolio_id,holding_id,before_state,after_state,result) values(p_id,u,aid,pid,hid,st,after_,v-array['before_state','prior_before_state','source_events','lot_updates','initial_linked_funding','external_cash']);
 if jsonb_array_length(v->'external_cash'->'members')>0 then
  if (select to_jsonb(a0)-'balance'-'updated_at' from public.accounts a0 where id=(v->'external_cash'->'members'->0->>'bank_account_id')::uuid) is distinct from (v->'external_cash'->'bank_preimage')-'balance'-'updated_at' or (select balance from public.accounts a0 where id=(v->'external_cash'->'members'->0->>'bank_account_id')::uuid) is distinct from (v->'external_cash'->>'bank_after')::numeric then raise exception 'Exact reciprocal bank account readback differs';end if;
  for x in select value from jsonb_array_elements(v->'external_cash'->'members') loop
   select to_jsonb(t) into book from public.transactions t where id=(x->>'bank_transaction_id')::uuid and user_id=u;
   select to_jsonb(t) into lotbook from public.investment_transactions t where id=(x->>'provider_transaction_id')::uuid and user_id=u;
   if book is null or lotbook is null or book->>'status' is distinct from 'Approved' or book->>'category' is distinct from 'Transfer' or (book->>'amount')::numeric is distinct from -(x->>'signed_native')::numeric or book->>'accountId' is distinct from x->>'bank_account_id' or book->>'transferGroupId' is distinct from x->>'transfer_group_id' or book->>'transfer_group_id' is distinct from x->>'transfer_group_id' or book->>'date' is distinct from x->>'bank_source_date' or book->>'transferRole' is distinct from (case when (x->>'signed_native')::numeric>0 then 'principal_out' else 'principal_in' end) or book->>'transfer_role' is distinct from book->>'transferRole' or book->>'budgetCategory' is not null or book->>'budget_category' is not null or (lotbook->>'total')::numeric is distinct from abs((x->>'signed_native')::numeric) or lotbook->>'linked_cash_account_id' is distinct from x->>'bank_account_id' or lotbook->>'account_id' is distinct from aid::text or lotbook->>'currency' is distinct from v->>'currency' or lotbook->>'type' is distinct from (case when (x->>'signed_native')::numeric>0 then 'deposit' else 'withdrawal' end) or lotbook->>'symbol' is distinct from 'CASH' or lotbook->>'date' is distinct from x->>'bank_source_date' or (lotbook->>'fees')::numeric is distinct from 0::numeric or (lotbook->>'quantity')::numeric is distinct from 0::numeric or (lotbook->>'price')::numeric is distinct from 0::numeric then raise exception 'Exact reciprocal generated source member readback differs';end if;
   insert into public.finova_fund_external_cash_members(posting_id,user_id,source_occurrence,bank_document_sha,bank_ordinal,bank_account_id,bank_transaction_id,provider_transaction_id,transfer_group_id,bank_snapshot,provider_snapshot,source_evidence)
   values(p_id,u,x->>'source_occurrence',x->>'bank_document_sha',x->>'bank_ordinal',(x->>'bank_account_id')::uuid,(x->>'bank_transaction_id')::uuid,(x->>'provider_transaction_id')::uuid,(x->>'transfer_group_id')::uuid,book,lotbook,x);
  end loop;
 end if;
 for x in select value from jsonb_array_elements(v->'initial_linked_funding') loop
  if (select to_jsonb(t) from public.transactions t where id=(x->>'bank_transaction_id')::uuid) is distinct from x->'bank_snapshot' or (select to_jsonb(t) from public.investment_transactions t where id=(x->>'provider_transaction_id')::uuid) is distinct from x->'provider_snapshot' or (select to_jsonb(a0) from public.accounts a0 where id=(x->>'bank_account_id')::uuid) is distinct from x->'bank_account_preflight' then raise exception 'Original reciprocal funding or bank current state changed during settlement';end if;
  insert into public.finova_fund_existing_funding(posting_id,user_id,source_occurrence,bank_document_sha,bank_ordinal,bank_transaction_id,provider_transaction_id,bank_snapshot,provider_snapshot,source_evidence)
  values(p_id,u,x->>'source_occurrence',x->>'bank_document_sha',x->>'bank_ordinal',(x->>'bank_transaction_id')::uuid,(x->>'provider_transaction_id')::uuid,x->'bank_snapshot',x->'provider_snapshot',x);
 end loop;
 if v->>'mode' in('archive_latest','acquisition_partial_replace','acquisition_remainder_archive') then
  for x in select value from jsonb_array_elements(rows) loop
   lotbook:=null;if x->>'lot_id' is not null then select value into lotbook from jsonb_array_elements(st->'lots') where value->>'id'=x->>'lot_id';end if;
   insert into public.finova_fund_economic_archives(member_id,reversal_posting_id,source_event,archived_book,archived_lot) values((x->>'member_id')::uuid,p_id,x->'source_event',x->'book_snapshot',lotbook);
  end loop;
 end if;
 for el in select value from jsonb_array_elements(v->'source_events') loop
   src:=(el->>'document_sha')||':'||(el->>'ordinal');hash_:=encode(sha256(convert_to(el::text,'UTF8')),'hex');book:=null;tx_id:=null;lot_id:=null;disposition:='source_only';
   select value into x from jsonb_array_elements(rows) where value->'source_event'=el;
   if found and v->>'mode'='settle' then
    disposition:='active_generated';tx_id:=(x->>'transaction_id')::uuid;lot_id:=(x->>'lot_id')::uuid;select to_jsonb(t)-'updated_at' into book from public.investment_transactions t where id=tx_id;
   elsif found and v->>'mode'='acquisition_partial_replace' then disposition:='active_generated';tx_id:=(x->>'replacement_transaction_id')::uuid;lot_id:=(x->>'replacement_lot_id')::uuid;select to_jsonb(t)-'updated_at' into book from public.investment_transactions t where id=tx_id;
   elsif found and v->>'mode' in('archive_latest','acquisition_remainder_archive') then disposition:='source_reversal_archive';
   elsif el->>'kind'='contribution' and exists(select 1 from jsonb_array_elements(v->'initial_linked_funding') f where f->>'source_occurrence'=src) then disposition:='linked_existing_funding';
   elsif exists(select 1 from jsonb_array_elements(v->'external_cash'->'members') f where f->>'source_occurrence'=src) then disposition:='new_external_funding';
   elsif el->>'kind' in('order_settlement','distribution','order_settlement_reversal','distribution_reversal') then disposition:='reversed_before_activation';end if;
   insert into public.finova_fund_economic_members(posting_id,user_id,source_hash,source_occurrence,source_event,transaction_id,lot_id,book_snapshot,disposition) values(p_id,u,hash_,src,el,tx_id,lot_id,book,disposition);
 end loop;
 delete from public.finova_fund_economic_gate where tx=txid_current() and user_id=u;
 return v-array['before_state','prior_before_state','source_events','lot_updates','initial_linked_funding','external_cash']||jsonb_build_object('status',case when v->>'mode' in('archive_latest','acquisition_remainder_archive') then 'archived_latest_source_generated_batch' when v->>'mode'='acquisition_partial_replace' then 'partial_acquisition_superseded' else 'posted_exact_native_fund' end,'financial_posting',true,'provider_order_sent',false);
end$$;
create function public.read_my_finova_fund_economic() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();c record;p public.finova_fund_economic_postings%rowtype;v jsonb;out jsonb:='[]';members jsonb;archives jsonb;active_members jsonb;begin
 if not public.exception_owner(u) then raise exception 'Owner-only fund economic scope';end if;
 for c in select x.* from public.finova_fund_source_commits x join public.finova_fund_source_reviews r on r.id=x.id where x.user_id=u and r.manifest->'economic_activation'->>'mode' in('current_native_fund','dated_native_fund') and public.distribution_owner_portfolio(u,x.portfolio_id) and not exists(select 1 from public.finova_fund_source_commits z where z.predecessor=x.id) loop
  select * into p from public.finova_fund_economic_postings where id=c.id and user_id=u;
  if p.id is not null then
    select coalesce(jsonb_agg(jsonb_build_object('transaction_id',m.transaction_id,'disposition',m.disposition,'source_event',m.source_event,'book_snapshot',m.book_snapshot)),'[]') into members from public.finova_fund_economic_members m where m.posting_id=p.id;
    select coalesce(jsonb_agg(jsonb_build_object('source_event',a.source_event,'archived_book',a.archived_book,'archived_lot',a.archived_lot)),'[]') into archives from public.finova_fund_economic_archives a join public.finova_fund_economic_postings ap on ap.id=a.reversal_posting_id where ap.user_id=u and ap.account_id=p.account_id and ap.portfolio_id=p.portfolio_id;
    select coalesce(jsonb_agg(jsonb_build_object('transaction_id',m.transaction_id,'source_event',m.source_event,'book_snapshot',m.book_snapshot)),'[]') into active_members from public.finova_fund_economic_members m join public.finova_fund_economic_postings mp on mp.id=m.posting_id where mp.user_id=u and mp.account_id=p.account_id and mp.portfolio_id=p.portfolio_id and m.disposition='active_generated' and not exists(select 1 from public.finova_fund_economic_archives a where a.member_id=m.id);
    out:=out||jsonb_build_array(p.result||jsonb_build_object('id',p.id,'status',case when public.finova_ca_state(u,p.portfolio_id,p.account_id,p.result->>'symbol') is distinct from p.after_state or not public.finova_fund_external_members_intact(u,p.account_id) or exists(select 1 from public.finova_fund_existing_funding f join public.finova_fund_economic_postings fp on fp.id=f.posting_id left join public.transactions bt on bt.id=f.bank_transaction_id left join public.investment_transactions pt on pt.id=f.provider_transaction_id where fp.user_id=u and fp.account_id=p.account_id and (to_jsonb(bt) is distinct from f.bank_snapshot or to_jsonb(pt) is distinct from f.provider_snapshot)) then 'held_changed_book' when p.result->>'mode' in('archive_latest','acquisition_remainder_archive') then 'archived_latest_source_generated_batch' when p.result->>'mode'='acquisition_partial_replace' then 'partial_acquisition_superseded' else 'posted_exact_native_fund' end,'members',members,'archives',archives,'active_book_members',active_members,'financial_posting',true));
  else begin
    v:=public.finova_fund_economic_preflight(u,c.id);out:=out||jsonb_build_array(v-array['before_state','prior_before_state','source_events','lot_updates','initial_linked_funding','external_cash']||jsonb_build_object('id',c.id,'status','ready_economic_activation'));
   exception when others then out:=out||jsonb_build_array(jsonb_build_object('id',c.id,'status','held_economic_activation','reason',sqlerrm,'financial_posting',false,'provider_order_sent',false));end;
  end if;
 end loop;return out;
end$$;
revoke all on function public.finova_fund_economic_guard(),public.finova_fund_money2(numeric),public.finova_fund_finite_frac(jsonb,int),public.finova_fund_economic_preflight(uuid,uuid),public.apply_my_finova_fund_economic(uuid,boolean),public.read_my_finova_fund_economic() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_my_finova_fund_economic(uuid,boolean),public.read_my_finova_fund_economic() to authenticated;

revoke all on function public.finova_fund_funding_bank_guard(),public.finova_fund_initial_linked_funding(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;

revoke all on function public.finova_fund_bank_book_digest(uuid,uuid),public.finova_fund_bank_authority_held(uuid,uuid),public.finova_fund_external_cash_preflight(uuid,uuid,text,jsonb,jsonb,jsonb),public.finova_fund_external_members_intact(uuid,uuid) from public,anon,authenticated,service_role;


-- 037 finova_native_fund_tracking
-- TEST ONLY: zero-source native fund tracking account. No deposit, order or financial posting.
create table public.finova_fund_tracking_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),custodian uuid not null references auth.users(id),
 manifest jsonb not null,digest text not null,created_at timestamptz not null default clock_timestamp(),check(custodian<>user_id));
create table public.finova_fund_tracking_confirmations(
 id uuid primary key references public.finova_fund_tracking_reviews(id),reviewer uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_fund_tracking_commits(
 id uuid primary key references public.finova_fund_tracking_reviews(id),user_id uuid not null references auth.users(id),
 provider_identity_sha text not null,account_id uuid not null unique references public.accounts(id),portfolio_id uuid not null unique references public.investment_portfolios(id),
 opening_source jsonb not null,initial_account jsonb not null,initial_portfolio jsonb not null,created_at timestamptz not null default clock_timestamp(),unique(user_id,provider_identity_sha));
do $$declare t text;begin foreach t in array array['finova_fund_tracking_reviews','finova_fund_tracking_confirmations','finova_fund_tracking_commits'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_native_fund_tracking before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);
 end loop;end$$;
create function public.finova_fund_tracking_validate(u uuid,m jsonb) returns void language plpgsql stable security definer set search_path='' as $$
declare a uuid;p uuid;d date;obs timestamptz;j jsonb;n text;
begin
 if not public.exception_owner(u) or jsonb_typeof(m) is distinct from 'object' or m->>'mode' is distinct from 'verified_zero_fund_tracking' or m->>'currency' not in('SAR','USD') or coalesce(m->>'provider_identity_sha','')!~'^[0-9a-f]{64}$'
 or nullif(trim(m->>'account_name'),'') is null or length(m->>'account_name')>100 or nullif(trim(m->>'portfolio_name'),'') is null or length(m->>'portfolio_name')>100
 or (m->'opening'->>'cash') is distinct from '0' or (m->'opening'->>'units') is distinct from '0' or (m->'opening'->>'carrying_basis') is distinct from '0'
 or (m->'opening'->>'pending_orders') is distinct from '0' or (m->'opening'->>'unsettled_cash') is distinct from '0'
 or jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents')<>2
 or m->'documents'->0->>'kind' is distinct from 'provider_account_identity' or m->'documents'->1->>'kind' is distinct from 'provider_zero_opening'
 or m->'opening'->>'document_sha' is distinct from m->'documents'->1->>'sha'
 or coalesce(m->'opening'->>'ordinal','')!~'^[1-9][0-9]*$'
 or coalesce(m->'opening'->>'observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' then raise exception 'Independent provider account identity and zero opening source required';end if;
 a:=(m->>'account_id')::uuid;p:=(m->>'portfolio_id')::uuid;d:=(m->'opening'->>'date')::date;obs:=(m->'opening'->>'observed_at')::timestamptz;
 if a is null or p is null or a=p or d is null or obs is null or timezone('Asia/Riyadh',obs)::date<>d or obs>now() or d<timezone('Asia/Riyadh',now())::date-30 then raise exception 'Current bounded source observation and new tracking ids required';end if;
 if exists(select 1 from public.accounts where id=a or (user_id=u and lower(trim(name))=lower(trim(m->>'account_name')))) or exists(select 1 from public.investment_portfolios where id=p)
 or exists(select 1 from public.finova_fund_tracking_commits where user_id=u and provider_identity_sha=m->>'provider_identity_sha') then raise exception 'Existing source tracking account, identity or name requires reconciliation instead';end if;
end$$;
create function public.retain_finova_fund_tracking(p_id uuid,p_owner uuid,p_manifest jsonb,p_documents bytea[]) returns text language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();h text;begin
 if current_setting('role',true)<>'finova_source_custodian' or u is null or u=p_owner then raise exception 'Independent source custodian required';end if;
 perform public.exception_economic_check_docs(p_manifest,p_documents);perform public.finova_fund_tracking_validate(p_owner,p_manifest);
 h:=encode(sha256(convert_to(p_manifest::text,'UTF8')),'hex');insert into public.finova_fund_tracking_reviews(id,user_id,custodian,manifest,digest) values(p_id,p_owner,u,p_manifest,h);return h;
end$$;
create function public.confirm_finova_fund_tracking(p_id uuid,p_digest text,p_documents bytea[]) returns void language plpgsql security definer set search_path='' as $$declare r public.finova_fund_tracking_reviews%rowtype;u uuid:=auth.uid();begin
 select * into r from public.finova_fund_tracking_reviews where id=p_id;
 if not found or current_setting('role',true)<>'finova_source_reviewer' or u is null or u in(r.user_id,r.custodian) or p_digest is distinct from r.digest then raise exception 'Independent source reviewer required';end if;
 perform public.exception_economic_check_docs(r.manifest,p_documents);perform public.finova_fund_tracking_validate(r.user_id,r.manifest);insert into public.finova_fund_tracking_confirmations(id,reviewer,digest) values(p_id,u,p_digest);
end$$;
create function public.create_my_finova_fund_tracking(p_id uuid,p_digest text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.finova_fund_tracking_reviews%rowtype;m jsonb;a uuid;p uuid;ar jsonb;pr jsonb;
begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.investment_portfolios,public.finova_fund_tracking_commits in share row exclusive mode;
 select * into r from public.finova_fund_tracking_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.finova_fund_tracking_confirmations c where c.id=r.id and c.digest=r.digest and c.reviewer not in(r.user_id,r.custodian)) then raise exception 'Exact independent reviewed provider account required';end if;
 if exists(select 1 from public.finova_fund_tracking_commits where id=p_id and user_id=u) then return jsonb_build_object('status','already_created','financial_posting',false);end if;
 m:=r.manifest;perform public.finova_fund_tracking_validate(u,m);a:=(m->>'account_id')::uuid;p:=(m->>'portfolio_id')::uuid;
 insert into public.accounts(id,user_id,name,type,currency,owner,balance) values(a,u,m->>'account_name','Investment',m->>'currency',null,0);
 insert into public.investment_portfolios(id,user_id,account_id,name,currency,owner) values(p,u,a,m->>'portfolio_name',m->>'currency',null);
 select to_jsonb(x) into ar from public.accounts x where id=a and user_id=u and balance=0 and type='Investment' and currency=m->>'currency';
 select to_jsonb(x) into pr from public.investment_portfolios x where id=p and user_id=u and account_id=a and currency=m->>'currency';
 if ar is null or pr is null or not public.distribution_owner_portfolio(u,p) or exists(select 1 from public.investment_transactions where account_id=a or portfolio_id=p) or exists(select 1 from public.holdings where portfolio_id=p) or exists(select 1 from public.investment_cost_lots where portfolio_id=p) then raise exception 'Exact zero source tracking readback failed';end if;
 insert into public.finova_fund_tracking_commits(id,user_id,provider_identity_sha,account_id,portfolio_id,opening_source,initial_account,initial_portfolio) values(p_id,u,m->>'provider_identity_sha',a,p,m->'opening',ar,pr);
 return jsonb_build_object('status','created_verified_zero_tracking','account_id',a,'portfolio_id',p,'financial_posting',false,'provider_order_sent',false);
end$$;
create function public.read_my_finova_fund_tracking() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();out jsonb:='[]';r record;s text;begin
 if not public.exception_owner(u) then raise exception 'Owner-only fund tracking';end if;
 for r in select x.* from public.finova_fund_tracking_reviews x join public.finova_fund_tracking_confirmations c on c.id=x.id and c.digest=x.digest and c.reviewer not in(x.user_id,x.custodian) where x.user_id=u order by x.created_at desc loop
  if exists(select 1 from public.finova_fund_tracking_commits where id=r.id) then s:='created_verified_zero_tracking';
  else begin perform public.finova_fund_tracking_validate(u,r.manifest);s:='ready_verified_zero_tracking';exception when others then s:='held_verified_zero_tracking';end;end if;
  out:=out||jsonb_build_array(jsonb_build_object('id',r.id,'digest',r.digest,'status',s,'account_name',r.manifest->>'account_name','portfolio_name',r.manifest->>'portfolio_name','currency',r.manifest->>'currency','source_opening',r.manifest->'opening'->>'date','financial_posting',false,'provider_order_sent',false));
 end loop;return out;
end$$;
revoke all on function public.finova_fund_tracking_validate(uuid,jsonb),public.retain_finova_fund_tracking(uuid,uuid,jsonb,bytea[]),public.confirm_finova_fund_tracking(uuid,text,bytea[]),public.create_my_finova_fund_tracking(uuid,text,boolean),public.read_my_finova_fund_tracking() from public,anon,authenticated,service_role;
grant execute on function public.retain_finova_fund_tracking(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_fund_tracking(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.create_my_finova_fund_tracking(uuid,text,boolean),public.read_my_finova_fund_tracking() to authenticated;


-- 038 finova_provider_mfa_boundary
-- TEST ONLY. Opt-in provider MFA with current session revocation validation.
-- Deployment must explicitly validate both Auth provider and API hook before enabling UI flag.
create function public.finova_provider_session_allowed() returns boolean
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();claims jsonb:=auth.jwt();sid uuid;needs_mfa boolean;
begin
 if u is null or claims->>'role' is distinct from 'authenticated' then return false;end if;
 if claims->>'session_id' is null or claims->>'session_id' !~ '^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$' then return false;end if;
 sid:=(claims->>'session_id')::uuid;
 if not exists(select 1 from auth.sessions s where s.id=sid and s.user_id=u and (s.not_after is null or s.not_after>now())) then return false;end if;
 select exists(select 1 from auth.mfa_factors f where f.user_id=u and f.status::text='verified') into needs_mfa;
 return (not needs_mfa or coalesce(claims->>'aal','aal1')='aal2') and coalesce(claims->>'aal','aal1') in ('aal1','aal2');
end$$;
revoke all on function public.finova_provider_session_allowed() from public,anon,authenticated,service_role;
grant execute on function public.finova_provider_session_allowed() to authenticated;
-- The pre-request hook applies to Data API RPCs too, including SECURITY DEFINER
-- source readers. Service-role jobs and genuinely anonymous public routes remain unchanged.
create function public.finova_provider_pre_request() returns void language plpgsql security invoker set search_path='' as $$
begin
 if current_user='authenticated' then
  if not coalesce(public.finova_provider_session_allowed(),false) then raise insufficient_privilege using message='Current provider session or authenticator verification required';end if;
 end if;
end$$;
revoke all on function public.finova_provider_pre_request() from public,anon,authenticated,service_role;
grant execute on function public.finova_provider_pre_request() to anon,authenticated,service_role;
create function public.read_finova_auth_boundary() returns boolean language sql stable security invoker set search_path='' as $$select public.finova_provider_session_allowed()$$;
revoke all on function public.read_finova_auth_boundary() from public,anon,authenticated,service_role;
grant execute on function public.read_finova_auth_boundary() to authenticated;
-- Do not override any prior pre-request configuration silently.
do $$declare p text;begin
 for p in select unnest(setconfig) from pg_db_role_setting where setrole='authenticator'::regrole loop
  if p like 'pgrst.db_pre_request=%' and p <> 'pgrst.db_pre_request=public.finova_provider_pre_request' then
   raise exception 'Existing API pre-request hook requires independent composition';
  end if;
 end loop;
end$$;
alter role authenticator set pgrst.db_pre_request to 'public.finova_provider_pre_request';
-- Restrictive RLS protects Realtime/GraphQL/storage paths, which bypass pre-request.
do $$declare t record;begin
 for t in select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in('r','p') and c.relrowsecurity loop
  execute format('create policy finova_provider_session_boundary on public.%I as restrictive for all to authenticated using ((select public.finova_provider_session_allowed())) with check ((select public.finova_provider_session_allowed()))',t.relname);
 end loop;
 if to_regclass('storage.objects') is not null then
  execute 'create policy finova_provider_session_boundary on storage.objects as restrictive for all to authenticated using ((select public.finova_provider_session_allowed())) with check ((select public.finova_provider_session_allowed()))';
 end if;
end$$;
notify pgrst, 'reload config';


-- 039 recovered_original_purchase_refunds
-- TEST ONLY. Actual cash receipt stays on its native posted date and amount.
-- Budget attribution is a signed, independently reviewed revision to the
-- original purchase; no additional transaction or fictitious earned income.
create table public.original_refund_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,projection jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.original_refund_confirmations(id uuid primary key references public.original_refund_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.original_refund_commits(id uuid primary key references public.original_refund_reviews(id),user_id uuid not null references auth.users(id),purchase_event uuid not null references public.exceptional_movement_evidence(id),receipt_event uuid not null unique references public.exceptional_movement_evidence(id),purchase_id uuid not null references public.transactions(id),receipt_id uuid not null unique references public.transactions(id),purchase_minor bigint not null,receipt_minor bigint not null,allocations jsonb not null,original_book jsonb not null,receipt_before jsonb not null,receipt_after jsonb not null,purchase_cycle text not null,receipt_cycle text not null,original_period_locked boolean not null,revision_at timestamptz not null default clock_timestamp());
create table public.original_refund_reversals(id uuid primary key references public.original_refund_commits(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300),revision_at timestamptz not null default clock_timestamp());
do $$declare t text;begin foreach t in array array['original_refund_reviews','original_refund_confirmations','original_refund_commits','original_refund_reversals'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_original_refund before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.original_refund_category(s text) returns boolean language sql immutable set search_path='' as $$select lower(trim(coalesce(s,'')))='verified merchant expense refund'$$;
create function public.original_refund_cycle(d date) returns text language sql immutable set search_path='' as $$select to_char(case when extract(day from d)>=28 then d else d-interval '1 month' end,'YYYY-MM')$$;
create function public.original_refund_shared(u uuid,t public.transactions,categories text[]) returns boolean language sql stable security definer set search_path='' as $$select
 exists(select 1 from public.account_shares where account_id=t."accountId") or exists(select 1 from public.budget_shared_transactions where source_transaction_id=t.id) or exists(select 1 from public.budget_shares where (owner_user_id=u or shared_with_user_id=u) and (category is null or lower(trim(category))='all' or lower(trim(category))=any(categories))) or exists(select 1 from public.rewards_tx_links where financial_tx_id=t.id::text)$$;
create function public.original_refund_book_allocations(t public.transactions) returns jsonb language plpgsql immutable set search_path='' as $$declare src jsonb;x jsonb;out jsonb:='{}';n numeric;c text;sum_minor numeric:=0;begin
 if coalesce(t.note,'') like '%__FINOVA_SPLITS__%' then
   if length(coalesce(t.note,''))-length(replace(coalesce(t.note,''),'__FINOVA_SPLITS__',''))<>length('__FINOVA_SPLITS__') then raise exception 'Ambiguous original split';end if;
   src:=trim(split_part(t.note,'__FINOVA_SPLITS__',2))::jsonb;
   if jsonb_typeof(src->'lines') is distinct from 'array' or jsonb_array_length(src->'lines')=0 then raise exception 'Original split evidence unavailable';end if;
   for x in select value from jsonb_array_elements(src->'lines') loop c:=trim(coalesce(x->>'category',''));n:=(x->>'amount')::numeric*100;
    if c='' or n is null or n<=0 or n<>trunc(n) or coalesce(x->>'currency','SAR')<>'SAR' then raise exception 'Original split allocation must be exact native SAR';end if;sum_minor:=sum_minor+n;out:=out||jsonb_build_object(c,(coalesce((out->>c)::numeric,0)+n)::text);
   end loop;
 else c:=trim(coalesce(t."budgetCategory",t.budget_category,t.category,''));if c='' then raise exception 'Original category unknown';end if;sum_minor:=-t.amount*100;out:=jsonb_build_object(c,sum_minor::text);end if;
 if sum_minor<>-t.amount*100 or sum_minor<=0 or sum_minor<>trunc(sum_minor) then raise exception 'Original budget split must balance purchase exactly';end if;return out;
end$$;
create function public.original_refund_project(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare a public.exceptional_movement_evidence%rowtype;b public.exceptional_movement_evidence%rowtype;ta public.transactions%rowtype;tb public.transactions%rowtype;c public.exceptional_movement_cases%rowtype;docs text[];book jsonb;cats text[];x record;prior numeric;total numeric:=0;after_book jsonb;locked boolean;
begin
 if not public.exception_owner(u) or p->>'policy' is distinct from 'original_purchase_cycle_28' or coalesce(p->>'basis_sha','')!~'^[0-9a-f]{64}$' or jsonb_typeof(p->'allocations') is distinct from 'object' then raise exception 'Owner original-purchase cycle policy and exact allocation required';end if;
 select * into a from public.exceptional_movement_evidence where id=(p->>'purchase_event')::uuid and user_id=u and kind='outlay' and source_basis='owner_verified_existing_book';
 select * into b from public.exceptional_movement_evidence where id=(p->>'receipt_event')::uuid and user_id=u and kind='return' and source_basis='owner_verified_existing_book';
 select * into c from public.exceptional_movement_cases where id=a.case_id and user_id=u;
 if a.id is null or b.id is null or a.case_id<>b.case_id or c.kind not in('merchant_refund','charge_dispute') or c.settlement_unknown or b.source_date<a.source_date or a.transaction_id=b.transaction_id or exists(select 1 from public.exceptional_movement_evidence_voids where id in(a.id,b.id)) then raise exception 'Exact reviewed original purchase and later native receipt required';end if;
 if (select count(*) from public.exceptional_movement_evidence e where e.case_id=c.id and e.kind='outlay' and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id))<>1 then raise exception 'Multiple original purchases require separate authoritative allocation';end if;
 select array_agg(value->>'sha') into docs from jsonb_array_elements(p->'documents');
 if not a.document_sha=any(docs) or not b.document_sha=any(docs) or not (p->>'basis_sha')=any(docs) or p->>'basis_sha' in(a.document_sha,b.document_sha) then raise exception 'Original booked sources plus independent allocation/final refund source required';end if;
 select * into ta from public.transactions where id=a.transaction_id and user_id=u and status='Approved' and amount*100=-a.amount_minor and date=a.source_date and type='expense';
 select * into tb from public.transactions where id=b.transaction_id and user_id=u and status='Approved' and amount*100=b.amount_minor and date=b.source_date and type='income';
 if ta.id is null or tb.id is null or to_jsonb(ta)-'updated_at' is distinct from a.source_snapshot-'updated_at' or to_jsonb(tb)-'updated_at' is distinct from b.source_snapshot-'updated_at' then raise exception 'Exact source preimage changed';end if;
 if exists(select 1 from public.original_refund_commits where receipt_id=tb.id) or exists(select 1 from public.exception_economic_members where transaction_id in(ta.id,tb.id)) or public.exception_economic_other_claim(ta.id,a.source_hash,a.document_sha,a.ordinal) or public.exception_economic_other_claim(tb.id,b.source_hash,b.document_sha,b.ordinal) then raise exception 'Source already economically claimed';end if;
 if not exists(select 1 from public.accounts where id=ta."accountId" and user_id=u and currency='SAR') or not exists(select 1 from public.accounts where id=tb."accountId" and user_id=u and currency='SAR') then raise exception 'Native cross-currency refund valuation held';end if;
 if ta."transferGroupId" is not null or ta.transfer_group_id is not null or tb."transferGroupId" is not null or tb.transfer_group_id is not null or ta.reconciliation_adjustment_id is not null or tb.reconciliation_adjustment_id is not null or ta.historical_transfer_restoration_id is not null or tb.historical_transfer_restoration_id is not null or ta.historical_false_transfer_reclassification_id is not null or tb.historical_false_transfer_reclassification_id is not null or coalesce(ta.note,'') ilike '%installment%' or coalesce(tb.note,'') ilike '%installment%' or coalesce(tb.note,'') like '%__FINOVA_SPLITS__%' or public.exception_economic_reserved(ta.category) or public.exception_economic_reserved(tb.category) or public.original_refund_category(tb.category) then raise exception 'Special or transfer source must use its dedicated lifecycle';end if;
 book:=public.original_refund_book_allocations(ta);select array_agg(lower(k)) into cats from jsonb_object_keys(book) k;
 if public.original_refund_shared(u,ta,cats) or public.original_refund_shared(u,tb,cats||lower(trim(coalesce(tb."budgetCategory",tb.budget_category,tb.category,'')))) then raise exception 'Shared budget/member authorization or linked rewards required; no shared mutation';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(public.original_refund_cycle(tb.date),to_char(tb.date,'YYYY-MM'),public.original_refund_cycle(timezone('Asia/Riyadh',now())::date))) then raise exception 'Refund receipt or current financial period locked';end if;
 locked:=exists(select 1 from public.period_locks where user_id=u and year_month in(public.original_refund_cycle(ta.date),to_char(ta.date,'YYYY-MM')));
 for x in select key,value from jsonb_each_text(p->'allocations') loop
  if not book ? x.key or x.value!~'^[1-9][0-9]{0,14}$' then raise exception 'Exact explicit original category allocation required';end if;
  select coalesce(sum((m.allocations->>x.key)::numeric),0) into prior from public.original_refund_commits m where m.purchase_id=ta.id and not exists(select 1 from public.original_refund_reversals r where r.id=m.id);
  if prior+x.value::numeric>(book->>x.key)::numeric then raise exception 'Refund cumulative category exceeds original split';end if;
  total:=total+x.value::numeric;
 end loop;
 if total<>b.amount_minor then raise exception 'Explicit category refunds must equal actual native cash receipt';end if;
 after_book:=to_jsonb(tb)-'updated_at'||jsonb_build_object('category','Verified merchant expense refund','budgetCategory',null,'budget_category',null,'category_id',null,'subcategory',null);
 return jsonb_build_object('purchase_event',a.id,'receipt_event',b.id,'purchase_id',ta.id,'receipt_id',tb.id,'purchase_minor',a.amount_minor::text,'receipt_minor',b.amount_minor::text,'allocations',p->'allocations','original_book',to_jsonb(ta)-'updated_at','receipt_before',to_jsonb(tb)-'updated_at','receipt_after',after_book,'purchase_cycle',public.original_refund_cycle(ta.date),'receipt_cycle',public.original_refund_cycle(tb.date),'original_period_locked',locked,'new_cash_posting',false,'earned_income',false);
end$$;
create function public.original_refund_retain(p_id uuid,p_owner uuid,p_plan jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();v jsonb;d text;begin if a is null or a=p_owner then raise exception 'Independent intake required';end if;perform public.exception_economic_check_docs(p_plan,p_docs);v:=public.original_refund_project(p_owner,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,v)::text,'UTF8')),'hex');insert into public.original_refund_reviews values(p_id,p_owner,a,p_plan,v,d);return d;end$$;
create function public.original_refund_confirm(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare r public.original_refund_reviews%rowtype;a uuid:=auth.uid();begin select * into r from public.original_refund_reviews where id=p_id;if not found or a is null or a in(r.user_id,r.intake_actor) or r.digest<>p_digest then raise exception 'Independent reviewer required';end if;perform public.exception_economic_check_docs(r.plan,p_docs);if public.original_refund_project(r.user_id,r.plan) is distinct from r.projection then raise exception 'Reviewed refund changed';end if;insert into public.original_refund_confirmations values(p_id,a,p_digest);end$$;
create function public.original_refund_apply(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.original_refund_reviews%rowtype;v jsonb;t public.transactions%rowtype;begin
 if not public.exception_owner(u) then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.rewards_tx_links,public.exceptional_movement_evidence,public.exceptional_movement_evidence_voids,public.original_refund_commits in share row exclusive mode;
 select * into r from public.original_refund_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.original_refund_confirmations f where f.id=r.id and f.digest=r.digest and f.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent reviewed authorization required';end if;
 if exists(select 1 from public.original_refund_commits where id=p_id) then return jsonb_build_object('status','already_applied','new_cash_posting',false);end if;
 v:=public.original_refund_project(u,r.plan);if v is distinct from r.projection then raise exception 'Reviewed refund preimage stale';end if;
 insert into public.original_refund_commits(id,user_id,purchase_event,receipt_event,purchase_id,receipt_id,purchase_minor,receipt_minor,allocations,original_book,receipt_before,receipt_after,purchase_cycle,receipt_cycle,original_period_locked) values(p_id,u,(v->>'purchase_event')::uuid,(v->>'receipt_event')::uuid,(v->>'purchase_id')::uuid,(v->>'receipt_id')::uuid,(v->>'purchase_minor')::bigint,(v->>'receipt_minor')::bigint,v->'allocations',v->'original_book',v->'receipt_before',v->'receipt_after',v->>'purchase_cycle',v->>'receipt_cycle',(v->>'original_period_locked')::boolean);
 update public.transactions set category='Verified merchant expense refund',"budgetCategory"=null,budget_category=null,category_id=null,subcategory=null where id=(v->>'receipt_id')::uuid and user_id=u returning * into t;
 if not found or to_jsonb(t)-'updated_at' is distinct from v->'receipt_after' then raise exception 'Receipt amount/date or unrelated metadata changed';end if;return v||jsonb_build_object('status','applied');
end$$;
create function public.guard_original_refund_book() returns trigger language plpgsql security definer set search_path='' as $$declare m public.original_refund_commits%rowtype;begin
 if tg_op='INSERT' then if public.original_refund_category(new.category) then raise exception 'Use independently verified original-purchase refund';end if;return new;end if;
 if exists(select 1 from public.original_refund_commits c where purchase_id=old.id and not exists(select 1 from public.original_refund_reversals r where r.id=c.id)) then raise exception 'Reverse verified refund attributions before changing original purchase';end if;
 select * into m from public.original_refund_commits where receipt_id=old.id;
 if found then if tg_op='DELETE' then raise exception 'Immutable refund source history';end if;
  if exists(select 1 from public.original_refund_reversals where id=m.id) then if to_jsonb(old)-'updated_at'=m.receipt_after and to_jsonb(new)-'updated_at'=m.receipt_before then return new;end if;if not public.original_refund_category(old.category) and not public.original_refund_category(new.category) then return new;end if;else if to_jsonb(old)-'updated_at'=m.receipt_before and to_jsonb(new)-'updated_at'=m.receipt_after then return new;end if;end if;raise exception 'Reverse verified refund before changing source';end if;
 if tg_op='DELETE' then return old;end if;if public.original_refund_category(new.category) or public.original_refund_category(old.category) then raise exception 'Use independently verified refund';end if;return new;
end$$;
create trigger guard_original_refund_book before insert or update or delete on public.transactions for each row execute function public.guard_original_refund_book();
create function public.original_refund_reverse(p_id uuid,p_reason text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();m public.original_refund_commits%rowtype;t public.transactions%rowtype;old public.transactions%rowtype;purchase public.transactions%rowtype;cats text[];begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit owner reversal required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.rewards_tx_links,public.original_refund_commits in share row exclusive mode;select * into m from public.original_refund_commits where id=p_id and user_id=u;if not found then raise exception 'Owner recognition required';end if;
 if exists(select 1 from public.original_refund_reversals where id=p_id) then return jsonb_build_object('status','already_reversed','new_cash_posting',false);end if;
 select * into t from public.transactions where id=m.receipt_id and user_id=u;select * into purchase from public.transactions where id=m.purchase_id and user_id=u;old:=jsonb_populate_record(null::public.transactions,m.receipt_before);select array_agg(lower(k)) into cats from jsonb_object_keys(m.allocations) k;
 if t.id is null or purchase.id is null or to_jsonb(t)-'updated_at' is distinct from m.receipt_after or to_jsonb(purchase)-'updated_at' is distinct from m.original_book or public.original_refund_shared(u,purchase,cats) or public.original_refund_shared(u,old,cats) or exists(select 1 from public.period_locks where user_id=u and year_month in(m.receipt_cycle,to_char(t.date,'YYYY-MM'),public.original_refund_cycle(timezone('Asia/Riyadh',now())::date))) then raise exception 'Reviewed source changed, receipt locked or new sharing';end if;
 insert into public.original_refund_reversals(id,user_id,reason) values(p_id,u,p_reason);
 update public.transactions set category=old.category,"budgetCategory"=old."budgetCategory",budget_category=old.budget_category,category_id=old.category_id,subcategory=old.subcategory where id=m.receipt_id returning * into t;if not found or to_jsonb(t)-'updated_at' is distinct from m.receipt_before then raise exception 'Atomic original receipt restoration failed';end if;return jsonb_build_object('status','reversed','new_cash_posting',false);
end$$;
create function public.read_my_original_refunds() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;out jsonb:='[]';v jsonb;status text;begin if not public.exception_owner(u) then return out;end if;
 for r in select x.id,x.digest,x.projection,m.id committed,m.original_book,m.receipt_after,m.revision_at as applied_at,m.original_period_locked,m.purchase_id,m.receipt_id,y.id reversed,y.revision_at as reversed_at from public.original_refund_reviews x join public.original_refund_confirmations f on f.id=x.id and f.digest=x.digest and f.reviewer_actor not in(u,x.intake_actor) left join public.original_refund_commits m on m.id=x.id left join public.original_refund_reversals y on y.id=m.id where x.user_id=u loop
  v:=r.projection;status:=case when r.reversed is not null then 'reversed' when r.committed is null then 'reviewed' when not exists(select 1 from public.transactions t where id=r.purchase_id and user_id=u and to_jsonb(t)-'updated_at'=r.original_book) or not exists(select 1 from public.transactions t where id=r.receipt_id and user_id=u and to_jsonb(t)-'updated_at'=r.receipt_after) then 'stale' else 'applied' end;
  out:=out||jsonb_build_array((v-'original_book'-'receipt_before'-'receipt_after')||jsonb_build_object('review_id',r.id,'digest',r.digest,'status',status,'purchase_date',v->'original_book'->>'date','receipt_date',v->'receipt_before'->>'date','applied_at',r.applied_at,'reversed_at',r.reversed_at,'cash_date_unchanged',true,'purchase_date_unchanged',true,'currency','SAR'));
 end loop;return out;end$$;
-- Keep review-only source case recognitions fresh after approved receipt metadata change.
create or replace function public.exception_economic_book_current(e public.exceptional_movement_evidence,t jsonb) returns boolean language plpgsql stable security definer set search_path='' as $$declare m public.exception_economic_members%rowtype;f public.original_refund_commits%rowtype;begin
 select * into f from public.original_refund_commits c where c.receipt_event=e.id and c.user_id=e.user_id and not exists(select 1 from public.original_refund_reversals r where r.id=c.id);if found then return t-'updated_at'=f.receipt_after;end if;
 select * into m from public.exception_economic_members x where x.event_id=e.id and x.user_id=e.user_id and not exists(select 1 from public.exception_economic_reversals z where z.review_id=x.review_id);if found then return t-'updated_at'=m.expected_book;end if;return t-'updated_at'=e.source_snapshot-'updated_at';end$$;
create function public.guard_original_refund_void() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.original_refund_commits c where new.id in(c.purchase_event,c.receipt_event) and not exists(select 1 from public.original_refund_reversals z where z.id=c.id)) then raise exception 'Reverse original-purchase attribution first';end if;return new;end$$;
create trigger guard_original_refund_void before insert on public.exceptional_movement_evidence_voids for each row execute function public.guard_original_refund_void();
revoke all on function public.original_refund_category(text),public.original_refund_cycle(date),public.original_refund_shared(uuid,public.transactions,text[]),public.original_refund_book_allocations(public.transactions),public.original_refund_project(uuid,jsonb),public.guard_original_refund_book(),public.guard_original_refund_void() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.original_refund_retain(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.original_refund_retain(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
revoke all on function public.original_refund_confirm(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.original_refund_confirm(uuid,text,bytea[]) to finova_source_reviewer;
revoke all on function public.original_refund_apply(uuid,text),public.original_refund_reverse(uuid,text,boolean),public.read_my_original_refunds() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.original_refund_apply(uuid,text),public.original_refund_reverse(uuid,text,boolean),public.read_my_original_refunds() to authenticated;
-- No later source workflow may economically claim the same active movement.
create function public.guard_original_refund_duplicate_source() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);begin if exists(select 1 from public.original_refund_commits c join public.exceptional_movement_evidence p on p.id=c.purchase_event join public.exceptional_movement_evidence e on e.id=c.receipt_event where not exists(select 1 from public.original_refund_reversals z where z.id=c.id) and (c.purchase_id::text=j->>'transaction_id' or c.receipt_id::text=j->>'transaction_id' or p.source_hash in(j->>'source_hash',j->>'obligation_hash') or e.source_hash in(j->>'source_hash',j->>'obligation_hash') or (p.document_sha=j->>'document_sha256' and p.ordinal=j->>'source_ordinal') or (e.document_sha=j->>'document_sha256' and e.ordinal=j->>'source_ordinal'))) then raise exception 'Active original refund source cannot be claimed again';end if;return new;end$$;
revoke all on function public.guard_original_refund_duplicate_source() from public,anon,authenticated,service_role;
do $$declare t text;begin foreach t in array array['third_party_reimbursement_claims','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_atm_duplicate_members','recovered_atm_duplicate_legacy','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy','recovered_native_bank_payroll_components','recovered_native_bank_payroll_legacy','recovered_merged_expense_legacy','recovered_merged_expense_new_members','recovered_merged_expense_transitions','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','recovered_card_export_members','recovered_card_export_legacy','recovered_card_merchant_reattribution_members','recovered_bnpl_lifecycle_members','exception_economic_members'] loop if to_regclass('public.'||t) is not null then execute format('create trigger guard_original_refund_duplicate_source before insert on public.%I for each row execute function public.guard_original_refund_duplicate_source()',t);end if;end loop;end$$;


-- 040 recovered_retirement_provider_ledger
-- TEST ONLY. Separates bank/card payment observations, provider allocation,
-- internal fund distributions/reinvestment and dated non-market valuation.
-- No actual account balance/transaction/holding/pension asset is inserted.
create table public.retirement_provider_plans(id uuid primary key,user_id uuid not null references auth.users(id),label text not null check(length(trim(label)) between 1 and 140),kind text not null check(kind in('retirement','nonmarket_fund')),currency text not null check(currency in('SAR','USD')),created_at timestamptz not null default clock_timestamp(),unique(id,user_id));
create table public.retirement_provider_schedules(id uuid primary key,plan_id uuid not null references public.retirement_provider_plans(id),user_id uuid not null references auth.users(id),payments_per_month int not null check(payments_per_month between 0 and 31),payment_minor bigint not null check(payment_minor>=0),effective_month date not null check(extract(day from effective_month)=1),owner_note text not null check(length(trim(owner_note)) between 1 and 300),created_at timestamptz not null default clock_timestamp(),check((payments_per_month=0)=(payment_minor=0)));
create table public.retirement_provider_reviews(id uuid primary key,user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.retirement_provider_confirmations(id uuid primary key references public.retirement_provider_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.retirement_provider_commits(id uuid primary key references public.retirement_provider_reviews(id),user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),digest text not null,committed_at timestamptz not null default clock_timestamp());
create table public.retirement_provider_events(id uuid primary key,review_id uuid not null references public.retirement_provider_commits(id),user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),kind text not null check(kind in('payment','provider_credit','bank_fee','allocation_principal','allocation_protection','allocation_provider_fee','allocation_refund','external_withdrawal','reinvested_distribution','provider_mark')),document_sha text not null,ordinal text not null,source_date date,observed_date date not null,amount_minor bigint not null check(amount_minor>=0),cash_ref uuid references public.retirement_provider_events(id),reverses uuid references public.retirement_provider_events(id),payload jsonb not null,unique(user_id,document_sha,ordinal));
create table public.retirement_provider_manual_marks(id uuid primary key,plan_id uuid not null references public.retirement_provider_plans(id),user_id uuid not null references auth.users(id),as_of date not null,amount_minor bigint not null check(amount_minor>=0),source_reference text not null check(length(trim(source_reference)) between 1 and 300),recorded_at timestamptz not null default clock_timestamp(),unique(plan_id,as_of,source_reference));
create table public.retirement_provider_event_voids(id uuid primary key references public.retirement_provider_events(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300),created_at timestamptz not null default clock_timestamp());
do $$declare t text;begin foreach t in array array['retirement_provider_plans','retirement_provider_schedules','retirement_provider_reviews','retirement_provider_confirmations','retirement_provider_commits','retirement_provider_events','retirement_provider_manual_marks','retirement_provider_event_voids'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_retirement_provider before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.retirement_provider_create(p_id uuid,p_label text,p_kind text,p_currency text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.retirement_provider_plans%rowtype;begin if not public.exception_owner(u) then raise exception 'Approved owner required';end if;insert into public.retirement_provider_plans(id,user_id,label,kind,currency) values(p_id,u,trim(p_label),p_kind,p_currency) on conflict(id) do nothing;select * into r from public.retirement_provider_plans where id=p_id and user_id=u;if not found or r.label<>trim(p_label) or r.kind<>p_kind or r.currency<>p_currency then raise exception 'Provider plan identity conflict';end if;return jsonb_build_object('status','created','financial_posting',false,'recognized_asset',false);end$$;
create function public.retirement_provider_schedule(p_id uuid,p_plan uuid,p_count integer,p_amount text,p_month date,p_note text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();n bigint;r public.retirement_provider_schedules%rowtype;begin
 if not public.exception_owner(u) or not exists(select 1 from public.retirement_provider_plans where id=p_plan and user_id=u and kind='retirement') or p_amount!~'^\d{1,15}[.]\d{2}$' or p_month<date_trunc('month',timezone('Asia/Riyadh',now()))::date then raise exception 'Explicit prospective retirement schedule only';end if;n:=(p_amount::numeric*100)::bigint;
 insert into public.retirement_provider_schedules(id,plan_id,user_id,payments_per_month,payment_minor,effective_month,owner_note) values(p_id,p_plan,u,p_count,n,p_month,trim(p_note)) on conflict(id) do nothing;select * into r from public.retirement_provider_schedules where id=p_id and user_id=u;
 if not found or r.plan_id<>p_plan or r.payments_per_month<>p_count or r.payment_minor<>n or r.effective_month<>p_month or r.owner_note<>trim(p_note) then raise exception 'Schedule identity conflict';end if;return jsonb_build_object('status','scheduled_expectation','financial_posting',false,'paid_due_assumed',false);
end$$;
create function public.retirement_provider_manual_mark(p_id uuid,p_plan uuid,p_as_of date,p_value text,p_source text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();n bigint;r public.retirement_provider_manual_marks%rowtype;begin
 if not public.exception_owner(u) or not exists(select 1 from public.retirement_provider_plans where id=p_plan and user_id=u) or p_value!~'^\d{1,15}[.]\d{2}$' or p_as_of>timezone('Asia/Riyadh',now())::date or trim(coalesce(p_source,''))='' then raise exception 'Exact dated owner observation required';end if;n:=(p_value::numeric*100)::bigint;
 insert into public.retirement_provider_manual_marks(id,plan_id,user_id,as_of,amount_minor,source_reference) values(p_id,p_plan,u,p_as_of,n,trim(p_source)) on conflict(id) do nothing;select * into r from public.retirement_provider_manual_marks where id=p_id and user_id=u;
 if not found or r.plan_id<>p_plan or r.as_of<>p_as_of or r.amount_minor<>n or r.source_reference<>trim(p_source) then raise exception 'Manual valuation identity conflict';end if;return jsonb_build_object('status','owner_reported_dated_value','financial_posting',false,'recognized_asset',false,'roi_authority',false);
end$$;
create function public.retirement_provider_validate(u uuid,p uuid,m jsonb,bs bytea[]) returns void language plpgsql stable security definer set search_path='' as $$declare plan public.retirement_provider_plans%rowtype;e jsonb;doc text[];k text;key text;seen text[]:='{}';n bigint;begin
 select * into plan from public.retirement_provider_plans where id=p and user_id=u;if not found or not public.exception_owner(u) or jsonb_typeof(m->'events') is distinct from 'array' or jsonb_array_length(m->'events') not between 1 and 500 then raise exception 'Exact approved provider plan and source events required';end if;
 perform public.exception_economic_check_docs(m,bs);select array_agg(x->>'sha') into doc from jsonb_array_elements(m->'documents') x;
 for e in select value from jsonb_array_elements(m->'events') loop
  k:=e->>'kind';if coalesce(e->>'id','')!~'^[0-9a-f-]{36}$' or not coalesce(e->>'document_sha','')=any(doc) or trim(coalesce(e->>'ordinal',''))='' or e->>'currency' is distinct from plan.currency or coalesce(e->>'amount_minor','')!~'^\d{1,15}$' or coalesce(e->>'observed_date','')='' or (e->>'observed_date')::date>timezone('Asia/Riyadh',now())::date or (e->>'source_date' is not null and (e->>'source_date')::date>(e->>'observed_date')::date) then raise exception 'Exact native source identity/date/amount required';end if;n:=(e->>'amount_minor')::bigint;key:=(e->>'document_sha')||':'||(e->>'ordinal');if key=any(seen) then raise exception 'Duplicate plan source occurrence';end if;seen:=array_append(seen,key);
  if k not in('payment','provider_credit','bank_fee','allocation_principal','allocation_protection','allocation_provider_fee','allocation_refund','external_withdrawal','reinvested_distribution','provider_mark') or (k<>'provider_mark' and n<=0) or (k not in('reinvested_distribution') and e->>'source_date' is null) then raise exception 'Explicit supported native source event required';end if;
  if k in('payment','provider_credit','bank_fee') and (e->>'account_source' not in('bank_checking','credit_card','other_owned_account') or trim(coalesce(e->>'source_label',''))='' or (k<>'bank_fee' and e->>'cash_ref' is not null)) then raise exception 'Bank/card source observation required';end if;
  if k='reinvested_distribution' then
   if plan.kind<>'nonmarket_fund' or not coalesce(e->>'linked_document_sha','')=any(doc) or e->>'linked_document_sha'=e->>'document_sha' or coalesce(e->>'order_ref','')='' or coalesce(e->>'units','')!~'^\d{1,12}([.]\d{1,12})?$' or coalesce(e->>'reported_unit_price','')!~'^\d{1,12}([.]\d{1,12})?$' or (e->>'units')::numeric<=0 or (e->>'reported_unit_price')::numeric<=0 or coalesce(e->>'purchase_minor','')!~'^\d{1,15}$' or coalesce(e->>'fee_minor','')!~'^\d{1,15}$' or coalesce(e->>'retained_cash_minor','')!~'^\d{1,15}$' or (e->>'purchase_minor')::bigint+(e->>'fee_minor')::bigint+(e->>'retained_cash_minor')::bigint<>n or coalesce(e->>'distribution_period','')!~'^\d{4}-\d{2}$' then raise exception 'Explicit distribution/purchase source conservation required';end if;
  end if;
  if k='provider_mark' and (jsonb_typeof(e->'complete_flow_coverage') is distinct from 'boolean' or ((e->>'complete_flow_coverage')::boolean and (coalesce(e->>'opening_minor','')<>'0' or coalesce(e->>'coverage_start','')='' or (e->>'coverage_start')::date>(e->>'source_date')::date or jsonb_typeof(e->'covered_event_ids') is distinct from 'array' or not coalesce(e->>'flow_document_sha','')=any(doc) or e->>'flow_document_sha'=e->>'document_sha'))) then raise exception 'Complete mark requires separately evidenced zero opening and explicit full native flow membership';end if;
 end loop;
end$$;
create function public.retirement_provider_retain(p_id uuid,p_owner uuid,p_plan uuid,p_manifest jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();d text;begin if a is null or a=p_owner then raise exception 'Independent source intake required';end if;perform public.retirement_provider_validate(p_owner,p_plan,p_manifest,p_docs);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,p_manifest)::text,'UTF8')),'hex');insert into public.retirement_provider_reviews values(p_id,p_owner,p_plan,a,p_manifest,d);return d;end$$;
create function public.retirement_provider_confirm(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.retirement_provider_reviews%rowtype;begin select * into r from public.retirement_provider_reviews where id=p_id;if not found or a is null or a in(r.user_id,r.intake_actor) or r.digest<>p_digest then raise exception 'Independent reviewer required';end if;perform public.retirement_provider_validate(r.user_id,r.plan_id,r.manifest,p_docs);insert into public.retirement_provider_confirmations values(p_id,a,p_digest);end$$;
create function public.retirement_provider_commit(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.retirement_provider_reviews%rowtype;e jsonb;ref public.retirement_provider_events%rowtype;rev public.retirement_provider_events%rowtype;k text;n bigint;cashid uuid;revid uuid;used bigint;begin
 if not public.exception_owner(u) then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.retirement_provider_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.retirement_provider_confirmations f where f.id=r.id and f.digest=r.digest and f.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent source review required';end if;
 if exists(select 1 from public.retirement_provider_commits where id=p_id) then return jsonb_build_object('status','already_committed','financial_posting',false);end if;
 insert into public.retirement_provider_commits(id,user_id,plan_id,digest) values(p_id,u,r.plan_id,p_digest);
 for e in select value from jsonb_array_elements(r.manifest->'events') loop
  k:=e->>'kind';n:=(e->>'amount_minor')::bigint;cashid:=(e->>'cash_ref')::uuid;revid:=(e->>'reverses')::uuid;
  if k in('bank_fee','allocation_principal','allocation_protection','allocation_provider_fee','allocation_refund','external_withdrawal') then
   select * into ref from public.retirement_provider_events x where x.id=cashid and x.user_id=u and x.plan_id=r.plan_id and not exists(select 1 from public.retirement_provider_event_voids v where v.id=x.id);
   if not found or ref.source_date>(e->>'source_date')::date or (k in('bank_fee','allocation_principal','allocation_protection','allocation_provider_fee') and ref.kind<>'payment') or (k in('allocation_refund','external_withdrawal') and ref.kind<>'provider_credit') then raise exception 'Exact existing payment or credit source required';end if;
   if k='bank_fee' then if ref.document_sha<>e->>'document_sha' or ref.source_date<>(e->>'source_date')::date then raise exception 'Separate same-source fee proof required';end if;
   else if ref.document_sha=e->>'document_sha' then raise exception 'Independent provider allocation receipt required';end if;
    select coalesce(sum(amount_minor),0) into used from public.retirement_provider_events x where x.cash_ref=cashid and x.kind in('allocation_principal','allocation_protection','allocation_provider_fee','allocation_refund','external_withdrawal') and not exists(select 1 from public.retirement_provider_event_voids v where v.id=x.id);
    if used+n>ref.amount_minor then raise exception 'Provider allocation exceeds observed payment or credit';end if;
   end if;
  elsif cashid is not null then raise exception 'Unexpected cash source relationship';end if;
  if k='allocation_refund' then
   select * into rev from public.retirement_provider_events x where x.id=revid and x.user_id=u and x.plan_id=r.plan_id and x.kind='allocation_principal' and not exists(select 1 from public.retirement_provider_event_voids v where v.id=x.id);
   if not found or rev.source_date>(e->>'source_date')::date then raise exception 'Exact prior allocated principal required';end if;select coalesce(sum(amount_minor),0) into used from public.retirement_provider_events x where x.reverses=revid and x.kind='allocation_refund' and not exists(select 1 from public.retirement_provider_event_voids v where v.id=x.id);if used+n>rev.amount_minor then raise exception 'Refund exceeds earlier allocated principal';end if;
  elsif revid is not null then raise exception 'Unexpected reversal link';end if;
  if k='reinvested_distribution' and exists(select 1 from public.retirement_provider_events x where x.user_id=u and x.plan_id=r.plan_id and x.kind=k and (x.payload->>'order_ref'=e->>'order_ref' or x.payload->>'linked_document_sha'=e->>'linked_document_sha')) then raise exception 'Reinvestment source already consumed';end if;
  insert into public.retirement_provider_events values((e->>'id')::uuid,p_id,u,r.plan_id,k,e->>'document_sha',e->>'ordinal',(e->>'source_date')::date,(e->>'observed_date')::date,n,cashid,revid,e);
 end loop;return jsonb_build_object('status','committed','events',jsonb_array_length(r.manifest->'events'),'financial_posting',false,'recognized_asset',false);
end$$;
create function public.retirement_provider_void(p_id uuid,p_reason text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();e public.retirement_provider_events%rowtype;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Owner source correction required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into e from public.retirement_provider_events where id=p_id and user_id=u;if not found then raise exception 'Owner event required';end if;if exists(select 1 from public.retirement_provider_event_voids where id=e.id) then return jsonb_build_object('status','already_voided','financial_posting',false);end if;
 if exists(select 1 from public.retirement_provider_events x where (x.cash_ref=e.id or x.reverses=e.id) and not exists(select 1 from public.retirement_provider_event_voids v where v.id=x.id)) then raise exception 'Dependent source allocation must be corrected first';end if;
 insert into public.retirement_provider_event_voids(id,user_id,reason) values(p_id,u,trim(p_reason));return jsonb_build_object('status','voided_review','financial_posting',false);
end$$;
create function public.read_my_retirement_provider_plans() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();p record;s record;mk public.retirement_provider_events%rowtype;manual public.retirement_provider_manual_marks%rowtype;out jsonb:='[]';rows jsonb;paid bigint;credited bigint;fees bigint;principal bigint;protection bigint;pfees bigint;refunds bigint;withdrawals bigint;dividends bigint;reinvented bigint;unallocated bigint;credit_unallocated bigint;netcapital bigint;gain bigint;roi boolean;cut date;start_ date;declared jsonb;actual jsonb;pc bigint;pr bigint;w bigint;begin
 if not public.exception_owner(u) then return out;end if;
 for p in select * from public.retirement_provider_plans where user_id=u order by label,id loop
  select * into s from public.retirement_provider_schedules x where x.plan_id=p.id and x.user_id=u and x.effective_month<=date_trunc('month',timezone('Asia/Riyadh',now()))::date order by effective_month desc,created_at desc,id desc limit 1;
  select coalesce(sum(amount_minor)filter(where kind='payment'),0),coalesce(sum(amount_minor)filter(where kind='provider_credit'),0),coalesce(sum(amount_minor)filter(where kind='bank_fee'),0),coalesce(sum(amount_minor)filter(where kind='allocation_principal'),0),coalesce(sum(amount_minor)filter(where kind='allocation_protection'),0),coalesce(sum(amount_minor)filter(where kind='allocation_provider_fee'),0),coalesce(sum(amount_minor)filter(where kind='allocation_refund'),0),coalesce(sum(amount_minor)filter(where kind='external_withdrawal'),0),coalesce(sum(amount_minor)filter(where kind='reinvested_distribution'),0),coalesce(sum((payload->>'purchase_minor')::bigint)filter(where kind='reinvested_distribution'),0)
  into paid,credited,fees,principal,protection,pfees,refunds,withdrawals,dividends,reinvented from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id);
  unallocated:=paid-principal-protection-pfees;credit_unallocated:=credited-refunds-withdrawals;
  select * into mk from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.kind='provider_mark' and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id) order by source_date desc,observed_date desc,id desc limit 1;
  select * into manual from public.retirement_provider_manual_marks m where m.plan_id=p.id and m.user_id=u order by as_of desc,recorded_at desc,id desc limit 1;
  roi:=false;gain:=null;netcapital:=null;
  if mk.id is not null and mk.payload->>'complete_flow_coverage'='true' then
   cut:=mk.source_date;start_:=(mk.payload->>'coverage_start')::date;
   select coalesce(jsonb_agg(id::text order by id::text),'[]') into actual from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.kind<>'provider_mark' and (e.source_date<=cut or (e.source_date is null and e.observed_date<=cut)) and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id);
   select coalesce(jsonb_agg(value order by value),'[]') into declared from jsonb_array_elements_text(mk.payload->'covered_event_ids');
   roi:=actual=declared and not exists(select 1 from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.kind<>'provider_mark' and (e.source_date<start_ or (e.source_date is null and e.observed_date<=cut)) and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id));
   if roi then
    roi:=not exists(select 1 from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.kind in('payment','provider_credit') and e.source_date between start_ and cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id) and e.amount_minor<>coalesce((select sum(x.amount_minor) from public.retirement_provider_events x where x.cash_ref=e.id and x.kind in('allocation_principal','allocation_protection','allocation_provider_fee','allocation_refund','external_withdrawal') and x.source_date<=cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=x.id)),0));
   end if;
   if roi then select coalesce(sum(amount_minor)filter(where kind='allocation_principal'),0),coalesce(sum(amount_minor)filter(where kind='allocation_refund'),0),coalesce(sum(amount_minor)filter(where kind='external_withdrawal'),0) into pc,pr,w from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.source_date between start_ and cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id);netcapital:=pc-pr-w;gain:=mk.amount_minor-netcapital;roi:=netcapital>0;if not roi then netcapital:=null;gain:=null;end if;end if;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'kind',e.kind,'document_sha',e.document_sha,'ordinal',e.ordinal,'source_date',e.source_date,'observed_date',e.observed_date,'amount_minor',e.amount_minor::text,'cash_ref',e.cash_ref,'reverses',e.reverses,'voided',v.id is not null,'source_label',e.payload->>'source_label','account_source',e.payload->>'account_source','units',e.payload->>'units','reported_unit_price',e.payload->>'reported_unit_price','purchase_minor',e.payload->>'purchase_minor','fee_minor',e.payload->>'fee_minor','retained_cash_minor',e.payload->>'retained_cash_minor','order_ref',e.payload->>'order_ref','distribution_period',e.payload->>'distribution_period','display_price_product',case when e.kind='reinvested_distribution' then trim_scale((e.payload->>'units')::numeric*(e.payload->>'reported_unit_price')::numeric)::text else null end,'display_price_residual',case when e.kind='reinvested_distribution' then trim_scale((e.payload->>'purchase_minor')::numeric/100-(e.payload->>'units')::numeric*(e.payload->>'reported_unit_price')::numeric)::text else null end) order by e.source_date nulls last,e.observed_date,e.id),'[]') into rows from public.retirement_provider_events e left join public.retirement_provider_event_voids v on v.id=e.id where e.plan_id=p.id and e.user_id=u;
  out:=out||jsonb_build_array(jsonb_build_object('plan_id',p.id,'label',p.label,'kind',p.kind,'currency',p.currency,'schedule',case when s.id is not null then jsonb_build_object('payments_per_month',s.payments_per_month,'payment_minor',s.payment_minor::text,'monthly_expected_minor',(s.payments_per_month*s.payment_minor)::text,'effective_month',s.effective_month,'paid_due_assumed',false,'owner_note',s.owner_note) else null end,'observed_payment_minor',paid::text,'observed_credit_minor',credited::text,'bank_fee_minor',fees::text,'observed_net_payment_minor',(paid-credited)::text,'observed_net_outlay_with_bank_fees_minor',(paid-credited+fees)::text,'allocated_principal_minor',principal::text,'allocated_refund_minor',refunds::text,'allocated_protection_minor',protection::text,'allocated_provider_fee_minor',pfees::text,'allocated_external_withdrawal_minor',withdrawals::text,'payment_allocation_pending_minor',unallocated::text,'credit_allocation_pending_minor',credit_unallocated::text,'provider_invested_principal_minor',case when unallocated=0 and credit_unallocated=0 and paid>0 then (principal-refunds)::text else null end,'reinvested_distribution_minor',dividends::text,'reinvested_purchase_minor',reinvented::text,'reinvest_external_capital_minor','0','official_mark',case when mk.id is null then null else jsonb_build_object('as_of',mk.source_date,'minor',mk.amount_minor::text,'status','reviewed_provider_dated_observation','complete_flow_coverage',roi) end,'manual_mark',case when manual.id is null then null else jsonb_build_object('as_of',manual.as_of,'minor',manual.amount_minor::text,'status','owner_reported_dated_observation','source_reference',manual.source_reference,'roi_authority',false) end,'roi_status',case when roi then 'verified_dated_native_plan' else 'held_missing_provider_flow_or_mark' end,'roi_gain_minor',gain::text,'roi_net_capital_minor',netcapital::text,'roi_as_of',case when roi then cut else null end,'events',rows,'financial_posting',false,'recognized_asset',false,'global_aggregation_authority',false));
 end loop;return out;
end$$;
revoke all on function public.retirement_provider_validate(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.retirement_provider_retain(uuid,uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.retirement_provider_retain(uuid,uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
revoke all on function public.retirement_provider_confirm(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.retirement_provider_confirm(uuid,text,bytea[]) to finova_source_reviewer;
revoke all on function public.retirement_provider_create(uuid,text,text,text),public.retirement_provider_schedule(uuid,uuid,integer,text,date,text),public.retirement_provider_manual_mark(uuid,uuid,date,text,text),public.retirement_provider_commit(uuid,text),public.retirement_provider_void(uuid,text,boolean),public.read_my_retirement_provider_plans() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retirement_provider_create(uuid,text,text,text),public.retirement_provider_schedule(uuid,uuid,integer,text,date,text),public.retirement_provider_manual_mark(uuid,uuid,date,text,text),public.retirement_provider_commit(uuid,text),public.retirement_provider_void(uuid,text,boolean),public.read_my_retirement_provider_plans() to authenticated;
-- Owner can select an existing charge for exact source review; it never
-- creates another charge, a policy unit, or an investment asset.
create table public.retirement_provider_payment_intents(id uuid primary key,plan_id uuid not null references public.retirement_provider_plans(id),user_id uuid not null references auth.users(id),transaction_id uuid not null unique references public.transactions(id),kind text not null check(kind in('payment','provider_credit')),note text not null check(length(trim(note)) between 1 and 300),book_snapshot jsonb not null);
create table public.retirement_provider_recognitions(event_id uuid primary key references public.retirement_provider_events(id),user_id uuid not null references auth.users(id),transaction_id uuid not null unique references public.transactions(id),before_book jsonb not null,after_book jsonb not null,created_at timestamptz not null default clock_timestamp());
create table public.retirement_provider_recognition_reversals(event_id uuid primary key references public.retirement_provider_recognitions(event_id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300));
do $$declare x text;begin foreach x in array array['retirement_provider_payment_intents','retirement_provider_recognitions','retirement_provider_recognition_reversals'] loop execute format('alter table public.%I enable row level security',x);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',x);execute format('create trigger immutable_retirement_recognition before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',x);end loop;end$$;
create function public.record_retirement_payment_intent(p_plan uuid,p_tx uuid,p_kind text,p_note text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();t public.transactions%rowtype;p public.retirement_provider_plans%rowtype;i public.retirement_provider_payment_intents%rowtype;begin
 if not public.exception_owner(u) or p_kind not in('payment','provider_credit') then raise exception 'Approved owner exact payment marker required';end if;select * into p from public.retirement_provider_plans where id=p_plan and user_id=u;if not found then raise exception 'Owner plan required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into t from public.transactions where id=p_tx and user_id=u and status='Approved' and ((p_kind='payment' and type='expense' and amount<0) or (p_kind='provider_credit' and type='income' and amount>0));if not found or not exists(select 1 from public.accounts where id=t."accountId" and user_id=u and currency=p.currency and type in('Checking','Savings','Credit','Cash')) or t."transferGroupId" is not null or t.transfer_group_id is not null then raise exception 'Exact existing owned bank/card movement required';end if;
 select * into i from public.retirement_provider_payment_intents where transaction_id=t.id;if found then if i.user_id=u and i.plan_id=p.id and i.kind=p_kind and i.note=trim(p_note) and i.book_snapshot=to_jsonb(t)-'updated_at' then return jsonb_build_object('status','already_marked','financial_posting',false);else raise exception 'Existing payment marker differs; no duplicate';end if;end if;
 insert into public.retirement_provider_payment_intents values(gen_random_uuid(),p.id,u,t.id,p_kind,trim(p_note),to_jsonb(t)-'updated_at');return jsonb_build_object('status','pending_independent_provider_review','financial_posting',false);
end$$;
create function public.retirement_provider_neutral(c text) returns boolean language sql immutable set search_path='' as $$select lower(trim(coalesce(c,''))) in('verified retirement contribution','verified retirement principal refund','verified retirement withdrawal')$$;
create function public.retirement_provider_classification_projection(u uuid,eid uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$declare e public.retirement_provider_events%rowtype;t public.transactions%rowtype;p public.retirement_provider_plans%rowtype;i public.retirement_provider_payment_intents%rowtype;principal bigint:=0;refund bigint:=0;withdrawal bigint:=0;cat text;begin
 select * into e from public.retirement_provider_events x where x.id=eid and x.user_id=u and x.kind in('payment','provider_credit') and not exists(select 1 from public.retirement_provider_event_voids v where v.id=x.id);
 if not found or e.payload->>'book_transaction_id' is null or jsonb_typeof(e.payload->'book_snapshot') is distinct from 'object' then raise exception 'Independently reviewed exact existing bookkeeping source required';end if;
 select * into p from public.retirement_provider_plans where id=e.plan_id and user_id=u;select * into t from public.transactions where id=(e.payload->>'book_transaction_id')::uuid and user_id=u and status='Approved' and date=e.source_date and amount*100=case when e.kind='payment' then -e.amount_minor else e.amount_minor end;
 if t.id is null or to_jsonb(t)-'updated_at' is distinct from (e.payload->'book_snapshot')-'updated_at' or not exists(select 1 from public.accounts where id=t."accountId" and user_id=u and currency=p.currency and type in('Checking','Savings','Credit','Cash')) or public.exception_economic_shared_or_locked(u,t) or public.exception_economic_other_claim(t.id,e.document_sha,e.document_sha,e.ordinal) or t."transferGroupId" is not null or t.transfer_group_id is not null or t.reconciliation_adjustment_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or coalesce(t.note,'') similar to '%(__FINOVA_SPLITS__|installment)%' or public.exception_economic_reserved(t.category) or public.original_refund_category(t.category) or public.retirement_provider_neutral(t.category) or lower(trim(coalesce(t.category,''))) in('transfer','transfers','third-party outlay','third-party reimbursement','reconciliation adjustment','source movement (classification held)','rewards statement credit','rewards cash deposit') then raise exception 'Stale, claimed, shared, locked, split or non-personal source remains held';end if;
 if exists(select 1 from public.exceptional_movement_evidence x where x.transaction_id=t.id and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=x.id)) or exists(select 1 from public.original_refund_commits x where t.id in(x.purchase_id,x.receipt_id) and not exists(select 1 from public.original_refund_reversals v where v.id=x.id)) then raise exception 'Another reviewed economic treatment owns this movement';end if;
 select * into i from public.retirement_provider_payment_intents where transaction_id=t.id;if found and (i.plan_id<>p.id or i.kind<>e.kind or i.book_snapshot is distinct from to_jsonb(t)-'updated_at') then raise exception 'Private payment intent differs from exact review';end if;
 select coalesce(sum(amount_minor)filter(where kind='allocation_principal'),0),coalesce(sum(amount_minor)filter(where kind='allocation_refund'),0),coalesce(sum(amount_minor)filter(where kind='external_withdrawal'),0) into principal,refund,withdrawal from public.retirement_provider_events x where x.cash_ref=e.id and x.user_id=u and not exists(select 1 from public.retirement_provider_event_voids v where v.id=x.id);
 if e.kind='payment' and principal=e.amount_minor and t.type='expense' then cat:='Verified retirement contribution';
 elsif e.kind='provider_credit' and refund=e.amount_minor and t.type='income' then cat:='Verified retirement principal refund';
 elsif e.kind='provider_credit' and withdrawal=e.amount_minor and t.type='income' then cat:='Verified retirement withdrawal';
 else raise exception 'Only independently proven complete pure-principal or payout source can be neutralized; partial/mixed protection and fee need separate economic allocations';end if;
 return jsonb_build_object('transaction_id',t.id,'before_book',to_jsonb(t)-'updated_at','after_book',to_jsonb(t)-'updated_at'||jsonb_build_object('category',cat,'budgetCategory',null,'budget_category',null,'category_id',null,'subcategory',null),'category',cat,'financial_posting',false);
end$$;
create function public.guard_retirement_provider_transaction() returns trigger language plpgsql security definer set search_path='' as $$declare m public.retirement_provider_recognitions%rowtype;begin
 if tg_op='INSERT' then if public.retirement_provider_neutral(new.category) then raise exception 'Use independently reviewed retirement source';end if;return new;end if;
 select * into m from public.retirement_provider_recognitions where transaction_id=old.id;
 if found then if tg_op='DELETE' then raise exception 'Immutable retirement recognition history';end if;if exists(select 1 from public.retirement_provider_recognition_reversals where event_id=m.event_id) then if to_jsonb(old)-'updated_at'=m.after_book and to_jsonb(new)-'updated_at'=m.before_book then return new;end if;if not public.retirement_provider_neutral(old.category) and not public.retirement_provider_neutral(new.category) then return new;end if;else if to_jsonb(old)-'updated_at'=m.before_book and to_jsonb(new)-'updated_at'=m.after_book then return new;end if;end if;raise exception 'Reverse verified retirement source recognition first';end if;
 if tg_op='DELETE' then return old;end if;if public.retirement_provider_neutral(old.category) or public.retirement_provider_neutral(new.category) then raise exception 'Use independently reviewed retirement source';end if;return new;
end$$;
create trigger guard_retirement_provider_transaction before insert or update or delete on public.transactions for each row execute function public.guard_retirement_provider_transaction();
create function public.retirement_provider_recognize(p_event uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();v jsonb;t public.transactions%rowtype;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit owner authority required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.rewards_tx_links,public.retirement_provider_events,public.retirement_provider_event_voids,public.retirement_provider_recognitions in share row exclusive mode;
 if exists(select 1 from public.retirement_provider_recognitions where event_id=p_event and user_id=u) then return jsonb_build_object('status','already_recognized','financial_posting',false);end if;v:=public.retirement_provider_classification_projection(u,p_event);
 insert into public.retirement_provider_recognitions(event_id,user_id,transaction_id,before_book,after_book) values(p_event,u,(v->>'transaction_id')::uuid,v->'before_book',v->'after_book');
 update public.transactions set category=v->>'category',"budgetCategory"=null,budget_category=null,category_id=null,subcategory=null where id=(v->>'transaction_id')::uuid and user_id=u returning * into t;if not found or to_jsonb(t)-'updated_at' is distinct from v->'after_book' then raise exception 'Unrelated book movement changed';end if;return jsonb_build_object('status','recognized_existing_movement','financial_posting',false,'recognized_asset',false);
end$$;
create function public.retirement_provider_reverse_recognition(p_event uuid,p_reason text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();m public.retirement_provider_recognitions%rowtype;t public.transactions%rowtype;prior public.transactions%rowtype;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit owner reversal required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.rewards_tx_links,public.retirement_provider_recognitions in share row exclusive mode;select * into m from public.retirement_provider_recognitions where event_id=p_event and user_id=u;if not found then raise exception 'Owner recognition required';end if;
 if exists(select 1 from public.retirement_provider_recognition_reversals where event_id=p_event) then return jsonb_build_object('status','already_reversed','financial_posting',false);end if;
 select * into t from public.transactions where id=m.transaction_id and user_id=u;prior:=jsonb_populate_record(null::public.transactions,m.before_book);if not found or to_jsonb(t)-'updated_at' is distinct from m.after_book or public.exception_economic_shared_or_locked(u,t) or public.exception_economic_shared_or_locked(u,prior) then raise exception 'Current/original book locked or shared';end if;
 insert into public.retirement_provider_recognition_reversals values(p_event,u,trim(p_reason));
 update public.transactions set category=prior.category,"budgetCategory"=prior."budgetCategory",budget_category=prior.budget_category,category_id=prior.category_id,subcategory=prior.subcategory where id=m.transaction_id and user_id=u returning * into t;if to_jsonb(t)-'updated_at' is distinct from m.before_book then raise exception 'Original metadata restoration failed';end if;return jsonb_build_object('status','restored','financial_posting',false);
end$$;
create function public.guard_retirement_source_void() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.retirement_provider_recognitions m where (m.event_id=new.id or m.event_id=(select cash_ref from public.retirement_provider_events where id=new.id)) and not exists(select 1 from public.retirement_provider_recognition_reversals r where r.event_id=m.event_id)) then raise exception 'Reverse recognized existing payment before correcting its provider allocation';end if;return new;end$$;
create trigger guard_retirement_source_void before insert on public.retirement_provider_event_voids for each row execute function public.guard_retirement_source_void();
create function public.read_my_retirement_payment_review() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();e record;v jsonb;out jsonb:='[]';state text;cat text;begin if not public.exception_owner(u) then return out;end if;
 for e in select x.id,x.plan_id,x.payload->>'book_transaction_id' transaction_id,x.kind,x.amount_minor,x.source_date,r.event_id prior,z.event_id reversed from public.retirement_provider_events x left join public.retirement_provider_recognitions r on r.event_id=x.id left join public.retirement_provider_recognition_reversals z on z.event_id=x.id where x.user_id=u and x.kind in('payment','provider_credit') and not exists(select 1 from public.retirement_provider_event_voids w where w.id=x.id) loop
  cat:=null;state:=case when e.reversed is not null then 'restored' when e.prior is not null then 'recognized' else 'held' end;
  if state='held' then begin v:=public.retirement_provider_classification_projection(u,e.id);state:='ready';cat:=v->>'category';exception when others then state:='held';end;end if;
  out:=out||jsonb_build_array(jsonb_build_object('event_id',e.id,'plan_id',e.plan_id,'transaction_id',e.transaction_id,'kind',e.kind,'source_date',e.source_date,'amount_minor',e.amount_minor::text,'status',state,'category',cat,'financial_posting',false));
 end loop;
 out:=out||coalesce((select jsonb_agg(jsonb_build_object('intent_id',i.id,'plan_id',i.plan_id,'transaction_id',i.transaction_id,'kind',i.kind,'source_date',t.date,'amount_minor',(abs(t.amount)*100)::bigint::text,'status','pending_independent_review','note',i.note,'financial_posting',false)) from public.retirement_provider_payment_intents i join public.transactions t on t.id=i.transaction_id and t.user_id=i.user_id where i.user_id=u and not exists(select 1 from public.retirement_provider_events x where x.user_id=u and x.plan_id=i.plan_id and x.payload->>'book_transaction_id'=i.transaction_id::text and not exists(select 1 from public.retirement_provider_event_voids w where w.id=x.id))),'[]');
 return out;
end$$;
create function public.read_my_retirement_provider_scope() returns boolean language sql stable security definer set search_path='' as $$select public.exception_owner(auth.uid()) and exists(select 1 from public.retirement_provider_plans where user_id=auth.uid())$$;
revoke all on function public.retirement_provider_neutral(text),public.retirement_provider_classification_projection(uuid,uuid),public.guard_retirement_provider_transaction(),public.guard_retirement_source_void() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.record_retirement_payment_intent(uuid,uuid,text,text),public.retirement_provider_recognize(uuid,boolean),public.retirement_provider_reverse_recognition(uuid,text,boolean),public.read_my_retirement_payment_review(),public.read_my_retirement_provider_scope() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.record_retirement_payment_intent(uuid,uuid,text,text),public.retirement_provider_recognize(uuid,boolean),public.retirement_provider_reverse_recognition(uuid,text,boolean),public.read_my_retirement_payment_review(),public.read_my_retirement_provider_scope() to authenticated;
-- Preserve a single independently recognized economic source identity.
create unique index retirement_provider_book_source_once on public.retirement_provider_events(user_id,(payload->>'book_transaction_id')) where kind in('payment','provider_credit') and payload->>'book_transaction_id' is not null;
create function public.guard_retirement_duplicate_economic_source() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);begin if exists(select 1 from public.retirement_provider_recognitions r join public.retirement_provider_events e on e.id=r.event_id where not exists(select 1 from public.retirement_provider_recognition_reversals z where z.event_id=r.event_id) and (r.transaction_id::text=j->>'transaction_id' or (e.document_sha=j->>'document_sha256' and e.ordinal=j->>'source_ordinal') or (e.payload->>'source_hash' is not null and e.payload->>'source_hash' in(j->>'source_hash',j->>'obligation_hash')))) then raise exception 'Independently recognized retirement economic source cannot be claimed again';end if;return new;end$$;
revoke all on function public.guard_retirement_duplicate_economic_source() from public,anon,authenticated,service_role;
do $$declare t text;begin foreach t in array array['third_party_reimbursement_claims','exceptional_movement_evidence','exception_economic_members','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_atm_duplicate_members','recovered_atm_duplicate_legacy','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy','recovered_native_bank_payroll_components','recovered_native_bank_payroll_legacy','recovered_merged_expense_legacy','recovered_merged_expense_new_members','recovered_merged_expense_transitions','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','recovered_card_export_members','recovered_card_export_legacy','recovered_card_merchant_reattribution_members','recovered_bnpl_lifecycle_members','original_refund_commits'] loop if to_regclass('public.'||t) is not null then execute format('create trigger guard_retirement_duplicate_economic_source before insert on public.%I for each row execute function public.guard_retirement_duplicate_economic_source()',t);end if;end loop;end$$;


-- 041 finova_retirement_policy_lifecycle
-- TEST ONLY. Source-native retirement/protection policy lifecycle; no financial posting or asset mutation.
create table public.retirement_policy_expectations(id uuid primary key,user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),due_date date not null,amount_minor bigint not null check(amount_minor>0),note text not null,created_at timestamptz not null default clock_timestamp());
create unique index retirement_policy_exact_expectation_once on public.retirement_policy_expectations(user_id,plan_id,due_date,amount_minor,note);
create table public.retirement_policy_expectation_cancellations(id uuid primary key references public.retirement_policy_expectations(id),user_id uuid not null references auth.users(id),reason text not null,created_at timestamptz not null default clock_timestamp());
create table public.retirement_policy_reviews(id uuid primary key,user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,book_hash text not null,digest text not null,created_at timestamptz not null default clock_timestamp());
create table public.retirement_policy_confirmations(id uuid primary key references public.retirement_policy_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.retirement_policy_receipts(id uuid primary key references public.retirement_policy_reviews(id),user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),supersedes uuid unique references public.retirement_policy_receipts(id),as_of date not null,created_at timestamptz not null default clock_timestamp());
create unique index retirement_policy_seed_once on public.retirement_policy_receipts(user_id,plan_id) where supersedes is null;
do $$declare t text;begin foreach t in array array['retirement_policy_expectations','retirement_policy_expectation_cancellations','retirement_policy_reviews','retirement_policy_confirmations','retirement_policy_receipts'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_retirement_policy before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.retirement_policy_expect(p_id uuid,p_plan uuid,p_due date,p_amount text,p_note text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.retirement_policy_expectations%rowtype;n bigint;begin
 if not public.exception_owner(u) or p_confirm is distinct from true or not exists(select 1 from public.retirement_provider_plans where id=p_plan and user_id=u and kind='retirement') or p_due is null or p_due<timezone('Asia/Riyadh',now())::date or coalesce(p_amount,'')!~'^[0-9]{1,13}[.][0-9]{2}$' or length(trim(coalesce(p_note,''))) not between 1 and 300 then raise exception 'Explicit prospective exact policy expectation required';end if;n:=(p_amount::numeric*100)::bigint;if n<=0 then raise exception 'Positive native contribution expectation required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));insert into public.retirement_policy_expectations(id,user_id,plan_id,due_date,amount_minor,note) values(p_id,u,p_plan,p_due,n,trim(p_note)) on conflict(id) do nothing;select * into r from public.retirement_policy_expectations where id=p_id and user_id=u;
 if r.id is null or r.plan_id<>p_plan or r.due_date<>p_due or r.amount_minor<>n or r.note<>trim(p_note) then raise exception 'Expectation identity conflict';end if;return jsonb_build_object('status','expected_only','financial_posting',false,'payment_assumed',false);
end$$;
create function public.retirement_policy_cancel(p_id uuid,p_reason text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin
 if not public.exception_owner(u) or p_confirm is distinct from true or length(trim(coalesce(p_reason,''))) not between 1 and 300 or not exists(select 1 from public.retirement_policy_expectations where id=p_id and user_id=u) then raise exception 'Explicit owner expectation cancellation required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));if exists(select 1 from public.retirement_policy_receipts r join public.retirement_policy_reviews v on v.id=r.id cross join lateral jsonb_array_elements(v.manifest->'schedule_links') l where r.user_id=u and l->>'expectation_id'=p_id::text and not exists(select 1 from public.retirement_policy_receipts s where s.supersedes=r.id)) then raise exception 'Reviewed linked policy expectation must remain in source history';end if;
 insert into public.retirement_policy_expectation_cancellations values(p_id,u,trim(p_reason),clock_timestamp()) on conflict(id) do nothing;return jsonb_build_object('status','cancelled_expectation','financial_posting',false,'payment_assumed',false);
end$$;
create function public.retirement_policy_units(s text) returns numeric language plpgsql immutable set search_path='' as $$begin if coalesce(s,'')!~'^(0|[1-9][0-9]{0,13})([.][0-9]{1,12})?$' then raise exception 'Exact nonnegative source units required; no rounding';end if;return s::numeric;end$$;
create function public.retirement_policy_book_hash(u uuid,p uuid,cut date) returns text language sql stable security definer set search_path='' as $$select encode(sha256(convert_to(jsonb_build_array(coalesce((select jsonb_agg(jsonb_build_array(to_jsonb(e),to_jsonb(v)) order by e.id) from public.retirement_provider_events e left join public.retirement_provider_event_voids v on v.id=e.id where e.user_id=u and e.plan_id=p and (e.source_date<=cut or (e.source_date is null and e.observed_date<=cut))),'[]'),coalesce((select jsonb_agg(to_jsonb(x) order by x.id) from public.retirement_policy_expectations x where x.user_id=u and x.plan_id=p and x.due_date<=cut),'[]'),coalesce((select jsonb_agg(to_jsonb(x) order by x.id) from public.retirement_policy_expectation_cancellations x join public.retirement_policy_expectations e on e.id=x.id where e.user_id=u and e.plan_id=p and e.due_date<=cut),'[]'))::text,'UTF8')),'hex')$$;
create function public.retirement_policy_validate(u uuid,p uuid,m jsonb,docs bytea[]) returns text language plpgsql stable security definer set search_path='' as $$declare plan public.retirement_provider_plans%rowtype; e public.retirement_provider_events%rowtype; x jsonb; hs text[]; cut date;start_ date;opening numeric;ending numeric;running numeric;delta numeric;k text;seen uuid[]:='{}';seen_pay uuid[]:='{}';keys text[]:='{}';ref uuid; terminal uuid; terminal_cut date;expected public.retirement_policy_expectations%rowtype;used bigint;prior public.retirement_policy_receipts%rowtype;unit_basis text;policy_status text;last_date date;source_key text;begin
 select * into plan from public.retirement_provider_plans where id=p and user_id=u and kind='retirement';if plan.id is null or not public.exception_owner(u) or jsonb_typeof(m) is distinct from 'object' or m-array['documents','policy_ref_sha','status','as_of','coverage_start','complete_unit_coverage','snapshot_document_sha','snapshot_ordinal','opening_document_sha','opening_ordinal','opening_units','current_units','unit_events','terminal_event_id','terminal_document_sha','terminal_ordinal','schedule_links','supersedes']<>'{}'::jsonb or coalesce(m->>'policy_ref_sha','')!~'^[a-f0-9]{64}$' then raise exception 'Exact owned retirement policy source required';end if;
 perform public.exception_economic_check_docs(m,docs);select array_agg(z->>'sha') into hs from jsonb_array_elements(m->'documents') z;cut:=(m->>'as_of')::date;start_:=(m->>'coverage_start')::date;policy_status:=m->>'status';
 if not coalesce(m->>'snapshot_document_sha','')=any(hs) or trim(coalesce(m->>'snapshot_ordinal',''))='' then raise exception 'Original policy status snapshot occurrence required';end if;
 if cut is null or start_ is null or cut>timezone('Asia/Riyadh',now())::date or start_>cut or coalesce(policy_status,'') not in('active','paid_up','suspended','surrendered','matured') or jsonb_typeof(m->'complete_unit_coverage') is distinct from 'boolean' or jsonb_typeof(m->'unit_events') is distinct from 'array' or jsonb_typeof(m->'schedule_links') is distinct from 'array' then raise exception 'Dated explicit policy status and source coverage required';end if;
 select * into prior from public.retirement_policy_receipts z where z.plan_id=p and z.user_id=u and not exists(select 1 from public.retirement_policy_receipts r where r.supersedes=z.id);if prior.id is distinct from (m->>'supersedes')::uuid or prior.id is not null and cut<prior.as_of then raise exception 'Current policy receipt must be explicitly superseded, never overwritten';end if;
 if prior.id is not null and not exists(select 1 from public.retirement_policy_reviews r where r.id=prior.id and r.manifest->>'policy_ref_sha'=m->>'policy_ref_sha') then raise exception 'Policy reference identity conflict';end if;
 if (m->>'complete_unit_coverage')::boolean then if not coalesce(m->>'opening_document_sha','')=any(hs) or trim(coalesce(m->>'opening_ordinal',''))='' then raise exception 'Original opening unit source occurrence required';end if;opening:=public.retirement_policy_units(m->>'opening_units');ending:=public.retirement_policy_units(m->>'current_units');running:=opening;
 else if m->'opening_document_sha' is distinct from 'null'::jsonb or m->'opening_ordinal' is distinct from 'null'::jsonb or m->'opening_units' is distinct from 'null'::jsonb or m->'current_units' is distinct from 'null'::jsonb or jsonb_array_length(m->'unit_events')<>0 then raise exception 'Unverified unit allocation or balance must remain unavailable';end if;end if;
 for x in select value from jsonb_array_elements(m->'unit_events') loop
  if x-array['event_id','direction','units','document_sha','ordinal']<>'{}'::jsonb or not coalesce(x->>'document_sha','')=any(hs) or trim(coalesce(x->>'ordinal',''))='' then raise exception 'Physical unit movement source required';end if;
  ref:=(x->>'event_id')::uuid;source_key:=(x->>'document_sha')||':'||(x->>'ordinal');if ref=any(seen) or source_key=any(keys) then raise exception 'Duplicate source unit movement';end if;seen:=array_append(seen,ref);keys:=array_append(keys,source_key);
  select * into e from public.retirement_provider_events z where z.id=ref and z.user_id=u and z.plan_id=p and z.source_date between start_ and cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=z.id);
  delta:=public.retirement_policy_units(x->>'units');k:=x->>'direction';if e.id is null or delta<=0 or (k='acquire' and e.kind<>'allocation_principal') or (k='redeem' and e.kind not in('allocation_refund','external_withdrawal')) or coalesce(k,'') not in('acquire','redeem') or last_date>e.source_date then raise exception 'Exact existing provider unit-linked allocation and chronological movement required';end if;last_date:=e.source_date;running:=running+case when k='acquire' then delta else -delta end;if running<0 then raise exception 'Source unit redemption exceeds units';end if;
 end loop;
 if (m->>'complete_unit_coverage')::boolean and (running<>ending or exists(select 1 from public.retirement_provider_events z where z.user_id=u and z.plan_id=p and z.kind in('allocation_principal','allocation_refund','external_withdrawal') and z.source_date between start_ and cut and not(z.id=any(seen)) and not exists(select 1 from public.retirement_provider_event_voids v where v.id=z.id))) then raise exception 'Complete unit replay must match explicit current units and all provider allocation events';end if;
 if policy_status in('surrendered','matured') then terminal:=(m->>'terminal_event_id')::uuid;select * into e from public.retirement_provider_events z where z.id=terminal and z.user_id=u and z.plan_id=p and z.kind='external_withdrawal' and z.source_date between start_ and cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=z.id);if e.id is null or not coalesce(m->>'terminal_document_sha','')=any(hs) or trim(coalesce(m->>'terminal_ordinal',''))='' or (m->>'complete_unit_coverage')::boolean and ending<>0 or exists(select 1 from public.retirement_provider_events z where z.user_id=u and z.plan_id=p and z.kind in('payment','allocation_principal','external_withdrawal') and z.source_date>e.source_date and z.source_date<=cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=z.id)) then raise exception 'Exact terminal provider payout, policy source and zero units if known required';end if;
 else if m->'terminal_event_id' is distinct from 'null'::jsonb or m->'terminal_document_sha' is distinct from 'null'::jsonb or m->'terminal_ordinal' is distinct from 'null'::jsonb then raise exception 'Unexpected terminal settlement';end if;end if;
 for x in select value from jsonb_array_elements(m->'schedule_links') loop
  if x-array['expectation_id','payment_event_id','document_sha','ordinal']<>'{}'::jsonb or not coalesce(x->>'document_sha','')=any(hs) or trim(coalesce(x->>'ordinal',''))='' then raise exception 'Explicit reviewed schedule/payment relationship source required';end if;
  ref:=(x->>'payment_event_id')::uuid;source_key:=(x->>'document_sha')||':'||(x->>'ordinal');if ref=any(seen_pay) or source_key=any(keys) then raise exception 'Duplicate schedule payment relationship';end if;seen_pay:=array_append(seen_pay,ref);keys:=array_append(keys,source_key);
  select * into expected from public.retirement_policy_expectations z where z.id=(x->>'expectation_id')::uuid and z.user_id=u and z.plan_id=p and z.due_date<=cut and not exists(select 1 from public.retirement_policy_expectation_cancellations v where v.id=z.id);select * into e from public.retirement_provider_events z where z.id=ref and z.user_id=u and z.plan_id=p and z.kind='payment' and z.source_date between start_ and cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=z.id);if expected.id is null or e.id is null then raise exception 'Exact own schedule and existing provider payment required';end if;
  select coalesce(sum(z.amount_minor),0) into used from jsonb_array_elements(m->'schedule_links') a join public.retirement_provider_events z on z.id=(a->>'payment_event_id')::uuid where a->>'expectation_id'=expected.id::text;if used>expected.amount_minor then raise exception 'Linked payment exceeds expectation; overpayment requires separately reviewed schedule';end if;
 end loop;
 return public.retirement_policy_book_hash(u,p,cut);
end$$;
create function public.retirement_policy_retain(p_id uuid,p_owner uuid,p_plan uuid,p_manifest jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();b text;d text;begin if a is null or a=p_owner then raise exception 'Independent policy intake required';end if;b:=public.retirement_policy_validate(p_owner,p_plan,p_manifest,p_docs);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,p_manifest,b)::text,'UTF8')),'hex');insert into public.retirement_policy_reviews values(p_id,p_owner,p_plan,a,p_manifest,b,d,clock_timestamp());return d;end$$;
create function public.retirement_policy_confirm(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.retirement_policy_reviews%rowtype;begin select * into r from public.retirement_policy_reviews where id=p_id;if r.id is null or a is null or a in(r.user_id,r.intake_actor) or r.digest<>p_digest or r.book_hash<>public.retirement_policy_validate(r.user_id,r.plan_id,r.manifest,p_docs) then raise exception 'Distinct independent policy reviewer and unchanged source required';end if;insert into public.retirement_policy_confirmations values(p_id,a,p_digest);end$$;
create function public.retirement_policy_commit(p_id uuid,p_digest text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.retirement_policy_reviews%rowtype;prior uuid;begin
 if not public.exception_owner(u) or p_confirm is distinct from true then raise exception 'Explicit approved policy owner confirmation required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.retirement_policy_reviews where id=p_id and user_id=u and digest=p_digest;if r.id is null or not exists(select 1 from public.retirement_policy_confirmations f where f.id=r.id and f.digest=r.digest and f.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent policy review required';end if;
 if exists(select 1 from public.retirement_policy_receipts where id=p_id) then return jsonb_build_object('status','already_retained','financial_posting',false);end if;
 if r.book_hash<>public.retirement_policy_book_hash(u,r.plan_id,(r.manifest->>'as_of')::date) then raise exception 'Policy source ledger or schedule changed; review again';end if;
 select z.id into prior from public.retirement_policy_receipts z where z.user_id=u and z.plan_id=r.plan_id and not exists(select 1 from public.retirement_policy_receipts s where s.supersedes=z.id);if prior is distinct from (r.manifest->>'supersedes')::uuid then raise exception 'Policy source successor stale';end if;
 if exists(select 1 from public.retirement_policy_receipts z join public.retirement_policy_reviews v on v.id=z.id where z.user_id=u and z.plan_id<>r.plan_id and v.manifest->>'policy_ref_sha'=r.manifest->>'policy_ref_sha') then raise exception 'Policy source identity already belongs to another plan';end if;
 insert into public.retirement_policy_receipts values(r.id,u,r.plan_id,prior,(r.manifest->>'as_of')::date,clock_timestamp());return jsonb_build_object('status','reviewed_policy_observation','financial_posting',false);
end$$;
create function public.read_my_retirement_policy_lifecycle() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();p record;active record;out jsonb:='[]';expectations jsonb;reviews jsonb;annual jsonb;stale boolean;paid bigint;begin if not public.exception_owner(u) then return out;end if;
 for p in select * from public.retirement_provider_plans where user_id=u and kind='retirement' order by id loop
  select z.id,z.as_of,v.manifest,v.book_hash into active from public.retirement_policy_receipts z join public.retirement_policy_reviews v on v.id=z.id where z.user_id=u and z.plan_id=p.id and not exists(select 1 from public.retirement_policy_receipts s where s.supersedes=z.id);stale:=active.id is not null and active.book_hash is distinct from public.retirement_policy_book_hash(u,p.id,active.as_of);
  select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'due_date',e.due_date,'amount_minor',e.amount_minor::text,'note',e.note,'cancelled',c.id is not null,'linked_paid_minor',case when active.id is null or stale then null else coalesce((select sum(z.amount_minor)::text from jsonb_array_elements(active.manifest->'schedule_links') l join public.retirement_provider_events z on z.id=(l->>'payment_event_id')::uuid where l->>'expectation_id'=e.id::text),'0') end) order by e.due_date,e.id),'[]') into expectations from public.retirement_policy_expectations e left join public.retirement_policy_expectation_cancellations c on c.id=e.id where e.user_id=u and e.plan_id=p.id;
  select coalesce(jsonb_agg(jsonb_build_object('review_id',v.id,'digest',v.digest,'status',v.manifest->>'status','as_of',v.manifest->>'as_of','state',case when v.book_hash=public.retirement_policy_book_hash(u,p.id,(v.manifest->>'as_of')::date) and (v.manifest->>'supersedes')::uuid is not distinct from active.id then 'awaiting_owner_confirmation' else 'stale_held' end,'complete_unit_coverage',v.manifest->'complete_unit_coverage','current_units',v.manifest->>'current_units') order by v.created_at),'[]') into reviews from public.retirement_policy_reviews v join public.retirement_policy_confirmations c on c.id=v.id and c.digest=v.digest where v.user_id=u and v.plan_id=p.id and not exists(select 1 from public.retirement_policy_receipts z where z.id=v.id);
  select coalesce(jsonb_agg(to_jsonb(y) order by y."year" nulls last),'[]') into annual from(select extract(year from e.source_date)::int as "year", count(*)::int source_events,coalesce(sum(amount_minor) filter(where kind='payment'),0)::text paid_minor,coalesce(sum(amount_minor) filter(where kind='provider_credit'),0)::text credit_minor,coalesce(sum(amount_minor) filter(where kind='bank_fee'),0)::text bank_fee_minor,coalesce(sum(amount_minor) filter(where kind='allocation_principal'),0)::text principal_minor,coalesce(sum(amount_minor) filter(where kind='allocation_protection'),0)::text protection_minor,coalesce(sum(amount_minor) filter(where kind='allocation_provider_fee'),0)::text provider_fee_minor,coalesce(sum(amount_minor) filter(where kind='allocation_refund'),0)::text principal_refund_minor,coalesce(sum(amount_minor) filter(where kind='external_withdrawal'),0)::text withdrawal_minor from public.retirement_provider_events e where e.user_id=u and e.plan_id=p.id and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id) and e.kind<>'provider_mark' group by 1)y;
  out:=out||jsonb_build_array(jsonb_build_object('plan_id',p.id,'label',p.label,'currency',p.currency,'expectations',expectations,'reviews',reviews,'annual_source',annual,'policy',case when active.id is null then null else jsonb_build_object('receipt_id',active.id,'as_of',active.as_of,'state',case when stale then 'source_changed_held' else 'reviewed_dated_policy' end,'status',case when stale then null else active.manifest->>'status' end,'current_units',case when stale then null else active.manifest->>'current_units' end,'complete_unit_coverage',not stale and (active.manifest->>'complete_unit_coverage')::boolean,'terminal_payout_event_id',case when stale then null else active.manifest->>'terminal_event_id' end) end,'financial_posting',false,'global_aggregation_authority',false));
 end loop;return out;
end$$;
do $$declare f text;begin foreach f in array array['retirement_policy_expect(uuid,uuid,date,text,text,boolean)','retirement_policy_cancel(uuid,text,boolean)','retirement_policy_units(text)','retirement_policy_book_hash(uuid,uuid,date)','retirement_policy_validate(uuid,uuid,jsonb,bytea[])','retirement_policy_retain(uuid,uuid,uuid,jsonb,bytea[])','retirement_policy_confirm(uuid,text,bytea[])','retirement_policy_commit(uuid,text,boolean)','read_my_retirement_policy_lifecycle()'] loop execute format('revoke all on function public.%s from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',f);end loop;end$$;
grant execute on function public.retirement_policy_expect(uuid,uuid,date,text,text,boolean),public.retirement_policy_cancel(uuid,text,boolean),public.retirement_policy_commit(uuid,text,boolean),public.read_my_retirement_policy_lifecycle() to authenticated;
grant execute on function public.retirement_policy_retain(uuid,uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.retirement_policy_confirm(uuid,text,bytea[]) to finova_source_reviewer;


-- 042 finova_reviewed_market_execution_posting
-- TEST ONLY. Narrow same-native, current-day source-confirmed stock settlements.
-- Financial action records an already executed source, never submits an order.
-- Existing personal ticker holdings only, exact independent marks/FIFO/WAC and cash.
-- Full source bust is archived reversal of the owned generated active row, not inverse trading.
create table public.finova_market_execution_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),custodian uuid not null references auth.users(id),
 plan jsonb not null,projection jsonb not null,digest text not null unique,check(user_id<>custodian));
create table public.finova_market_execution_confirmations(
 review_id uuid primary key references public.finova_market_execution_reviews(id),reviewer uuid not null references auth.users(id),digest text not null);
create table public.finova_market_execution_posts(
 review_id uuid primary key references public.finova_market_execution_confirmations(review_id),user_id uuid not null references auth.users(id),
 account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),symbol text not null,
 journal_id uuid not null references public.finova_market_order_commits(review_id),settlement_ref text not null,
 settlement_hash text not null unique,trade_id uuid not null unique,new_lot_id uuid unique,
 before_state jsonb not null,after_state jsonb not null,account_context jsonb not null,result jsonb not null);
create table public.finova_market_execution_reversals(
 review_id uuid primary key references public.finova_market_execution_confirmations(review_id),posting_id uuid not null unique references public.finova_market_execution_posts(review_id),
 user_id uuid not null references auth.users(id),archived_generated_trade jsonb not null,archived_generated_lot jsonb,archived_generated_holding jsonb,
 before_state jsonb not null,restored_state jsonb not null,result jsonb not null);
create table public.finova_market_execution_source_claims(
 review_id uuid primary key references public.finova_market_execution_confirmations(review_id),user_id uuid not null references auth.users(id),
 document_sha text not null,ordinal int not null,source_hash text not null unique,unique(user_id,document_sha,ordinal));
create table public.finova_market_execution_gate(txid bigint primary key,user_id uuid not null,portfolio_id uuid not null,symbol text not null,review_id uuid not null,expected_trade jsonb);
do $$declare n text;begin foreach n in array array['reviews','confirmations','posts','reversals','source_claims','gate'] loop
 execute format('alter table public.finova_market_execution_%I enable row level security',n);
 execute format('revoke all on public.finova_market_execution_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',n);
 if n<>'gate' then execute format('create trigger immutable_market_execution before update or delete on public.finova_market_execution_%I for each row execute function public.finova_market_order_immutable()',n);end if;end loop;end$$;
create function public.finova_market_execution_other_state(u uuid,a uuid,p uuid,s text) returns jsonb language sql stable security definer set search_path='' as $$
select jsonb_build_object(
 'accounts',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.accounts x where user_id=u and id<>a),
 'portfolios',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.investment_portfolios x where user_id=u),
 'bank',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.transactions x where user_id=u),
 'trades',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.investment_transactions x where user_id=u and (portfolio_id is distinct from p or symbol is distinct from s)),
 'holdings',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.holdings x where user_id=u and (portfolio_id is distinct from p or symbol is distinct from s)),
 'lots',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.investment_cost_lots x where user_id=u and (portfolio_id is distinct from p or symbol is distinct from s)),
 'anchors',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.reconciliation_adjustments x where user_id=u))
$$;
-- Full sibling account history must remain unchanged for full generated bust.
create function public.finova_market_execution_account_context(u uuid,a uuid,p uuid,s text) returns jsonb language sql stable security definer set search_path='' as $$
select jsonb_build_object('peer_trades',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.investment_transactions x where user_id=u and account_id=a and (portfolio_id is distinct from p or symbol is distinct from s)),
 'peer_holdings',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.holdings x where user_id=u and portfolio_id in(select id from public.investment_portfolios f where f.user_id=u and f.account_id=a) and (portfolio_id is distinct from p or symbol is distinct from s)),
 'peer_lots',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.investment_cost_lots x where user_id=u and portfolio_id in(select id from public.investment_portfolios f where f.user_id=u and f.account_id=a) and (portfolio_id is distinct from p or symbol is distinct from s)),
 'bank',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.transactions x where user_id=u and coalesce(to_jsonb(x)->>'accountId',to_jsonb(x)->>'account_id')=a::text),
 'portfolios',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.investment_portfolios x where user_id=u and account_id=a),
 'corporate_events',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.corporate_action_events x where user_id=u and portfolio_id in(select id from public.investment_portfolios f where f.user_id=u and f.account_id=a))
)
$$;
revoke all on function public.finova_market_execution_account_context(uuid,uuid,uuid,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.finova_market_position_matches(h jsonb,v jsonb) returns boolean language plpgsql immutable set search_path='' as $$declare k text;begin
 if jsonb_typeof(h) is distinct from 'object' or jsonb_typeof(v) is distinct from 'object' then return false;end if;
 foreach k in array array['quantity','avg_cost','realized_pnl','current_price','current_value'] loop
  if public.finova_market_order_decimal(v->>k,k='realized_pnl') is distinct from (h->>k)::numeric then return false;end if;
 end loop;
 if coalesce(v->>'price_updated_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' or (v->>'price_updated_at')::timestamptz is distinct from (h->>'price_updated_at')::timestamptz then return false;end if;
 if not (v?'unrealized_pnl') or (case when v->>'unrealized_pnl' is null then (h->>'unrealized_pnl') is not null else public.finova_market_order_decimal(v->>'unrealized_pnl',true) is distinct from (h->>'unrealized_pnl')::numeric end) then return false;end if;
 return true;end$$;
-- Private server date. No caller-supplied cutoff or period override.
create function public.finova_market_execution_day() returns date language sql stable security definer set search_path='' as $$select timezone('Asia/Riyadh',now())::date$$;
revoke all on function public.finova_market_execution_day() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.finova_market_execution_project(u uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare j public.finova_market_order_commits;r public.finova_market_order_reviews;post public.finova_market_execution_posts;old jsonb;fill jsonb;settle jsonb;st jsonb;h jsonb;bef jsonb;aft jsonb;l jsonb;f jsonb;lot_plan jsonb:='[]';other_st jsonb;
 native text;cashcur text;cross_fx boolean:=false;fx numeric;res numeric;source_receipt jsonb:=null;side text;sym text;kind text:=m->>'kind';cash_before numeric;cash_after numeric;qty numeric;px numeric;gross numeric;fee numeric;tax numeric;net numeric;cash numeric;oldqty numeric;newqty numeric;oldavg numeric;newavg numeric;oldreal numeric;newreal numeric;fifo numeric:=0;leftqty numeric;take numeric;lotqty numeric;lotsum numeric:=0;rank_ int;source_date date;settle_date date;exec_date date;bust_date date;today date:=public.finova_market_execution_day();first_position boolean:=false;remove_position boolean:=false;reversed_cash numeric;proof_id uuid;
begin
 if coalesce(kind,'') not in('post','bust') or coalesce(m->>'document_sha','')!~'^[a-f0-9]{64}$' or coalesce(m->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or coalesce(m->>'page','')!~'^[1-9][0-9]{0,8}$'
 or m->>'source_hash' is distinct from public.finova_market_order_hash(jsonb_build_array(m->>'document_sha',m-'source_hash'))
 or m->>'basis_policy' is distinct from 'gross_fifo_and_native_wac_explicit_cash_fees_tax'
 or coalesce(m->>'position_type','')<>'listed_equity'
 or coalesce(m->>'market','') not in('US','Tadawul','Other')
 or jsonb_typeof(m->'lots') is distinct from 'array' then raise exception 'Exact independently reviewed current market settlement source required';end if;
 if public.finova_market_source_claimed_by_fund(u,m->>'document_sha',m->>'ordinal') then raise exception 'Physical source occurrence belongs to a fund source scope';end if;
 if exists(select 1 from public.finova_market_execution_source_claims q where q.user_id=u and (q.document_sha=m->>'document_sha' and q.ordinal=(m->>'ordinal')::int or q.source_hash=m->>'source_hash'))
 or exists(select 1 from public.finova_market_order_occurrences q where q.user_id=u and q.document_sha=m->>'document_sha' and q.ordinal=(m->>'ordinal')::int)
 then raise exception 'Distinct financial source occurrence required';end if;
 select * into j from public.finova_market_order_commits where review_id=(m->>'journal_id')::uuid and user_id=u;
 if not found or exists(select 1 from public.finova_market_order_commits x where x.prior_review=j.review_id) then raise exception 'Latest accepted source journal required';end if;
 select * into r from public.finova_market_order_reviews where id=j.review_id;
 select value into settle from jsonb_array_elements(r.manifest->'events') where value->>'type'='settled' and value->>'event_ref'=m->>'settlement_ref';
 if settle is null then raise exception 'Unique accepted native settlement required';end if;
 select value into fill from jsonb_array_elements(r.manifest->'events') where value->>'type'='fill' and value->>'event_ref'=settle->>'fill_ref';
 if fill is null then raise exception 'Source execution missing';end if;
 if public.finova_market_source_claimed_by_fund(u,fill->>'document_sha',fill->>'ordinal') or public.finova_market_source_claimed_by_fund(u,settle->>'document_sha',settle->>'ordinal')
 or exists(select 1 from jsonb_array_elements(r.manifest->'events') x where x->>'type'='cash_reversal' and x->>'settlement_ref'=settle->>'event_ref' and public.finova_market_source_claimed_by_fund(u,x->>'document_sha',x->>'ordinal'))
 then raise exception 'Reviewed execution or settlement occurrence belongs to a fund source scope';end if;
 native:=r.manifest->>'native_currency';side:=r.manifest->>'side';sym:=r.manifest->>'symbol';
 cashcur:=settle->>'cash_currency';cross_fx:=cashcur is distinct from native;
 if settle->>'book_id' is not null or (not cross_fx and settle->>'fx_rate' is not null) or (cross_fx and not (native='USD' and cashcur='SAR')) then raise exception 'Only unbooked native execution or reviewed USD execution with SAR settlement supported';end if;
 if exists(select 1 from public.finova_market_order_book_observations o where o.event_ref=settle->>'event_ref' and o.review_id in(select x.review_id from public.finova_market_order_commits x where x.user_id=u and x.account_id=j.account_id and x.provider=j.provider and x.order_ref=j.order_ref)) then raise exception 'Existing book observation must not be double posted';end if;
 st:=public.finova_ca_state(u,r.portfolio_id,j.account_id,sym);h:=st->'holding';bef:=m->'position_before';aft:=m->'position_after';
 if st->'account'->>'type' is distinct from 'Investment' or st->'account'->>'currency' is distinct from cashcur or st->'portfolio'->>'currency' is distinct from native
 or coalesce(st->'account'->>'owner','')<>'' or coalesce(st->'portfolio'->>'owner','')<>'' 
 or exists(select 1 from public.verified_trade_history_repairs h where h.user_id=u and h.portfolio_id=r.portfolio_id and upper(trim(h.symbol))=upper(trim(sym)) and h.reversed_at is null) or jsonb_array_length(st->'events')<>0
 or exists(select 1 from public.account_shares where account_id=j.account_id) then raise exception 'Private ordinary ticker source required';end if;
 if exists(select 1 from public.holdings t where t.user_id=u and t.portfolio_id=r.portfolio_id and upper(trim(t.symbol))=upper(trim(sym)) and t.symbol<>sym)
 or exists(select 1 from public.investment_transactions t where t.user_id=u and t.portfolio_id=r.portfolio_id and upper(trim(t.symbol))=upper(trim(sym)) and t.symbol<>sym)
 or exists(select 1 from public.investment_cost_lots t where t.user_id=u and t.portfolio_id=r.portfolio_id and upper(trim(t.symbol))=upper(trim(sym)) and t.symbol<>sym)
 or exists(select 1 from public.corporate_action_events t where t.user_id=u and t.portfolio_id=r.portfolio_id and (upper(trim(t.symbol))=upper(trim(sym)) or upper(trim(t.linked_symbol))=upper(trim(sym)))) then raise exception 'Exact symbol or corporate history requires separate review';end if;
 if h='null'::jsonb then
  if kind<>'post' or side<>'buy' or m->'position_before' is distinct from 'null'::jsonb or m->'position_absent_before' is distinct from 'true'::jsonb
   or jsonb_array_length(st->'trades')<>0 or jsonb_array_length(st->'lots')<>0
   or length(trim(coalesce(m->>'security_name',''))) not between 1 and 160 or length(trim(coalesce(m->>'provider_security_id',''))) not between 3 and 160 or coalesce(m->>'zakah_class','') not in('Zakatable','Non-Zakatable')
   or m->>'asset_class' is distinct from 'Stock' or m->>'holding_type' is distinct from 'ticker' or m->'security_identity_reviewed' is distinct from 'true'::jsonb
   or exists(select 1 from public.finova_market_execution_posts p where p.user_id=u and p.portfolio_id=r.portfolio_id and upper(trim(p.symbol))=upper(trim(sym)) and not exists(select 1 from public.finova_market_execution_reversals v where v.posting_id=p.review_id))
  then raise exception 'Explicit reviewed first listed purchase and absent original holding/history required';end if;first_position:=true;
 else
  if m->'position_absent_before'='true'::jsonb or coalesce(lower(h->>'holding_type'),'') not in('ticker','stock') or not public.finova_market_position_matches(h,bef) then raise exception 'Exact current existing listed position required';end if;
 end if;
 if kind='bust' then
  select * into post from public.finova_market_execution_posts where review_id=(m->>'posting_id')::uuid and user_id=u and account_id=j.account_id and portfolio_id=r.portfolio_id and settlement_hash=settle->>'source_hash';
  if not found or exists(select 1 from public.finova_market_execution_reversals x where posting_id=post.review_id) then raise exception 'Exact active generated source execution required';end if;
  remove_position:=post.before_state->'holding'='null'::jsonb;
  if remove_position and (m->'position_after' is distinct from 'null'::jsonb or m->'position_absent_after' is distinct from 'true'::jsonb) then raise exception 'Explicit original absence restoration source required';end if;
 end if;
 cash_before:=public.finova_market_order_decimal(m->>'cash_before');cash_after:=public.finova_market_order_decimal(m->>'cash_after');
 if cash_before is distinct from (st->'account'->>'balance')::numeric or not exists(select 1 from public.reconciliation_adjustments a where id=(m->>'anchor_id')::uuid and user_id=u and entity_type='account' and entity_id=j.account_id and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash_before) then raise exception 'Independently matched current cash anchor required';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current financial period locked';end if;
 qty:=public.finova_market_order_decimal(fill->>'quantity');px:=public.finova_market_order_decimal(fill->>'unit_price');gross:=public.finova_market_order_decimal(fill->>'gross');fee:=public.finova_market_order_decimal(settle->>'fee');tax:=public.finova_market_order_decimal(settle->>'tax');net:=public.finova_market_order_decimal(settle->>'native_net');cash:=public.finova_market_order_decimal(settle->>'cash_signed',true);
 if cross_fx then
  fx:=public.finova_market_order_decimal(settle->>'fx_rate');res:=public.finova_market_order_decimal(coalesce(settle->>'fx_residual','0'),true);
  if m->'cross_currency_settlement_confirmed' is distinct from 'true'::jsonb or m->>'settlement_currency' is distinct from cashcur or public.finova_market_order_decimal(m->>'settlement_cash_signed',true) is distinct from cash
   or public.finova_market_order_decimal(m->>'actual_fx_rate') is distinct from fx or m->>'actual_fx_ref' is distinct from settle->>'fx_ref'
   or public.finova_market_order_decimal(m->>'actual_fx_residual',true) is distinct from res or m->>'actual_fx_residual_reason' is distinct from settle->>'fx_residual_reason'
   or fx<=0 or length(trim(coalesce(settle->>'fx_ref','')))<3 or (res<>0 and length(trim(coalesce(settle->>'fx_residual_reason','')))<3)
   or cash is distinct from (case when side='buy' then -net else net end)*fx+res
   then raise exception 'Independent exact source USD to SAR cash settlement, FX and residual required';end if;
  source_receipt:=jsonb_build_object('authority','immutable_reviewed_market_settlement','financial_posting',false,'nativeCurrency',native,'settlementCurrency',cashcur,'nativeNet',net::text,'gross',gross::text,'fee',fee::text,'tax',tax::text,'cashSigned',cash::text,'fxRate',fx::text,'fxResidual',res::text,'fxReference',settle->>'fx_ref','fxResidualReason',settle->>'fx_residual_reason','sourceHash',settle->>'source_hash','documentSha',settle->>'document_sha','ordinal',settle->>'ordinal','page',settle->>'page','executionDate',fill->>'economic_date','settlementDate',settle->>'economic_date','type',side);
 end if;
 exec_date:=(fill->>'economic_date')::date;settle_date:=(settle->>'economic_date')::date;source_date:=settle_date;
 if exec_date>settle_date or settle_date>today then raise exception 'Source execution and settlement dates out of order';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(exec_date,'YYYY-MM'),to_char(settle_date,'YYYY-MM'))) then raise exception 'Original execution or settlement period locked';end if;
 if exec_date<>settle_date and (m->>'recognition_basis' is distinct from 'source_confirmed_settled_ownership_cash_and_lot' or m->>'recognized_date' is distinct from settle_date::text or (case when side='buy' then m->>'acquisition_basis_date' else m->>'disposal_basis_date' end) is distinct from settle_date::text) then raise exception 'Distinct execution and settlement dates require explicit settled economic/lot recognition source';end if;
 if kind='post' and exec_date<>settle_date and exists(select 1 from public.investment_transactions t where t.user_id=u and t.portfolio_id=r.portfolio_id and t.symbol=sym and t.date::date between exec_date and settle_date and t.type in('buy','sell','dividend','dividend_reversal')) then raise exception 'Intervening execution or distribution history requires replay review';end if;
 if qty<=0 or qty<>trunc(qty,6) or px<=0 or px<>trunc(px,4) or gross<>qty*px or cash<>trunc(cash,2) or cash_before<>trunc(cash_before,2) or cash_after<>trunc(cash_after,2) then raise exception 'Native exact book precision or settlement held';end if;
 if jsonb_array_length(m->'lots')<>jsonb_array_length(st->'lots') then raise exception 'Complete reviewed lot identities required';end if;
 for l in select value from jsonb_array_elements(st->'lots') loop
  select value into f from jsonb_array_elements(m->'lots') where value->>'id'=l->>'id';
  if (select count(*) from jsonb_array_elements(m->'lots') x where x->>'id'=l->>'id')<>1 or f->>'source_transaction_id' is distinct from l->>'source_transaction_id'
    or f->>'acquisition_date' is distinct from l->>'acquisition_date' or f->>'verified_acquisition_rank' is distinct from l->>'verified_acquisition_rank'
    or public.finova_market_order_decimal(f->>'quantity_remaining') is distinct from (l->>'quantity_remaining')::numeric or public.finova_market_order_decimal(f->>'cost_per_share') is distinct from (l->>'cost_per_share')::numeric
    or l->>'book_currency' is distinct from native or l->>'market' is distinct from m->>'market'
    or ((l->>'quantity_remaining')::numeric>0 and not exists(select 1 from public.investment_transactions t where t.id=(l->>'source_transaction_id')::uuid and t.user_id=u and t.portfolio_id=r.portfolio_id and t.account_id=j.account_id and t.symbol=sym and t.type='buy' and t.currency=native))
    then raise exception 'Exact current source lot and original trade identity required';end if;
  lotsum:=lotsum+(l->>'quantity_remaining')::numeric;
 end loop;
 if first_position then oldqty:=0;oldavg:=0;oldreal:=0;else oldqty:=public.finova_market_order_decimal(bef->>'quantity');oldavg:=public.finova_market_order_decimal(bef->>'avg_cost');oldreal:=public.finova_market_order_decimal(bef->>'realized_pnl',true);end if;
 if remove_position then newqty:=0;newavg:=0;newreal:=0;else newqty:=public.finova_market_order_decimal(aft->>'quantity');newavg:=public.finova_market_order_decimal(aft->>'avg_cost');newreal:=public.finova_market_order_decimal(aft->>'realized_pnl',true);end if;
 if lotsum<>oldqty or newqty<>trunc(newqty,6) or newavg<>trunc(newavg,4) or newreal<>trunc(newreal,2) then raise exception 'Exact position quantity, WAC or realized precision required';end if;
 if not remove_position then
  if public.finova_market_order_decimal(aft->>'current_value')<>newqty*public.finova_market_order_decimal(aft->>'current_price')
  or coalesce(aft->>'price_updated_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$'
  or (kind='post' and timezone('Asia/Riyadh',(aft->>'price_updated_at')::timestamptz)::date<>today) or not (aft?'unrealized_pnl') then raise exception 'Exact source dated mark required';end if;
  if aft->>'unrealized_pnl' is not null then perform public.finova_market_order_decimal(aft->>'unrealized_pnl',true);end if;
 end if;
 select coalesce(sum((x->>'cash_signed')::numeric),0) into reversed_cash from jsonb_array_elements(r.manifest->'events') x where x->>'type'='cash_reversal' and x->>'settlement_ref'=settle->>'event_ref';
 if kind='post' then
  if coalesce(m->>'verified_execution_rank','')!~'^(0|[1-9][0-9]{0,8})$'
  or exists(select 1 from public.investment_transactions t where t.user_id=u and t.account_id=j.account_id and t.portfolio_id=r.portfolio_id and t.symbol=sym and t.type in('buy','sell') and t.date::date=source_date and (t.verified_execution_rank is null or t.verified_execution_rank>=(m->>'verified_execution_rank')::int))
  then raise exception 'Independent same-day execution ordering required';end if;
  if settle_date<>today or reversed_cash<>0 or cash_after<>cash_before+cash then raise exception 'Only current-day unreturned source settlement with exact cash before/after supported';end if;
  if exists(select 1 from public.finova_market_execution_posts q where q.settlement_hash=settle->>'source_hash') then raise exception 'Source execution already posted or reversed';end if;
  if exists(select 1 from public.investment_transactions t where t.user_id=u and t.account_id=j.account_id and t.portfolio_id=r.portfolio_id and t.symbol=sym and t.type=side and t.date::date=source_date and t.quantity=qty and t.price=px and t.total=net and not exists(select 1 from public.finova_market_execution_posts k where k.trade_id=t.id and k.settlement_hash<>settle->>'source_hash')) then raise exception 'Existing potential recorded execution; independently identify, do not double post';end if;
  if side='buy' then
   if newqty<>oldqty+qty or newavg*newqty<>oldavg*oldqty+gross or newreal<>oldreal or coalesce(m->>'new_lot_rank','')!~'^(0|[1-9][0-9]{0,8})$' then raise exception 'Exact source buy WAC/realized/lot rank differs';end if;
   rank_:=(m->>'new_lot_rank')::int;
   if exists(select 1 from jsonb_array_elements(st->'lots') x where (x->>'quantity_remaining')::numeric>0 and (x->>'acquisition_date')::date=source_date and ((x->>'verified_acquisition_rank') is null or (x->>'verified_acquisition_rank')::int>=rank_)) then raise exception 'Independent same-day acquisition order required';end if;
  else
   if qty>oldqty or newqty<>oldqty-qty or newavg<>(case when newqty=0 then 0 else oldavg end) then raise exception 'Exact source sell quantity/WAC differs';end if;
   if exists(select 1 from jsonb_array_elements(st->'lots') x where (x->>'quantity_remaining')::numeric>0 group by x->>'acquisition_date' having count(*)>1 and (count(x->>'verified_acquisition_rank')<>count(*) or count(distinct x->>'verified_acquisition_rank')<>count(*))) then raise exception 'Review exact same-day FIFO source order required';end if;
   leftqty:=qty;
   for l in select value from jsonb_array_elements(st->'lots') where (value->>'quantity_remaining')::numeric>0 order by (value->>'acquisition_date')::date,(value->>'verified_acquisition_rank')::int nulls first loop
    exit when leftqty=0;lotqty:=(l->>'quantity_remaining')::numeric;take:=least(leftqty,lotqty);leftqty:=leftqty-take;fifo:=fifo+(px-(l->>'cost_per_share')::numeric)*take;
    lot_plan:=lot_plan||jsonb_build_array(jsonb_build_object('id',l->>'id','previous_qty',lotqty::text,'remaining_qty',(lotqty-take)::text));
   end loop;
   if leftqty<>0 or newreal<>oldreal+fifo then raise exception 'Exact source FIFO realized differs';end if;
  end if;
 else
  select * into post from public.finova_market_execution_posts where review_id=(m->>'posting_id')::uuid and user_id=u and account_id=j.account_id and portfolio_id=r.portfolio_id and settlement_hash=settle->>'source_hash';
  if not found or exists(select 1 from public.finova_market_execution_reversals x where posting_id=post.review_id)
   or st is distinct from post.after_state or public.finova_market_execution_account_context(u,j.account_id,r.portfolio_id,sym) is distinct from post.account_context or reversed_cash<>-cash or cash_after<>cash_before-cash
   or length(trim(coalesce(m->>'issuer_bust_ref','')))<3 or m->>'busted_execution_ref' is distinct from fill->>'event_ref'
   or public.finova_market_order_decimal(m->>'busted_quantity')<>qty
   or (not remove_position and not public.finova_market_position_matches(post.before_state->'holding',aft))
   or exists(select 1 from jsonb_array_elements(r.manifest->'events') x where x->>'type'='cash_reversal' and x->>'settlement_ref'=settle->>'event_ref' and (x->>'economic_date')::date<>today)
   then raise exception 'Exact last generated execution, full source cash offset and issuer bust proof required';end if;
  if cash_after is distinct from (post.before_state->'account'->>'balance')::numeric then raise exception 'Bust cash does not restore original source scope';end if;
  bust_date:=today;fifo:=-(oldreal-newreal); -- only displayed reversal amount; original cumulative state restored exactly.
 end if;
 other_st:=public.finova_market_execution_other_state(u,j.account_id,r.portfolio_id,sym);
 return jsonb_build_object('state','ready_exact_source_scoped','kind',kind,'financial_posting',false,'provider_order_ref',j.order_ref,'settlement_ref',settle->>'event_ref','settlement_hash',settle->>'source_hash','symbol',sym,'side',side,'native_currency',native,'settlement_currency',cashcur,'settlement_cash_signed',cash::text,'reviewed_market_settlement',source_receipt,'trade_key',case when cross_fx then 'source-market-fx-fill|' else 'source-market-fill|' end||(settle->>'source_hash'),'quantity',qty::text,'execution_price',px::text,'gross',gross::text,'fee',fee::text,'tax',tax::text,'native_net',net::text,'fifo_gross_change',fifo::text,'cash_before',cash_before::text,'cash_after',cash_after::text,'source_date',source_date,'execution_date',exec_date,'settlement_date',settle_date,'bust_date',bust_date,'first_position',first_position,'remove_position',remove_position,'security_name',case when first_position then m->>'security_name' else h->>'name' end,'provider_security_id',case when first_position then m->>'provider_security_id' else null end,'zakah_class',case when first_position then m->>'zakah_class' else null end,'before_position',bef,'after_position',aft,'lot_plan',lot_plan,'new_lot_rank',rank_,
 'account_id',j.account_id,'portfolio_id',r.portfolio_id,'before_state',st,'account_context',public.finova_market_execution_account_context(u,j.account_id,r.portfolio_id,sym),'other_state',other_st,'aggregate_roi_authority',false);
end$$;
create function public.retain_finova_market_execution(p_id uuid,p_user uuid,p_plan jsonb,p_doc bytea) returns text
language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();v jsonb;d text;begin
 if actor is null or actor=p_user or p_id is null or not coalesce(octet_length(p_doc) between 1 and 20000000 and encode(sha256(p_doc),'hex')=p_plan->>'document_sha',false) then raise exception 'Independent exact financial settlement source bytes required';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_user::text,0));v:=public.finova_market_execution_project(p_user,p_plan);d:=public.finova_market_order_hash(jsonb_build_array(p_user,p_plan,v));insert into public.finova_market_execution_reviews values(p_id,p_user,actor,p_plan,v,d);return d;end$$;
create function public.confirm_finova_market_execution(p_id uuid,p_digest text,p_doc bytea) returns void
language plpgsql security definer set search_path='' as $$declare r public.finova_market_execution_reviews;actor uuid:=auth.uid();begin
 select * into r from public.finova_market_execution_reviews where id=p_id;
 if r.id is null or actor is null or actor in(r.user_id,r.custodian) or r.digest is distinct from p_digest or not coalesce(octet_length(p_doc) between 1 and 20000000 and encode(sha256(p_doc),'hex')=r.plan->>'document_sha',false) then raise exception 'Independent same-byte financial settlement review required';end if;
 perform pg_advisory_xact_lock(hashtextextended(r.user_id::text,0));if public.finova_market_execution_project(r.user_id,r.plan) is distinct from r.projection then raise exception 'Reviewed financial settlement scope stale';end if;insert into public.finova_market_execution_confirmations values(r.id,actor,r.digest);end$$;
create function public.apply_my_finova_market_execution(p_id uuid,p_digest text) returns jsonb
language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();r public.finova_market_execution_reviews;post public.finova_market_execution_posts;v jsonb;st jsonb;after_st jsonb;a uuid;p uuid;s text;tid uuid;lid uuid;l jsonb;h jsonb;archived_trade jsonb;archived_lot jsonb;archived_holding jsonb;hid uuid;expected_lots jsonb;expected_trades jsonb;oldqty numeric;newqty numeric;kind text;begin
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.finova_market_execution_reviews where id=p_id and user_id=u and digest=p_digest;
 if r.id is null or not exists(select 1 from public.finova_market_execution_confirmations c where c.review_id=r.id and c.reviewer not in(u,r.custodian) and c.digest=r.digest) then raise exception 'Independently reviewed owner execution required';end if;
 if exists(select 1 from public.finova_market_execution_posts where review_id=r.id) or exists(select 1 from public.finova_market_execution_reversals where review_id=r.id) then return jsonb_build_object('state','already_applied_review','financial_posting',false);end if;
 a:=(r.projection->>'account_id')::uuid;p:=(r.projection->>'portfolio_id')::uuid;s:=r.projection->>'symbol';
 lock table public.accounts,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.investment_transactions,public.transactions,public.reconciliation_adjustments in share row exclusive mode;
 v:=public.finova_market_execution_project(u,r.plan);if v is distinct from r.projection or public.finova_market_order_hash(jsonb_build_array(u,r.plan,v)) is distinct from p_digest then raise exception 'Exact reviewed execution scope stale';end if;st:=v->'before_state';kind:=v->>'kind';h:=v->'after_position';
 insert into public.finova_market_execution_gate values(txid_current(),u,p,s,r.id,null);
 if kind='post' then
  tid:=gen_random_uuid();
  update public.finova_market_execution_gate set expected_trade=jsonb_build_object('id',tid,'user_id',u,'account_id',a,'portfolio_id',p,'symbol',s,'type',v->>'side','date',v->>'source_date','currency',v->>'native_currency','quantity',(v->>'quantity')::numeric,'price',(v->>'execution_price')::numeric,'total',(v->>'native_net')::numeric,'fees',(v->>'fee')::numeric+(v->>'tax')::numeric,'note','Independently reviewed native market execution','idempotency_key',v->>'trade_key','verified_execution_rank',(r.plan->>'verified_execution_rank')::int,'verified_trade_history_repair_id',null,'verified_source_hash',null,'verified_broker_cash_sar',null,'linked_cash_account_id',null) where txid=txid_current();
  insert into public.investment_transactions(id,user_id,account_id,portfolio_id,type,symbol,date,currency,total,quantity,price,fees,note,idempotency_key,verified_execution_rank) values(tid,u,a,p,v->>'side',s,(v->>'source_date')::date,v->>'native_currency',(v->>'native_net')::numeric,(v->>'quantity')::numeric,(v->>'execution_price')::numeric,(v->>'fee')::numeric+(v->>'tax')::numeric,'Independently reviewed native market execution',v->>'trade_key',(r.plan->>'verified_execution_rank')::int);
  if v->>'side'='buy' then
   lid:=gen_random_uuid();insert into public.investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id,verified_acquisition_rank) values(lid,u,p,s,r.plan->>'market',(v->>'source_date')::date,(v->>'quantity')::numeric,(v->>'execution_price')::numeric,v->>'native_currency',tid,(v->>'new_lot_rank')::int);
  else for l in select value from jsonb_array_elements(v->'lot_plan') loop update public.investment_cost_lots set quantity_remaining=(l->>'remaining_qty')::numeric where id=(l->>'id')::uuid and user_id=u and portfolio_id=p and symbol=s and quantity_remaining=(l->>'previous_qty')::numeric;if not found then raise exception 'FIFO lot CAS changed';end if;end loop;end if;
 else
  select * into post from public.finova_market_execution_posts where review_id=(r.plan->>'posting_id')::uuid and user_id=u;tid:=post.trade_id;lid:=post.new_lot_id;
  select to_jsonb(t) into archived_trade from public.investment_transactions t where id=tid and user_id=u and account_id=a and portfolio_id=p;
  if archived_trade is null or archived_trade->>'idempotency_key' is distinct from coalesce(post.result->>'trade_key','source-market-fill|'||post.settlement_hash) then raise exception 'Only original exact generated active trade may be archived';end if;
  if lid is not null then select to_jsonb(t) into archived_lot from public.investment_cost_lots t where id=lid and user_id=u and portfolio_id=p and source_transaction_id=tid;if archived_lot is null then raise exception 'Generated active lot missing';end if;delete from public.investment_cost_lots where id=lid and user_id=u;end if;
  for l in select value from jsonb_array_elements(post.before_state->'lots') loop update public.investment_cost_lots set quantity_remaining=(l->>'quantity_remaining')::numeric where id=(l->>'id')::uuid and user_id=u and portfolio_id=p and symbol=s;if not found then raise exception 'Original lot restoration failed';end if;end loop;
  delete from public.investment_transactions where id=tid and user_id=u and account_id=a and portfolio_id=p;if not found then raise exception 'Exact generated trade archive failed';end if;
 end if;
 update public.accounts set balance=(v->>'cash_after')::numeric where id=a and user_id=u and balance=(v->>'cash_before')::numeric;if not found then raise exception 'Cash CAS changed';end if;
 if (v->>'first_position')::boolean then
  hid:=gen_random_uuid();
  insert into public.holdings(id,user_id,portfolio_id,symbol,name,quantity,avg_cost,realized_pnl,current_price,current_value,price_updated_at,unrealized_pnl,holding_type,asset_class,zakah_class,acquisition_date,goal_id) values(hid,u,p,s,r.plan->>'security_name',(h->>'quantity')::numeric,(h->>'avg_cost')::numeric,(h->>'realized_pnl')::numeric,(h->>'current_price')::numeric,(h->>'current_value')::numeric,(h->>'price_updated_at')::timestamptz,(h->>'unrealized_pnl')::numeric,'ticker','Stock',r.plan->>'zakah_class',v->>'source_date',null);
 elsif (v->>'remove_position')::boolean then
  select to_jsonb(t) into archived_holding from public.holdings t where id=(post.after_state->'holding'->>'id')::uuid and user_id=u and portfolio_id=p and symbol=s;
  if archived_holding is distinct from post.after_state->'holding' or post.before_state->'holding' is distinct from 'null'::jsonb or not exists(select 1 from public.finova_market_execution_reviews rr where rr.id=post.review_id and rr.plan->'position_absent_before'='true'::jsonb) then raise exception 'Only original generated holding may be archived';end if;
  delete from public.holdings where id=(archived_holding->>'id')::uuid and user_id=u and portfolio_id=p and symbol=s;if not found then raise exception 'Generated holding archive failed';end if;
 else
  update public.holdings set quantity=(h->>'quantity')::numeric,avg_cost=(h->>'avg_cost')::numeric,realized_pnl=(h->>'realized_pnl')::numeric,current_price=(h->>'current_price')::numeric,current_value=(h->>'current_value')::numeric,price_updated_at=(h->>'price_updated_at')::timestamptz,unrealized_pnl=(h->>'unrealized_pnl')::numeric where id=(st->'holding'->>'id')::uuid and user_id=u and portfolio_id=p and symbol=s;if not found then raise exception 'Current holding CAS changed';end if;
 end if;
 after_st:=public.finova_ca_state(u,p,a,s);
 if ((v->>'remove_position')::boolean and after_st->'holding' is distinct from 'null'::jsonb) or (not (v->>'remove_position')::boolean and not public.finova_market_position_matches(after_st->'holding',h)) or (after_st->'account'->>'balance')::numeric is distinct from (v->>'cash_after')::numeric
 or ((after_st->'account')-'balance'-'updated_at') is distinct from ((st->'account')-'balance'-'updated_at')
 or (case when (v->>'first_position')::boolean or (v->>'remove_position')::boolean then false else ((after_st->'holding')-array['quantity','avg_cost','realized_pnl','current_price','current_value','price_updated_at','unrealized_pnl','updated_at']) is distinct from ((st->'holding')-array['quantity','avg_cost','realized_pnl','current_price','current_value','price_updated_at','unrealized_pnl','updated_at']) end)
 or ((v->>'first_position')::boolean and not exists(select 1 from public.holdings t where id=hid and user_id=u and portfolio_id=p and symbol=s and name=r.plan->>'security_name' and holding_type='ticker' and asset_class='Stock' and zakah_class=r.plan->>'zakah_class' and acquisition_date::date=(v->>'source_date')::date and goal_id is null))
 or public.finova_market_execution_account_context(u,a,p,s) is distinct from v->'account_context' or after_st->'events' is distinct from st->'events' or after_st->'portfolio' is distinct from st->'portfolio' or public.finova_market_execution_other_state(u,a,p,s) is distinct from v->'other_state' then raise exception 'Exact financial scope persistence differs; rollback';end if;
 if kind='post' then
  if jsonb_array_length(after_st->'trades')<>jsonb_array_length(st->'trades')+1 or exists(select 1 from jsonb_array_elements(st->'trades') x where not after_st->'trades' @> jsonb_build_array(x.value))
  or not exists(select 1 from public.investment_transactions t where t.id=tid and t.user_id=u and t.account_id=a and t.portfolio_id=p and t.symbol=s and t.type=v->>'side' and t.currency=v->>'native_currency' and t.quantity=(v->>'quantity')::numeric and t.price=(v->>'execution_price')::numeric and t.total=(v->>'native_net')::numeric and t.fees=(v->>'fee')::numeric+(v->>'tax')::numeric and t.verified_execution_rank=(r.plan->>'verified_execution_rank')::int) then raise exception 'Exact new execution persistence differs';end if;
  if lid is not null then
   if jsonb_array_length(after_st->'lots')<>jsonb_array_length(st->'lots')+1 or exists(select 1 from jsonb_array_elements(st->'lots') x where not after_st->'lots' @> jsonb_build_array(x.value))
   or not exists(select 1 from public.investment_cost_lots x where id=lid and source_transaction_id=tid and quantity_remaining=(v->>'quantity')::numeric and cost_per_share=(v->>'execution_price')::numeric and verified_acquisition_rank=(v->>'new_lot_rank')::int) then raise exception 'Exact new source lot persistence differs';end if;
  else
   if jsonb_array_length(after_st->'lots')<>jsonb_array_length(st->'lots') or exists(select 1 from jsonb_array_elements(st->'lots') x where not exists(select 1 from jsonb_array_elements(after_st->'lots') y where y->>'id'=x->>'id' and (y-'quantity_remaining') is not distinct from (x-'quantity_remaining') and (y->>'quantity_remaining')::numeric=coalesce((select (z->>'remaining_qty')::numeric from jsonb_array_elements(v->'lot_plan') z where z->>'id'=x->>'id'),(x->>'quantity_remaining')::numeric))) then raise exception 'Exact FIFO successor differs';end if;
  end if;
  insert into public.finova_market_execution_posts values(r.id,u,a,p,s,(r.plan->>'journal_id')::uuid,v->>'settlement_ref',v->>'settlement_hash',tid,lid,st,after_st,v->'account_context',v-array['before_state','other_state','account_context']);
 else
  if after_st->'trades' is distinct from post.before_state->'trades' or after_st->'lots' is distinct from post.before_state->'lots' or (case when (v->>'remove_position')::boolean then after_st->'holding' is distinct from 'null'::jsonb else ((after_st->'holding')-'updated_at') is distinct from ((post.before_state->'holding')-'updated_at') end) or ((after_st->'account')-'updated_at') is distinct from ((post.before_state->'account')-'updated_at') then raise exception 'Exact source bust restoration differs';end if;
  insert into public.finova_market_execution_reversals values(r.id,post.review_id,u,archived_trade,archived_lot,archived_holding,st,after_st,v-array['before_state','other_state','account_context']);
 end if;
 if (select coalesce(sum((x->>'quantity_remaining')::numeric),0) from jsonb_array_elements(after_st->'lots') x) is distinct from (case when (v->>'remove_position')::boolean then 0 else (h->>'quantity')::numeric end) then raise exception 'Current lot quantity invariant failed';end if;
 insert into public.finova_market_execution_source_claims values(r.id,u,r.plan->>'document_sha',(r.plan->>'ordinal')::int,r.plan->>'source_hash');
 delete from public.finova_market_execution_gate where txid=txid_current();
 return (v-array['before_state','other_state','account_context'])||jsonb_build_object('state',case when kind='post' then 'posted_exact_current_execution' else 'reversed_exact_generated_execution' end,'financial_posting',true);end$$;
create function public.finova_market_execution_guard() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb;u uuid;p uuid;s text;begin
 foreach j in array array[case when tg_op='INSERT' then null else to_jsonb(old) end,case when tg_op='DELETE' then null else to_jsonb(new) end] loop
  if j is null then continue;end if;u:=(j->>'user_id')::uuid;p:=(j->>'portfolio_id')::uuid;s:=j->>'symbol';
  if tg_table_name='investment_transactions' and (coalesce(j->>'idempotency_key','') like 'source-market-fill|%' or coalesce(j->>'idempotency_key','') like 'source-market-fx-fill|%')
   and not exists(select 1 from public.finova_market_execution_gate g where g.txid=txid_current() and g.user_id=u and g.portfolio_id=p and g.symbol=s)
   then raise exception 'Generated market source key requires exact source-specific successor authority';end if;
 if exists(select 1 from public.finova_market_execution_posts x where x.user_id=u and x.portfolio_id=p and x.symbol=s and not exists(select 1 from public.finova_market_execution_reversals v where v.posting_id=x.review_id))
   and not exists(select 1 from public.finova_market_execution_gate g where g.txid=txid_current() and g.user_id=u and g.portfolio_id=p and g.symbol=s)
   then raise exception 'Reviewed market execution requires source-specific successor authority';end if;
 end loop;if tg_op='DELETE' then return old;else return new;end if;end$$;
create trigger guard_reviewed_market_trades before insert or update or delete on public.investment_transactions for each row execute function public.finova_market_execution_guard();
create trigger guard_reviewed_market_lots before insert or update or delete on public.investment_cost_lots for each row execute function public.finova_market_execution_guard();
create trigger guard_reviewed_market_holdings before insert or update or delete on public.holdings for each row execute function public.finova_market_execution_guard();
create function public.read_my_finova_market_execution_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();r record;v jsonb;outv jsonb:='[]';state text;begin
 for r in select x.* from public.finova_market_execution_reviews x join public.finova_market_execution_confirmations c on c.review_id=x.id where x.user_id=u order by x.id loop
  if exists(select 1 from public.finova_market_execution_posts p where p.review_id=r.id) then state:=case when exists(select 1 from public.finova_market_execution_reversals b where b.posting_id=r.id) then 'bust_reversed' else 'posted_exact_current_execution' end;
  elsif exists(select 1 from public.finova_market_execution_reversals b where b.review_id=r.id) then state:='reversed_exact_generated_execution';
  else begin v:=public.finova_market_execution_project(u,r.plan);state:=case when v is not distinct from r.projection then 'ready_exact_source_scoped' else 'source_stale_held' end;exception when others then state:='source_stale_held';end;end if;
  outv:=outv||jsonb_build_array((r.projection-array['before_state','other_state','account_context','lot_plan'])||jsonb_build_object('id',r.id,'digest',r.digest,'state',state,'financial_posting',false));
 end loop;return outv;end$$;
-- Preserve the original legacy historical repair guard exactly; only a generated
-- current-trade INSERT with an independent reviewed private transaction gate may
-- introduce a new execution rank. No historical source hash or cash metadata is borrowed.
create function public.finova_market_execution_permits_rank(p_row jsonb) returns boolean language sql stable security definer set search_path='' as $$
select coalesce(exists(select 1 from public.finova_market_execution_gate g
 join public.finova_market_execution_reviews r on r.id=g.review_id and r.user_id=g.user_id
 join public.finova_market_execution_confirmations c on c.review_id=r.id and c.digest=r.digest and c.reviewer not in(r.user_id,r.custodian)
 where g.txid=txid_current() and g.user_id=auth.uid() and r.plan->>'kind'='post' and g.expected_trade is not null and p_row @> g.expected_trade
 and not exists(select 1 from public.finova_market_execution_posts p where p.review_id=r.id)),false)
$$;
revoke all on function public.finova_market_execution_permits_rank(jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.finova_market_execution_permits_rank(jsonb) to authenticated,service_role;
do $$begin
 if (select encode(sha256(convert_to(p.prosrc,'UTF8')),'hex') from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='guard_verified_trade_history_rows' and p.pronargs=0) is distinct from '02498b3ae9002268188caa0b09af7ecb7ecd0a852bbe52d8d7e6c67115185334' then raise exception 'Exact prior legacy trade guard required; no unsupported replacement';end if;
end$$;
create or replace function public.guard_verified_trade_history_rows() returns trigger language plpgsql security invoker set search_path='' as $$
declare j public.verified_trade_history_repairs%rowtype;e record;
begin
 if tg_op='UPDATE' and old.verified_trade_history_repair_id is not null then raise exception 'Reverse the complete verified trade repair instead of editing a row.';end if;
 if tg_op='DELETE' then
  if old.verified_trade_history_repair_id is null then return old;end if;
  select * into j from public.verified_trade_history_repairs where id=old.verified_trade_history_repair_id;
  if not found or j.reversed_at is null then raise exception 'Reverse the complete verified trade repair instead of deleting a row.';end if;
  return old;
 end if;
 if new.verified_trade_history_repair_id is null then
  if tg_op='INSERT' and new.verified_execution_rank is not null and new.verified_source_hash is null and new.verified_broker_cash_sar is null and public.finova_market_execution_permits_rank(to_jsonb(new)) then return new;end if;
  if new.verified_source_hash is not null or new.verified_execution_rank is not null or new.verified_broker_cash_sar is not null then raise exception 'Verified trade metadata requires an audited repair.';end if;
  return new;
 end if;
 if tg_op<>'INSERT' then raise exception 'Cannot attach a verified trade repair to an existing row.';end if;
 select * into j from public.verified_trade_history_repairs where id=new.verified_trade_history_repair_id;
 if not found or j.reversed_at is not null or new.user_id is distinct from j.user_id or new.account_id is distinct from j.account_id or new.portfolio_id is distinct from j.portfolio_id or new.currency is distinct from 'USD' then raise exception 'Verified trade row differs from audit.';end if;
 if new.linked_cash_account_id is distinct from (select (value->>'linked_cash_account_id')::uuid from jsonb_array_elements(j.before_trades) where value->>'id'=new.id::text) then raise exception 'Verified trade link differs from archived original.';end if;
 if new.id=j.basis_id then
  if new.symbol<>'CASH' or new.quantity<>0 or new.price<>0 or new.total is distinct from abs(j.basis_usd) or new.type is distinct from (case when j.basis_usd>0 then 'deposit' else 'withdrawal' end) or new.note not like 'reconciliation:historical_trade_basis:%' or new.verified_source_hash is not null or new.verified_execution_rank is not null or new.verified_broker_cash_sar is not null then raise exception 'Invalid verified trade cash basis.';end if;
 else
  select * into e from jsonb_to_recordset(j.verified_events) as x(id uuid,trade_date date,rank integer,type text,quantity numeric,price numeric,source_hash text,cash_sar numeric) where id=new.id;
  if not found or new.symbol is distinct from j.symbol or new.date::date is distinct from e.trade_date or new.type is distinct from e.type or new.quantity is distinct from e.quantity or new.price is distinct from e.price or new.total is distinct from e.quantity*e.price or new.verified_source_hash is distinct from e.source_hash or new.verified_broker_cash_sar is distinct from e.cash_sar or new.verified_execution_rank is distinct from e.rank then raise exception 'Verified trade row differs from statement evidence.';end if;
 end if;
 return new;
end;$$;

-- Cross-currency facts remain separate from the raw native transaction; no
-- schema change to older immutable raw snapshots and no legacy SAR metadata reuse.
create function public.read_my_finova_market_settlements() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=public.finova_ca_owner();outv jsonb;
begin
 select coalesce(jsonb_agg((p.result->'reviewed_market_settlement')||jsonb_build_object('transactionId',t.id,'accountId',t.account_id,'portfolioId',t.portfolio_id,'symbol',t.symbol,'date',t.date::date) order by t.id),'[]') into outv
 from public.finova_market_execution_posts p join public.investment_transactions t on t.id=p.trade_id and t.user_id=p.user_id and t.account_id=p.account_id and t.portfolio_id=p.portfolio_id and t.symbol=p.symbol
 join public.accounts a on a.id=p.account_id and a.user_id=u and a.type='Investment' and a.currency='SAR' and coalesce(a.owner,'')=''
 join public.investment_portfolios f on f.id=p.portfolio_id and f.user_id=u and f.account_id=a.id and f.currency='USD' and coalesce(f.owner,'')=''
 where p.user_id=u and jsonb_typeof(p.result->'reviewed_market_settlement')='object' and t.idempotency_key='source-market-fx-fill|'||p.settlement_hash
 and exists(select 1 from jsonb_array_elements(p.after_state->'trades') r where r->>'id'=t.id::text and r=to_jsonb(t))
 and not exists(select 1 from public.finova_market_execution_reversals r where r.posting_id=p.review_id)
 and not exists(select 1 from public.account_shares s where s.account_id=a.id);
 return outv;
end$$;
revoke all on function public.read_my_finova_market_settlements() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_finova_market_settlements() to authenticated;
revoke all on function public.finova_market_execution_guard(),public.finova_market_execution_other_state(uuid,uuid,uuid,text),public.finova_market_position_matches(jsonb,jsonb),public.finova_market_execution_project(uuid,jsonb),public.retain_finova_market_execution(uuid,uuid,jsonb,bytea),public.confirm_finova_market_execution(uuid,text,bytea),public.apply_my_finova_market_execution(uuid,text),public.read_my_finova_market_execution_reviews() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_market_execution(uuid,uuid,jsonb,bytea) to finova_source_custodian;
grant execute on function public.confirm_finova_market_execution(uuid,text,bytea) to finova_source_reviewer;
grant execute on function public.apply_my_finova_market_execution(uuid,text),public.read_my_finova_market_execution_reviews() to authenticated;


-- 043 finova_reviewed_sukuk_lifecycle
-- TEST ONLY: supplemental legal terms, payout allocation and source-native contract economics.
-- Never replaces the existing source wallet authority, posts a cash transaction, or assumes an order/payment.
create table public.finova_sukuk_lifecycle_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),contract_key text not null,manifest jsonb not null,projection jsonb not null,digest text not null unique,created_at timestamptz not null default clock_timestamp(),check(user_id<>intake_actor));
create table public.finova_sukuk_lifecycle_confirms(id uuid primary key references public.finova_sukuk_lifecycle_reviews(id),reviewer uuid not null references auth.users(id),digest text not null);
create table public.finova_sukuk_lifecycle_commits(id uuid primary key references public.finova_sukuk_lifecycle_confirms(id),user_id uuid not null references auth.users(id),confirmed_at timestamptz not null default clock_timestamp());
create table public.finova_sukuk_lifecycle_voids(id uuid primary key references public.finova_sukuk_lifecycle_commits(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason))>0),voided_at timestamptz not null default clock_timestamp());
create table public.finova_sukuk_lifecycle_members(commit_id uuid not null references public.finova_sukuk_lifecycle_commits(id),user_id uuid not null references auth.users(id),document_sha text not null,ordinal integer not null,primary key(commit_id,document_sha,ordinal));
do $$declare t text;begin foreach t in array array['finova_sukuk_lifecycle_reviews','finova_sukuk_lifecycle_confirms','finova_sukuk_lifecycle_commits','finova_sukuk_lifecycle_voids','finova_sukuk_lifecycle_members'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_sukuk_lifecycle before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);end loop;end$$;
create function public.finova_sukuk_amount(j jsonb,k text) returns numeric language plpgsql immutable set search_path='' as $$declare v text:=j->>k;begin if jsonb_typeof(j->k) is distinct from 'string' or coalesce(v,'')!~'^(0|[1-9][0-9]{0,15})(\.[0-9]{1,18})?$' then raise exception 'Exact native nonnegative decimal string required: %',k;end if;return v::numeric;end$$;
create function public.finova_sukuk_date(j jsonb,k text) returns date language plpgsql immutable set search_path='' as $$declare v text:=j->>k;begin if coalesce(v,'')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact source date required: %',k;end if;return v::date;end$$;
create function public.finova_sukuk_source(m jsonb,x jsonb) returns boolean language sql immutable set search_path='' as $$select coalesce(m->'documents' ? (x->>'document_sha'),false) and coalesce(x->>'ordinal','')~'^[1-9][0-9]{0,6}$' and coalesce(trim(x->>'source_ref'),'')<>''$$;
create function public.finova_sukuk_docs(m jsonb,docs bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare h text;seen text[]:='{}';i int:=0;begin
 if jsonb_typeof(m->'documents') is distinct from 'array' or cardinality(docs) is distinct from jsonb_array_length(m->'documents') or cardinality(docs) not between 1 and 96 then return false;end if;
 for h in select value from jsonb_array_elements_text(m->'documents') loop i:=i+1;if h!~'^[a-f0-9]{64}$' or h=any(seen) or docs[i] is null or octet_length(docs[i]) not between 1 and 20000000 or encode(sha256(docs[i]),'hex')<>h then return false;end if;seen:=array_append(seen,h);end loop;return true;end$$;
create function public.finova_sukuk_project(u uuid,m jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare aid uuid;account_name text;cur_ text;label_ text;rid uuid;native_report record;native_row record;native_commit record;native_current jsonb;native_count int:=0;expected_native_count int;native_ord int[]:='{}';native_sum numeric;native_bound boolean:=false;
 start_ date;cut date;issue_ date;maturity_ date;d date;prev date;terms jsonb;terms_ok boolean;complete boolean;schedule_complete boolean;target numeric;face numeric;yield_ numeric;
 p jsonb;x jsonb;old jsonb;s jsonb;prior jsonb;sid text;op text;typ text;orig text;src text;amount numeric;delta numeric;cash numeric:=0;funded numeric:=0;cancelled numeric:=0;returned numeric:=0;profit numeric:=0;fee numeric:=0;vat numeric:=0;outstanding numeric;schedule_cancelled_principal numeric:=0;planned_principal numeric:=0;planned_profit numeric:=0;plan_future_profit numeric:=0;plan_future_principal numeric:=0;overdue_principal numeric:=0;overdue_profit numeric:=0;future_fee numeric:=0;future_vat numeric:=0;future_costs_known boolean:=true;unallocated_principal numeric:=0;unallocated_profit numeric:=0;paid_principal numeric;paid_profit numeric;duepr numeric;duepf numeric;cancelpr numeric;cancelpf numeric;remaining numeric;
 defaulted boolean:=false;default_id text;contract_cancelled boolean:=false;cancel_id text;schedules jsonb:='{}';seen jsonb:='{}';events jsonb:='[]';schedule_rows jsonb:='[]';occ jsonb:='[]';arows jsonb:='[]';status_ text;expected_schedule_ok boolean:=false;
begin
 if not public.exception_owner(u) or m->>'scope' is distinct from 'reviewed_sukuk_contract_lifecycle' or coalesce(trim(m->>'contract_key'),'')='' or coalesce(trim(m->>'source_contract_label'),'')='' or jsonb_typeof(m->'coverage_complete') is distinct from 'boolean' or jsonb_typeof(m->'schedule_complete') is distinct from 'boolean' or not public.finova_sukuk_source(m,m->'coverage_source') then raise exception 'Exact approved owner contract scope and original coverage evidence required';end if;
 aid:=(m->>'account_id')::uuid;cur_:=m->>'currency';label_:=m->>'source_contract_label';start_:=public.finova_sukuk_date(m,'coverage_start');cut:=public.finova_sukuk_date(m,'cutoff');complete:=(m->>'coverage_complete')::boolean;schedule_complete:=(m->>'schedule_complete')::boolean;
 if complete and (m->>'coverage_basis' is distinct from 'first_funding_through_cutoff' or public.finova_sukuk_amount(m,'opening_principal')<>0) then raise exception 'Complete period must explicitly begin before the first funding with zero original principal';end if;
 select a.name into account_name from public.accounts a where a.id=aid and a.user_id=u and a.type='Investment' and coalesce(a.currency,'SAR')=cur_ and coalesce(trim(a.owner),'')='' and not exists(select 1 from public.account_shares z where z.account_id=a.id);
 if not found or coalesce(cur_,'') not in('SAR','USD') or cut<start_ or jsonb_typeof(m->'events') is distinct from 'array' or jsonb_array_length(m->'events')>5000 or jsonb_typeof(m->'schedule') is distinct from 'array' or jsonb_array_length(m->'schedule')>1000 then raise exception 'Exact owned private wallet and bounded contract scope required';end if;
 terms:=m->'terms';terms_ok:=terms is not null and terms<>'null'::jsonb;
 if terms_ok then
  if not public.finova_sukuk_source(m,terms) then raise exception 'Original legal terms required';end if;
  issue_:=public.finova_sukuk_date(terms,'issue_date');maturity_:=public.finova_sukuk_date(terms,'maturity_date');face:=public.finova_sukuk_amount(terms,'face_value');target:=public.finova_sukuk_amount(terms,'participation_principal');
  if maturity_<issue_ or face<=0 or target<=0 or target>face then raise exception 'Exact legal dates and participation not exceeding face required';end if;
  if terms->>'reported_yield_percent' is not null then yield_:=public.finova_sukuk_amount(terms,'reported_yield_percent');if coalesce(terms->>'yield_basis','') not in('annual','total_contract','per_period') then raise exception 'Explicit provider yield basis required';end if;end if;
 elsif schedule_complete or jsonb_array_length(m->'schedule')<>0 then raise exception 'No schedule without independent legal terms';end if;
 -- Existing reviewed provider wallet remains the sole economic authority. This journal may only supplement its same original rows.
 if to_regclass('public.source_native_recovery_reports') is not null then
  execute 'select id,user_id,account_id,cutoff,source_type,expected_rows,source_cash_document_sha,opening_minor,source_cash_minor,reviewed_by from public.source_native_recovery_reports where user_id=$1 and account_id=$2 and source_type=''wallet''' into native_report using u,aid;
  if native_report.id is not null then
   rid:=(m->>'wallet_report_id')::uuid;
   if rid is distinct from native_report.id or cur_<>'SAR' or cut is distinct from native_report.cutoff or native_report.reviewed_by=u then raise exception 'Existing native wallet requires exact same source and cutoff; successor held';end if;
   execute 'select count(*),coalesce(sum(amount_minor),0) from public.source_native_recovery_rows where report_id=$1 and user_id=$2' into native_count,native_sum using rid,u;
   if native_count<>native_report.expected_rows or native_report.opening_minor+native_sum<>native_report.source_cash_minor then raise exception 'Original native wallet chain no longer reconciles';end if;
   if to_regclass('public.source_wallet_account_authority_commits') is not null then
    execute 'select c.snapshot,r.plan from public.source_wallet_account_authority_commits c join public.source_wallet_account_authority_reviews r on r.id=c.review_id and r.user_id=c.user_id where c.report_id=$1 and c.user_id=$2' into native_commit using rid,u;
    if native_commit.snapshot is not null then execute 'select public.source_wallet_authority_snapshot($1,$2,$3)' into native_current using u,rid,native_commit.plan;if native_current is distinct from native_commit.snapshot then raise exception 'Existing wallet economic source authority held stale';end if;end if;
   end if;
   execute 'select count(*) from public.source_native_recovery_rows where report_id=$1 and user_id=$2 and source_label=$3' into expected_native_count using rid,u,label_;
   if expected_native_count=0 then raise exception 'Exact native contract identity not found';end if;native_bound:=true;
  elsif m->>'wallet_report_id' is not null then raise exception 'Native wallet report unavailable';end if;
 elsif m->>'wallet_report_id' is not null then raise exception 'Native wallet registry unavailable';end if;
 for p in select value from jsonb_array_elements(m->'schedule') loop
  sid:=p->>'schedule_id';d:=public.finova_sukuk_date(p,'due_date');duepr:=public.finova_sukuk_amount(p,'principal_due');duepf:=public.finova_sukuk_amount(p,'profit_due');
  if coalesce(trim(sid),'')='' or schedules?sid or not public.finova_sukuk_source(m,p) or not terms_ok or d<issue_ or d>maturity_ or duepr+duepf<=0 then raise exception 'Unique source installment and legal due date required';end if;
  src:=(p->>'document_sha')||':'||(p->>'ordinal');if occ@>jsonb_build_array(src) then raise exception 'Duplicate physical schedule occurrence';end if;occ:=occ||jsonb_build_array(src);
  if p->>'expected_remaining_fee' is not null or p->>'expected_remaining_VAT' is not null then
   perform public.finova_sukuk_amount(p,'expected_remaining_fee');perform public.finova_sukuk_amount(p,'expected_remaining_VAT');
   if p->>'fee_projection_cutoff' is distinct from cut::text or not public.finova_sukuk_source(m,p->'fee_projection_source') then raise exception 'Exact dated future fee and VAT source required';end if;
  end if;
  planned_principal:=planned_principal+duepr;planned_profit:=planned_profit+duepf;
  schedules:=jsonb_set(schedules,array[sid],p||jsonb_build_object('paid_principal','0','paid_profit','0','cancelled_principal','0','cancelled_profit','0','late_source_receipt',false));
 end loop;
 if schedule_complete and (planned_principal<>target or planned_principal<=0) then raise exception 'Complete installment principal must match contractual subscribed amount';end if;
 for x in select value from jsonb_array_elements(m->'events') loop
  op:=x->>'event_id';typ:=x->>'kind';sid:=x->>'schedule_id';d:=public.finova_sukuk_date(x,'event_date');if coalesce(trim(op),'')='' or seen?op or not public.finova_sukuk_source(m,x) or d<start_ or d>cut or (prev is not null and d<prev) or coalesce(typ,'') not in('funding','cancellation','principal_return','profit','agency_fee','VAT','reversal','default_notice','default_resolved','contract_cancelled','contract_reinstated','cancel_due','reopen_due') then raise exception 'Unique ordered native source event required';end if;prev:=d;
  src:=(x->>'document_sha')||':'||(x->>'ordinal');if occ@>jsonb_build_array(src) then raise exception 'Duplicate physical source occurrence';end if;occ:=occ||jsonb_build_array(src);
  if typ in('default_notice','default_resolved','contract_cancelled','contract_reinstated','cancel_due','reopen_due') then
   if x->>'amount' is not null or coalesce(trim(x->>'reason'),'')='' then raise exception 'Noncash source notice must not contain payment';end if;
   if typ='default_notice' then if defaulted then raise exception 'Default notice already active';end if;defaulted:=true;default_id:=op;
   elsif typ='default_resolved' then if not defaulted or x->>'resolves' is distinct from default_id then raise exception 'Exact original default notice required to resolve';end if;defaulted:=false;default_id:=null;
   elsif typ='contract_cancelled' then if contract_cancelled then raise exception 'Contract cancellation already observed';end if;contract_cancelled:=true;cancel_id:=op;
   elsif typ='contract_reinstated' then if not contract_cancelled or x->>'reverses' is distinct from cancel_id then raise exception 'Exact original cancellation notice required to reinstate';end if;contract_cancelled:=false;cancel_id:=null;
   elsif typ='reopen_due' then
    orig:=x->>'reverses';old:=seen->orig;s:=schedules->sid;
    if old is null or s is null or old->>'kind' is distinct from 'cancel_due' or old->>'schedule_id' is distinct from sid then raise exception 'Exact original schedule cancellation required';end if;
    cancelpr:=public.finova_sukuk_amount(x,'principal_reopened');cancelpf:=public.finova_sukuk_amount(x,'profit_reopened');
    if cancelpr+cancelpf<=0 or cancelpr>(old->>'remaining_cancelled_principal')::numeric or cancelpf>(old->>'remaining_cancelled_profit')::numeric then raise exception 'Schedule reopening exceeds original cancellation';end if;
    schedules:=jsonb_set(schedules,array[sid],s||jsonb_build_object('cancelled_principal',trim_scale((s->>'cancelled_principal')::numeric-cancelpr)::text,'cancelled_profit',trim_scale((s->>'cancelled_profit')::numeric-cancelpf)::text));
    seen:=jsonb_set(seen,array[orig],old||jsonb_build_object('remaining_cancelled_principal',trim_scale((old->>'remaining_cancelled_principal')::numeric-cancelpr)::text,'remaining_cancelled_profit',trim_scale((old->>'remaining_cancelled_profit')::numeric-cancelpf)::text));
   else
    s:=schedules->sid;if s is null then raise exception 'Exact cancelled installment required';end if;
    cancelpr:=public.finova_sukuk_amount(x,'principal_cancelled');cancelpf:=public.finova_sukuk_amount(x,'profit_cancelled');
    if cancelpr+cancelpf<=0 or cancelpr<>public.finova_sukuk_amount(s,'principal_due')-(s->>'paid_principal')::numeric-(s->>'cancelled_principal')::numeric or cancelpf<>public.finova_sukuk_amount(s,'profit_due')-(s->>'paid_profit')::numeric-(s->>'cancelled_profit')::numeric then raise exception 'Cancellation must match remaining source schedule exactly';end if;
    schedules:=jsonb_set(schedules,array[sid],s||jsonb_build_object('cancelled_principal',trim_scale((s->>'cancelled_principal')::numeric+cancelpr)::text,'cancelled_profit',trim_scale((s->>'cancelled_profit')::numeric+cancelpf)::text));
   end if;
   seen:=jsonb_set(seen,array[op],jsonb_build_object('kind',typ,'economic',false,'schedule_id',sid,'remaining_cancelled_principal',case when typ='cancel_due' then trim_scale(cancelpr)::text end,'remaining_cancelled_profit',case when typ='cancel_due' then trim_scale(cancelpf)::text end));events:=events||jsonb_build_array(x||jsonb_build_object('wallet_delta','0','financial_posting',false));continue;
  end if;
  amount:=public.finova_sukuk_amount(x,'amount');if amount<=0 then raise exception 'Positive native financial source amount required';end if;
  if typ='reversal' then
   orig:=x->>'reverses';old:=seen->orig;if old is null or old->>'economic' is distinct from 'true' or old->>'kind'='reversal' or amount>(old->>'amount')::numeric-(old->>'reversed')::numeric or sid is distinct from old->>'schedule_id' then raise exception 'Reversal must bind exact original source component and available amount';end if;
   if native_bound then raise exception 'Native wallet reversal requires independently reviewed wallet successor';end if;
   typ:=old->>'kind';seen:=jsonb_set(seen,array[orig],old||jsonb_build_object('reversed',trim_scale((old->>'reversed')::numeric+amount)::text));delta:=-amount;
  else
   if typ='funding' and contract_cancelled then raise exception 'Cancelled contract cannot receive new participation funding';end if;delta:=amount;
  end if;
  if native_bound then
   if coalesce(x->>'wallet_ordinal','')!~'^[1-9][0-9]{0,6}$' or x->>'ordinal' is distinct from x->>'wallet_ordinal' or (x->>'wallet_ordinal')::int=any(native_ord) then raise exception 'Exact unique native wallet row required';end if;
   execute 'select ordinal,sha,doc_sha,page_no,line_no,event_date,source_label,kind,amount_minor from public.source_native_recovery_rows where report_id=$1 and user_id=$2 and ordinal=$3' into native_row using rid,u,(x->>'wallet_ordinal')::int;
   if native_row.ordinal is null or native_row.sha is distinct from x->>'wallet_row_sha' or native_row.doc_sha is distinct from x->>'document_sha' or native_row.page_no::text is distinct from x->>'wallet_page' or native_row.line_no::text is distinct from x->>'wallet_line' or native_row.event_date<>d or native_row.source_label is distinct from label_ or native_row.kind is distinct from typ or native_row.amount_minor<>(case when typ in('funding','agency_fee','VAT') then -amount*100 else amount*100 end) then raise exception 'Exact original native wallet component mismatch';end if;
   native_ord:=array_append(native_ord,native_row.ordinal);
  end if;
  if typ='funding' then funded:=funded+delta;cash:=cash-delta;
  elsif typ='cancellation' then cancelled:=cancelled+delta;cash:=cash+delta;
  elsif typ='principal_return' then returned:=returned+delta;cash:=cash+delta;
  elsif typ='profit' then profit:=profit+delta;cash:=cash+delta;
  elsif typ='agency_fee' then fee:=fee+delta;cash:=cash-delta;
  elsif typ='VAT' then vat:=vat+delta;cash:=cash-delta;end if;
  outstanding:=funded-cancelled-returned;
  if least(funded,cancelled,returned,profit,fee,vat,outstanding)<0 or (terms_ok and funded-cancelled>target) then raise exception 'Source principal or component outside verified participation';end if;
  if typ in('principal_return','profit') then
   if sid is null then if typ='principal_return' then unallocated_principal:=unallocated_principal+delta;else unallocated_profit:=unallocated_profit+delta;end if;
   else
    s:=schedules->sid;if s is null then raise exception 'Receipt allocation requires exact original installment';end if;
    paid_principal:=(s->>'paid_principal')::numeric;paid_profit:=(s->>'paid_profit')::numeric;if typ='principal_return' then paid_principal:=paid_principal+delta;else paid_profit:=paid_profit+delta;end if;
    if paid_principal<0 or paid_profit<0 or paid_principal+(s->>'cancelled_principal')::numeric>public.finova_sukuk_amount(s,'principal_due') or paid_profit+(s->>'cancelled_profit')::numeric>public.finova_sukuk_amount(s,'profit_due') then raise exception 'Receipt exceeds exact installment or cancellation';end if;
    schedules:=jsonb_set(schedules,array[sid],s||jsonb_build_object('paid_principal',trim_scale(paid_principal)::text,'paid_profit',trim_scale(paid_profit)::text,'late_source_receipt',coalesce((s->>'late_source_receipt')::boolean,false) or (delta>0 and d>public.finova_sukuk_date(s,'due_date'))));
   end if;
  elsif sid is not null then raise exception 'Fee, funding and other components cannot be misallocated as principal or profit receipt';end if;
  seen:=jsonb_set(seen,array[op],jsonb_build_object('kind',x->>'kind','economic',true,'amount',trim_scale(amount)::text,'reversed','0','schedule_id',sid));
  events:=events||jsonb_build_array(x||jsonb_build_object('effective_component',typ,'wallet_delta',trim_scale(case when typ in('funding','agency_fee','VAT') then -delta else delta end)::text,'principal_after',trim_scale(outstanding)::text,'financial_posting',false));
 end loop;
 if native_bound and cardinality(native_ord)<>expected_native_count then raise exception 'Complete original native contract row membership required';end if;
 outstanding:=funded-cancelled-returned;
 for s in select value from jsonb_each(schedules) order by value->>'due_date',key loop
  d:=public.finova_sukuk_date(s,'due_date');duepr:=public.finova_sukuk_amount(s,'principal_due');duepf:=public.finova_sukuk_amount(s,'profit_due');paid_principal:=(s->>'paid_principal')::numeric;paid_profit:=(s->>'paid_profit')::numeric;cancelpr:=(s->>'cancelled_principal')::numeric;cancelpf:=(s->>'cancelled_profit')::numeric;
  remaining:=duepr+duepf-paid_principal-paid_profit-cancelpr-cancelpf;
  if remaining=0 then status_:=case when cancelpr+cancelpf>0 then 'cancelled_or_partially_paid_cancelled' else 'settled' end;
  elsif not complete or not schedule_complete or unallocated_principal<>0 or unallocated_profit<>0 then status_:='allocation_or_source_held';
  elsif d<cut then status_:=case when paid_principal+paid_profit>0 then 'late_partial' else 'overdue' end;
  elsif d=cut then status_:='due_today';elsif paid_principal+paid_profit>0 then status_:='partial_before_due';else status_:='scheduled';end if;
  schedule_cancelled_principal:=schedule_cancelled_principal+cancelpr;
  if d>cut and remaining>0 then if s->>'expected_remaining_fee' is null then future_costs_known:=false;else future_fee:=future_fee+public.finova_sukuk_amount(s,'expected_remaining_fee');future_vat:=future_vat+public.finova_sukuk_amount(s,'expected_remaining_VAT');end if;end if;
  if d>cut then plan_future_principal:=plan_future_principal+duepr-paid_principal-cancelpr;plan_future_profit:=plan_future_profit+duepf-paid_profit-cancelpf;elsif d<cut then overdue_principal:=overdue_principal+duepr-paid_principal-cancelpr;overdue_profit:=overdue_profit+duepf-paid_profit-cancelpf;end if;
  schedule_rows:=schedule_rows||jsonb_build_array(s||jsonb_build_object('status',status_,'remaining_principal',trim_scale(duepr-paid_principal-cancelpr)::text,'remaining_profit',trim_scale(duepf-paid_profit-cancelpf)::text));
 end loop;
 expected_schedule_ok:=complete and terms_ok and schedule_complete and unallocated_principal=0 and unallocated_profit=0 and (funded-cancelled=planned_principal-schedule_cancelled_principal) and not contract_cancelled;
 return jsonb_build_object('status',case when complete then 'reviewed_native_sukuk_contract' else 'held_incomplete_sukuk_contract' end,'account_id',aid,'account_name',account_name,'contract_key',m->>'contract_key','source_contract_label',label_,'currency',cur_,'coverage_start',start_,'cutoff',cut,'coverage_complete',complete,'legal_terms_available',terms_ok,'terms',terms,'schedule_complete',schedule_complete,'source_wallet_report_id',rid,'native_wallet_membership_verified',native_bound,'native_wallet_rows',cardinality(native_ord),'events',events,'schedule',schedule_rows,'occurrences',occ,'funded',case when complete then trim_scale(funded)::text end,'funding_cancelled',case when complete then trim_scale(cancelled)::text end,'returned_principal',case when complete then trim_scale(returned)::text end,'outstanding_principal',case when complete then trim_scale(outstanding)::text end,'gross_profit',case when complete then trim_scale(profit)::text end,'fee',case when complete then trim_scale(fee)::text end,'VAT',case when complete then trim_scale(vat)::text end,'realized_net_profit',case when complete then trim_scale(profit-fee-vat)::text end,'wallet_contract_delta',case when complete then trim_scale(cash)::text end,'unallocated_principal_receipt',trim_scale(unallocated_principal)::text,'unallocated_profit_receipt',trim_scale(unallocated_profit)::text,'future_scheduled_principal',case when expected_schedule_ok then trim_scale(plan_future_principal)::text end,'future_scheduled_gross_profit',case when expected_schedule_ok then trim_scale(plan_future_profit)::text end,'overdue_principal',case when expected_schedule_ok then trim_scale(overdue_principal)::text end,'overdue_profit',case when expected_schedule_ok then trim_scale(overdue_profit)::text end,'future_expected_fee',case when expected_schedule_ok and future_costs_known then trim_scale(future_fee)::text end,'future_expected_VAT',case when expected_schedule_ok and future_costs_known then trim_scale(future_vat)::text end,'future_expected_net_profit',case when expected_schedule_ok and future_costs_known then trim_scale(plan_future_profit-future_fee-future_vat)::text end,'expected_net_profit_available',expected_schedule_ok and future_costs_known,'provider_default_observed',defaulted,'contract_cancelled_observed',contract_cancelled,'participation_funding_status',case when not complete then 'held' when not terms_ok then 'legal_target_held' when funded-cancelled=0 then 'not_funded' when funded-cancelled<target and cancelled>0 then 'partially_funded_after_funding_cancellation' when funded-cancelled<target then 'partially_funded' else 'fully_funded_target' end,'participation_status',case when not complete then 'held' when contract_cancelled then 'source_cancelled' when outstanding=0 and funded>0 then 'principal_returned_or_cancelled' when terms_ok and funded-cancelled<target then 'partially_funded' when funded>0 then 'funded_outstanding' else 'not_funded' end,'maturity_status',case when not terms_ok then 'legal_maturity_held' when cut>maturity_ and outstanding>0 then 'past_maturity_principal_open' when cut=maturity_ and outstanding>0 then 'maturity_due_principal_open' when cut>=maturity_ and outstanding=0 then 'maturity_principal_closed' else 'before_maturity' end,'wallet_balance_authority',false,'global_aggregation_authority',false,'financial_posting',false);
end$$;
create function public.retain_reviewed_sukuk_lifecycle(p_id uuid,u uuid,m jsonb,docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();v jsonb;dg text;begin
 if a is null or a=u or not public.finova_sukuk_docs(m,docs) then raise exception 'Independent original legal and transaction evidence required';end if;v:=public.finova_sukuk_project(u,m);dg:=encode(sha256(convert_to(jsonb_build_array(u,m,v)::text,'UTF8')),'hex');insert into public.finova_sukuk_lifecycle_reviews values(p_id,u,a,(m->>'account_id')::uuid,m->>'contract_key',m,v,dg,clock_timestamp());return dg;end$$;
create function public.confirm_reviewed_sukuk_lifecycle(p_id uuid,m jsonb,docs bytea[],dg text) returns jsonb language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.finova_sukuk_lifecycle_reviews;v jsonb;begin
 select * into r from public.finova_sukuk_lifecycle_reviews where id=p_id for update;if not found or a is null or a in(r.user_id,r.intake_actor) or r.manifest is distinct from m or r.digest is distinct from dg or not public.finova_sukuk_docs(m,docs) then raise exception 'Independent exact original source confirmation required';end if;v:=public.finova_sukuk_project(r.user_id,m);if v is distinct from r.projection then raise exception 'Original source contract scope changed';end if;insert into public.finova_sukuk_lifecycle_confirms values(p_id,a,dg);return v;end$$;
create function public.commit_my_reviewed_sukuk_lifecycle(p_id uuid,dg text,confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.finova_sukuk_lifecycle_reviews;v jsonb;x text;begin
 if confirmed is distinct from true or not public.exception_owner(u) then raise exception 'Explicit approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select a.* into r from public.finova_sukuk_lifecycle_reviews a join public.finova_sukuk_lifecycle_confirms b on b.id=a.id and b.digest=a.digest and b.reviewer not in(a.user_id,a.intake_actor) where a.id=p_id and a.user_id=u and a.digest=dg;
 if not found then raise exception 'Independent reviewed exact source required';end if;if exists(select 1 from public.finova_sukuk_lifecycle_commits where id=p_id) then raise exception 'Source review already committed';end if;
 v:=public.finova_sukuk_project(u,r.manifest);if v is distinct from r.projection then raise exception 'Original source contract scope changed';end if;
 if exists(select 1 from public.finova_sukuk_lifecycle_reviews a join public.finova_sukuk_lifecycle_commits c on c.id=a.id left join public.finova_sukuk_lifecycle_voids z on z.id=c.id where c.user_id=u and z.id is null and a.account_id=r.account_id and (a.contract_key=r.contract_key or a.projection->>'source_contract_label'=v->>'source_contract_label')) then raise exception 'Active original contract lifecycle already reviewed; correct prior scope first';end if;
 for x in select value from jsonb_array_elements_text(v->'occurrences') loop if exists(select 1 from public.finova_sukuk_lifecycle_members s left join public.finova_sukuk_lifecycle_voids z on z.id=s.commit_id where s.user_id=u and s.document_sha=split_part(x,':',1) and s.ordinal=split_part(x,':',2)::int and z.id is null) then raise exception 'Physical source occurrence already committed';end if;end loop;
 insert into public.finova_sukuk_lifecycle_commits values(p_id,u,clock_timestamp());for x in select value from jsonb_array_elements_text(v->'occurrences') loop insert into public.finova_sukuk_lifecycle_members values(p_id,u,split_part(x,':',1),split_part(x,':',2)::int);end loop;return v;end$$;
create function public.void_my_reviewed_sukuk_lifecycle(p_id uuid,reason text,confirmed boolean) returns boolean language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin if confirmed is distinct from true or not public.exception_owner(u) or coalesce(trim(reason),'')='' or not exists(select 1 from public.finova_sukuk_lifecycle_commits where id=p_id and user_id=u) then raise exception 'Explicit owner review correction required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));insert into public.finova_sukuk_lifecycle_voids values(p_id,u,trim(reason),clock_timestamp()) on conflict do nothing;return true;end$$;
create function public.read_my_reviewed_sukuk_lifecycle() returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r record;v jsonb;outrows jsonb:='[]';begin
 if not public.exception_owner(u) then raise exception 'Approved owner only';end if;
 for r in select a.*,c.id commit_id,z.reason from public.finova_sukuk_lifecycle_reviews a join public.finova_sukuk_lifecycle_confirms b on b.id=a.id and b.digest=a.digest and b.reviewer not in(a.user_id,a.intake_actor) left join public.finova_sukuk_lifecycle_commits c on c.id=a.id left join public.finova_sukuk_lifecycle_voids z on z.id=a.id where a.user_id=u order by a.created_at desc,a.id loop
  if r.reason is not null then outrows:=outrows||jsonb_build_array(r.projection||jsonb_build_object('id',r.id,'review_status','voided','void_reason',r.reason));continue;end if;
  begin v:=public.finova_sukuk_project(u,r.manifest);if v is distinct from r.projection then raise exception 'Original source scope changed';end if;outrows:=outrows||jsonb_build_array(v||jsonb_build_object('id',r.id,'digest',r.digest,'review_status',case when r.commit_id is null then 'awaiting_owner' else 'committed' end));exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('id',r.id,'review_status','held_stale_scope','financial_posting',false));end;
 end loop;return outrows;end$$;
revoke all on function public.finova_sukuk_amount(jsonb,text),public.finova_sukuk_date(jsonb,text),public.finova_sukuk_source(jsonb,jsonb),public.finova_sukuk_docs(jsonb,bytea[]),public.finova_sukuk_project(uuid,jsonb),public.retain_reviewed_sukuk_lifecycle(uuid,uuid,jsonb,bytea[]),public.confirm_reviewed_sukuk_lifecycle(uuid,jsonb,bytea[],text),public.commit_my_reviewed_sukuk_lifecycle(uuid,text,boolean),public.void_my_reviewed_sukuk_lifecycle(uuid,text,boolean),public.read_my_reviewed_sukuk_lifecycle() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_reviewed_sukuk_lifecycle(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_reviewed_sukuk_lifecycle(uuid,jsonb,bytea[],text) to finova_source_reviewer;
grant execute on function public.commit_my_reviewed_sukuk_lifecycle(uuid,text,boolean),public.void_my_reviewed_sukuk_lifecycle(uuid,text,boolean),public.read_my_reviewed_sukuk_lifecycle() to authenticated;


-- 044 finova_reviewed_technical_series
-- TEST ONLY. Independently reviewed complete, native OHLCV and exchange calendar.
-- No live quote fetching, trading recommendation, alert, order or financial ledger mutation.
create table public.finova_ta_series_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),custodian uuid not null references auth.users(id),
 manifest jsonb not null,source_projection jsonb not null,digest text not null,created_at timestamptz not null default clock_timestamp(),check(user_id<>custodian));
create table public.finova_ta_series_confirmations(
 id uuid primary key references public.finova_ta_series_reviews(id),reviewer uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_ta_series_commits(
 id uuid primary key references public.finova_ta_series_reviews(id),user_id uuid not null references auth.users(id),scope_key text not null,
 predecessor uuid unique references public.finova_ta_series_commits(id),cutoff_at timestamptz not null,observed_at timestamptz not null,created_at timestamptz not null default clock_timestamp());
create index finova_ta_owner_scope on public.finova_ta_series_commits(user_id,scope_key,cutoff_at desc);
do $$declare t text;begin foreach t in array array['finova_ta_series_reviews','finova_ta_series_confirmations','finova_ta_series_commits'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_ta_series before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);
 end loop;end$$;
create function public.finova_ta_time(j jsonb,k text) returns timestamptz language plpgsql immutable set search_path='' as $$declare v text:=j->>k;begin
 if coalesce(v,'')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$' then raise exception 'Explicit UTC source timestamp required: %',k;end if;return v::timestamptz;
end$$;
create function public.finova_ta_price(j jsonb,k text) returns numeric language plpgsql immutable set search_path='' as $$declare v text:=j->>k;begin
 if jsonb_typeof(j->k) is distinct from 'string' or coalesce(v,'')!~'^\d{1,12}(\.\d{1,8})?$' or v::numeric<=0 then raise exception 'Positive exact native OHLC decimal required: %',k;end if;return v::numeric;
end$$;
create function public.finova_ta_native_projection(m jsonb) returns jsonb language plpgsql stable set search_path='' as $$
declare i jsonb:=m->'identity';c jsonb:=m->'calendar';adj jsonb:=m->'adjustment';b jsonb;s jsonb;action jsonb;di text;it text:=m->>'interval';session_ text:=m->>'session';tz text;obs timestamptz;first_start timestamptz;last_complete timestamptz;next_end timestamptz;first_date date;lastdate date;sd date;st timestamptz;en timestamptz;slot_start timestamptz;slot_end timestamptz;prior_end timestamptz;expected jsonb:='[]';n int:=0;minutes_ int;op numeric;hi numeric;lo numeric;cl numeric;vol numeric;seen_ord text[]:='{}';event_dates text[]:='{}';x jsonb;basis text;through date;src text:=m->>'source_kind';
begin
 if m->>'version' is distinct from 'ta_native_ohlcv_v1' or jsonb_typeof(i) is distinct from 'object' or jsonb_typeof(c) is distinct from 'object' or jsonb_typeof(adj) is distinct from 'object'
 or src not in('provider_native_json','synthetic_test_only') or src is null or m->'coverage_complete' is distinct from 'true'::jsonb
 or coalesce(i->>'symbol','')!~'^[A-Z0-9][A-Z0-9.:-]{0,39}$' or coalesce(i->>'exchange_mic','')!~'^[A-Z0-9]{4}$' or coalesce(i->>'security_id','')!~'^[A-Za-z0-9:_-]{4,80}$'
 or coalesce(i->>'currency','') not in('SAR','USD','EUR','GBP','JPY','HKD','KRW','CAD','CHF','AED','KWD','QAR','OMR','BHD','SGD','AUD')
 or coalesce(i->>'instrument_type','') not in('listed_equity','listed_fund','index') or coalesce(m->'provider'->>'name','')='' or coalesce(m->'provider'->>'source_url','')!~'^https://'
 or it not in('1D','15m','1h') or it is null or session_ not in('regular','pre_market','after_hours') or session_ is null
 or c->>'exchange_mic' is distinct from i->>'exchange_mic' or c->>'timezone' is distinct from i->>'timezone' or c->>'session' is distinct from session_ or c->'coverage_complete' is distinct from 'true'::jsonb
 or jsonb_typeof(c->'sessions') is distinct from 'array' or jsonb_array_length(c->'sessions') not between 2 and 520
 or jsonb_typeof(m->'bars') is distinct from 'array' or jsonb_array_length(m->'bars') not between 1 and 520
 or adj->>'security_id' is distinct from i->>'security_id' or adj->>'exchange_mic' is distinct from i->>'exchange_mic' or adj->>'currency' is distinct from i->>'currency' or adj->'coverage_complete' is distinct from 'true'::jsonb
 or jsonb_typeof(adj->'corporate_actions') is distinct from 'array'
 then raise exception 'Complete native identity, timeframe, one session and independent source calendar/adjustment required';end if;
 tz:=i->>'timezone';if not exists(select 1 from pg_catalog.pg_timezone_names where name=tz) or tz in('UTC','GMT') then raise exception 'Known exchange local timezone required';end if;
 if src='provider_native_json' and (i->>'exchange_mic' not in('XNAS','XNYS','ARCX','XASE','XSAU','XHKG','XKRX') or m->'provider'->>'source_url'~'(example\.invalid|localhost)') then raise exception 'Unsupported real listing or provider source identity';end if;
 if (i->>'exchange_mic' in('XNAS','XNYS','ARCX','XASE') and (tz<>'America/New_York' or i->>'currency'<>'USD')) or (i->>'exchange_mic'='XSAU' and (tz<>'Asia/Riyadh' or i->>'currency'<>'SAR')) or (i->>'exchange_mic'='XHKG' and (tz<>'Asia/Hong_Kong' or i->>'currency'<>'HKD')) or (i->>'exchange_mic'='XKRX' and (tz<>'Asia/Seoul' or i->>'currency'<>'KRW')) then raise exception 'Native listing/timezone/currency mismatch';end if;
 obs:=public.finova_ta_time(m,'observed_at');if obs>clock_timestamp() then raise exception 'Future source observation refused';end if;
 if (src='provider_native_json' and (m->'provider'->>'native_source_authority' is distinct from 'provider_native_export' or c->>'source_authority' is distinct from 'exchange_published_schedule' or adj->>'source_authority' is distinct from 'provider_explicit_split_basis')) or (src='synthetic_test_only' and (m->'provider'->>'native_source_authority' is distinct from 'synthetic_fixture_only' or c->>'source_authority' is distinct from 'synthetic_calendar_fixture' or adj->>'source_authority' is distinct from 'synthetic_adjustment_fixture')) then raise exception 'Provider-native original and official source calendar/adjustment authority required';end if;
 if m->'provider'->>'observation_time_authority' is distinct from 'provider_reported_utc' then raise exception 'Provider source observation timestamp required';end if;
 minutes_:=case it when '15m' then 15 when '1h' then 60 else 0 end;
 for s in select value from jsonb_array_elements(c->'sessions') loop
  if coalesce(s->>'session_date','')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Calendar session date required';end if;
  sd:=(s->>'session_date')::date;st:=public.finova_ta_time(s,'open_at');en:=public.finova_ta_time(s,'close_at');
  if timezone(tz,st)::date<>sd or timezone(tz,en)::date<>sd or st>=en or (prior_end is not null and st<=prior_end) or (lastdate is not null and sd<=lastdate) or s->>'status' is distinct from 'scheduled_trading' then raise exception 'Calendar session overlap, unsupported interruption or local identity mismatch';end if;
  if first_date is null then first_date:=sd;first_start:=st;end if;
  prior_end:=en;lastdate:=sd;slot_start:=st;
  loop
   slot_end:=case when it='1D' then en else least(en,slot_start+make_interval(mins=>minutes_)) end;
   if slot_end<=obs then
    expected:=expected||jsonb_build_array(jsonb_build_object('session_date',sd::text,'start_at',to_char(slot_start at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'end_at',to_char(slot_end at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"')));
    last_complete:=slot_end;if jsonb_array_length(expected)>520 then raise exception 'Bounded supported series size exceeded';end if;
   elsif next_end is null then next_end:=slot_end;end if;
   exit when slot_end=en;slot_start:=slot_end;
  end loop;
 end loop;
 if first_date is null or lastdate is null or first_start>obs or last_complete is null or next_end is null or next_end>obs+interval '14 days'
 or c->>'coverage_from' is distinct from first_date::text or coalesce(c->>'coverage_through','')!~'^\d{4}-\d{2}-\d{2}$' or (c->>'coverage_through')::date<lastdate
 or jsonb_array_length(expected)<>jsonb_array_length(m->'bars') or public.finova_ta_time(m,'cutoff_at') is distinct from last_complete
 then raise exception 'Incomplete source bars or missing next expected complete calendar interval';end if;
 basis:=adj->>'price_basis';
 if basis not in('split_adjusted_to_cutoff','unadjusted_no_split_in_scope') or basis is null or (basis='split_adjusted_to_cutoff' and adj->>'volume_basis' is distinct from 'split_adjusted_consistent')
 or (basis='unadjusted_no_split_in_scope' and (adj->>'volume_basis' is distinct from 'native_reported' or jsonb_array_length(adj->'corporate_actions')<>0))
 or coalesce(adj->>'effective_through','')!~'^\d{4}-\d{2}-\d{2}$' or (adj->>'effective_through')::date is distinct from timezone(tz,last_complete)::date then raise exception 'Unknown or mixed split/volume adjustment basis';end if;
 through:=(adj->>'effective_through')::date;
 for action in select value from jsonb_array_elements(adj->'corporate_actions') loop
  if action->>'kind' is distinct from 'split' or coalesce(action->>'effective_date','')!~'^\d{4}-\d{2}-\d{2}$' or (action->>'effective_date')::date not between first_date and through
   or coalesce(action->>'new_units','')!~'^[1-9][0-9]{0,8}$' or coalesce(action->>'old_units','')!~'^[1-9][0-9]{0,8}$' or action->>'new_units'=action->>'old_units' or action->>'effective_date'=any(event_dates) then raise exception 'Explicit original split action ratio/date required';end if;
  event_dates:=array_append(event_dates,action->>'effective_date');
 end loop;
 for b in select value from jsonb_array_elements(m->'bars') loop
  x:=expected->n;n:=n+1;
  if b->>'ordinal' is distinct from n::text or b->>'ordinal'=any(seen_ord) or b->>'session_date' is distinct from x->>'session_date' or b->>'start_at' is distinct from x->>'start_at' or b->>'end_at' is distinct from x->>'end_at'
   or b->>'currency' is distinct from i->>'currency' or b->>'security_id' is distinct from i->>'security_id' or b->'closed' is distinct from 'true'::jsonb then raise exception 'Missing, duplicate, unordered, open or wrong-native source OHLCV interval';end if;seen_ord:=array_append(seen_ord,b->>'ordinal');
  op:=public.finova_ta_price(b,'open');hi:=public.finova_ta_price(b,'high');lo:=public.finova_ta_price(b,'low');cl:=public.finova_ta_price(b,'close');
  if hi<greatest(op,cl,lo) or lo>least(op,cl,hi) or jsonb_typeof(b->'volume') is distinct from 'string' or coalesce(b->>'volume','')!~'^[0-9]{1,18}$' then raise exception 'OHLC range or exact native volume invalid';end if;
  vol:=(b->>'volume')::numeric;if vol=0 and b->'zero_volume_confirmed' is distinct from 'true'::jsonb then raise exception 'Missing or unconfirmed zero-volume observation';end if;
 end loop;
 return jsonb_build_object('scope_key',encode(sha256(convert_to(jsonb_build_array(i->>'security_id',i->>'exchange_mic',i->>'currency',it,session_)::text,'UTF8')),'hex'),'identity',i,'interval',it,'session',session_,'source_kind',src,'provider',m->'provider','observed_at',m->>'observed_at','cutoff_at',m->>'cutoff_at','next_expected_complete_at',to_char(next_end at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'adjustment',adj,'bar_count',n,'bars',m->'bars','source_complete',true,'live_price_claim',false,'signal_authority',false,'alert_mutation',false,'order_mutation',false,'financial_posting',false);
end$$;
create function public.finova_ta_json_has_duplicate_keys(j json) returns boolean language plpgsql immutable set search_path='' as $$declare v json;begin
 if json_typeof(j)='object' then
  if exists(select 1 from json_each(j) group by key having count(*)>1) then return true;end if;
  for v in select value from json_each(j) loop if public.finova_ta_json_has_duplicate_keys(v) then return true;end if;end loop;
 elsif json_typeof(j)='array' then
  for v in select value from json_array_elements(j) loop if public.finova_ta_json_has_duplicate_keys(v) then return true;end if;end loop;
 end if;return false;
end$$;
-- Strict reviewed original source JSON packet documents. No guessed parsing or data fetching.
create function public.finova_ta_check_original_docs(m jsonb,bs bytea[]) returns void language plpgsql immutable set search_path='' as $$
declare d jsonb;idx int:=0;h text;seen text[]:='{}';j jsonb;expected jsonb;k text;
begin
 if jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents')<>3 or cardinality(bs)<>3 then raise exception 'Original OHLCV, official session calendar and adjustment evidence packets required';end if;
 for d in select value from jsonb_array_elements(m->'documents') loop
  idx:=idx+1;h:=encode(sha256(bs[idx]),'hex');k:=d->>'kind';
  if h is null or h is distinct from d->>'sha' or h=any(seen) or coalesce(d->>'source_url','')!~'^https://' or k is distinct from (array['native_ohlcv','session_calendar','adjustment_basis'])[idx] or octet_length(bs[idx])>2000000 then raise exception 'Original source packet digest/identity mismatch';end if;seen:=array_append(seen,h);
  if public.finova_ta_json_has_duplicate_keys(convert_from(bs[idx],'UTF8')::json) then raise exception 'Original source packet contains ambiguous duplicate JSON keys';end if;j:=convert_from(bs[idx],'UTF8')::jsonb;
  expected:=case idx when 1 then jsonb_build_object('identity',m->'identity','provider',m->'provider','interval',m->>'interval','session',m->>'session','observed_at',m->>'observed_at','cutoff_at',m->>'cutoff_at','bars',m->'bars','source_kind',m->>'source_kind') when 2 then m->'calendar' else m->'adjustment' end;
  if idx=1 and d->>'source_url' is distinct from m->'provider'->>'source_url' then raise exception 'Provider original source URI differs';end if;
  if m->>'source_kind'='provider_native_json' and d->>'source_url'~'(example\.invalid|localhost)' then raise exception 'Synthetic source cannot authorize actual analysis';end if;
  if j is distinct from expected then raise exception 'Original parsed source packet differs from reviewed projection';end if;
 end loop;
end$$;
create function public.retain_finova_ta_series(p_id uuid,p_owner uuid,p_manifest jsonb,p_documents bytea[]) returns text language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();v jsonb;d text;begin
 if current_setting('role',true)<>'finova_source_custodian' or u is null or u=p_owner or not public.exception_owner(p_owner) then raise exception 'Independent source custodian and approved owner required';end if;
 perform public.finova_ta_check_original_docs(p_manifest,p_documents);v:=public.finova_ta_native_projection(p_manifest);d:=encode(sha256(convert_to(p_manifest::text,'UTF8')),'hex');
 insert into public.finova_ta_series_reviews(id,user_id,custodian,manifest,source_projection,digest) values(p_id,p_owner,u,p_manifest,v,d);return d;
end$$;
create function public.confirm_finova_ta_series(p_id uuid,p_digest text,p_documents bytea[]) returns void language plpgsql security definer set search_path='' as $$declare r public.finova_ta_series_reviews%rowtype;u uuid:=auth.uid();begin
 select * into r from public.finova_ta_series_reviews where id=p_id;
 if not found or current_setting('role',true)<>'finova_source_reviewer' or u is null or u in(r.user_id,r.custodian) or p_digest is distinct from r.digest or not public.exception_owner(r.user_id) then raise exception 'Independent original-source reviewer required';end if;
 perform public.finova_ta_check_original_docs(r.manifest,p_documents);if public.finova_ta_native_projection(r.manifest) is distinct from r.source_projection then raise exception 'Source projection differs';end if;insert into public.finova_ta_series_confirmations(id,reviewer,digest) values(p_id,u,p_digest);
end$$;
create function public.accept_my_finova_ta_series(p_id uuid,p_digest text,p_predecessor uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.finova_ta_series_reviews%rowtype;old public.finova_ta_series_commits%rowtype;prior jsonb;v jsonb;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.finova_ta_series_commits in share row exclusive mode;
 select * into r from public.finova_ta_series_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.finova_ta_series_confirmations c where c.id=r.id and c.digest=r.digest and c.reviewer not in(r.user_id,r.custodian)) then raise exception 'Exact independently reviewed source series required';end if;
 if exists(select 1 from public.finova_ta_series_commits where id=p_id and user_id=u) then return jsonb_build_object('status','already_accepted','financial_posting',false);end if;
 v:=public.finova_ta_native_projection(r.manifest);if v is distinct from r.source_projection then raise exception 'Original source projection differs';end if;
 select k.* into old from public.finova_ta_series_commits k where k.user_id=u and k.scope_key=v->>'scope_key' and not exists(select 1 from public.finova_ta_series_commits s where s.predecessor=k.id);
 if old.id is distinct from p_predecessor then raise exception 'Exact active reviewed series predecessor required';end if;
 if old.id is not null then
  select source_projection into prior from public.finova_ta_series_reviews where id=old.id;
  if old.cutoff_at>(v->>'cutoff_at')::timestamptz or old.observed_at>=(v->>'observed_at')::timestamptz or prior->'identity' is distinct from v->'identity' or prior->>'source_kind' is distinct from v->>'source_kind' then raise exception 'Stale or incompatible source successor';end if;
  -- Overlap economics must match exactly unless independently reviewed full split-basis revision.
  if exists(select 1 from jsonb_array_elements(prior->'bars') x join jsonb_array_elements(v->'bars') y on x->>'start_at'=y->>'start_at' and x->>'end_at'=y->>'end_at' where x-'ordinal' is distinct from y-'ordinal')
    and not (r.manifest->>'supersession_reason'='provider_split_adjusted_revision' and v->'adjustment'->>'price_basis'='split_adjusted_to_cutoff' and v->'adjustment'->'corporate_actions' is distinct from prior->'adjustment'->'corporate_actions') then raise exception 'Overlapping source OHLCV correction held; no mixed history';end if;
 end if;
 insert into public.finova_ta_series_commits(id,user_id,scope_key,predecessor,cutoff_at,observed_at) values(p_id,u,v->>'scope_key',p_predecessor,(v->>'cutoff_at')::timestamptz,(v->>'observed_at')::timestamptz);
 return jsonb_build_object('status','accepted_reviewed_dated_source','financial_posting',false,'signal_authority',false,'alert_mutation',false,'order_mutation',false);
end$$;
create function public.finova_ta_source_status(src text,next_end timestamptz,observation timestamptz,check_at timestamptz,accepted boolean) returns text language sql immutable set search_path='' as $$
select case when not coalesce(accepted,false) then 'review_ready' when src='synthetic_test_only' then 'synthetic_test_only' when src is distinct from 'provider_native_json' or next_end is null or observation is null or check_at is null or observation>check_at or check_at>next_end then 'historical_stale_source' else 'verified_dated_source' end$$;
create function public.read_my_finova_ta_series() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();rec record;out jsonb:='[]';v jsonb;status_ text;pred uuid;begin
 if not public.exception_owner(u) then raise exception 'Owner-only reviewed technical source';end if;
 for rec in select r.*,c.id as committed_id from public.finova_ta_series_reviews r join public.finova_ta_series_confirmations k on k.id=r.id and k.digest=r.digest and k.reviewer not in(r.user_id,r.custodian) left join public.finova_ta_series_commits c on c.id=r.id where r.user_id=u and (c.id is null or not exists(select 1 from public.finova_ta_series_commits z where z.predecessor=c.id)) order by r.created_at desc loop
  v:=rec.source_projection;
  select c.id into pred from public.finova_ta_series_commits c where c.user_id=u and c.scope_key=v->>'scope_key' and not exists(select 1 from public.finova_ta_series_commits z where z.predecessor=c.id);
  status_:=public.finova_ta_source_status(v->>'source_kind',(v->>'next_expected_complete_at')::timestamptz,(v->>'observed_at')::timestamptz,clock_timestamp(),rec.committed_id is not null);
  out:=out||jsonb_build_array(v||jsonb_build_object('id',rec.id,'digest',rec.digest,'status',status_,'predecessor',case when rec.committed_id is null then pred else null end,'analysis_allowed',(status_='verified_dated_source' or status_='synthetic_test_only') and clock_timestamp()<=(v->>'next_expected_complete_at')::timestamptz,'source_docs',rec.manifest->'documents'));
 end loop;return out;
end$$;
revoke all on function public.finova_ta_time(jsonb,text),public.finova_ta_price(jsonb,text),public.finova_ta_native_projection(jsonb),public.finova_ta_check_original_docs(jsonb,bytea[]),public.finova_ta_json_has_duplicate_keys(json),public.retain_finova_ta_series(uuid,uuid,jsonb,bytea[]),public.confirm_finova_ta_series(uuid,text,bytea[]),public.accept_my_finova_ta_series(uuid,text,uuid,boolean),public.read_my_finova_ta_series(),public.finova_ta_source_status(text,timestamptz,timestamptz,timestamptz,boolean) from public,anon,authenticated,service_role;
grant execute on function public.retain_finova_ta_series(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_ta_series(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.accept_my_finova_ta_series(uuid,text,uuid,boolean),public.read_my_finova_ta_series() to authenticated;


-- 045 finova_rewards_source_lifecycle
-- Test-only exact owner-attested source rewards. Existing bank movements are linked, never created/deleted.
create table public.finova_reward_source_events(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.rewards_accounts(id),
 operation text not null check(operation in ('earn','redeem','reverse','expire')),
 provider_reference text not null,source_sha text not null,source_ordinal int not null,request jsonb not null,
 reward_tx_id uuid not null unique references public.rewards_transactions(id),original_event_id uuid unique references public.finova_reward_source_events(id),
 financial_tx_id uuid unique,lot_allocations jsonb not null,result jsonb not null,created_at timestamptz not null default now(),
 unique(user_id,source_sha,source_ordinal),unique(user_id,provider_reference)
);
alter table public.finova_reward_source_events enable row level security;
revoke all on public.finova_reward_source_events from public,anon,authenticated,service_role;
create function public.finova_rewards_source_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Reward source audit immutable';end$$;
create trigger reward_source_immutable before update or delete on public.finova_reward_source_events for each row execute function public.finova_rewards_source_immutable();
-- Direct legacy client mutations must not coexist with atomic writer.
revoke insert,update,delete on public.rewards_accounts,public.rewards_transactions,public.rewards_lots,public.rewards_tx_links from anon,authenticated;
create function public.finova_my_reward_owner() returns boolean language sql stable security definer set search_path='' as $$select public.finova_job_owner(auth.uid())$$;
revoke all on function public.finova_my_reward_owner() from public,anon,service_role;
grant execute on function public.finova_my_reward_owner() to authenticated;
create policy reward_account_owner_only on public.rewards_accounts as restrictive for select to authenticated using(public.finova_my_reward_owner());
create policy reward_tx_owner_only on public.rewards_transactions as restrictive for select to authenticated using(public.finova_my_reward_owner());
create policy reward_lot_owner_only on public.rewards_lots as restrictive for select to authenticated using(public.finova_my_reward_owner());
create policy reward_link_owner_only on public.rewards_tx_links as restrictive for select to authenticated using(public.finova_my_reward_owner());
-- Read only existing independently reviewed issuer source; never infer earned/unspent rewards.
create function public.read_my_source_reward_settlements() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();scope jsonb;card jsonb;rowv jsonb;outv jsonb:='[]';n numeric;scopes int:=0;begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 if to_regprocedure('public.read_my_recovered_card_issuer_ledgers()') is null or to_regprocedure('public.read_my_recovered_card_issuer_ledger(uuid)') is null then return jsonb_build_object('status','issuer_source_unavailable','rows','[]'::jsonb);end if;
 for scope in select value from jsonb_array_elements(public.read_my_recovered_card_issuer_ledgers()) loop
  if scope->>'status' is distinct from 'complete_source_card_economic_ledger' then continue;end if;
  card:=public.read_my_recovered_card_issuer_ledger((scope->>'account_id')::uuid);
  if card->>'status' is distinct from 'complete_source_card_economic_ledger' then continue;end if;scopes:=scopes+1;
  for rowv in select value from jsonb_array_elements(coalesce(card->'source_rows','[]'::jsonb)) loop
   if rowv->>'source_state'='issuer_posted' and rowv->>'type'='merchant_credit' and (upper(trim(rowv->>'description'))='LOYALTY CASH BACK' or upper(trim(rowv->>'description')) like 'CASHBACK - %') and coalesce(rowv->>'issuer_posted_minor','')~'^[1-9][0-9]*$' and rowv->>'amount_minor'=rowv->>'issuer_posted_minor' then
    n:=(rowv->>'issuer_posted_minor')::numeric;
    outv:=outv||jsonb_build_array(jsonb_build_object('account_id',scope->>'account_id','source_ordinal',rowv->>'source_ordinal','description',rowv->>'description','underlying_date',rowv->>'date','posting_date',rowv->>'posting_date','amount_minor',n::text,'currency','SAR'));
   end if;
  end loop;
 end loop;
 return jsonb_build_object('status',case when scopes=0 then 'issuer_source_unavailable' else 'reviewed_issuer_history_only' end,'rows',outv,'available_reward_balance',null,'financial_posting',false);
end$$;
revoke all on function public.read_my_source_reward_settlements() from public,anon,service_role;
grant execute on function public.read_my_source_reward_settlements() to authenticated;
create function public.create_my_source_reward_account(p_id uuid,p_provider text,p_kind text,p_currency text) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a public.rewards_accounts%rowtype;begin
 if not public.finova_job_owner(u) or p_id is null or p_kind not in ('cash','points','miles') or p_currency not in ('SAR','USD') or length(trim(p_provider)) not between 1 and 100 then raise exception 'Approved owner and exact reward account details required';end if;
 perform pg_advisory_xact_lock(hashtextextended('reward:'||u::text,0));
 select * into a from public.rewards_accounts where id=p_id;
 if found then if a.user_id=u and a.provider_name=trim(p_provider) and a.reward_type=p_kind and a.fiat_currency=p_currency then return p_id;end if;raise exception 'Reward account identifier conflict';end if;
 if exists(select 1 from public.rewards_accounts where user_id=u and lower(trim(provider_name))=lower(trim(p_provider)) and reward_type=p_kind and fiat_currency=p_currency and not archived) then raise exception 'Existing provider reward account';end if;
 insert into public.rewards_accounts(id,user_id,provider_name,reward_type,unit_label,fiat_currency,points_per_fiat_unit,current_balance,template_key) values(p_id,u,trim(p_provider),p_kind,case when p_kind='cash' then p_currency else p_kind end,p_currency,1,0,'source_native_unvalued');
 return p_id;
end$$;
create function public.finova_reward_settlement_current(p_user uuid,p_account uuid) returns boolean language sql stable security definer set search_path='' as $$
 select not exists(select 1 from public.finova_reward_source_events e where e.user_id=p_user and e.account_id=p_account and e.financial_tx_id is not null and not exists(select 1 from public.transactions t join public.accounts a on a.id=t."accountId" and a.user_id=p_user where t.id=e.financial_tx_id and t.user_id=p_user and t.status='Approved' and jsonb_build_object('id',t.id,'account',a.id,'date',t.date,'amount',t.amount::text,'category',t.category,'currency',a.currency,'type',a.type)=e.result->'settlement_snapshot'))
$$;
revoke all on function public.finova_reward_settlement_current(uuid,uuid) from public,anon,authenticated,service_role;
create function public.read_my_source_rewards() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();outv jsonb;begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'provider',a.provider_name,'kind',a.reward_type,'currency',a.fiat_currency,'quantity',a.current_balance::text,'status',case when a.template_key='source_native_unvalued' and public.finova_reward_settlement_current(u,a.id) and a.current_balance=coalesce((select sum(l.quantity_remaining) from public.rewards_lots l where l.user_id=u and l.account_id=a.id),0) then 'source_owner_attested' else 'legacy_held' end,'lots',coalesce((select jsonb_agg(jsonb_build_object('id',l.id,'quantity',l.quantity_remaining::text,'expires',l.expires_on) order by l.expires_on nulls last,l.created_at,l.id) from public.rewards_lots l where l.user_id=u and l.account_id=a.id),'[]'),'events',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'operation',e.operation,'provider_reference',e.provider_reference,'date',e.request->>'date','quantity',e.request->>'quantity','mode',e.request->>'mode','financial_tx_id',e.financial_tx_id,'reversed',exists(select 1 from public.finova_reward_source_events z where z.original_event_id=e.id)) order by e.created_at desc) from public.finova_reward_source_events e where e.user_id=u and e.account_id=a.id),'[]')) order by a.created_at,a.id),'[]') into outv from public.rewards_accounts a where a.user_id=u and not a.archived;
 return outv;
end$$;
create function public.apply_my_source_reward_event(p_id uuid,p_account uuid,p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a public.rewards_accounts%rowtype;e public.finova_reward_source_events%rowtype;orig public.finova_reward_source_events%rowtype;l public.rewards_lots%rowtype;t public.transactions%rowtype;bank public.accounts%rowtype;op text:=p_req->>'operation';ref text:=lower(trim(p_req->>'provider_reference'));sha text:=lower(p_req->>'source_sha');ord int;qty numeric;dt date;ex date;mode text:=coalesce(p_req->>'mode','non_ledger');bankid uuid;origid uuid;rt uuid;remaining numeric;take numeric;alloc jsonb:='[]';j jsonb;result jsonb;newqty numeric;fiat numeric:=0;expected_category text;asof date:=timezone('Asia/Riyadh',clock_timestamp())::date;begin
 if not public.finova_job_owner(u) or p_id is null or p_account is null then raise exception 'Approved owner required';end if;
 if p_req->'confirmed' is distinct from 'true'::jsonb or op not in ('earn','redeem','reverse','expire') or coalesce(length(ref),0) not between 1 and 160 or coalesce(sha,'')!~'^[0-9a-f]{64}$' or coalesce(p_req->>'ordinal','')!~'^[1-9][0-9]{0,7}$' or coalesce(p_req->>'quantity','')!~'^[0-9]{1,14}([.][0-9]{1,8})?$' then raise exception 'Exact source reference, amount and owner confirmation required';end if;
 ord:=(p_req->>'ordinal')::int;qty:=(p_req->>'quantity')::numeric;dt:=(p_req->>'date')::date;ex:=nullif(p_req->>'expires','')::date;
 if qty<=0 or dt is null or dt>asof or (ex is not null and ex<dt) then raise exception 'Invalid source quantity/date';end if;
 perform pg_advisory_xact_lock(hashtextextended('reward:'||u::text,0));
 lock table public.rewards_accounts,public.rewards_transactions,public.rewards_lots,public.rewards_tx_links,public.finova_reward_source_events in share row exclusive mode;
 select * into e from public.finova_reward_source_events where id=p_id;
 if found then if e.user_id=u and e.account_id=p_account and e.request=p_req then return e.result||jsonb_build_object('idempotent',true);end if;raise exception 'Reward request identity conflict';end if;
 if exists(select 1 from public.finova_reward_source_events where user_id=u and ((source_sha=sha and source_ordinal=ord) or provider_reference=ref)) then raise exception 'Source occurrence or provider reference already linked';end if;
 select * into a from public.rewards_accounts where id=p_account and user_id=u and not archived for update;
 if not found or not public.finova_reward_settlement_current(u,p_account) or a.template_key is distinct from 'source_native_unvalued' or nullif(trim(coalesce(a.owner,'')),'') is not null or a.current_balance<0 or a.current_balance<>coalesce((select sum(quantity_remaining) from public.rewards_lots where account_id=p_account and user_id=u),0)
 or a.current_balance<>coalesce((select sum(case when transaction_type in('earn','transfer_in','adjust') then amount else -amount end) from public.rewards_transactions where account_id=p_account and user_id=u and status='posted'),0)
 or exists(select 1 from public.rewards_transactions where account_id=p_account and (user_id<>u or status<>'posted')) then raise exception 'Legacy or incomplete reward ledger held';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month=to_char(dt,'YYYY-MM')) then raise exception 'Source period is locked';end if;
 if op='earn' and (mode<>'non_ledger' or p_req->>'financial_tx_id' is not null) then raise exception 'Accrual is native reward only';end if;
 if op='reverse' then
  origid:=(p_req->>'original_event_id')::uuid;select * into orig from public.finova_reward_source_events where id=origid and account_id=p_account and user_id=u and operation='redeem';
  if not found or exists(select 1 from public.finova_reward_source_events where original_event_id=origid) or qty<>(orig.request->>'quantity')::numeric or dt<(orig.request->>'date')::date or mode<>coalesce(orig.request->>'mode','non_ledger') then raise exception 'Exact unreversed prior redemption required';end if;
 elsif p_req->>'original_event_id' is not null then raise exception 'Unexpected original event';end if;
 if mode not in ('non_ledger','statement_credit','cash_deposit') or (op not in('redeem','reverse') and mode<>'non_ledger') then raise exception 'Unsupported settlement mode';end if;
 if mode<>'non_ledger' then
  bankid:=(p_req->>'financial_tx_id')::uuid;
  lock table public.transactions,public.accounts in share row exclusive mode;
  select * into t from public.transactions where id=bankid and user_id=u;
  if not found then raise exception 'Existing approved source bank movement required';end if;
  select * into bank from public.accounts where id=t."accountId" and user_id=u;
  expected_category:=case when mode='statement_credit' then 'Rewards Statement Credit' else 'Rewards Cash Deposit' end;
  if not found or nullif(trim(coalesce(bank.owner,'')),'') is not null or bank.currency<>a.fiat_currency or t.status<>'Approved' or coalesce(to_jsonb(t)->>'transferGroupId',to_jsonb(t)->>'transfer_group_id') is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=t.id) or t.date<>dt or t.category<>expected_category or (mode='statement_credit' and bank.type<>'Credit') or (mode='cash_deposit' and bank.type not in ('Checking','Savings','Cash')) or exists(select 1 from public.rewards_tx_links where financial_tx_id=bankid::text) or exists(select 1 from public.finova_reward_source_events where financial_tx_id=bankid) then raise exception 'Exact unlinked approved matching reward-only settlement required';end if;
  if a.reward_type='cash' then fiat:=qty;else
   if coalesce(p_req->>'settlement_amount','')!~'^[0-9]{1,14}([.][0-9]{1,2})?$' then raise exception 'Exact issuer monetary settlement required';end if;fiat:=(p_req->>'settlement_amount')::numeric;
  end if;
  if fiat<=0 or fiat*100<>trunc(fiat*100) or t.amount<>(case when op='reverse' then -fiat else fiat end) or (op='reverse' and (select x."accountId" from public.transactions x where x.id=orig.financial_tx_id) is distinct from t."accountId") or (op='reverse' and (select abs(x.amount) from public.transactions x where x.id=orig.financial_tx_id) is distinct from fiat) then raise exception 'Exact signed settlement amount and reversal account required';end if;
 elsif p_req->>'financial_tx_id' is not null then raise exception 'Unexpected bank movement';end if;
 if op in ('redeem','expire') then
  remaining:=qty;
  for l in select * from public.rewards_lots where user_id=u and account_id=p_account and quantity_remaining>0 and exists(select 1 from public.rewards_transactions earn where earn.id=earn_tx_id and earn.user_id=u and earn.account_id=p_account and earn.status='posted' and earn.effective_date<=dt) and ((op='redeem' and (expires_on is null or expires_on>=dt)) or (op='expire' and expires_on<dt)) order by expires_on nulls last,(select effective_date from public.rewards_transactions where id=earn_tx_id),created_at,id for update loop
   exit when remaining=0;take:=least(remaining,l.quantity_remaining);
   alloc:=alloc||jsonb_build_array(jsonb_build_object('lot_id',l.id,'quantity',take::text,'expires',l.expires_on));
   update public.rewards_lots set quantity_remaining=quantity_remaining-take where id=l.id;
   remaining:=remaining-take;
  end loop;
  if remaining<>0 then raise exception 'Insufficient eligible native source lots';end if;
  newqty:=a.current_balance-qty;
 elsif op='reverse' then
  for j in select value from jsonb_array_elements(orig.lot_allocations) loop
   select * into l from public.rewards_lots where id=(j->>'lot_id')::uuid and account_id=p_account and user_id=u for update;
   if not found or l.expires_on is distinct from (j->>'expires')::date or (l.expires_on is not null and l.expires_on<dt) then raise exception 'Historical lot expiry needs explicit source successor';end if;
   take:=(j->>'quantity')::numeric;
   if l.quantity_remaining+take>(select amount from public.rewards_transactions where id=l.earn_tx_id) then raise exception 'Restored quantity exceeds original source lot';end if;
   update public.rewards_lots set quantity_remaining=quantity_remaining+take where id=l.id;
  end loop;
  alloc:=orig.lot_allocations;newqty:=a.current_balance+qty;
 else newqty:=a.current_balance+qty;end if;
 insert into public.rewards_transactions(user_id,account_id,transaction_type,amount,fiat_equivalent,effective_date,expires_on,note,reason,idempotency_key,status) values(u,p_account,case when op='reverse' then 'adjust' else op end,qty,fiat,dt,case when op='earn' then ex else null end,ref,'Owner-attested exact provider occurrence','reward-source:'||p_id::text,'posted') returning id into rt;
 if op='earn' then insert into public.rewards_lots(user_id,account_id,earn_tx_id,quantity_remaining,expires_on) values(u,p_account,rt,qty,ex);end if;
 if bankid is not null then insert into public.rewards_tx_links(user_id,reward_tx_id,financial_tx_id,link_kind) values(u,rt,bankid::text,mode);end if;
 update public.rewards_accounts set current_balance=newqty,updated_at=clock_timestamp() where id=p_account and user_id=u;
 if newqty<>coalesce((select sum(quantity_remaining) from public.rewards_lots where user_id=u and account_id=p_account),0) then raise exception 'Native lot closure mismatch';end if;
 result:=jsonb_build_object('status','applied','quantity',newqty::text,'financial_posting',false,'source','owner_attested','settlement_amount',fiat::text);
 if bankid is not null then result:=result||jsonb_build_object('settlement_snapshot',jsonb_build_object('id',t.id,'account',bank.id,'date',t.date,'amount',t.amount::text,'category',t.category,'currency',bank.currency,'type',bank.type));end if;
 insert into public.finova_reward_source_events(id,user_id,account_id,operation,provider_reference,source_sha,source_ordinal,request,reward_tx_id,original_event_id,financial_tx_id,lot_allocations,result) values(p_id,u,p_account,op,ref,sha,ord,p_req,rt,origid,bankid,alloc,result);
 return result;
end$$;
revoke all on function public.finova_rewards_source_immutable(),public.create_my_source_reward_account(uuid,text,text,text),public.read_my_source_rewards(),public.apply_my_source_reward_event(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.create_my_source_reward_account(uuid,text,text,text),public.read_my_source_rewards(),public.apply_my_source_reward_event(uuid,uuid,jsonb) to authenticated;


-- 046 finova_unquoted_valuations
-- Isolated source-valued observations, not a purchase, asset recognition or cash
-- posting. Existing native Sukuk/provider/retirement ledgers remain separate.
create table public.finova_unquoted_mark_intake(id uuid primary key,user_id uuid not null references auth.users(id),kind text not null,subject_id uuid not null,intake_actor uuid not null references auth.users(id),manifest jsonb not null,subject_identity jsonb not null,digest text not null unique,created_at timestamptz not null default clock_timestamp(),check(user_id<>intake_actor));
create table public.finova_unquoted_marks(id uuid primary key,user_id uuid not null references auth.users(id),kind text not null check(kind in('holding','asset','sukuk')),subject_id uuid not null,subject_identity jsonb not null,as_of date not null,currency text not null check(currency in('SAR','USD')),amount numeric not null check(amount>=0),method text not null check(method in('provider_nav_total','provider_unit_nav','owner_appraisal','independent_appraisal','contract_carrying_observation','owner_observation')),source_reference text not null,authority text not null check(authority in('owner_reported','independently_reviewed')),source_sha text,source_ordinal text,review_id uuid unique references public.finova_unquoted_mark_intake(id),reviewer_id uuid references auth.users(id),fx_rate numeric,fx_as_of date,fx_reference text,fx_sha text,basis_in numeric,basis_out numeric,basis_as_of date,basis_sha text,units numeric,unit_nav numeric,explicit_zero boolean not null default false,created_at timestamptz not null default clock_timestamp(),check(amount>0 or explicit_zero),check((authority='owner_reported' and review_id is null and reviewer_id is null and basis_in is null and basis_out is null) or(authority='independently_reviewed' and review_id is not null and reviewer_id is not null)),check(fx_rate is null or(fx_rate>0 and fx_as_of=as_of and currency='USD')),check((units is null and unit_nav is null) or(units>0 and unit_nav>=0 and amount=units*unit_nav)));
create unique index finova_unquoted_mark_source_once on public.finova_unquoted_marks(user_id,source_sha,source_ordinal) where authority='independently_reviewed';
create table public.finova_unquoted_basis_members(user_id uuid not null references auth.users(id),document_sha text not null,ordinal text not null,kind text not null,subject_id uuid not null,source_row jsonb not null,first_mark_id uuid not null references public.finova_unquoted_marks(id),primary key(user_id,document_sha,ordinal));
create table public.finova_unquoted_mark_voids(mark_id uuid primary key references public.finova_unquoted_marks(id),user_id uuid not null references auth.users(id),replacement_id uuid references public.finova_unquoted_marks(id),actor_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 500),created_at timestamptz not null default clock_timestamp());
create table public.finova_retirement_manual_mark_voids(mark_id uuid primary key references public.retirement_provider_manual_marks(id),user_id uuid not null references auth.users(id),replacement_id uuid references public.retirement_provider_manual_marks(id) deferrable initially deferred,reason text not null check(length(trim(reason)) between 1 and 500),created_at timestamptz not null default clock_timestamp());
do $$declare t text;begin foreach t in array array['finova_unquoted_mark_intake','finova_unquoted_marks','finova_unquoted_mark_voids','finova_unquoted_basis_members','finova_retirement_manual_mark_voids'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_unquoted_valuation before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
-- Preserve the existing provider mark table/ids, allowing explicit same-source revision.
do $$declare c record;begin for c in select conname from pg_constraint where conrelid='public.retirement_provider_manual_marks'::regclass and contype='u' and pg_get_constraintdef(oid)='UNIQUE (plan_id, as_of, source_reference)' loop execute format('alter table public.retirement_provider_manual_marks drop constraint %I',c.conname);end loop;end$$;
create function public.finova_uval_owner() returns uuid language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();begin if not public.exception_owner(u) then raise exception 'Approved valuation owner required';end if;return u;end$$;
create function public.finova_uval_subject(u uuid,k text,i uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$declare r jsonb;p jsonb;a jsonb;curr text;begin
 if k='holding' then select to_jsonb(x) into r from public.holdings x where x.id=i and x.user_id=u;if not found or lower(coalesce(r->>'holding_type',r->>'holdingType',''))<>'manual_fund' then return null;end if;
 select to_jsonb(x) into p from public.investment_portfolios x where x.id=(r->>'portfolio_id')::uuid and x.user_id=u;if not found or coalesce(p->>'owner','')<>'' then return null;end if;
 select to_jsonb(x) into a from public.accounts x where x.id=(p->>'account_id')::uuid and x.user_id=u;if not found or coalesce(a->>'owner','')<>'' or exists(select 1 from public.account_shares where account_id=(a->>'id')::uuid) then return null;end if;
 curr:=p->>'currency';if curr not in('SAR','USD') or curr is null then return null;end if;return jsonb_build_object('kind',k,'id',i,'label',coalesce(nullif(r->>'name',''),r->>'symbol'),'currency',curr,'portfolio_id',p->>'id','symbol',r->>'symbol','units_observed_current',r->>'quantity','holding_type','manual_fund','account_id',a->>'id');
 elsif k='asset' then select to_jsonb(x) into r from public.assets x where x.id=i and x.user_id=u;if not found or coalesce(r->>'owner','')<>'' or r->>'type' not in('Property','Land','Vehicle','Jewelry','Artworks and collectibles','Islamic finance instruments','Household Goods','Electronics','Other') then return null;end if;
 -- Existing standalone Asset model stores SAR values (no currency field).
 if coalesce(r->>'currency','SAR')<>'SAR' then return null;end if;return jsonb_build_object('kind',k,'id',i,'label',r->>'name','currency','SAR','type',r->>'type','currency_basis','standalone_asset_sar_book_convention');
 elsif k='sukuk' then select to_jsonb(x) into r from public.sukuk_positions x where x.id=i and x.user_id=u;if not found then return null;end if;curr:=r->>'currency';if curr not in('SAR','USD') or curr is null then return null;end if;
 select to_jsonb(x) into a from public.accounts x where x.id=(r->>'investment_account_id')::uuid and x.user_id=u;if not found or coalesce(a->>'owner','')<>'' or exists(select 1 from public.account_shares where account_id=(a->>'id')::uuid) then return null;end if;
 return jsonb_build_object('kind',k,'id',i,'label',r->>'name','currency',curr,'account_id',a->>'id','principal_observed_current',r->>'outstanding_principal','status',r->>'status','method_note','manual observation is not verified principal or expected profit');
 elsif k='retirement' then select to_jsonb(x) into r from public.retirement_provider_plans x where x.id=i and x.user_id=u;if not found then return null;end if;return jsonb_build_object('kind',k,'id',i,'label',r->>'label','currency',r->>'currency','plan_kind',r->>'kind');
 else return null;end if;end$$;
create function public.finova_uval_decimal(s text) returns numeric language sql immutable strict set search_path='' as $$select case when s~'^\d{1,20}([.]\d{1,18})?$' then s::numeric else null end$$;
create function public.finova_uval_frac(x numeric,y numeric) returns jsonb language plpgsql immutable strict set search_path='' as $$declare xscale numeric:=('1'||repeat('0',scale(x)))::numeric;yscale numeric:=('1'||repeat('0',scale(y)))::numeric;n numeric:=x*xscale*yscale;d numeric:=y*yscale*xscale;g numeric;begin if y<=0 then return null;end if;g:=public.exact_numeric_gcd(abs(n),d);return jsonb_build_object('numerator',trim_scale(div(n,g))::text,'denominator',trim_scale(div(d,g))::text);end$$;
create function public.finova_uval_validate(subject jsonb,m jsonb,reviewed boolean) returns jsonb language plpgsql immutable set search_path='' as $$declare d date;amount numeric;units numeric;nav numeric;fx numeric;bi numeric;bo numeric;method text:=m->>'method';cur text:=subject->>'currency';r jsonb;seen text[]:='{}';in_sum numeric:=0;out_sum numeric:=0;amt numeric;begin
 d:=public.finova_threshold_date(m->>'as_of');amount:=public.finova_uval_decimal(m->>'amount');if subject is null or d is null or amount is null or m->>'currency' is distinct from cur or coalesce(method,'') not in('provider_nav_total','provider_unit_nav','owner_appraisal','independent_appraisal','contract_carrying_observation','owner_observation') or trim(coalesce(m->>'source_reference',''))='' or length(m->>'source_reference')>300 or amount=0 and m->'explicit_zero' is distinct from 'true'::jsonb then raise exception 'Exact dated native value, method, source and explicit zero confirmation required';end if;
 if method='provider_unit_nav' then units:=public.finova_uval_decimal(m->>'units');nav:=public.finova_uval_decimal(m->>'unit_nav');if subject->>'kind'<>'holding' or units is null or units<=0 or nav is null or units*nav<>amount or m->>'units_as_of' is distinct from m->>'as_of' then raise exception 'Source units and NAV must be exact at the same mark date';end if;
 elsif m->>'units' is not null or m->>'unit_nav' is not null then raise exception 'Units require dated NAV valuation';end if;
 if m->>'fx_rate' is not null then fx:=public.finova_uval_decimal(m->>'fx_rate');if cur<>'USD' or fx is null or fx<=0 or m->>'fx_as_of' is distinct from m->>'as_of' or trim(coalesce(m->>'fx_reference',''))='' or reviewed and coalesce(m->>'fx_sha','')!~'^[a-f0-9]{64}$' then raise exception 'Same-date explicit mark FX required';end if;end if;
 if m->'basis' is not null and m->'basis'<>'null'::jsonb then
  bi:=public.finova_uval_decimal(m->'basis'->>'external_in');bo:=public.finova_uval_decimal(m->'basis'->>'external_out');if not reviewed or bi is null or bo is null or bi<=bo or m->'basis'->>'cutoff' is distinct from m->>'as_of' or m->'basis'->>'currency' is distinct from cur or m->'basis'->'complete_flow_coverage' is distinct from 'true'::jsonb or m->'basis'->'zero_opening_verified' is distinct from 'true'::jsonb or public.finova_threshold_date(m->'basis'->>'coverage_start') is null or (m->'basis'->>'coverage_start')::date>d or coalesce(m->'basis'->>'source_sha','')!~'^[a-f0-9]{64}$' then raise exception 'Independent complete same-cutoff native capital required';end if;
  if jsonb_typeof(m->'basis'->'flow_rows') is distinct from 'array' or jsonb_array_length(m->'basis'->'flow_rows')<1 then raise exception 'Complete explicit native source flow rows required';end if;
  for r in select value from jsonb_array_elements(m->'basis'->'flow_rows') loop
   amt:=public.finova_uval_decimal(r->>'amount');if amt is null or amt<=0 or coalesce(r->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or r->>'ordinal'=any(seen) or r->>'currency' is distinct from cur or coalesce(r->>'direction','') not in('in','out') or public.finova_threshold_date(r->>'date') is null or (r->>'date')::date not between (m->'basis'->>'coverage_start')::date and d then raise exception 'Invalid native capital source member';end if;
   seen:=array_append(seen,r->>'ordinal');if r->>'direction'='in' then in_sum:=in_sum+amt;else out_sum:=out_sum+amt;end if;
  end loop;if in_sum<>bi or out_sum<>bo then raise exception 'Source capital flow conservation mismatch';end if;
 end if;
 if reviewed and (coalesce(m->>'source_sha','')!~'^[a-f0-9]{64}$' or coalesce(m->>'source_ordinal','')!~'^[1-9][0-9]{0,8}$') then raise exception 'Reviewed original document required';end if;
 return jsonb_build_object('as_of',d,'currency',cur,'amount',trim_scale(amount)::text,'method',method,'units',case when units is null then null else trim_scale(units)::text end,'unit_nav',case when nav is null then null else trim_scale(nav)::text end,'source_reference',trim(m->>'source_reference'),'explicit_zero',coalesce((m->>'explicit_zero')::boolean,false),'fx_rate',case when fx is null then null else trim_scale(fx)::text end,'fx_as_of',m->>'fx_as_of','fx_reference',m->>'fx_reference','fx_sha',m->>'fx_sha','basis_in',case when bi is null then null else trim_scale(bi)::text end,'basis_out',case when bo is null then null else trim_scale(bo)::text end,'basis_as_of',m->'basis'->>'cutoff','basis_sha',m->'basis'->>'source_sha','source_sha',m->>'source_sha','source_ordinal',m->>'source_ordinal');
end$$;
create function public.finova_uval_insert(u uuid,k text,i uuid,id_ uuid,sub jsonb,m jsonb,review_id_ uuid default null,reviewer uuid default null) returns jsonb language plpgsql security definer set search_path='' as $$declare v jsonb;prev public.finova_unquoted_marks%rowtype;auth_ text:=case when reviewer is null then 'owner_reported' else 'independently_reviewed' end;expected_id text:=m->>'expected_prior_id';f jsonb;b public.finova_unquoted_basis_members;begin
 v:=public.finova_uval_validate(sub,m,reviewer is not null);if (v->>'as_of')::date>(now() at time zone 'Asia/Riyadh')::date then raise exception 'Future value not permitted';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));if sub is distinct from public.finova_uval_subject(u,k,i) then raise exception 'Valuation subject changed';end if;
 select * into prev from public.finova_unquoted_marks x where x.user_id=u and x.kind=k and x.subject_id=i and x.authority=auth_ and not exists(select 1 from public.finova_unquoted_mark_voids z where z.mark_id=x.id) order by as_of desc,created_at desc,id desc limit 1;
 if exists(select 1 from public.finova_unquoted_marks where id=id_) then raise exception 'Observation already recorded; refresh history';end if;
 if expected_id is distinct from prev.id::text then raise exception 'Stale prior dated observation; refresh';end if;
 if prev.id is not null and (v->>'as_of')::date<prev.as_of then raise exception 'Backdated revision requires chronology review';end if;
 insert into public.finova_unquoted_marks(id,user_id,kind,subject_id,subject_identity,as_of,currency,amount,method,source_reference,authority,source_sha,source_ordinal,review_id,reviewer_id,fx_rate,fx_as_of,fx_reference,fx_sha,basis_in,basis_out,basis_as_of,basis_sha,units,unit_nav,explicit_zero)
 values(id_,u,k,i,sub,(v->>'as_of')::date,v->>'currency',(v->>'amount')::numeric,v->>'method',v->>'source_reference',auth_,case when reviewer is null then null else v->>'source_sha' end,case when reviewer is null then null else v->>'source_ordinal' end,review_id_,reviewer,(v->>'fx_rate')::numeric,(v->>'fx_as_of')::date,v->>'fx_reference',case when reviewer is null then null else v->>'fx_sha' end,(v->>'basis_in')::numeric,(v->>'basis_out')::numeric,(v->>'basis_as_of')::date,v->>'basis_sha',(v->>'units')::numeric,(v->>'unit_nav')::numeric,(v->>'explicit_zero')::boolean);
 if reviewer is not null and m->'basis' is not null and m->'basis'<>'null'::jsonb then
  for f in select value from jsonb_array_elements(m->'basis'->'flow_rows') loop
   select * into b from public.finova_unquoted_basis_members where user_id=u and document_sha=m->'basis'->>'source_sha' and ordinal=f->>'ordinal';
   if found then if b.kind<>k or b.subject_id<>i or b.source_row is distinct from f then raise exception 'Native capital source occurrence already belongs to another subject or changed';end if;
   else insert into public.finova_unquoted_basis_members values(u,m->'basis'->>'source_sha',f->>'ordinal',k,i,f,id_);end if;
  end loop;
 end if;
 if prev.id is not null and prev.as_of=(v->>'as_of')::date then insert into public.finova_unquoted_mark_voids(mark_id,user_id,replacement_id,actor_id,reason) values(prev.id,u,id_,coalesce(reviewer,u),'Explicit same-date revised observation');end if;
 return jsonb_build_object('status','dated_observation_saved','id',id_,'financial_posting',false,'recognized_asset',false,'aggregate_authority',false);end$$;
create function public.record_my_unquoted_valuation(p_id uuid,p_kind text,p_subject uuid,p_manifest jsonb) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_uval_owner();s jsonb;begin if p_kind not in('holding','asset','sukuk') or p_id is null then raise exception 'Existing unquoted subject required';end if;s:=public.finova_uval_subject(u,p_kind,p_subject);return public.finova_uval_insert(u,p_kind,p_subject,p_id,s,p_manifest);end$$;
create function public.reverse_my_unquoted_valuation(p_mark uuid,p_reason text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_uval_owner();r public.finova_unquoted_marks;begin perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.finova_unquoted_marks where id=p_mark and user_id=u and authority='owner_reported';if not found or exists(select 1 from public.finova_unquoted_mark_voids where mark_id=p_mark) or trim(coalesce(p_reason,''))='' then raise exception 'Active owner reported value and reason required; reviewed source needs independent supersession';end if;insert into public.finova_unquoted_mark_voids values(p_mark,u,null,u,trim(p_reason),clock_timestamp());return jsonb_build_object('status','observation_reversed','financial_posting',false,'recognized_asset',false);end$$;
-- Independent provider document + optional FX and capital-flow original documents.
create function public.finova_uval_docs(m jsonb,b bytea,fx bytea,capital bytea) returns boolean language sql immutable set search_path='' as $$select coalesce(octet_length(b) between 1 and 20000000 and encode(sha256(b),'hex')=m->>'source_sha' and(case when m->>'fx_rate' is null then fx is null else octet_length(fx) between 1 and 20000000 and encode(sha256(fx),'hex')=m->>'fx_sha' and m->>'fx_sha'<>m->>'source_sha' end) and(case when m->'basis' is null or m->'basis'='null'::jsonb then capital is null else octet_length(capital) between 1 and 20000000 and encode(sha256(capital),'hex')=m->'basis'->>'source_sha' and m->'basis'->>'source_sha'<>m->>'source_sha' end),false)$$;
create function public.retain_unquoted_valuation_source(p_id uuid,p_owner uuid,p_kind text,p_subject uuid,p_manifest jsonb,p_doc bytea,p_fx bytea,p_basis bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;v jsonb;d text;begin if p_id is null or actor is null or actor=p_owner or p_kind not in('holding','asset','sukuk') or not public.finova_uval_docs(p_manifest,p_doc,p_fx,p_basis) then raise exception 'Independent original valuation documents required';end if;s:=public.finova_uval_subject(p_owner,p_kind,p_subject);v:=public.finova_uval_validate(s,p_manifest,true);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_kind,p_subject,p_manifest,s,v)::text,'UTF8')),'hex');insert into public.finova_unquoted_mark_intake values(p_id,p_owner,p_kind,p_subject,actor,p_manifest,s,d,clock_timestamp());return d;end$$;
create function public.confirm_unquoted_valuation_source(p_id uuid,p_digest text,p_manifest jsonb,p_doc bytea,p_fx bytea,p_basis bytea) returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();x public.finova_unquoted_mark_intake;v jsonb;s jsonb;begin select * into x from public.finova_unquoted_mark_intake where id=p_id;if not found or actor is null or actor in(x.user_id,x.intake_actor) or not public.exception_owner(actor) or x.digest is distinct from p_digest or x.manifest is distinct from p_manifest or not public.finova_uval_docs(p_manifest,p_doc,p_fx,p_basis) then raise exception 'Independent same original valuation document review required';end if;s:=public.finova_uval_subject(x.user_id,x.kind,x.subject_id);if s is distinct from x.subject_identity then raise exception 'Reviewed valuation subject changed';end if;v:=public.finova_uval_validate(s,p_manifest,true);if encode(sha256(convert_to(jsonb_build_array(x.user_id,x.kind,x.subject_id,p_manifest,s,v)::text,'UTF8')),'hex')<>x.digest then raise exception 'Reviewed valuation digest differs';end if;return public.finova_uval_insert(x.user_id,x.kind,x.subject_id,x.id,s,p_manifest,x.id,actor);end$$;
-- Retirement manual marks already have a native immutable table; reuse, only
-- introduce revision/reversal references (no duplicate valuation storage).
create or replace function public.retirement_provider_manual_mark(p_id uuid,p_plan uuid,p_as_of date,p_value text,p_source text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_uval_owner();n bigint;r public.retirement_provider_manual_marks%rowtype;begin
 if not exists(select 1 from public.retirement_provider_plans where id=p_plan and user_id=u) or p_value!~'^\d{1,15}[.]\d{2}$' or p_as_of is null or p_as_of>timezone('Asia/Riyadh',now())::date or trim(coalesce(p_source,''))='' then raise exception 'Exact dated owner observation required';end if;n:=(p_value::numeric*100)::bigint;perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 if exists(select 1 from public.retirement_provider_manual_marks x where x.plan_id=p_plan and x.user_id=u and x.as_of>=p_as_of and x.id<>p_id and not exists(select 1 from public.finova_retirement_manual_mark_voids z where z.mark_id=x.id)) then raise exception 'Dated retirement revision required; use valuation history';end if;
 insert into public.retirement_provider_manual_marks(id,plan_id,user_id,as_of,amount_minor,source_reference) values(p_id,p_plan,u,p_as_of,n,trim(p_source)) on conflict(id) do nothing;select * into r from public.retirement_provider_manual_marks where id=p_id and user_id=u;
 if not found or r.plan_id<>p_plan or r.as_of<>p_as_of or r.amount_minor<>n or r.source_reference<>trim(p_source) then raise exception 'Manual valuation identity conflict';end if;return jsonb_build_object('status','owner_reported_dated_value','financial_posting',false,'recognized_asset',false,'roi_authority',false);end$$;
create function public.revise_my_retirement_manual_mark(p_id uuid,p_plan uuid,p_prior uuid,p_date date,p_value text,p_source text,p_explicit_zero boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_uval_owner();r public.retirement_provider_manual_marks;v jsonb;begin perform pg_advisory_xact_lock(hashtextextended(u::text,0));if public.finova_uval_decimal(p_value)=0 and not coalesce(p_explicit_zero,false) then raise exception 'Explicit zero valuation required';end if;select * into r from public.retirement_provider_manual_marks where user_id=u and plan_id=p_plan and not exists(select 1 from public.finova_retirement_manual_mark_voids z where z.mark_id=retirement_provider_manual_marks.id) order by as_of desc,recorded_at desc,id desc limit 1;if r.id is distinct from p_prior then raise exception 'Stale retirement valuation';end if;
 if r.id is not null and p_date<r.as_of then raise exception 'Backdated revision held';end if;
 if r.id is not null and p_date=r.as_of then insert into public.finova_retirement_manual_mark_voids(mark_id,user_id,replacement_id,reason) values(r.id,u,p_id,'Explicit same-date revised retirement observation');end if;
 v:=public.retirement_provider_manual_mark(p_id,p_plan,p_date,p_value,p_source);
 -- Immutable void links prior and replacement; original mark is never deleted.
 return v;end$$;
create function public.reverse_my_retirement_manual_mark(p_mark uuid,p_reason text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_uval_owner();begin perform pg_advisory_xact_lock(hashtextextended(u::text,0));if not exists(select 1 from public.retirement_provider_manual_marks where id=p_mark and user_id=u) or exists(select 1 from public.finova_retirement_manual_mark_voids where mark_id=p_mark) or trim(coalesce(p_reason,''))='' then raise exception 'Active owner retirement value and reason required';end if;insert into public.finova_retirement_manual_mark_voids(mark_id,user_id,reason) values(p_mark,u,trim(p_reason));return jsonb_build_object('status','observation_reversed','financial_posting',false);end$$;
create function public.finova_uval_public_mark(r public.finova_unquoted_marks,sub jsonb) returns jsonb language plpgsql stable set search_path='' as $$declare gain numeric;netcap numeric;today date:=(now() at time zone 'Asia/Riyadh')::date;fresh boolean:=r.as_of=today and r.subject_identity=sub;begin if r.basis_in is not null and r.basis_out is not null and r.basis_as_of=r.as_of then netcap:=r.basis_in-r.basis_out;if netcap>0 then gain:=r.amount-netcap;end if;end if;
 return jsonb_build_object('id',r.id,'as_of',r.as_of,'currency',r.currency,'amount',trim_scale(r.amount)::text,'method',r.method,'source_reference',r.source_reference,'authority',r.authority,'date_status',case when fresh then 'same_date_observation' else 'dated_not_current' end,'current_verified_amount',case when fresh and r.authority='independently_reviewed' then trim_scale(r.amount)::text else null end,'sar_value',case when r.currency='SAR' then trim_scale(r.amount)::text when r.fx_rate is not null and r.fx_as_of=r.as_of then trim_scale(r.amount*r.fx_rate)::text else null end,'fx_rate',case when r.fx_rate is null then null else trim_scale(r.fx_rate)::text end,'fx_as_of',r.fx_as_of,'fx_reference',r.fx_reference,'units',case when r.units is null then null else trim_scale(r.units)::text end,'unit_nav',case when r.unit_nav is null then null else trim_scale(r.unit_nav)::text end,'native_gain',case when gain is null then null else trim_scale(gain)::text end,'native_net_capital',case when netcap is null then null else trim_scale(netcap)::text end,'native_roi_percent',case when gain is null then null else public.finova_uval_frac(gain*100,netcap) end,'roi_scope',case when gain is null then 'held_no_complete_same_cutoff_capital' else 'reviewed_dated_native_only' end,'aggregate_authority',false,'financial_posting',false);
end$$;
create function public.read_my_unquoted_valuations() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_uval_owner();k text;i uuid;s jsonb;outv jsonb:='[]';manual jsonb;official jsonb;history jsonb;rec record;cur record;begin
 for rec in select 'holding' k,id from public.holdings where user_id=u union all select 'asset',id from public.assets where user_id=u union all select 'sukuk',id from public.sukuk_positions where user_id=u union all select 'retirement',id from public.retirement_provider_plans where user_id=u loop
  k:=rec.k;i:=rec.id;s:=public.finova_uval_subject(u,k,i);if s is null then continue;end if;manual:=null;official:=null;history:='[]';
  if k='retirement' then
   select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'as_of',m.as_of,'amount',trim_scale(m.amount_minor::numeric/100)::text,'authority','owner_reported','method','owner_observation','source_reference',m.source_reference,'voided',v.mark_id is not null,'void_reason',v.reason,'replacement_id',v.replacement_id) order by m.as_of desc,m.recorded_at desc,m.id desc),'[]') into history from public.retirement_provider_manual_marks m left join public.finova_retirement_manual_mark_voids v on v.mark_id=m.id where m.user_id=u and m.plan_id=i;
   select value into manual from jsonb_array_elements(history) where (value->>'voided')::boolean=false limit 1;
   -- Official retirement source remains in the pre-existing provider reader.
   outv:=outv||jsonb_build_array(s||jsonb_build_object('manual',manual,'reviewed',null,'history',history,'current_verified_amount',null,'native_provider_authority','existing_retirement_provider_panel','aggregate_authority',false));continue;
  end if;
  select public.finova_uval_public_mark(x,s) into manual from public.finova_unquoted_marks x where x.user_id=u and x.kind=k and x.subject_id=i and x.authority='owner_reported' and not exists(select 1 from public.finova_unquoted_mark_voids v where v.mark_id=x.id) order by as_of desc,created_at desc,id desc limit 1;
  select public.finova_uval_public_mark(x,s) into official from public.finova_unquoted_marks x where x.user_id=u and x.kind=k and x.subject_id=i and x.authority='independently_reviewed' and not exists(select 1 from public.finova_unquoted_mark_voids v where v.mark_id=x.id) order by as_of desc,created_at desc,id desc limit 1;
  select coalesce(jsonb_agg(public.finova_uval_public_mark(x,s)||jsonb_build_object('voided',v.mark_id is not null,'void_reason',v.reason,'replacement_id',v.replacement_id) order by x.as_of desc,x.created_at desc,x.id desc),'[]') into history from public.finova_unquoted_marks x left join public.finova_unquoted_mark_voids v on v.mark_id=x.id where x.user_id=u and x.kind=k and x.subject_id=i;
  outv:=outv||jsonb_build_array(s||jsonb_build_object('manual',manual,'reviewed',official,'history',history,'current_verified_amount',official->>'current_verified_amount','native_provider_authority',case when k='sukuk' then 'existing_source_wallet_carrying_not_fair_value' when k='holding' then 'existing_provider_dated_mark_separate' else 'standalone_asset_observation_only' end,'aggregate_authority',false));
 end loop;return outv;end$$;
revoke all on function public.finova_uval_owner(),public.finova_uval_subject(uuid,text,uuid),public.finova_uval_decimal(text),public.finova_uval_frac(numeric,numeric),public.finova_uval_validate(jsonb,jsonb,boolean),public.finova_uval_insert(uuid,text,uuid,uuid,jsonb,jsonb,uuid,uuid),public.finova_uval_docs(jsonb,bytea,bytea,bytea),public.finova_uval_public_mark(public.finova_unquoted_marks,jsonb),public.record_my_unquoted_valuation(uuid,text,uuid,jsonb),public.reverse_my_unquoted_valuation(uuid,text),public.retain_unquoted_valuation_source(uuid,uuid,text,uuid,jsonb,bytea,bytea,bytea),public.confirm_unquoted_valuation_source(uuid,text,jsonb,bytea,bytea,bytea),public.revise_my_retirement_manual_mark(uuid,uuid,uuid,date,text,text,boolean),public.reverse_my_retirement_manual_mark(uuid,text),public.read_my_unquoted_valuations() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.record_my_unquoted_valuation(uuid,text,uuid,jsonb),public.reverse_my_unquoted_valuation(uuid,text),public.revise_my_retirement_manual_mark(uuid,uuid,uuid,date,text,text,boolean),public.reverse_my_retirement_manual_mark(uuid,text),public.read_my_unquoted_valuations() to authenticated;
grant execute on function public.retain_unquoted_valuation_source(uuid,uuid,text,uuid,jsonb,bytea,bytea,bytea) to finova_source_custodian;
grant execute on function public.confirm_unquoted_valuation_source(uuid,text,jsonb,bytea,bytea,bytea) to finova_source_reviewer;
create or replace function public.read_my_retirement_provider_plans() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();p record;s record;mk public.retirement_provider_events%rowtype;manual public.retirement_provider_manual_marks%rowtype;out jsonb:='[]';rows jsonb;paid bigint;credited bigint;fees bigint;principal bigint;protection bigint;pfees bigint;refunds bigint;withdrawals bigint;dividends bigint;reinvented bigint;unallocated bigint;credit_unallocated bigint;netcapital bigint;gain bigint;roi boolean;cut date;start_ date;declared jsonb;actual jsonb;pc bigint;pr bigint;w bigint;begin
 if not public.exception_owner(u) then return out;end if;
 for p in select * from public.retirement_provider_plans where user_id=u order by label,id loop
  select * into s from public.retirement_provider_schedules x where x.plan_id=p.id and x.user_id=u and x.effective_month<=date_trunc('month',timezone('Asia/Riyadh',now()))::date order by effective_month desc,created_at desc,id desc limit 1;
  select coalesce(sum(amount_minor)filter(where kind='payment'),0),coalesce(sum(amount_minor)filter(where kind='provider_credit'),0),coalesce(sum(amount_minor)filter(where kind='bank_fee'),0),coalesce(sum(amount_minor)filter(where kind='allocation_principal'),0),coalesce(sum(amount_minor)filter(where kind='allocation_protection'),0),coalesce(sum(amount_minor)filter(where kind='allocation_provider_fee'),0),coalesce(sum(amount_minor)filter(where kind='allocation_refund'),0),coalesce(sum(amount_minor)filter(where kind='external_withdrawal'),0),coalesce(sum(amount_minor)filter(where kind='reinvested_distribution'),0),coalesce(sum((payload->>'purchase_minor')::bigint)filter(where kind='reinvested_distribution'),0)
  into paid,credited,fees,principal,protection,pfees,refunds,withdrawals,dividends,reinvented from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id);
  unallocated:=paid-principal-protection-pfees;credit_unallocated:=credited-refunds-withdrawals;
  select * into mk from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.kind='provider_mark' and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id) order by source_date desc,observed_date desc,id desc limit 1;
  select * into manual from public.retirement_provider_manual_marks m where m.plan_id=p.id and m.user_id=u and not exists(select 1 from public.finova_retirement_manual_mark_voids z where z.mark_id=m.id) order by as_of desc,recorded_at desc,id desc limit 1;
  roi:=false;gain:=null;netcapital:=null;
  if mk.id is not null and mk.payload->>'complete_flow_coverage'='true' then
   cut:=mk.source_date;start_:=(mk.payload->>'coverage_start')::date;
   select coalesce(jsonb_agg(id::text order by id::text),'[]') into actual from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.kind<>'provider_mark' and (e.source_date<=cut or (e.source_date is null and e.observed_date<=cut)) and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id);
   select coalesce(jsonb_agg(value order by value),'[]') into declared from jsonb_array_elements_text(mk.payload->'covered_event_ids');
   roi:=actual=declared and not exists(select 1 from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.kind<>'provider_mark' and (e.source_date<start_ or (e.source_date is null and e.observed_date<=cut)) and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id));
   if roi then
    roi:=not exists(select 1 from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.kind in('payment','provider_credit') and e.source_date between start_ and cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id) and e.amount_minor<>coalesce((select sum(x.amount_minor) from public.retirement_provider_events x where x.cash_ref=e.id and x.kind in('allocation_principal','allocation_protection','allocation_provider_fee','allocation_refund','external_withdrawal') and x.source_date<=cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=x.id)),0));
   end if;
   if roi then select coalesce(sum(amount_minor)filter(where kind='allocation_principal'),0),coalesce(sum(amount_minor)filter(where kind='allocation_refund'),0),coalesce(sum(amount_minor)filter(where kind='external_withdrawal'),0) into pc,pr,w from public.retirement_provider_events e where e.plan_id=p.id and e.user_id=u and e.source_date between start_ and cut and not exists(select 1 from public.retirement_provider_event_voids v where v.id=e.id);netcapital:=pc-pr-w;gain:=mk.amount_minor-netcapital;roi:=netcapital>0;if not roi then netcapital:=null;gain:=null;end if;end if;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'kind',e.kind,'document_sha',e.document_sha,'ordinal',e.ordinal,'source_date',e.source_date,'observed_date',e.observed_date,'amount_minor',e.amount_minor::text,'cash_ref',e.cash_ref,'reverses',e.reverses,'voided',v.id is not null,'source_label',e.payload->>'source_label','account_source',e.payload->>'account_source','units',e.payload->>'units','reported_unit_price',e.payload->>'reported_unit_price','purchase_minor',e.payload->>'purchase_minor','fee_minor',e.payload->>'fee_minor','retained_cash_minor',e.payload->>'retained_cash_minor','order_ref',e.payload->>'order_ref','distribution_period',e.payload->>'distribution_period','display_price_product',case when e.kind='reinvested_distribution' then trim_scale((e.payload->>'units')::numeric*(e.payload->>'reported_unit_price')::numeric)::text else null end,'display_price_residual',case when e.kind='reinvested_distribution' then trim_scale((e.payload->>'purchase_minor')::numeric/100-(e.payload->>'units')::numeric*(e.payload->>'reported_unit_price')::numeric)::text else null end) order by e.source_date nulls last,e.observed_date,e.id),'[]') into rows from public.retirement_provider_events e left join public.retirement_provider_event_voids v on v.id=e.id where e.plan_id=p.id and e.user_id=u;
  out:=out||jsonb_build_array(jsonb_build_object('plan_id',p.id,'label',p.label,'kind',p.kind,'currency',p.currency,'schedule',case when s.id is not null then jsonb_build_object('payments_per_month',s.payments_per_month,'payment_minor',s.payment_minor::text,'monthly_expected_minor',(s.payments_per_month*s.payment_minor)::text,'effective_month',s.effective_month,'paid_due_assumed',false,'owner_note',s.owner_note) else null end,'observed_payment_minor',paid::text,'observed_credit_minor',credited::text,'bank_fee_minor',fees::text,'observed_net_payment_minor',(paid-credited)::text,'observed_net_outlay_with_bank_fees_minor',(paid-credited+fees)::text,'allocated_principal_minor',principal::text,'allocated_refund_minor',refunds::text,'allocated_protection_minor',protection::text,'allocated_provider_fee_minor',pfees::text,'allocated_external_withdrawal_minor',withdrawals::text,'payment_allocation_pending_minor',unallocated::text,'credit_allocation_pending_minor',credit_unallocated::text,'provider_invested_principal_minor',case when unallocated=0 and credit_unallocated=0 and paid>0 then (principal-refunds)::text else null end,'reinvested_distribution_minor',dividends::text,'reinvested_purchase_minor',reinvented::text,'reinvest_external_capital_minor','0','official_mark',case when mk.id is null then null else jsonb_build_object('as_of',mk.source_date,'minor',mk.amount_minor::text,'status','reviewed_provider_dated_observation','complete_flow_coverage',roi) end,'manual_mark',case when manual.id is null then null else jsonb_build_object('as_of',manual.as_of,'minor',manual.amount_minor::text,'status','owner_reported_dated_observation','source_reference',manual.source_reference,'roi_authority',false) end,'roi_status',case when roi then 'verified_dated_native_plan' else 'held_missing_provider_flow_or_mark' end,'roi_gain_minor',gain::text,'roi_net_capital_minor',netcapital::text,'roi_as_of',case when roi then cut else null end,'events',rows,'financial_posting',false,'recognized_asset',false,'global_aggregation_authority',false));
 end loop;return out;
end$$;


-- 047 finova_verified_market_alert_receipts
-- Test-only: owner-attested direct provider observations, not independently signed exchange data.
-- No financial posting, scheduler activation or external delivery.
create table public.finova_verified_price_alert_receipts(
 alert_id text primary key,user_id uuid not null references auth.users(id),
 symbol text not null,currency text not null check(currency='USD'),provider text not null check(provider='finnhub'),
 session text not null check(session in('regular','pre-market','post-market')),
 prior_price numeric not null,price numeric not null,target numeric not null,
 prior_source_at timestamptz not null,prior_observed_at timestamptz not null,source_at timestamptz not null,observed_at timestamptz not null,
 created_at timestamptz not null default clock_timestamp()
);
alter table public.finova_verified_price_alert_receipts enable row level security;
revoke all on public.finova_verified_price_alert_receipts from public,anon,authenticated,service_role;
create function public.finova_verified_price_receipt_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Immutable quote alert receipt';end$$;
create trigger immutable_price_receipt before update or delete on public.finova_verified_price_alert_receipts for each row execute function public.finova_verified_price_receipt_immutable();
create function public.confirm_my_verified_price_alert(p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a public.price_alerts%rowtype;prior numeric;curr numeric;target_ numeric;pt timestamptz;pot timestamptz;ct timestamptz;ot timestamptz;n timestamptz:=clock_timestamp();sess text;id_ text;begin
 if not public.finova_job_owner(u) then raise exception 'Owner-only quote alert receipt';end if;
 if jsonb_typeof(p) is distinct from 'object' or p->>'currency' is distinct from 'USD' or p->>'provider' is distinct from 'finnhub' or p->>'exchange' is distinct from 'US' then raise exception 'Native source evidence required';end if;
 id_:=p->>'alert_id';sess:=p->>'session';if id_ is null or sess is null or sess not in('regular','pre-market','post-market') or coalesce(p->>'symbol','')!~'^[A-Z][A-Z0-9]{0,4}([.-][A-Z])?$' then raise exception 'Source identity';end if;
 if coalesce(p->>'prior_price','')!~'^[0-9]{1,15}([.][0-9]{1,12})?$' or coalesce(p->>'price','')!~'^[0-9]{1,15}([.][0-9]{1,12})?$' or coalesce(p->>'target','')!~'^[0-9]{1,15}([.][0-9]{1,12})?$' then raise exception 'Exact native values required';end if;
 prior:=(p->>'prior_price')::numeric;curr:=(p->>'price')::numeric;target_:=(p->>'target')::numeric;
 pt:=(p->>'prior_source_at')::timestamptz;pot:=(p->>'prior_observed_at')::timestamptz;ct:=(p->>'source_at')::timestamptz;ot:=(p->>'observed_at')::timestamptz;
 if pt is null or pot is null or pt>pot or pot>=ot or pot-pt>interval '2 minutes' or ct is null or ot is null or pt>=ct or ct>ot or ot>n or n-ot>interval '2 minutes' or ot-ct>interval '2 minutes' or ct-pt>interval '15 minutes' or (pt at time zone 'America/New_York')::date<>(ct at time zone 'America/New_York')::date or (ct at time zone 'America/New_York')::date<>(ot at time zone 'America/New_York')::date then raise exception 'Stale or unordered source observations';end if;
 if prior<=0 or curr<=0 or target_<=0 or not ((prior<target_ and curr>=target_) or (prior>target_ and curr<=target_)) then raise exception 'No genuine crossing';end if;
 select * into a from public.price_alerts where id::text=id_ and user_id=u for update;
 if not found or a.currency is distinct from 'USD' or a.symbol is distinct from p->>'symbol' or a.target_price is distinct from target_ then raise exception 'Alert preimage changed';end if;
 if exists(select 1 from public.finova_verified_price_alert_receipts x where x.alert_id=id_ and x.user_id=u) then return jsonb_build_object('status','duplicate');end if;
 if a.status::text<>'active' then raise exception 'Inactive or legacy alert without receipt';end if;
 insert into public.finova_verified_price_alert_receipts(alert_id,user_id,symbol,currency,provider,session,prior_price,price,target,prior_source_at,prior_observed_at,source_at,observed_at) values(id_,u,a.symbol,'USD','finnhub',sess,prior,curr,target_,pt,pot,ct,ot);
 update public.price_alerts set status='triggered' where id=a.id and user_id=u and status='active';if not found then raise exception 'Alert CAS failed';end if;
 return jsonb_build_object('status','recorded');
end$$;
create function public.read_my_verified_price_alert_receipts() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();result jsonb;begin
 if not public.finova_job_owner(u) then raise exception 'Owner-only quote alerts';end if;
 select coalesce(jsonb_agg(jsonb_build_object('alert_id',r.alert_id,'symbol',r.symbol,'currency',r.currency,'provider',r.provider,'session',r.session,'prior_price',r.prior_price::text,'price',r.price::text,'target',r.target::text,'source_at',r.source_at,'observed_at',r.observed_at,'financial_posting',false,'external_delivery',false) order by r.created_at desc),'[]') into result from public.finova_verified_price_alert_receipts r where r.user_id=u;
 return result;
end$$;
revoke all on function public.confirm_my_verified_price_alert(jsonb),public.read_my_verified_price_alert_receipts(),public.finova_verified_price_receipt_immutable() from public,anon,authenticated,service_role;
grant execute on function public.confirm_my_verified_price_alert(jsonb),public.read_my_verified_price_alert_receipts() to authenticated;


-- 048 recovered_archived_own_account_transfer
-- TEST-ONLY additive archive authority. This is a historical peer relationship, not an active account.
create table public.recovered_archived_own_account_relationships(review_id uuid primary key references public.recovered_bank_scope_commits(review_id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),peer_hash text not null check(peer_hash~'^[a-f0-9]{64}$'),peer_mask text not null check(peer_mask~'^[0-9]{4}$'),closure_date date check(closure_date is null),observed_in numeric not null check(observed_in>0),observed_out numeric not null check(observed_out>0),source_count integer not null,owner_confirmed_date date not null,created_at timestamptz not null default now(),unique(user_id,peer_hash));
alter table public.recovered_archived_own_account_relationships enable row level security;
revoke all on public.recovered_archived_own_account_relationships from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_archived_own_account_relationship before update or delete on public.recovered_archived_own_account_relationships for each row execute function public.reject_recovered_bank_scope_mutation();

create or replace function public.recovered_bank_scope_validate(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;m text:=p->>'mode';s jsonb;v numeric;running numeric;ending numeric;d date;prior_d date;uid uuid;rowv public.transactions%rowtype;acct public.accounts%rowtype;bankv public.transactions%rowtype;legacy uuid[];ids uuid[]:='{}';hashes text[]:='{}';i integer:=0;owner_rows int:=0;legacy_total numeric:=0;n int;src text;
begin
 if u is null or a is null or jsonb_typeof(p) is distinct from 'object' or p-array['mode','account_id','account_name','source_identity_hash','issuer_sha256','owner_attestation_sha256','opening','closing','issuer_cutoff','owner_cutoff','rows','legacy_ids','reciprocal_bank_id','archived_peer_hash','archived_peer_mask']<>'{}'::jsonb or m not in('new_issuer_checking','existing_issuer_owner_suffix','single_owner_deposit_quarantine','confirmed_missing_bonus','confirmed_external_outlay','source_identity_observation','confirmed_archived_own_transfer') or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'issuer_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'opening','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(p->>'closing','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(p->>'issuer_cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 200 or jsonb_typeof(p->'legacy_ids') is distinct from 'array' or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Exact owner source scope required';end if;
 if m in('existing_issuer_owner_suffix','single_owner_deposit_quarantine','confirmed_missing_bonus','confirmed_external_outlay','confirmed_archived_own_transfer') and (coalesce(p->>'owner_attestation_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_cutoff','')!~'^\d{4}-\d{2}-\d{2}$') then raise exception 'Independent owner interval or explicit fact required';end if;
 if m in('new_issuer_checking','source_identity_observation') and (p->>'owner_attestation_sha256' is not null or p->>'owner_cutoff' is not null) then raise exception 'No invented owner attestation';end if;
 if m='confirmed_archived_own_transfer' and exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','archived own-account transfer'))) then raise exception 'Shared all-category archival source requires separate review';end if;
 if m='confirmed_archived_own_transfer' and (coalesce(p->>'archived_peer_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'archived_peer_mask','')!~'^[0-9]{4}$' or exists(select 1 from public.recovered_archived_own_account_relationships where user_id=u and peer_hash=p->>'archived_peer_hash')) then raise exception 'Distinct independently confirmed closed peer account required';end if;
 if m<>'confirmed_archived_own_transfer' and (p->>'archived_peer_hash' is not null or p->>'archived_peer_mask' is not null) then raise exception 'Unexpected archived peer metadata';end if;
 if exists(select 1 from public.recovered_bank_scope_commits where source_identity_hash=p->>'source_identity_hash') then raise exception 'Source scope already committed';end if;
 select coalesce(array_agg(value::uuid),'{}'::uuid[]) into legacy from jsonb_array_elements_text(p->'legacy_ids');
 if cardinality(legacy)<>(select count(distinct x) from unnest(legacy)x) then raise exception 'Repeated original row';end if;
 select * into acct from public.accounts where id=a and user_id=u;
 if m='new_issuer_checking' then
  if found or exists(select 1 from public.accounts where user_id=u and lower(trim(name))=lower(trim(p->>'account_name'))) or cardinality(legacy)<>0 or length(trim(coalesce(p->>'account_name','')))<2 then raise exception 'Existing account identity or legacy rows prevent new checking';end if;
 else
  if not found or acct.type<>'Checking' or acct.currency<>'SAR' or coalesce(trim(acct.owner),'')<>'' or acct.balance<>(p->>'closing')::numeric or acct.name is distinct from p->>'account_name' then raise exception 'Existing owned account current anchor differs';end if;
  if m in('existing_issuer_owner_suffix','single_owner_deposit_quarantine') and exists(select 1 from public.account_shares where account_id=a) then raise exception 'Shared source economic reconstruction held';end if;
  if m in('confirmed_missing_bonus','confirmed_external_outlay','source_identity_observation','confirmed_archived_own_transfer') and exists(select 1 from public.account_shares where account_id=a and (owner_user_id<>u or show_balance is distinct from false)) then raise exception 'Unexpected source audience';end if;
 end if;
 if m='existing_issuer_owner_suffix' and (cardinality(legacy)<>1 or (select count(*) from public.transactions where "accountId"=a)<>1) then raise exception 'Exact sole existing source account history required';end if;
 if m='single_owner_deposit_quarantine' and (cardinality(legacy)<>2 or (select count(*) from public.transactions where "accountId"=a)<>3 or jsonb_array_length(p->'rows')<>1 or (p->>'opening')::numeric<>0) then raise exception 'Exact sole owner deposit and two unsupported original records required';end if;
 if m in('confirmed_missing_bonus','confirmed_external_outlay','source_identity_observation','confirmed_archived_own_transfer') and cardinality(legacy)<>0 then raise exception 'No unrelated original disposition permitted';end if;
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
  if m='confirmed_archived_own_transfer' and (src<>'issuer' or s->>'kind' not in('owner_confirmed_archived_own_transfer_to','owner_confirmed_archived_own_transfer_from') or ((v<0) is distinct from (s->>'kind'='owner_confirmed_archived_own_transfer_to')) or (s->>'existing')::boolean or exists(select 1 from public.transactions where user_id=u and "accountId"=a and date=d and amount=v) or not exists(select 1 from public.reconciliation_adjustments where user_id=u and entity_id=a and entity_type='account' and status='applied' and mechanism='reconcile_balance' and effective_date>d and actual_value=ending and reversed_by_adjustment_id is null)) then raise exception 'Exact unbooked owner-confirmed archived transfer and current anchor required';end if;
 if m='confirmed_external_outlay' and (src<>'issuer' or v>=0 or s->>'kind'<>'owner_confirmed_third_party_outlay_receipt_unlinked' or exists(select 1 from public.transactions where user_id=u and amount=v and abs(date-d)<=3) or not exists(select 1 from public.reconciliation_adjustments where user_id=u and entity_id=a and entity_type='account' and status='applied' and mechanism='reconcile_balance' and effective_date>d and actual_value=ending and reversed_by_adjustment_id is null)) then raise exception 'Exact unique confirmed third-party source debit required; reimbursement remains unlinked';end if;

 end loop;
 if m in('new_issuer_checking','existing_issuer_owner_suffix','single_owner_deposit_quarantine') and running<>ending then raise exception 'Source closing balance differs';end if;
 if m in('new_issuer_checking','source_identity_observation','confirmed_missing_bonus','confirmed_external_outlay','confirmed_archived_own_transfer') and owner_rows<>0 then raise exception 'Unexpected owner source row';end if;
 if m in('existing_issuer_owner_suffix','single_owner_deposit_quarantine') and owner_rows<>1 then raise exception 'Exact owner-attested source interval required';end if;
 if m='existing_issuer_owner_suffix' and not exists(select 1 from public.transactions where id=legacy[1] and amount in(select (x->>'amount')::numeric from jsonb_array_elements(p->'rows')x where x->>'kind'='external_reimbursement' and x->>'basis'='issuer')) then raise exception 'Legacy receipt amount must match source reimbursement';end if;
 if m='confirmed_archived_own_transfer' and (not exists(select 1 from jsonb_array_elements(p->'rows')x where (x->>'amount')::numeric<0) or not exists(select 1 from jsonb_array_elements(p->'rows')x where (x->>'amount')::numeric>0)) then raise exception 'Archived observed source requires both transfer directions';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;

create or replace function public.apply_recovered_bank_scope(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_bank_scope_reviews%rowtype;a uuid;m text;before_s jsonb;after_s jsonb;s jsonb;idv uuid;oldrow jsonb;rowv public.transactions%rowtype;changed_ids uuid[]:='{}';n int;amountv numeric;expected int;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner Admin required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_bank_scope_commits,public.recovered_bank_scope_rows,public.recovered_bank_scope_legacy,public.recovered_bank_scope_holds,public.recovered_archived_own_account_relationships in share row exclusive mode;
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
   insert into public.transactions(id,user_id,"accountId",date,amount,type,category,status,description,note) values(idv,u,a,(s->>'date')::date,amountv,case when amountv>0 then 'income' else 'expense' end,case when m='confirmed_missing_bonus' then 'Bonus' when m='confirmed_archived_own_transfer' then 'Archived own-account transfer' else 'Source movement (classification held)' end,'Approved',s->>'description',case when m='confirmed_missing_bonus' then 'Exact issuer receipt, owner-confirmed bonus; already reflected in current source cash' when m='confirmed_archived_own_transfer' then 'Verified historical own-account transfer, archived closed relationship; no active account or opening inferred' else 'Exact source cash occurrence; economic relationship or category held, not earned income or personal expense' end) returning * into rowv;
   changed_ids:=array_append(changed_ids,idv);
  end if;
  if rowv.amount<>amountv or rowv.date<>(s->>'date')::date or rowv.status<>'Approved' then raise exception 'Source transaction readback differs';end if;
  insert into public.recovered_bank_scope_rows values(p_id,(s->>'ordinal')::int,s->>'source_hash',idv,s,to_jsonb(rowv));
 end loop;
 if m='confirmed_archived_own_transfer' then insert into public.recovered_archived_own_account_relationships(review_id,user_id,account_id,peer_hash,peer_mask,observed_in,observed_out,source_count,owner_confirmed_date) select p_id,u,a,r.plan->>'archived_peer_hash',r.plan->>'archived_peer_mask',coalesce(sum((x->>'amount')::numeric) filter(where (x->>'amount')::numeric>0),0),-coalesce(sum((x->>'amount')::numeric) filter(where (x->>'amount')::numeric<0),0),expected,(r.plan->>'owner_cutoff')::date from jsonb_array_elements(r.plan->'rows')x;insert into public.recovered_bank_scope_holds(review_id,user_id,account_id,reason,source_count,blocks_account_application) values(p_id,u,a,'owner_closed_savings_archive_relationship_no_balance',expected,false);end if;
 if m='confirmed_external_outlay' then insert into public.recovered_bank_scope_holds(review_id,user_id,account_id,reason,source_count,blocks_account_application) values(p_id,u,a,'owner_future_third_party_reimbursement_review_nonledger',expected,false);end if;
 after_s:=public.recovered_bank_scope_snapshot(u);
 if before_s-array['accounts','bank'] is distinct from after_s-array['accounts','bank'] or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'accounts')x where m<>'new_issuer_checking' or (x->>'id')::uuid<>a) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'accounts')x where m<>'new_issuer_checking' or (x->>'id')::uuid<>a) or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'bank')x where not (x->>'id')::uuid=any(changed_ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'bank')x where not (x->>'id')::uuid=any(changed_ids)) then raise exception 'Unrelated records, investment or sharing changed; rollback';end if;
 if (select balance from public.accounts where id=a and user_id=u)<>(r.plan->>'closing')::numeric then raise exception 'Current source anchor differs';end if;
 return jsonb_build_object('status','applied','financial_scope',m,'source_count',expected,'current_cash_delta','0.00','current_cash_delta_scope','preexisting_accounts_only','new_source_account_value',case when m='new_issuer_checking' then r.plan->>'closing' else '0.00' end,'source_closing',r.plan->>'closing','economic_counterpart_claim',false,'whole_account_release',false);
end$$;


create function public.guard_archived_own_account_transfer() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if lower(trim(coalesce(new.category,'')))<>'archived own-account transfer' then return new;end if;
 if tg_op<>'INSERT' or not exists(select 1 from public.recovered_bank_scope_commits c join public.recovered_bank_scope_reviews v on v.id=c.review_id cross join lateral jsonb_array_elements(v.plan->'rows')x where c.user_id=new.user_id and c.account_id=new."accountId" and c.mode='confirmed_archived_own_transfer' and (x->>'transaction_id')::uuid=new.id and (x->>'amount')::numeric=new.amount and (x->>'date')::date=new.date and x->>'description'=new.description and new.status='Approved' and new.type=case when new.amount>0 then 'income' else 'expense' end and new."transferGroupId" is null and new.transfer_group_id is null) then raise exception 'Archived own-account transfer requires independently reviewed source';end if;return new;
end$$;
revoke all on function public.guard_archived_own_account_transfer() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_archived_own_account_transfer before insert or update on public.transactions for each row execute function public.guard_archived_own_account_transfer();


-- 049 recovered_bank_broker_economic_route
-- TEST ONLY. Effective economic bank↔broker source route supersedes a wrong raw link,
-- while preserving the full immutable prior broker membership and source-bank book rows.
create table public.recovered_bank_broker_route_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,created_at timestamptz not null default now(),check(user_id<>intake_actor));
create table public.recovered_bank_broker_route_confirmations(
 review_id uuid primary key references public.recovered_bank_broker_route_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_bank_broker_economic_routes(
 id uuid primary key references public.recovered_bank_broker_route_reviews(id),user_id uuid not null references auth.users(id),bank_transaction_id uuid not null unique references public.transactions(id),broker_transaction_id uuid not null unique references public.investment_transactions(id),broker_source_group uuid not null unique,
 prior_cash_account_id uuid not null references public.accounts(id),effective_cash_account_id uuid not null references public.accounts(id),broker_account_id uuid not null references public.accounts(id),amount_sar numeric not null check(amount_sar>0),source_date date not null,identity_snapshot jsonb not null,applied_at timestamptz not null default now(),check(prior_cash_account_id<>effective_cash_account_id));
do $$declare t text;begin foreach t in array array['recovered_bank_broker_route_reviews','recovered_bank_broker_route_confirmations','recovered_bank_broker_economic_routes'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_recovered_bank_broker_route before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.validate_recovered_bank_broker_route(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare olda uuid:=(p->>'prior_cash_account_id')::uuid;newa uuid:=(p->>'effective_cash_account_id')::uuid;ba uuid:=(p->>'broker_account_id')::uuid;bid uuid:=(p->>'broker_transaction_id')::uuid;tid uuid:=(p->>'bank_transaction_id')::uuid;groupid uuid:=(p->>'broker_source_group')::uuid;route_amount numeric:=(p->>'amount_sar')::numeric;d date:=(p->>'source_date')::date;
 br public.recovered_broker_source_reviews%rowtype;bc public.recovered_bank_scope_commits%rowtype;bs public.recovered_bank_scope_rows%rowtype;bank public.transactions%rowtype;inv public.investment_transactions%rowtype;source jsonb;mapv jsonb;orig jsonb;legacy jsonb;res jsonb;oldr jsonb;running numeric;n integer:=0;seen text[]:='{}';identity jsonb;third_party_conflict boolean:=false;
begin
 if u is null or olda is null or newa is null or ba is null or bid is null or tid is null or groupid is null or olda=newa or olda=ba or newa=ba or jsonb_typeof(p) is distinct from 'object' or p-array['scope','prior_cash_account_id','effective_cash_account_id','broker_account_id','broker_transaction_id','bank_transaction_id','broker_source_group','amount_sar','source_date','broker_review_id','bank_review_id','broker_sequence','bank_ordinal','prior_statement_sha256','prior_opening','prior_closing','prior_source_rows','prior_expected_rows','prior_cutoff']<>'{}'::jsonb or p->>'scope' is distinct from 'effective_reviewed_native_bank_broker_funding_route_no_financial_row_mutation' or coalesce(p->>'amount_sar','')!~'^[1-9][0-9]*[.][0-9]{2}$' or coalesce(p->>'source_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(p->>'prior_statement_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'prior_opening','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(p->>'prior_closing','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or jsonb_typeof(p->'prior_source_rows') is distinct from 'array' or jsonb_array_length(p->'prior_source_rows')<>(p->>'prior_expected_rows')::int or jsonb_array_length(p->'prior_source_rows') not between 1 and 5000 or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Exact independent economic route scope required';end if;
 if (select count(*) from public.accounts where id in(olda,newa) and user_id=u and type='Checking' and currency='SAR' and coalesce(trim(owner),'')='')<>2 or not exists(select 1 from public.accounts where id=ba and user_id=u and type='Investment' and currency='SAR' and coalesce(trim(owner),'')='') or exists(select 1 from public.account_shares where account_id in(newa,ba)) or exists(select 1 from public.account_shares where account_id=olda and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','transfer','source movement (classification held)'))) then raise exception 'Owned unshared effective accounts and hidden prior-bank audience required';end if;
 select * into br from public.recovered_broker_source_reviews where id=(p->>'broker_review_id')::uuid and user_id=u and account_id=ba;
 if not found or not exists(select 1 from public.recovered_broker_source_confirmations c where c.review_id=br.id and c.manifest_hash=br.manifest_hash and c.reviewer_actor not in(u,br.intake_actor)) then raise exception 'Independent active broker source review required';end if;
 res:=public.rbr_project(br.user_id,br.account_id,br.portfolio_id,br.manifest,br.source_rows);
 if res is distinct from br.result then raise exception 'Broker source review or original preimage stale';end if;
 select value into mapv from jsonb_array_elements(br.manifest->'capital_groups') where value->>'group_id'=groupid::text;
 if not found or jsonb_array_length(mapv->'sequences')<>1 or (mapv->'sequences'->>0)::int<>(p->>'broker_sequence')::int then raise exception 'Exact singleton canonical capital occurrence required';end if;
 select value into source from jsonb_array_elements(br.source_rows) where (value->>'sequence')::int=(p->>'broker_sequence')::int;
 if not found or source->>'kind'<>'deposit' or (source->>'amount_sar')::numeric<>route_amount or left(source->>'datetime',10)::date<>d then raise exception 'Exact recovered broker deposit occurrence differs';end if;
 select j into orig from public.verified_native_capital_membership_batches b cross join lateral jsonb_array_elements(b.groups) j where b.id=(mapv->>'batch_id')::uuid and b.user_id=u and b.account_id=ba and j->>'id'=groupid::text and not exists(select 1 from public.verified_native_capital_membership_revocations v where v.batch_id=b.id);
 if not found or jsonb_array_length(orig->'legacy_rows')<>1 or orig->'legacy_rows'->0->>'id'<>bid::text or (orig->>'amount_sar')::numeric<>route_amount or orig->>'date'<>d::text or orig->>'type'<>'deposit' then raise exception 'Original independent immutable singleton capital membership differs';end if;
 legacy:=orig->'legacy_rows'->0->'prior_row';select * into inv from public.investment_transactions where id=bid and user_id=u and account_id=ba;
 if not found or to_jsonb(inv) is distinct from legacy or inv.linked_cash_account_id<>olda or inv.type<>'deposit' or inv.total<>route_amount or inv.currency<>'SAR' or left(inv.date,10)<>d::text then raise exception 'Immutable original broker funding link preimage differs';end if;
 select * into bc from public.recovered_bank_scope_commits where review_id=(p->>'bank_review_id')::uuid and user_id=u and account_id=newa and mode='existing_issuer_owner_suffix';
 select * into bs from public.recovered_bank_scope_rows where review_id=bc.review_id and source_ordinal=(p->>'bank_ordinal')::int and transaction_id=tid;
 if bc.review_id is null or not found or bs.source_row->>'basis'<>'issuer' or bs.source_row->>'kind'<>'outbound_awaed_counterpart_held' or (bs.source_row->>'amount')::numeric<>-route_amount or (bs.source_row->>'date')::date<>d or (select count(*) from public.recovered_bank_scope_rows where review_id=bc.review_id)<>bc.source_count then raise exception 'Exact covered bank debit source required';end if;
 select * into bank from public.transactions where id=tid and user_id=u and "accountId"=newa;
 if not found or to_jsonb(bank) is distinct from bs.book_snapshot or bank.amount<>-route_amount or bank.date<>d or bank.status<>'Approved' or bank.type<>'expense' or bank.category<>'Source movement (classification held)' or bank."transferGroupId" is not null or bank.transfer_group_id is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Exact canonical bank source debit preimage differs';end if;
 -- Existing reciprocal source conflict trigger prevents later third-party reuse; also
 -- reject an older overlapping claim when that optional workflow is installed.
 if to_regclass('public.third_party_reimbursement_claims') is not null then
  execute 'select exists(select 1 from public.third_party_reimbursement_claims where transaction_id=$1 or source_hash=$2 or obligation_hash=$2)' into third_party_conflict using tid,bs.source_hash;
  if third_party_conflict then raise exception 'Existing third-party source claim conflicts with bank-broker route';end if;
 end if;
 running:=(p->>'prior_opening')::numeric;
 for oldr in select value from jsonb_array_elements(p->'prior_source_rows') loop
  n:=n+1;
  if (oldr->>'ordinal')::int<>n or coalesce(oldr->>'source_hash','')!~'^[a-f0-9]{64}$' or oldr->>'source_hash'=any(seen) or coalesce(oldr->>'amount','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(oldr->>'running_balance','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(oldr->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(oldr->>'physical_page','')!~'^[1-9][0-9]*$' or coalesce(oldr->>'physical_row','')!~'^[1-9][0-9]*$' or abs((oldr->>'amount')::numeric)=route_amount or (oldr->>'date')::date>(p->>'prior_cutoff')::date then raise exception 'Prior-bank native absence or physical source differs';end if;
  running:=running+(oldr->>'amount')::numeric;seen:=array_append(seen,oldr->>'source_hash');if running<>(oldr->>'running_balance')::numeric then raise exception 'Prior-bank complete native running chain differs';end if;
 end loop;
 if running<>(p->>'prior_closing')::numeric or (p->>'prior_cutoff')::date<d or not exists(select 1 from jsonb_array_elements(p->'prior_source_rows')r where (r->>'date')::date<=d) or exists(select 1 from public.transactions t where t.user_id=u and t.id<>tid and abs(t.amount)=route_amount) then raise exception 'Prior-bank absence or competing book debit/credit not proven';end if;
 identity:=jsonb_build_object('broker_review_id',br.id,'bank_review_id',bc.review_id,'broker_group',orig,'legacy_book',legacy,'broker_source',source,'bank_source',bs.source_row,'bank_book',bs.book_snapshot,'broker_result',res,'prior_statement_sha256',p->>'prior_statement_sha256','prior_source_count',n,'prior_source_has_matching_amount',false,'effective_cash_account_id',newa,'prior_cash_account_id',olda,'broker_account_id',ba);
 return jsonb_build_object('identity',identity,'financial',public.recovered_bank_scope_snapshot(u));
end$$;
revoke all on function public.validate_recovered_bank_broker_route(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_bank_broker_route(p_id uuid,p_owner uuid,p_plan jsonb,p_old_statement bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();s jsonb;h text;
begin
 if actor is null or actor=p_owner or p_id is null or p_old_statement is null or encode(sha256(p_old_statement),'hex') is distinct from p_plan->>'prior_statement_sha256' then raise exception 'Independent original prior-bank statement bytes required';end if;
 s:=public.validate_recovered_bank_broker_route(p_owner,p_plan);h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,s)::text,'UTF8')),'hex');
 insert into public.recovered_bank_broker_route_reviews(id,user_id,intake_actor,plan,snapshot,digest) values(p_id,p_owner,actor,p_plan,s,h);return h;
end$$;
revoke all on function public.retain_recovered_bank_broker_route(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_bank_broker_route(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_bank_broker_route(p_id uuid,p_digest text,p_old_statement bytea) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_bank_broker_route_reviews%rowtype;actor uuid:=auth.uid();
begin
 select * into r from public.recovered_bank_broker_route_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or p_old_statement is null or encode(sha256(p_old_statement),'hex') is distinct from r.plan->>'prior_statement_sha256' or public.validate_recovered_bank_broker_route(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent complete source route review changed';end if;
 insert into public.recovered_bank_broker_route_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_recovered_bank_broker_route(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_bank_broker_route(uuid,text,bytea) to finova_source_reviewer;
create function public.apply_recovered_bank_broker_route(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_bank_broker_route_reviews%rowtype;s jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner admin required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_bank_broker_economic_routes,public.recovered_bank_scope_rows,public.recovered_broker_source_reviews,public.verified_native_capital_membership_batches in share row exclusive mode;
 select * into r from public.recovered_bank_broker_route_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.recovered_bank_broker_route_confirmations c where review_id=p_id and c.digest=p_digest and c.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent complete route review required';end if;
 s:=public.validate_recovered_bank_broker_route(u,r.plan);
 if exists(select 1 from public.recovered_bank_broker_economic_routes where id=p_id) then
  if not exists(select 1 from public.recovered_bank_broker_economic_routes where id=p_id and identity_snapshot=s->'identity') then raise exception 'Stale effective route retry';end if;return jsonb_build_object('status','already_effective','current_cash_delta','0.00','capital_delta','0.00','raw_legacy_mutated',false);
 end if;
 if s is distinct from r.snapshot or exists(select 1 from public.recovered_bank_broker_economic_routes e where e.bank_transaction_id=(r.plan->>'bank_transaction_id')::uuid or e.broker_transaction_id=(r.plan->>'broker_transaction_id')::uuid or e.broker_source_group=(r.plan->>'broker_source_group')::uuid) then raise exception 'Reviewed route changed or duplicate economic source claim';end if;
 insert into public.recovered_bank_broker_economic_routes(id,user_id,bank_transaction_id,broker_transaction_id,broker_source_group,prior_cash_account_id,effective_cash_account_id,broker_account_id,amount_sar,source_date,identity_snapshot) values(p_id,u,(r.plan->>'bank_transaction_id')::uuid,(r.plan->>'broker_transaction_id')::uuid,(r.plan->>'broker_source_group')::uuid,(r.plan->>'prior_cash_account_id')::uuid,(r.plan->>'effective_cash_account_id')::uuid,(r.plan->>'broker_account_id')::uuid,(r.plan->>'amount_sar')::numeric,(r.plan->>'source_date')::date,s->'identity');
 if public.recovered_bank_scope_snapshot(u) is distinct from s->'financial' or public.validate_recovered_bank_broker_route(u,r.plan)->'identity' is distinct from s->'identity' then raise exception 'Raw immutable source, balance or capital changed; rollback';end if;
 return jsonb_build_object('status','effective_economic_route','current_cash_delta','0.00','capital_delta','0.00','raw_legacy_mutated',false);
end$$;
revoke all on function public.apply_recovered_bank_broker_route(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_bank_broker_route(uuid,text) to authenticated;
create function public.read_my_recovered_bank_broker_routes() returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r record;s jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only recovered economic routes required';end if;
 for r in select e.*,v.plan from public.recovered_bank_broker_economic_routes e join public.recovered_bank_broker_route_reviews v on v.id=e.id where e.user_id=u loop
  begin
   s:=public.validate_recovered_bank_broker_route(u,r.plan);
   if s->'identity' is distinct from r.identity_snapshot then raise exception 'Stale economic route';end if;
   outrows:=outrows||jsonb_build_array(jsonb_build_object('status','effective_economic_route','id',r.id,'bank_transaction_id',r.bank_transaction_id,'broker_transaction_id',r.broker_transaction_id,'broker_source_group',r.broker_source_group,'prior_cash_account_id',r.prior_cash_account_id,'effective_cash_account_id',r.effective_cash_account_id,'broker_account_id',r.broker_account_id,'amount_sar',r.amount_sar::text,'source_date',r.source_date::text,'raw_legacy_mutated',false,'current_cash_delta','0.00','capital_delta','0.00'));
  exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('id',r.id,'status','source_route_stale'));end;
 end loop;return outrows;
end$$;
revoke all on function public.read_my_recovered_bank_broker_routes() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_bank_broker_routes() to authenticated;
-- A later edit to the raw reviewed broker row requires explicit supersession; never
-- let a normal edit silently invalidate the full historical source proof.
create function public.guard_recovered_broker_route_raw() returns trigger language plpgsql security definer set search_path='' as $$
begin if exists(select 1 from public.recovered_bank_broker_economic_routes where broker_transaction_id=old.id) then raise exception 'Effective recovered bank source route requires audited correction';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
revoke all on function public.guard_recovered_broker_route_raw() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_recovered_broker_route_raw before update or delete on public.investment_transactions for each row execute function public.guard_recovered_broker_route_raw();


-- 050 recovered_credit_card_issuer_ledger
-- TEST ONLY. Complete source-native credit card accounting. Requires the independently
-- reviewed complete reciprocal bank economic member registry. No Production.
-- The issuer documents, owner's sent authorizations and observed available/pending
-- amounts establish exact accounting; no fabricated charge or reconciliation transaction.
create table public.recovered_card_issuer_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),intake_actor uuid not null references auth.users(id),
 plan jsonb not null,preimage_hash text not null check(preimage_hash~'^[a-f0-9]{64}$'),digest text not null check(digest~'^[a-f0-9]{64}$'),created_at timestamptz not null default now(),
 review_mode text not null default 'independent' check(review_mode in('independent','owner_verified')),check((review_mode='independent' and user_id<>intake_actor) or (review_mode='owner_verified' and user_id=intake_actor)),unique(account_id,digest));
create table public.recovered_card_issuer_confirmations(
 review_id uuid primary key references public.recovered_card_issuer_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_card_issuer_commits(
 review_id uuid primary key references public.recovered_card_issuer_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null unique references public.accounts(id),
 before_account jsonb not null,after_account jsonb not null,receipt jsonb not null,committed_at timestamptz not null default now());
create table public.recovered_card_issuer_groups(
 review_id uuid not null references public.recovered_card_issuer_commits(review_id),transaction_id uuid primary key references public.transactions(id),user_id uuid not null references auth.users(id),
 group_plan jsonb not null,original_book jsonb,applied_book jsonb not null);
create table public.recovered_card_issuer_occurrences(
 review_id uuid not null references public.recovered_card_issuer_commits(review_id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 document_sha256 text not null check(document_sha256~'^[a-f0-9]{64}$'),source_ordinal integer not null check(source_ordinal>0),source_hash text not null unique check(source_hash~'^[a-f0-9]{64}$'),
 transaction_id uuid not null references public.recovered_card_issuer_groups(transaction_id),source_row jsonb not null,source_kind text not null check(source_kind in('issuer_posted','owner_authorization_observation')),primary key(document_sha256,source_ordinal));
create table public.recovered_card_issuer_peer_links(
 review_id uuid not null references public.recovered_card_issuer_commits(review_id),transaction_id uuid primary key references public.transactions(id),user_id uuid not null references auth.users(id),
 document_sha256 text not null,source_ordinal integer not null,source_hash text not null,peer_snapshot jsonb not null,
 unique(document_sha256,source_ordinal),foreign key(document_sha256,source_ordinal) references public.recovered_complete_bank_economic_members(document_sha256,source_ordinal));
create table public.recovered_card_issuer_legacy(
 review_id uuid not null references public.recovered_card_issuer_commits(review_id),transaction_id uuid primary key references public.transactions(id),user_id uuid not null references auth.users(id),
 original_book jsonb not null,superseded_book jsonb not null,reason text not null,prior_adjustment jsonb);
do $$declare t text;begin foreach t in array array['recovered_card_issuer_reviews','recovered_card_issuer_confirmations','recovered_card_issuer_commits','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_peer_links','recovered_card_issuer_legacy'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_card_issuer_review before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);
end loop;end$$;

-- Strict integer halalas and physical source hash bound to reviewed raw extraction.
create function public.recovered_card_minor(p jsonb,k text) returns bigint language plpgsql immutable security invoker set search_path='' as $$
begin if coalesce(p->>k,'')!~'^-?(0|[1-9][0-9]{0,12})$' or jsonb_typeof(p->k) is distinct from 'number' then raise exception 'Exact integer halala required: %',k;end if;return (p->>k)::bigint;end;$$;
revoke all on function public.recovered_card_minor(jsonb,text) from public,anon,authenticated,service_role;
create function public.recovered_card_assert_issuer_row(r jsonb) returns void language plpgsql immutable security invoker set search_path='' as $$
declare raw jsonb;
begin
 if jsonb_typeof(r) is distinct from 'object' or coalesce(r->>'document_sha256','')!~'^[a-f0-9]{64}$' or coalesce(r->>'source_hash','')!~'^[a-f0-9]{64}$' or coalesce(r->>'amount_sar','')!~'^-?[0-9]{1,12}[.][0-9]{2}$'
 or public.recovered_card_minor(r,'physical_page')<1 or public.recovered_card_minor(r,'physical_line')<1 or public.recovered_card_minor(r,'row_in_cycle')<1 or public.recovered_card_minor(r,'amount_minor')=0 or (r->>'amount_sar')::numeric*100<>public.recovered_card_minor(r,'amount_minor')
 or coalesce(r->>'transaction_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(r->>'posting_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(r->>'statement_date','')!~'^\d{4}-\d{2}-\d{2}$'
 or coalesce(r->>'description','')='' or coalesce(r->>'fee_display','')!~'^[0-9]{1,10}[.][0-9]{2}$'
 then raise exception 'Complete exact native physical source row required';end if;
 raw:=(r->>'source_hash_basis')::jsonb;
 if raw is distinct from r-array['source_hash_basis','source_hash','row_in_cycle','kind','amount_minor','running_minor','ordinal'] or encode(sha256(convert_to(r->>'source_hash_basis','UTF8')),'hex') is distinct from r->>'source_hash' then raise exception 'Source occurrence extraction digest differs';end if;
 if (r->>'kind'='payment') is distinct from (r->>'description' in('Account to Card Transfer','Direct Debit Payment')) or not ((r->>'kind' in('payment','refund_or_credit') and public.recovered_card_minor(r,'amount_minor')<0) or (r->>'kind'='purchase_or_explicit_charge' and public.recovered_card_minor(r,'amount_minor')>0)) then raise exception 'Native issuer movement kind/sign differs';end if;
end;$$;
revoke all on function public.recovered_card_assert_issuer_row(jsonb) from public,anon,authenticated,service_role;

-- Validate complete statement cycles, prior opening certificate, and separately dated
-- owner sent authorizations/current issuer display. One halala is an observed
-- source reconciliation difference only, never a synthetic transaction or fee.
create function public.recovered_card_issuer_plan_math(p jsonb) returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare c jsonb;r jsonb;m jsonb;ownerobs jsonb:=p->'owner_observation';opening bigint;running bigint;cycle_d date;last_d date;rows_count int:=0;cycle_n int:=0;n int;idx int;pos bigint;neg bigint;amount bigint;posted bigint;repay bigint:=0;credits bigint:=0;charges bigint:=0;completed_suffix bigint:=0;pending bigint:=0;used bigint;gap bigint;available bigint;limit_minor bigint;
 hashes text[]:='{}';physical text[]:='{}';docs text[]:='{}';h text;owner_hashes text[]:='{}';post_n int:=0;peer_n int:=0;peer_total bigint:=0;peer_usage int[]:='{}';group_usage int[]:='{}';group_post int[]:='{}';group_ids uuid[]:='{}';group_amt bigint;g jsonb;ordinal int;group_ref text;group_date date;group_posted date;group_desc text;first boolean;post_g jsonb;source_rows jsonb;raw_prior jsonb;legacy jsonb;matched_count int:=0;legacy_count int:=0;classification_held int:=0;source_receipt jsonb;
begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['scope','account_id','peer_bank_id','expected_book_balance_minor','expected_book_updated_at','currency','card_suffix','issuer_cutoff','owner_cutoff','opening_minor','issuer_closing_minor','expected_issuer_row_count','issuer_documents','owner_documents','cycles','opening_prior_rows','issuer_rows','post_rows','payments','groups','legacy','owner_observation']<>'{}'::jsonb
 or p->>'scope' is distinct from 'complete_exact_credit_card_account_issuer_and_owner_observed_suffix' or p->>'currency' is distinct from 'SAR' or coalesce(p->>'card_suffix','')!~'^[0-9]{4}$' or coalesce(p->>'issuer_cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(p->>'owner_cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or (p->>'owner_cutoff')::date<(p->>'issuer_cutoff')::date
 or jsonb_typeof(p->'cycles') is distinct from 'array' or jsonb_array_length(p->'cycles') not between 2 and 24 or jsonb_typeof(p->'issuer_documents') is distinct from 'array' or jsonb_typeof(p->'owner_documents') is distinct from 'array' or jsonb_array_length(p->'owner_documents')<2
 or jsonb_typeof(p->'opening_prior_rows') is distinct from 'array' or jsonb_typeof(p->'issuer_rows') is distinct from 'array' or jsonb_array_length(p->'issuer_rows') not between 1 and 3000
 or jsonb_typeof(p->'post_rows') is distinct from 'array' or jsonb_typeof(p->'payments') is distinct from 'array' or jsonb_typeof(p->'groups') is distinct from 'array' or jsonb_typeof(p->'legacy') is distinct from 'array'
 then raise exception 'Complete exact credit card source review required';end if;
 opening:=public.recovered_card_minor(p,'opening_minor');running:=opening;
 limit_minor:=public.recovered_card_minor(ownerobs,'credit_limit_minor');available:=public.recovered_card_minor(ownerobs,'available_minor');used:=public.recovered_card_minor(ownerobs,'utilized_minor');gap:=public.recovered_card_minor(ownerobs,'unclassified_observed_difference_minor');
 if ownerobs-array['credit_limit_minor','available_minor','completed_exposure_minor','pending_exposure_minor','utilized_minor','unclassified_observed_difference_minor','neutral_observation_basis','source_hashes','no_new_events_beyond_sent_owner_confirmation']<>'{}'::jsonb or limit_minor<=0 or available+used<>limit_minor or used<>public.recovered_card_minor(ownerobs,'completed_exposure_minor')+public.recovered_card_minor(ownerobs,'pending_exposure_minor') or available<0 or abs(gap)>1 or ownerobs->>'neutral_observation_basis' is distinct from 'exact_difference_between_authorized_native_history_and_latest_owner_issuer_exposure_not_a_transaction' or ownerobs->'no_new_events_beyond_sent_owner_confirmation' is distinct from 'true'::jsonb or ownerobs->'source_hashes' is distinct from p->'owner_documents' then raise exception 'Exact observed issuer limit, completed/pending exposure and neutral difference required';end if;
 for h in select value from jsonb_array_elements_text(p->'owner_documents') loop if h!~'^[a-f0-9]{64}$' or h=any(owner_hashes) then raise exception 'Distinct owner source documents required';end if;owner_hashes:=array_append(owner_hashes,h);end loop;
 for c in select value from jsonb_array_elements(p->'cycles') loop
  cycle_n:=cycle_n+1;cycle_d:=(c->>'statement_date')::date;
  if cycle_d is null or (last_d is not null and cycle_d<>(last_d+interval '1 month')::date) or c->>'document_sha256' is distinct from p->'issuer_documents'->>(cycle_n-1) or coalesce(c->>'document_sha256','')!~'^[a-f0-9]{64}$' or c->>'document_sha256'=any(docs) or c->>'document_sha256'=any(owner_hashes) or public.recovered_card_minor(c,'due_minor')+public.recovered_card_minor(c,'available_minor')<>limit_minor then raise exception 'Exact continuous issuer cycle/credit limit required';end if;
  docs:=array_append(docs,c->>'document_sha256');last_d:=cycle_d;pos:=0;neg:=0;n:=0;
  if cycle_n=1 then
   if public.recovered_card_minor(c,'due_minor')<>opening then raise exception 'Issuer opening balance not proven';end if;source_rows:=p->'opening_prior_rows';
  else
   if public.recovered_card_minor(c,'validated_opening_minor')<>running then raise exception 'Issuer cycle opening differs';end if;select coalesce(jsonb_agg(z order by (z->>'ordinal')::int),'[]'::jsonb) into source_rows from jsonb_array_elements(p->'issuer_rows') z where z->>'statement_date'=c->>'statement_date';
  end if;
  for r in select value from jsonb_array_elements(source_rows) loop
   perform public.recovered_card_assert_issuer_row(r);n:=n+1;amount:=public.recovered_card_minor(r,'amount_minor');
   h:=(r->>'document_sha256')||':'||(r->>'physical_page')||':'||(r->>'physical_line');
   if r->>'document_sha256' is distinct from c->>'document_sha256' or r->>'statement_date' is distinct from c->>'statement_date' or public.recovered_card_minor(r,'row_in_cycle')<>n or h=any(physical) or r->>'source_hash'=any(hashes) or (r->>'posting_date')::date>cycle_d or (r->>'posting_date')::date<(cycle_d-interval '1 month')::date then raise exception 'Distinct chronological issuer cycle physical occurrence required';end if;
   physical:=array_append(physical,h);hashes:=array_append(hashes,r->>'source_hash');if amount>0 then pos:=pos+amount;else neg:=neg-amount;end if;
   if cycle_n>1 then
    rows_count:=rows_count+1;running:=running+amount;
    if public.recovered_card_minor(r,'ordinal')<>rows_count or public.recovered_card_minor(r,'running_minor')<>running then raise exception 'Exact issuer source running liability differs';end if;
    case r->>'kind' when 'payment' then repay:=repay-amount;when 'refund_or_credit' then credits:=credits-amount;else charges:=charges+amount;end case;
   end if;
  end loop;
  if n<>public.recovered_card_minor(c,'row_count') or pos<>public.recovered_card_minor(c,'purchase_header_minor') or neg<>public.recovered_card_minor(c,'payments_header_minor') or (cycle_n>1 and running<>public.recovered_card_minor(c,'due_minor')) then raise exception 'Exact issuer cycle row totals or closing balance differs';end if;
 end loop;
 if last_d<>(p->>'issuer_cutoff')::date or cycle_n<>jsonb_array_length(p->'issuer_documents') or rows_count<>jsonb_array_length(p->'issuer_rows') or rows_count<>public.recovered_card_minor(p,'expected_issuer_row_count') or running<>public.recovered_card_minor(p,'issuer_closing_minor') or opening+charges-repay-credits<>running then raise exception 'Complete issuer liability chain differs';end if;

 for r in select value from jsonb_array_elements(p->'post_rows') loop
  post_n:=post_n+1;amount:=public.recovered_card_minor(r,'amount_minor');
  if public.recovered_card_minor(r,'post_ordinal')<>post_n or amount<=0 or coalesce(r->>'source_hash','')!~'^[a-f0-9]{64}$' or r->>'source_hash'=any(hashes) or (r->>'source_hash_basis')::jsonb is distinct from r-array['source_hash','source_hash_basis'] or encode(sha256(convert_to(r->>'source_hash_basis','UTF8')),'hex') is distinct from r->>'source_hash'
  or coalesce(r->>'authorized_date','')!~'^\d{4}-\d{2}-\d{2}$' or (r->>'authorized_date')::date not between (p->>'issuer_cutoff')::date and (p->>'owner_cutoff')::date or coalesce(r->>'completed_or_pending_observed_date','')!~'^\d{4}-\d{2}-\d{2}$' or (r->>'completed_or_pending_observed_date')::date>(p->>'owner_cutoff')::date
  or coalesce(r->>'message_id','')='' or not ((r->>'sms_evidence_sha256')=any(owner_hashes)) or not ((r->>'observation_sha256')=any(owner_hashes))
  or r->>'state' not in('completed_observed','completed_observed_native_authorization_only','pending_observed') then raise exception 'Distinct owner authorization and observed card state required';end if;
  hashes:=array_append(hashes,r->>'source_hash');if r->>'state'='pending_observed' then pending:=pending+amount;else completed_suffix:=completed_suffix+amount;end if;
 end loop;
 for m in select value from jsonb_array_elements(p->'payments') loop
  peer_n:=peer_n+1;amount:=public.recovered_card_minor(m,'signed_minor');peer_total:=peer_total+amount;
  if amount<=0 or coalesce(m->>'source_hash','')!~'^[a-f0-9]{64}$' or coalesce(m->>'document_sha256','')!~'^[a-f0-9]{64}$' or public.recovered_card_minor(m,'source_ordinal')<=0 or m->>'bank_peer_expected' is distinct from p->>'peer_bank_id' or coalesce(m->>'accounting_date','')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact reciprocal source payment reference required';end if;
  if m->>'evidence_kind'='issuer_posted' then
   ordinal:=(m->>'issuer_ordinal')::int;select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ordinal;
   if not found or ordinal=any(peer_usage) or r->>'kind'<>'payment' or public.recovered_card_minor(r,'amount_minor')<>-amount or r->>'document_sha256' is distinct from m->>'document_sha256' or public.recovered_card_minor(r,'row_in_cycle')<>public.recovered_card_minor(m,'source_ordinal') or r->>'source_hash' is distinct from m->>'source_hash' or m->>'accounting_date' not in(r->>'transaction_date',r->>'posting_date') then raise exception 'Issuer reciprocal occurrence differs';end if;peer_usage:=array_append(peer_usage,ordinal);
  elsif m->>'evidence_kind'='issuer_alert_and_bank_native' then
   if m->>'issuer_ordinal' is not null or coalesce(m->>'message_id','')='' or (m->>'accounting_date')::date not between (p->>'issuer_cutoff')::date and (p->>'owner_cutoff')::date then raise exception 'Separate post-statement repayment alert proof required';end if;
  else raise exception 'Unsupported repayment evidence';end if;
 end loop;
 if cardinality(peer_usage)<>(select count(*) from jsonb_array_elements(p->'issuer_rows') x where x->>'kind'='payment') or (select count(distinct (x->>'document_sha256',x->>'source_ordinal')) from jsonb_array_elements(p->'payments')x)<>peer_n or (select count(distinct x->>'transaction_id') from jsonb_array_elements(p->'payments')x)<>peer_n then raise exception 'Every issuer payment must have exactly one verified reciprocal reference';end if;
 posted:=running+completed_suffix-(peer_total-repay);
 if pending<>public.recovered_card_minor(ownerobs,'pending_exposure_minor') or posted+gap<>public.recovered_card_minor(ownerobs,'completed_exposure_minor') or posted+pending+gap<>used then raise exception 'Completed/pending issuer exposure or observed exact difference does not reconcile';end if;

 for g in select value from jsonb_array_elements(p->'groups') loop
  if jsonb_typeof(g) is distinct from 'object' or g-array['transaction_id','existing','prior_book','issuer_ordinals','post_ordinal','authority','amount_minor','date','category','subcategory','budget_category','budgetCategory','description','transaction_type','classification_state','source_state']<>'{}'::jsonb or (g->>'transaction_id')::uuid=any(group_ids) or jsonb_typeof(g->'existing') is distinct from 'boolean' or jsonb_typeof(g->'issuer_ordinals') is distinct from 'array' or coalesce(g->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(g->>'description','')='' or coalesce(g->>'category','')='' then raise exception 'Exact unique economic card group required';end if;
  group_ids:=array_append(group_ids,(g->>'transaction_id')::uuid);group_amt:=0;first:=true;group_ref:=null;
  if g->>'post_ordinal' is not null then
   ordinal:=(g->>'post_ordinal')::int;select value into post_g from jsonb_array_elements(p->'post_rows') where (value->>'post_ordinal')::int=ordinal;
   if not found or ordinal=any(group_post) or jsonb_array_length(g->'issuer_ordinals')<>0 or g->>'date' is distinct from post_g->>'authorized_date' or g->>'source_state' is distinct from post_g->>'state' or g->>'authority' is distinct from 'exact_owner_sent_authorization_and_observed_card_state' or g->'existing' is distinct from 'true'::jsonb then raise exception 'Exact distinct owner post-statement economic group required';end if;group_post:=array_append(group_post,ordinal);group_amt:=public.recovered_card_minor(post_g,'amount_minor');
  else
   if jsonb_array_length(g->'issuer_ordinals') not between 1 and 5 or g->>'source_state'<>'issuer_posted' then raise exception 'Independent issuer group required';end if;
   for ordinal in select value::int from jsonb_array_elements_text(g->'issuer_ordinals') loop
    select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ordinal;
    if not found or ordinal=any(group_usage) or r->>'kind'='payment' then raise exception 'Issuer economic occurrence cannot be reused';end if;
    if first then group_ref:=r->>'reference';group_desc:=r->>'description';group_date:=(r->>'transaction_date')::date;group_posted:=(r->>'posting_date')::date;first:=false;
    elsif group_ref is null or r->>'reference' is distinct from group_ref or r->>'description' is distinct from group_desc or (r->>'transaction_date')::date<>group_date or (r->>'posting_date')::date<>group_posted then raise exception 'Only same issuer reference/date/merchant charge and fee rows may aggregate';end if;
    group_usage:=array_append(group_usage,ordinal);group_amt:=group_amt+public.recovered_card_minor(r,'amount_minor');
   end loop;
   if (g->>'date')::date<>group_date then raise exception 'Canonical expense date differs from issuer transaction date';end if;
  end if;
  if public.recovered_card_minor(g,'amount_minor')<>-group_amt or group_amt=0 or g->>'transaction_type' is distinct from (case when group_amt>0 then 'expense' else 'income' end) then raise exception 'Exact canonical signed economic group amount differs';end if;
  if g->'existing'='true'::jsonb then
   raw_prior:=g->'prior_book';matched_count:=matched_count+1;
   if jsonb_typeof(raw_prior) is distinct from 'object' or raw_prior->>'id' is distinct from g->>'transaction_id' or raw_prior->>'accountId' is distinct from p->>'account_id' or raw_prior->>'type' is distinct from g->>'transaction_type' or raw_prior->>'status'<>'Approved'
   or raw_prior->>'category' is distinct from g->>'category' or raw_prior->>'subcategory' is distinct from g->>'subcategory' or raw_prior->>'budget_category' is distinct from g->>'budget_category' or raw_prior->>'budgetCategory' is distinct from g->>'budgetCategory' or raw_prior->>'description' is distinct from g->>'description' or g->>'classification_state' not in('existing_reviewed_category','classification_held') then raise exception 'Preserve exact previously reviewed purpose/category and legacy source identity';end if;
   if g->>'authority'='unique_native_amount_and_exact_transaction_or_posted_date' then
    if (raw_prior->>'amount')::numeric*100<>-group_amt or (raw_prior->>'date')::date not in(group_date,group_posted) then raise exception 'Unique exact prior amount/date group differs';end if;
   elsif g->>'authority'='reviewed_unique_exact_merchant_amount_date_alias' then
    if (raw_prior->>'amount')::numeric*100<>-group_amt or least(abs((raw_prior->>'date')::date-group_date),abs((raw_prior->>'date')::date-group_posted))>7 or jsonb_array_length(g->'issuer_ordinals')<>1 then raise exception 'Reviewed exact source merchant date alias differs';end if;
   elsif g->>'authority'='unique_explicit_merchant_principal_plus_issuer_fee_and_vat' then
    select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=(g->'issuer_ordinals'->>0)::int;
    if jsonb_array_length(g->'issuer_ordinals')<>2 or (r->>'fee_display')::numeric<=0 or public.recovered_card_minor(r,'amount_minor')-(r->>'fee_display')::numeric*100<>-(raw_prior->>'amount')::numeric*100 or least(abs((raw_prior->>'date')::date-group_date),abs((raw_prior->>'date')::date-group_posted))>7 then raise exception 'Explicit source principal and fee/VAT component proof differs';end if;
   elsif g->>'authority'='exact_owner_sent_authorization_and_observed_card_state' then
    if (raw_prior->>'amount')::numeric*100<>-group_amt or raw_prior->>'date' is distinct from g->>'date' or g->>'post_ordinal' is null then raise exception 'Owner-sent source exactly matches original raw charge required';end if;
   else raise exception 'Unsupported preexisting raw source association';end if;
  else
   if g->'prior_book' is distinct from 'null'::jsonb or g->>'authority'<>'new_independent_issuer_source_group' or g->>'post_ordinal' is not null or g->>'budget_category' is not null or g->>'budgetCategory' is not null or g->>'subcategory' is not null or g->>'description' is distinct from group_desc
   or not ((g->>'classification_state'='classification_held' and g->>'category'='Source movement (classification held)') or (g->>'classification_state'='explicit_issuer_cashback' and g->>'category'='Cashback' and group_desc='Cashback Received' and group_amt<0) or (g->>'classification_state'='explicit_issuer_charge' and g->>'category'='Card Charges' and group_desc='PROFIT TRX' and group_amt>0)) then raise exception 'New source merchant purpose may not be invented';end if;
  end if;
  if g->>'classification_state'='classification_held' then classification_held:=classification_held+1;end if;
 end loop;
 if cardinality(group_usage)+cardinality(peer_usage)<>rows_count or cardinality(group_post)<>post_n or exists(select 1 from jsonb_array_elements(p->'payments') x where (x->>'transaction_id')::uuid=any(group_ids)) then raise exception 'Every source economic movement must occur exactly once';end if;
 for legacy in select value from jsonb_array_elements(p->'legacy') loop
  legacy_count:=legacy_count+1;
  if (legacy->>'transaction_id')::uuid=any(group_ids) or jsonb_typeof(legacy->'prior_book') is distinct from 'object' or legacy->'prior_book'->>'id' is distinct from legacy->>'transaction_id' or legacy->'prior_book'->>'accountId' is distinct from p->>'account_id' or legacy->'prior_book'->>'status'<>'Approved' or legacy->>'reason' not in('issuer_account_membership_unproven_preserve_original_in_audit','prior_adjustment_superseded_by_complete_issuer_history') then raise exception 'Unsupported original history requires explicit immutable supersession';end if;
  group_ids:=array_append(group_ids,(legacy->>'transaction_id')::uuid);
  if legacy->>'reason'='prior_adjustment_superseded_by_complete_issuer_history' then
   select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=(legacy->>'prior_adjustment_source_ordinal')::int;
   if not found or legacy->'prior_adjustment'->>'generated_transaction_id' is distinct from legacy->>'transaction_id' or legacy->'prior_adjustment'->>'id' is distinct from legacy->'prior_book'->>'reconciliation_adjustment_id' or legacy->'prior_adjustment'->>'status'<>'applied' or (legacy->'prior_adjustment'->>'actual_value')::numeric*100<>-public.recovered_card_minor(r,'running_minor') or (r->>'posting_date')::date>(legacy->'prior_adjustment'->>'effective_date')::date then raise exception 'Prior reconciliation audit preserved as exact issuer source balance observation and superseded from economic ledger';end if;
  elsif not (legacy->'prior_book'->>'reconciliation_adjustment_id' is null and legacy->'prior_book'->>'transferGroupId' is null and legacy->'prior_book'->>'transfer_group_id' is null) then raise exception 'Unsupported grouped or adjustment record cannot be silently superseded';end if;
 end loop;
 if (select coalesce(sum((x->>'amount_minor')::bigint),0) from jsonb_array_elements(p->'groups')x)+peer_total<>opening-(used-gap) then raise exception 'Canonical transaction ledger does not lead to source exposure';end if;
 return jsonb_build_object('opening_minor',opening,'issuer_closing_minor',running,'issuer_cycles',cycle_n,'issuer_rows',rows_count,'issuer_charge_minor',charges,'issuer_payment_minor',repay,'issuer_credit_minor',credits,'post_completed_authorized_minor',completed_suffix,'post_pending_minor',pending,'post_payment_minor',peer_total-repay,'post_payment_groups',peer_n-cardinality(peer_usage),'computed_completed_minor',posted,'completed_exposure_minor',posted+gap,'pending_exposure_minor',pending,'credit_limit_minor',limit_minor,'available_minor',available,'utilized_minor',used,'unclassified_observed_difference_minor',gap,'canonical_groups',jsonb_array_length(p->'groups')+peer_n,'peer_payment_groups',peer_n,'owner_observation_rows',post_n,'legacy_superseded_count',legacy_count,'matched_existing_groups',matched_count,'classification_held_groups',classification_held,'approved_ledger_net_minor',opening-(used-gap),'budget_classification_complete',classification_held=0,'neutral_observation_is_transaction',false);
end;$$;
revoke all on function public.recovered_card_issuer_plan_math(jsonb) from public,anon,authenticated,service_role;

create function public.recovered_card_document_custody(p jsonb,issuer_bytes bytea[],owner_bytes bytea[]) returns boolean language plpgsql immutable security invoker set search_path='' as $$
declare i int:=0;h text;
begin
 if cardinality(issuer_bytes) is distinct from jsonb_array_length(p->'issuer_documents') or cardinality(owner_bytes) is distinct from jsonb_array_length(p->'owner_documents') then return false;end if;
 for h in select value from jsonb_array_elements_text(p->'issuer_documents') loop i:=i+1;if issuer_bytes[i] is null or encode(sha256(issuer_bytes[i]),'hex') is distinct from h then return false;end if;end loop;i:=0;
 for h in select value from jsonb_array_elements_text(p->'owner_documents') loop i:=i+1;if owner_bytes[i] is null or encode(sha256(owner_bytes[i]),'hex') is distinct from h then return false;end if;end loop;
 return true;
end;$$;
revoke all on function public.recovered_card_document_custody(jsonb,bytea[],bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

-- Entire owner snapshot excluding only the reviewed card raw rows/account. Shared
-- RPC calculates exact category/day owner spend from snake legacy fields, not source
-- guesses. Do not change member-visible historical amounts in this scope.
create function public.recovered_card_unrelated_snapshot(u uuid,a uuid) returns jsonb language sql volatile security definer set search_path='' as $$
select (public.recovered_bank_scope_snapshot(u)-'accounts'-'bank')||jsonb_build_object('other_accounts',(select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from public.accounts x where x.user_id=u and x.id<>a),'other_transactions',(select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from public.transactions x where x.user_id=u and x."accountId" is distinct from a))
$$;
revoke all on function public.recovered_card_unrelated_snapshot(uuid,uuid) from public,anon,authenticated,service_role;
create function public.recovered_card_shared_spend(u uuid) returns jsonb language sql stable security definer set search_path='' as $$
select coalesce(jsonb_agg(jsonb_build_array(x.category,x.date,x.amount) order by x.category,x.date),'[]'::jsonb) from (
 select lower(coalesce(t.budget_category,t.category,'')) category,t.date,sum(abs(t.amount)) amount
 from public.transactions t where t.user_id=u and t.type='expense' and coalesce(t.status,'Approved')='Approved' and exists(select 1 from public.budget_shares b where b.owner_user_id=u and (b.category is null or lower(trim(b.category))='all' or lower(b.category)=lower(coalesce(t.budget_category,t.category,''))))
 group by 1,2
)x
$$;
revoke all on function public.recovered_card_shared_spend(uuid) from public,anon,authenticated,service_role;

create function public.recovered_card_peer_validate(u uuid,a uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m jsonb;member public.recovered_complete_bank_economic_members%rowtype;commit_row public.recovered_complete_bank_economic_commits%rowtype;card public.transactions%rowtype;bank public.transactions%rowtype;bankmember public.recovered_complete_bank_economic_members%rowtype;gid uuid;v numeric;out_rows jsonb:='[]';
begin
 for m in select value from jsonb_array_elements(p->'payments') loop
  select * into member from public.recovered_complete_bank_economic_members where document_sha256=m->>'document_sha256' and source_ordinal=(m->>'source_ordinal')::integer and account_id=a and transaction_id=(m->>'transaction_id')::uuid and source_hash=m->>'source_hash';
  if not found then raise exception 'Independent reciprocal card source membership missing';end if;
  select * into commit_row from public.recovered_complete_bank_economic_commits where review_id=member.review_id and user_id=u and account_id=(p->>'peer_bank_id')::uuid;
  if not found then raise exception 'Owner reviewed bank counterpart lineage missing';end if;
  if not exists(select 1 from public.recovered_complete_bank_economic_reviews z join public.recovered_complete_bank_economic_confirmations q on q.review_id=z.id and q.digest=z.digest and public.complete_bank_review_is_authorized(z.id,z.digest) where z.id=commit_row.review_id and z.user_id=u) then raise exception 'Independent reciprocal source confirmation missing';end if;
  select * into card from public.transactions where id=member.transaction_id and user_id=u and "accountId"=a;
  if not found or to_jsonb(card) is distinct from member.applied_book then raise exception 'Active exact card peer source book changed';end if;
  gid:=coalesce(card."transferGroupId",card.transfer_group_id);v:=public.recovered_card_minor(m,'signed_minor')::numeric/100;
  if gid is null or gid<>(m->>'transfer_group_id')::uuid or card.amount<>v or card.date is distinct from (m->>'accounting_date')::date or card.type<>'income' or card.status<>'Approved' or coalesce(card."transferRole",card.transfer_role)<>'principal_in' or card.category<>'Transfer' then raise exception 'Exact card repayment economic leg differs';end if;
  select * into bank from public.transactions where user_id=u and "accountId"=(p->>'peer_bank_id')::uuid and coalesce("transferGroupId",transfer_group_id)=gid and status='Approved' and type='expense' and amount=-v and coalesce("transferRole",transfer_role)='principal_out' and category='Transfer';
  if not found or (select count(*) from public.transactions where coalesce("transferGroupId",transfer_group_id)=gid and status='Approved')<>2 then raise exception 'Exactly two reciprocal source payment economic legs required';end if;
  select * into bankmember from public.recovered_complete_bank_economic_members where review_id=member.review_id and transaction_id=bank.id and account_id=bank."accountId";
  if not found or to_jsonb(bank) is distinct from bankmember.applied_book then raise exception 'Confirmed source bank repayment leg missing or changed';end if;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('card_transaction_id',card.id,'bank_transaction_id',bank.id,'review_id',member.review_id,'document_sha256',member.document_sha256,'source_ordinal',member.source_ordinal,'source_hash',member.source_hash,'transfer_group_id',gid,'card_book',to_jsonb(card),'bank_book',to_jsonb(bank),'bank_source_native_date',bankmember.source_row->'native_date'));
 end loop;
 return out_rows;
end;$$;
revoke all on function public.recovered_card_peer_validate(uuid,uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.recovered_card_assert_source_free(p_review uuid,p_tx uuid,p_doc text,p_ord int,p_hash text) returns void language plpgsql security definer set search_path='' as $$
declare conflict boolean;
begin
 perform pg_advisory_xact_lock(hashtextextended('finova:source-transaction:'||p_tx::text,0));
 perform pg_advisory_xact_lock(hashtextextended('finova:source-occurrence:'||p_hash,0));
 if exists(select 1 from public.recovered_complete_bank_economic_members where transaction_id=p_tx or (document_sha256=p_doc and source_ordinal=p_ord) or source_hash=p_hash) or exists(select 1 from public.recovered_complete_bank_economic_legacy where transaction_id=p_tx)
 or exists(select 1 from public.recovered_bank_scope_rows where transaction_id=p_tx or source_hash=p_hash) or exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=p_tx)
 or exists(select 1 from public.recovered_card_issuer_occurrences where (transaction_id=p_tx and review_id is distinct from p_review) or (document_sha256=p_doc and source_ordinal=p_ord) or source_hash=p_hash) or exists(select 1 from public.recovered_card_issuer_legacy where transaction_id=p_tx) then raise exception 'Existing immutable source occurrence/transaction claim conflict';end if;
 if to_regclass('public.third_party_reimbursement_claims') is not null then
  execute 'select exists(select 1 from public.third_party_reimbursement_claims where (transaction_id=$1 and reversed_at is null) or source_hash=$2 or obligation_hash=$2)' into conflict using p_tx,p_hash;
  if conflict then raise exception 'Existing third-party reimbursement must be jointly reviewed before card source economic reassignment';end if;
 end if;
end;$$;
revoke all on function public.recovered_card_assert_source_free(uuid,uuid,text,int,text) from public,anon,authenticated,service_role;

create function public.recovered_card_validate_preimage(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;acc public.accounts%rowtype;g jsonb;l jsonb;r jsonb;tx public.transactions%rowtype;tid uuid;ordinal int;ids uuid[]:='{}';peer_ids uuid[]:='{}';peer jsonb;actual_approved uuid[];expected_approved uuid[];f jsonb;calc jsonb;old_adjust jsonb;h text;source_date date;before_shared jsonb;competing int;
begin
 if u is null or a is null or a=(p->>'peer_bank_id')::uuid or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner-only card scope required';end if;
 calc:=public.recovered_card_issuer_plan_math(p);
 select * into acc from public.accounts where user_id=u and id=a;
 if not found or acc.type<>'Credit' or acc.currency<>'SAR' or nullif(trim(coalesce(acc.owner,'')),'') is not null or acc.platform_details->>'cardLast4' is distinct from p->>'card_suffix' or acc.balance*100<>public.recovered_card_minor(p,'expected_book_balance_minor') or acc.updated_at is distinct from (p->>'expected_book_updated_at')::timestamptz or exists(select 1 from public.account_shares where account_id=a) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category))='all')) then raise exception 'Exact owned unshared credit card identity/current preimage required';end if;
 if not exists(select 1 from public.accounts where id=(p->>'peer_bank_id')::uuid and user_id=u and type='Checking' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null) then raise exception 'Owned card repayment peer required';end if;
 if exists(select 1 from public.recovered_card_issuer_commits where account_id=a) then raise exception 'Card already has an active complete source review';end if;
 peer:=public.recovered_card_peer_validate(u,a,p);select coalesce(array_agg((z->>'card_transaction_id')::uuid),'{}') into peer_ids from jsonb_array_elements(peer)z;
 for g in select value from jsonb_array_elements(p->'groups') loop
  tid:=(g->>'transaction_id')::uuid;
  if tid=any(ids) or tid=any(peer_ids) then raise exception 'Card group cannot reuse peer financial row';end if;
  if (g->>'existing')::boolean then
   select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
   if not found or to_jsonb(tx) is distinct from g->'prior_book' or tx.status<>'Approved' or coalesce(tx."transferGroupId",tx.transfer_group_id) is not null or coalesce(tx."transferRole",tx.transfer_role) is not null or tx.reconciliation_adjustment_id is not null or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null or (coalesce(tx."recurringId",tx.recurring_id) is not null and (g->>'authority'<>'unique_explicit_merchant_principal_plus_issuer_fee_and_vat' or to_char(tx.date,'YYYY-MM')<>to_char((g->>'date')::date,'YYYY-MM') or (tx."recurringId" is not null and tx.recurring_id is not null and tx."recurringId"<>tx.recurring_id))) then raise exception 'Exact original nonpayment card group preimage or linkage differs';end if;
   if g->>'authority'='unique_native_amount_and_exact_transaction_or_posted_date' then
    select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=(g->'issuer_ordinals'->>0)::int;
    select count(*) into competing from public.transactions q where q.user_id=u and q."accountId"=a and q.status='Approved' and q.amount=tx.amount and q.date in((r->>'transaction_date')::date,(r->>'posting_date')::date) and coalesce(q."transferGroupId",q.transfer_group_id) is null and q.reconciliation_adjustment_id is null;
    if competing<>1 then raise exception 'Exact amount/date old source association is ambiguous';end if;
   end if;
   ids:=array_append(ids,tid);
  elsif exists(select 1 from public.transactions where id=tid) then raise exception 'New issuer group identity already exists';end if;
  if exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char((g->>'date')::date,'YYYY-MM')) or ((g->>'existing')::boolean and exists(select 1 from public.period_locks where user_id=u and year_month=to_char(tx.date,'YYYY-MM'))) then raise exception 'Source group has a linked contribution/reward/locked period requiring separate review';end if;
  if g->>'post_ordinal' is not null then
   select value into r from jsonb_array_elements(p->'post_rows') where (value->>'post_ordinal')::int=(g->>'post_ordinal')::int;
   perform public.recovered_card_assert_source_free(null,tid,r->>'sms_evidence_sha256',(r->>'post_ordinal')::int,r->>'source_hash');
  else for ordinal in select value::int from jsonb_array_elements_text(g->'issuer_ordinals') loop
   select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ordinal;
   perform public.recovered_card_assert_source_free(null,tid,r->>'document_sha256',(r->>'row_in_cycle')::int,r->>'source_hash');
  end loop;end if;
 end loop;
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
  if not found or tid=any(ids) or tid=any(peer_ids) or to_jsonb(tx) is distinct from l->'prior_book' or tx.status<>'Approved' or coalesce(tx."transferGroupId",tx.transfer_group_id) is not null or (tx."recurringId" is not null and tx.recurring_id is not null and tx."recurringId"<>tx.recurring_id) or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(tx.date,'YYYY-MM')) then raise exception 'Unsupported old card row must be exact unlinked audited preimage';end if;
  if l->>'reason'='prior_adjustment_superseded_by_complete_issuer_history' then
   select to_jsonb(z) into old_adjust from public.reconciliation_adjustments z where z.id=tx.reconciliation_adjustment_id and z.user_id=u and z.entity_id=a and z.entity_type='account' and z.mechanism='reconcile_balance' and z.status='applied' and z.generated_transaction_id=tid and z.reversed_by_adjustment_id is null;
   if not found or old_adjust is distinct from l->'prior_adjustment' or (old_adjust->>'delta')::numeric<>tx.amount then raise exception 'Prior adjustment audit changed or unsupported';end if;
  elsif tx.reconciliation_adjustment_id is not null then raise exception 'Unexpected adjustment history';end if;
  -- The original unsupported economic record is retained, not silently removed.
  perform public.recovered_card_assert_source_free(null,tid,'',0,encode(sha256(convert_to('card-legacy:'||tid::text,'UTF8')),'hex'));
  ids:=array_append(ids,tid);
 end loop;
 select coalesce(array_agg(id order by id),'{}') into actual_approved from public.transactions where user_id=u and "accountId"=a and status='Approved';
 select coalesce(array_agg(id order by id),'{}') into expected_approved from unnest(ids||peer_ids)id;
 if actual_approved is distinct from expected_approved then raise exception 'Complete approved legacy/source/peer card population differs; cannot hide an extra transaction';end if;
 before_shared:=public.recovered_card_shared_spend(u);f:=public.recovered_card_unrelated_snapshot(u,a);
 return jsonb_build_object('account',to_jsonb(acc),'peer',peer,'math',calc,'unrelated_hash',encode(sha256(convert_to(f::text,'UTF8')),'hex'),'shared_spend_hash',encode(sha256(convert_to(before_shared::text,'UTF8')),'hex'));
end;$$;
revoke all on function public.recovered_card_validate_preimage(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.retain_recovered_card_issuer(p_id uuid,p_owner uuid,p_plan jsonb,p_issuer bytea[],p_owner_documents bytea[])
returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();s jsonb;h text;pre_hash text;
begin
 if actor is null or actor=p_owner or p_id is null or not public.recovered_card_document_custody(p_plan,p_issuer,p_owner_documents) then raise exception 'Original issuer PDFs and owner evidence bytes required for independent custody';end if;
 s:=public.recovered_card_validate_preimage(p_owner,p_plan);pre_hash:=encode(sha256(convert_to(s::text,'UTF8')),'hex');h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,pre_hash)::text,'UTF8')),'hex');
 insert into public.recovered_card_issuer_reviews(id,user_id,account_id,intake_actor,plan,preimage_hash,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,actor,p_plan,pre_hash,h);return h;
end;$$;
revoke all on function public.retain_recovered_card_issuer(uuid,uuid,jsonb,bytea[],bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_card_issuer(uuid,uuid,jsonb,bytea[],bytea[]) to finova_source_custodian;
create function public.confirm_recovered_card_issuer(p_id uuid,p_digest text,p_issuer bytea[],p_owner_documents bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_card_issuer_reviews%rowtype;actor uuid:=auth.uid();h text;
begin
 select * into r from public.recovered_card_issuer_reviews where id=p_id;
 if not found or r.review_mode<>'independent' or actor is null or actor in(r.user_id,r.intake_actor) or p_digest is distinct from r.digest or not public.recovered_card_document_custody(r.plan,p_issuer,p_owner_documents) then raise exception 'Independent same original issuer and owner source review required';end if;
 h:=encode(sha256(convert_to(public.recovered_card_validate_preimage(r.user_id,r.plan)::text,'UTF8')),'hex');
 if h is distinct from r.preimage_hash or r.digest is distinct from encode(sha256(convert_to(jsonb_build_array(r.user_id,r.plan,h)::text,'UTF8')),'hex') then raise exception 'Reviewed exact source card preimage changed';end if;
 insert into public.recovered_card_issuer_confirmations values(p_id,actor,p_digest,now());
end;$$;
revoke all on function public.confirm_recovered_card_issuer(uuid,text,bytea[],bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_card_issuer(uuid,text,bytea[],bytea[]) to finova_source_reviewer;


create function public.card_issuer_review_is_authorized(p_id uuid,p_digest text) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.recovered_card_issuer_reviews r join public.recovered_card_issuer_confirmations c on c.review_id=r.id and c.digest=r.digest
 where r.id=p_id and r.digest=p_digest and ((r.review_mode='independent' and c.reviewer_actor not in(r.user_id,r.intake_actor)) or (r.review_mode='owner_verified' and r.intake_actor=r.user_id and c.reviewer_actor=r.user_id)))
$$;
revoke all on function public.card_issuer_review_is_authorized(uuid,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.stage_my_owner_card_issuer_review(p_id uuid,p_plan jsonb,p_issuer bytea[],p_owner_documents bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();s jsonb;h text;pre_hash text;
begin
 if u is null or p_id is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not public.recovered_card_document_custody(p_plan,p_issuer,p_owner_documents) then raise exception 'Approved owner and exact original issuer PDFs and owner evidence required';end if;
 s:=public.recovered_card_validate_preimage(u,p_plan);pre_hash:=encode(sha256(convert_to(s::text,'UTF8')),'hex');h:=encode(sha256(convert_to(jsonb_build_array('owner_verified',u,p_plan,pre_hash)::text,'UTF8')),'hex');
 insert into public.recovered_card_issuer_reviews(id,user_id,account_id,intake_actor,plan,preimage_hash,digest,review_mode) values(p_id,u,(p_plan->>'account_id')::uuid,u,p_plan,pre_hash,h,'owner_verified');
 return jsonb_build_object('review_id',p_id,'review_mode','owner_verified','status','awaiting_owner_confirmation','digest',h,'account_id',p_plan->>'account_id','issuer_cutoff',p_plan->>'issuer_cutoff','owner_cutoff',p_plan->>'owner_cutoff','math',s->'math');
end$$;
revoke all on function public.stage_my_owner_card_issuer_review(uuid,jsonb,bytea[],bytea[]) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.stage_my_owner_card_issuer_review(uuid,jsonb,bytea[],bytea[]) to authenticated;
create function public.confirm_my_owner_card_issuer_review(p_id uuid,p_digest text,p_issuer bytea[],p_owner_documents bytea[],p_accept_exact_source boolean) returns void language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_card_issuer_reviews%rowtype;h text;
begin
 if u is null or p_accept_exact_source is distinct from true or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Explicit authenticated owner issuer approval required';end if;
 select * into r from public.recovered_card_issuer_reviews where id=p_id and user_id=u and intake_actor=u and review_mode='owner_verified' and digest=p_digest;
 if not found or not public.recovered_card_document_custody(r.plan,p_issuer,p_owner_documents) then raise exception 'Owner exact issuer review missing or digest/documents changed';end if;
 h:=encode(sha256(convert_to(public.recovered_card_validate_preimage(u,r.plan)::text,'UTF8')),'hex');
 if h is distinct from r.preimage_hash or r.digest is distinct from encode(sha256(convert_to(jsonb_build_array('owner_verified',u,r.plan,h)::text,'UTF8')),'hex') then raise exception 'Owner issuer preimage changed';end if;
 insert into public.recovered_card_issuer_confirmations values(p_id,u,p_digest,now());
end$$;
revoke all on function public.confirm_my_owner_card_issuer_review(uuid,text,bytea[],bytea[],boolean) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.confirm_my_owner_card_issuer_review(uuid,text,bytea[],bytea[],boolean) to authenticated;

create function public.read_my_recovered_card_issuer_ledger(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_card_issuer_commits%rowtype;r public.recovered_card_issuer_reviews%rowtype;acc public.accounts%rowtype;m jsonb;peer jsonb;actual_ids uuid[];expected_ids uuid[];net numeric;stale boolean;rows_out jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only card issuer ledger required';end if;
 select * into c from public.recovered_card_issuer_commits where account_id=p_account and user_id=u;
 if not found then return jsonb_build_object('status','not_reviewed','account_id',p_account);end if;
 select * into r from public.recovered_card_issuer_reviews where id=c.review_id;
 m:=public.recovered_card_issuer_plan_math(r.plan);
 begin peer:=public.recovered_card_peer_validate(u,p_account,r.plan);exception when others then return jsonb_build_object('status','source_identity_stale','account_id',p_account);end;
 if not public.card_issuer_review_is_authorized(r.id,r.digest) or exists(select 1 from public.recovered_card_issuer_groups g left join public.transactions t on t.id=g.transaction_id where g.review_id=r.id and to_jsonb(t) is distinct from g.applied_book) or exists(select 1 from public.recovered_card_issuer_legacy g left join public.transactions t on t.id=g.transaction_id where g.review_id=r.id and to_jsonb(t) is distinct from g.superseded_book) or (select count(*) from public.recovered_card_issuer_groups where review_id=r.id)+(select count(*) from public.recovered_card_issuer_peer_links where review_id=r.id)<>public.recovered_card_minor(m,'canonical_groups') or (select count(*) from public.recovered_card_issuer_occurrences where review_id=r.id)+(select count(*) from public.recovered_card_issuer_peer_links where review_id=r.id)<>public.recovered_card_minor(m,'issuer_rows')+public.recovered_card_minor(m,'owner_observation_rows')+public.recovered_card_minor(m,'post_payment_groups') then return jsonb_build_object('status','source_identity_stale','account_id',p_account);end if;
 select * into acc from public.accounts where user_id=u and id=p_account;
 select coalesce(array_agg(id order by id),'{}'),coalesce(sum(amount),0) into actual_ids,net from public.transactions where user_id=u and "accountId"=p_account and status='Approved';
 select coalesce(array_agg(transaction_id order by transaction_id),'{}') into expected_ids from (select transaction_id from public.recovered_card_issuer_groups where review_id=r.id union all select transaction_id from public.recovered_card_issuer_peer_links where review_id=r.id) q;
 stale:=actual_ids is distinct from expected_ids or net*100<>public.recovered_card_minor(m,'approved_ledger_net_minor') or acc.balance*100<>-public.recovered_card_minor(m,'utilized_minor') or acc.type<>'Credit' or acc.currency<>'SAR' or acc.platform_details->>'cardLast4' is distinct from r.plan->>'card_suffix' or exists(select 1 from public.account_shares where account_id=p_account);
 select coalesce(jsonb_agg(jsonb_build_object('source_ordinal',z->'ordinal','type',z->'kind','date',z->'transaction_date','posting_date',z->'posting_date','description',z->'description','amount_minor',-(z->>'amount_minor')::bigint,'running_exposure_minor',z->'running_minor') order by (z->>'ordinal')::integer),'[]') into rows_out from jsonb_array_elements(r.plan->'issuer_rows') z;
 return m||jsonb_build_object('status',case when stale then 'historical_source_ledger_current_mark_changed' else 'complete_source_card_economic_ledger' end,'account_id',p_account,'review_mode',r.review_mode,'account_name',acc.name,'issuer_cutoff',r.plan->'issuer_cutoff','owner_cutoff',r.plan->'owner_cutoff','current_balance_minor',acc.balance*100,'no_cash_plug',true,'peer_current_balances_changed',false,'source_rows',rows_out,'post_payment_rows',(select coalesce(jsonb_agg(jsonb_build_object('card_date',x->'accounting_date','bank_posting_date',y->'bank_source_native_date','amount_minor',x->'signed_minor') order by x->>'accounting_date'),'[]') from jsonb_array_elements(r.plan->'payments')x join jsonb_array_elements(peer)y on x->>'transaction_id'=y->>'card_transaction_id' where x->>'evidence_kind'='issuer_alert_and_bank_native'),'post_rows',(select jsonb_agg(z-array['source_hash_basis','source_hash','sms_evidence_sha256','observation_sha256','message_id','source_context'] order by (z->>'post_ordinal')::int) from jsonb_array_elements(r.plan->'post_rows')z));
end;$$;
revoke all on function public.read_my_recovered_card_issuer_ledger(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_card_issuer_ledger(uuid) to authenticated;
create function public.read_my_recovered_card_issuer_ledgers() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();a uuid;v jsonb:='[]';begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only card issuer ledger required';end if;
 for a in select account_id from public.recovered_card_issuer_commits where user_id=u loop v:=v||jsonb_build_array(public.read_my_recovered_card_issuer_ledger(a)-'source_rows'-'post_rows'-'post_payment_rows');end loop;return v;
end$$;
revoke all on function public.read_my_recovered_card_issuer_ledgers() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_card_issuer_ledgers() to authenticated;

create function public.apply_recovered_card_issuer(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.recovered_card_issuer_reviews%rowtype;u uuid:=auth.uid();p jsonb;a uuid;pre jsonb;math jsonb;after_acc jsonb;g jsonb;l jsonb;z jsonb;tid uuid;ordinal integer;applied jsonb;result jsonb;
begin
 select * into r from public.recovered_card_issuer_reviews where id=p_id and user_id=u;
 if not found or p_digest is distinct from r.digest or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not public.card_issuer_review_is_authorized(p_id,p_digest) then raise exception 'Independent owner-approved source review required';end if;
 p:=r.plan;a:=r.account_id;perform pg_advisory_xact_lock(hashtextextended('finova:complete-bank-economic:'||u::text,0));
 lock table public.accounts,public.transactions,public.reconciliation_adjustments,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.period_locks,public.recovered_complete_bank_economic_members,public.recovered_complete_bank_economic_legacy,public.recovered_bank_scope_rows,public.recovered_bank_scope_legacy in share row exclusive mode;
 if exists(select 1 from public.recovered_card_issuer_commits where review_id=p_id) then return public.read_my_recovered_card_issuer_ledger(a)||jsonb_build_object('idempotent',true);end if;
 pre:=public.recovered_card_validate_preimage(u,p);math:=pre->'math';
 if r.preimage_hash is distinct from encode(sha256(convert_to(pre::text,'UTF8')),'hex') then raise exception 'Reviewed card source preimage changed';end if;
 update public.accounts set balance=-public.recovered_card_minor(math,'utilized_minor')::numeric/100,updated_at=now() where id=a and user_id=u returning to_jsonb(accounts) into after_acc;
 insert into public.recovered_card_issuer_commits(review_id,user_id,account_id,before_account,after_account,receipt) values(p_id,u,a,pre->'account',after_acc,math);
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;
  update public.transactions set status='Rejected',rejection_reason='Superseded by complete issuer accounting ('||r.review_mode||'); retained original evidence.',updated_at=now() where id=tid returning to_jsonb(transactions) into applied;
  insert into public.recovered_card_issuer_legacy values(p_id,tid,u,l->'prior_book',applied,l->>'reason',case when l->'prior_adjustment'='null'::jsonb then null else l->'prior_adjustment' end);
 end loop;
 for g in select value from jsonb_array_elements(p->'groups') loop
  tid:=(g->>'transaction_id')::uuid;
  if (g->>'existing')::boolean then
   if exists(select 1 from public.transactions where id=tid and (date is distinct from (g->>'date')::date or amount<>public.recovered_card_minor(g,'amount_minor')::numeric/100)) then update public.transactions set date=(g->>'date')::date,amount=public.recovered_card_minor(g,'amount_minor')::numeric/100,updated_at=now() where id=tid;end if;
  else
   insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,subcategory,"budgetCategory",budget_category,status,note,created_at,updated_at) values(tid,u,a,(g->>'date')::date,g->>'description',public.recovered_card_minor(g,'amount_minor')::numeric/100,g->>'transaction_type',g->>'category',g->>'subcategory',g->>'budgetCategory',g->>'budget_category','Approved','Verified exact issuer source ('||r.review_mode||'); see immutable physical source record.',now(),now());
  end if;
  select to_jsonb(t) into applied from public.transactions t where id=tid;
  insert into public.recovered_card_issuer_groups values(p_id,tid,u,g,case when g->'prior_book'='null'::jsonb then null else g->'prior_book' end,applied);
  if g->>'post_ordinal' is not null then
   select value into z from jsonb_array_elements(p->'post_rows') where (value->>'post_ordinal')::int=(g->>'post_ordinal')::int;
   perform public.recovered_card_assert_source_free(p_id,tid,z->>'sms_evidence_sha256',(z->>'post_ordinal')::int,z->>'source_hash');
   insert into public.recovered_card_issuer_occurrences values(p_id,u,a,z->>'sms_evidence_sha256',(z->>'post_ordinal')::int,z->>'source_hash',tid,z,'owner_authorization_observation');
  else for ordinal in select value::int from jsonb_array_elements_text(g->'issuer_ordinals') loop
   select value into z from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ordinal;
   perform public.recovered_card_assert_source_free(p_id,tid,z->>'document_sha256',(z->>'row_in_cycle')::int,z->>'source_hash');
   insert into public.recovered_card_issuer_occurrences values(p_id,u,a,z->>'document_sha256',(z->>'row_in_cycle')::int,z->>'source_hash',tid,z,'issuer_posted');
  end loop;end if;
 end loop;
 for z in select value from jsonb_array_elements(pre->'peer') loop
  insert into public.recovered_card_issuer_peer_links values(p_id,(z->>'card_transaction_id')::uuid,u,z->>'document_sha256',(z->>'source_ordinal')::int,z->>'source_hash',z);
 end loop;
 if pre->>'unrelated_hash' is distinct from encode(sha256(convert_to(public.recovered_card_unrelated_snapshot(u,a)::text,'UTF8')),'hex') or pre->>'shared_spend_hash' is distinct from encode(sha256(convert_to(public.recovered_card_shared_spend(u)::text,'UTF8')),'hex') then raise exception 'Unrelated balance, investment, audit, or shared spending changed';end if;
 result:=public.read_my_recovered_card_issuer_ledger(a);
 if result->>'status'<>'complete_source_card_economic_ledger' then raise exception 'Applied exact issuer ledger failed readback';end if;return result;
end;$$;
revoke all on function public.apply_recovered_card_issuer(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_card_issuer(uuid,text) to authenticated;

create function public.guard_recovered_card_economic_member_raw() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.recovered_card_issuer_groups where transaction_id=old.id) or exists(select 1 from public.recovered_card_issuer_legacy where transaction_id=old.id) then raise exception 'Reviewed card issuer ledger requires independent audited successor';end if;if tg_op='DELETE' then return old;end if;return new;
end$$;
revoke all on function public.guard_recovered_card_economic_member_raw() from public,anon,authenticated,service_role;
create trigger guard_recovered_card_economic_member_raw before update or delete on public.transactions for each row execute function public.guard_recovered_card_economic_member_raw();
create function public.guard_recovered_card_cross_claim() returns trigger language plpgsql security definer set search_path='' as $$
declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;h text:=j->>'source_hash';oh text:=j->>'obligation_hash';begin
 if exists(select 1 from public.recovered_card_issuer_occurrences m where m.transaction_id=tid or m.source_hash=h or m.source_hash=oh or (m.document_sha256=j->>'document_sha256' and m.source_ordinal::text=j->>'source_ordinal')) or exists(select 1 from public.recovered_card_issuer_legacy where transaction_id=tid) then raise exception 'Reviewed card issuer ledger requires jointly audited successor, no duplicate claim';end if;return new;
end$$;
revoke all on function public.guard_recovered_card_cross_claim() from public,anon,authenticated,service_role;
create trigger complete_card_no_duplicate_bank before insert on public.recovered_complete_bank_economic_members for each row execute function public.guard_recovered_card_cross_claim();
create trigger complete_card_no_duplicate_bank_legacy before insert on public.recovered_complete_bank_economic_legacy for each row execute function public.guard_recovered_card_cross_claim();
create trigger complete_card_no_duplicate_scope before insert on public.recovered_bank_scope_rows for each row execute function public.guard_recovered_card_cross_claim();
create trigger complete_card_no_duplicate_scope_legacy before insert on public.recovered_bank_scope_legacy for each row execute function public.guard_recovered_card_cross_claim();
do $$begin if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'create trigger complete_card_no_duplicate_reimbursement before insert on public.third_party_reimbursement_claims for each row execute function public.guard_recovered_card_cross_claim()';end if;end$$;


-- 051 recovered_rajhi_card_peer_ledger
-- TEST ONLY: joint independently reviewed native bank/card peer ledger.
-- Does not assert that unrelated accounts or owner cutoffs are closed. Existing historical restoration rows remain immutable.
create table public.recovered_rajhi_card_peer_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_rajhi_card_peer_confirmations(review_id uuid primary key references public.recovered_rajhi_card_peer_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_rajhi_card_peer_commits(review_id uuid primary key references public.recovered_rajhi_card_peer_reviews(id),user_id uuid not null references auth.users(id),bank_account_id uuid not null references public.accounts(id),repayment_count int not null,refund_count int not null,repayment_minor numeric not null,refund_minor numeric not null,committed_at timestamptz not null default now());
create table public.recovered_rajhi_card_peer_members(review_id uuid not null references public.recovered_rajhi_card_peer_commits(review_id),account_id uuid not null references public.accounts(id),document_sha256 text not null,source_ordinal int not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),source_row jsonb not null,original_book jsonb,applied_book jsonb not null,transfer_group_id uuid not null,side text not null check(side in('bank','card')),direction text not null check(direction in('repayment','card_to_bank')),primary key(document_sha256,source_ordinal),unique(transfer_group_id,side));
create table public.recovered_rajhi_card_peer_legacy(review_id uuid not null references public.recovered_rajhi_card_peer_commits(review_id),transaction_id uuid primary key references public.transactions(id),transfer_group_id uuid not null,before_book jsonb not null,rejected_book jsonb not null);
do $$declare n text;begin foreach n in array array['reviews','confirmations','commits','members','legacy'] loop execute format('alter table public.recovered_rajhi_card_peer_%I enable row level security',n);execute format('revoke all on public.recovered_rajhi_card_peer_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',n);execute format('create trigger immutable_rajhi_card_peer before update or delete on public.recovered_rajhi_card_peer_%I for each row execute function public.reject_recovered_bank_scope_mutation()',n);end loop;end$$;
create function public.rajhi_card_peer_member_current(m public.recovered_rajhi_card_peer_members) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.transactions t join public.recovered_rajhi_card_peer_commits c on c.review_id=m.review_id where t.id=m.transaction_id and t.user_id=c.user_id and t."accountId"=m.account_id and t.status='Approved' and to_jsonb(t)=m.applied_book and t.amount*100=(m.source_row->>'signed_minor')::numeric and coalesce(t."transferGroupId",t.transfer_group_id)=m.transfer_group_id)$$;
revoke all on function public.rajhi_card_peer_member_current(public.recovered_rajhi_card_peer_members) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.rajhi_card_peer_source_docs(p jsonb,b bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare d jsonb;i int:=0;h text[]:='{}';begin if cardinality(b)<>jsonb_array_length(p->'documents') or cardinality(b)<2 then return false;end if;for d in select value from jsonb_array_elements(p->'documents') loop i:=i+1;if coalesce(d->>'sha256','')!~'^[a-f0-9]{64}$' or d->>'sha256'=any(h) or b[i] is null or encode(sha256(b[i]),'hex')<>d->>'sha256' then return false;end if;h:=array_append(h,d->>'sha256');end loop;return true;end$$;
revoke all on function public.rajhi_card_peer_source_docs(jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Other economic source registries may not claim the same physical occurrence or raw row.
create function public.rajhi_card_peer_claim_conflict(tid uuid,h text,o integer,sha text,allow_observation boolean) returns boolean language plpgsql stable security definer set search_path='' as $$
declare tbl text;hit boolean;
begin
 if exists(select 1 from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits k on k.review_id=b.review_id join public.recovered_bank_scope_reviews r on r.id=k.review_id where (b.transaction_id=tid or (r.plan->>'issuer_sha256'=h and b.source_ordinal=o)) and not (allow_observation and k.mode='source_identity_observation' and b.transaction_id=tid and r.plan->>'issuer_sha256'=h and b.source_ordinal=o)) or exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=tid) then return true;end if;
 foreach tbl in array array['recovered_card_issuer_occurrences','recovered_card_issuer_groups','recovered_card_issuer_peer_links','recovered_card_issuer_legacy','third_party_reimbursement_claims'] loop
  if to_regclass('public.'||tbl) is not null then execute format('select exists(select 1 from public.%I z where to_jsonb(z)->>''transaction_id''=$1::text or (to_jsonb(z)->>''document_sha256''=$2 and to_jsonb(z)->>''source_ordinal''=$3::text) or to_jsonb(z)->>''source_hash''=$4)',tbl) into hit using tid,h,o,sha;if hit then return true;end if;end if;
 end loop;return false;
end$$;
revoke all on function public.rajhi_card_peer_claim_conflict(uuid,text,integer,text,boolean) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.validate_rajhi_card_peers(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare d jsonb;s jsonb;r jsonb;v jsonb;g jsonb;l jsonb;t public.transactions%rowtype;bank uuid:=(p->>'bank_account_id')::uuid;card uuid;gid uuid;tid uuid;raw jsonb;signed numeric;ord int;keys text[]:='{}';used text[]:='{}';ids uuid[]:='{}';groups uuid[]:='{}';legacy_ids uuid[]:='{}';src jsonb;side_ text;row_count int;account_ uuid;pair_amount numeric;source_keys text[];rest_count int;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p->'documents') is distinct from 'array' or jsonb_typeof(p->'pairs') is distinct from 'array' or jsonb_typeof(p->'legacy') is distinct from 'array' or jsonb_array_length(p->'pairs')<1 then raise exception 'Independent complete native peer plan required';end if;
 if exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','transfer'))) then raise exception 'Shared transfer classification would change shared budget; independent review required';end if;
 if not exists(select 1 from public.accounts where id=bank and user_id=u and type='Checking' and currency='SAR') then raise exception 'Exact owner bank account required';end if;
 for d in select value from jsonb_array_elements(p->'documents') loop
  account_:=(d->>'account_id')::uuid;side_:=d->>'side';ord:=0;
  if not exists(select 1 from public.accounts where id=account_ and user_id=u and currency='SAR' and ((side_='bank' and type='Checking' and id=bank) or (side_='card' and type='Credit' and id<>bank))) or jsonb_typeof(d->'rows') is distinct from 'array' or jsonb_array_length(d->'rows')<>(d->>'row_count')::int or jsonb_array_length(d->'rows')<1 then raise exception 'Full native source account/physical row coverage required';end if;
  for s in select value from jsonb_array_elements(d->'rows') loop
   ord:=ord+1; if (s->>'source_ordinal')::int<>ord or s->>'document_sha256' is distinct from d->>'sha256' or s->>'account_id' is distinct from d->>'account_id' or coalesce(s->>'signed_minor','')!~'^-?(0|[1-9][0-9]{0,24})$' or coalesce(s->>'economic_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(s->>'source_hash','')!~'^[a-f0-9]{64}$' or encode(sha256(convert_to(s->>'source_hash_basis','UTF8')),'hex') is distinct from s->>'source_hash' or s->>'kind' not in('repayment','card_to_bank','other') or ((d->>'sha256')||':'||ord::text)=any(keys) then raise exception 'Exact native source occurrence malformed or reused';end if;
   keys:=array_append(keys,(d->>'sha256')||':'||ord::text);
  end loop;
 end loop;
 if (select count(*) from jsonb_array_elements(p->'documents')d where d->>'side'='bank')<>1 or (select count(distinct d->>'account_id') from jsonb_array_elements(p->'documents')d where d->>'side'='card')<>jsonb_array_length(p->'documents')-1 then raise exception 'Distinct bank/card source documents required';end if;
 for g in select value from jsonb_array_elements(p->'pairs') loop
  gid:=(g->>'transfer_group_id')::uuid;if gid is null or gid=any(groups) or g->>'direction' not in('repayment','card_to_bank') or jsonb_typeof(g->'existing') is distinct from 'boolean' or jsonb_typeof(g->'members') is distinct from 'array' or jsonb_array_length(g->'members')<>2 then raise exception 'Exact two-sided peer group required';end if;groups:=array_append(groups,gid);pair_amount:=0;source_keys:='{}';
  if (select count(*) from jsonb_array_elements(g->'members')m where m->>'side'='bank')<>1 or (select count(*) from jsonb_array_elements(g->'members')m where m->>'side'='card')<>1 then raise exception 'One exact bank and one card occurrence required';end if;
  for r in select value from jsonb_array_elements(g->'members') loop
   tid:=(r->>'transaction_id')::uuid;side_:=r->>'side';account_:=(r->>'account_id')::uuid;
   select x into src from jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where d->>'side'=side_ and d->>'account_id'=r->>'account_id' and x->>'document_sha256'=r->>'document_sha256' and x->>'source_ordinal'=r->>'source_ordinal';
   if not found or tid is null or tid=any(ids) or src->>'source_hash' is distinct from r->>'source_hash' or src->>'kind' is distinct from g->>'direction' or ((src->>'document_sha256')||':'||(src->>'source_ordinal'))=any(used) or src->>'economic_date' is distinct from g->>'economic_date' then raise exception 'Distinct native payment source pair required';end if;
   used:=array_append(used,(src->>'document_sha256')||':'||(src->>'source_ordinal'));ids:=array_append(ids,tid);signed:=(src->>'signed_minor')::numeric;pair_amount:=pair_amount+signed;
   if signed=0 or ((signed<0) is distinct from ((side_='bank')=(g->>'direction'='repayment'))) then raise exception 'Peer direction/sign differs';end if;
   if exists(select 1 from public.recovered_rajhi_card_peer_members where transaction_id=tid or (document_sha256=r->>'document_sha256' and source_ordinal=(r->>'source_ordinal')::int)) or exists(select 1 from public.recovered_complete_bank_economic_members where transaction_id=tid or (document_sha256=r->>'document_sha256' and source_ordinal=(r->>'source_ordinal')::int)) or exists(select 1 from public.recovered_complete_bank_economic_legacy where transaction_id=tid) or public.rajhi_card_peer_claim_conflict(tid,r->>'document_sha256',(r->>'source_ordinal')::int,r->>'source_hash',true) then raise exception 'Peer source already independently claimed';end if;
   if (g->>'existing')::boolean then
    select * into t from public.transactions where id=tid and user_id=u;
    if not found or to_jsonb(t) is distinct from r->'original_book' or t."accountId"<>account_ or t.status<>'Approved' or t.amount*100<>signed or t.category<>'Transfer' or coalesce(t."transferGroupId",t.transfer_group_id)<>gid or coalesce(t."transferRole",t.transfer_role)<>(case when signed<0 then 'principal_out' else 'principal_in' end) then raise exception 'Exact existing reciprocal preimage changed';end if;
    -- Historical restorations have immutable physical dates, with explicit native date stored only in source membership.
    if t.historical_transfer_restoration_id is not null and not exists(select 1 from public.historical_transfer_restorations h where h.id=t.historical_transfer_restoration_id and h.id=gid and h.user_id=u and h.reversed_at is null and ((signed<0 and h.debit_principal_id=tid) or (signed>0 and h.credit_principal_id=tid))) then raise exception 'Historical immutable restoration audit differs';end if;
   else
    if r->'original_book' is distinct from 'null'::jsonb or exists(select 1 from public.transactions where id=tid or coalesce("transferGroupId",transfer_group_id)=gid) or exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=account_ and t.status='Approved' and t.amount*100=signed and coalesce(t."transferGroupId",t.transfer_group_id) is not null and t.date::date between (src->>'economic_date')::date-3 and (src->>'economic_date')::date+3) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char((src->>'economic_date')::date,'YYYY-MM')) then raise exception 'Missing source group is not uniquely unbooked or period locked';end if;
   end if;
  end loop;
  if pair_amount<>0 or ((g->>'existing')::boolean and (select count(*) from public.transactions where coalesce("transferGroupId",transfer_group_id)=gid)<>2) then raise exception 'Whole reciprocal group does not net zero';end if;
 end loop;
 if cardinality(used)<>(select count(*) from jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')r where r->>'kind' in('repayment','card_to_bank')) then raise exception 'Every native repayment/refund occurrence must be paired exactly once';end if;
 for l in select value from jsonb_array_elements(p->'legacy') loop
  gid:=(l->>'transfer_group_id')::uuid;if gid=any(groups) or jsonb_typeof(l->'rows') is distinct from 'array' or jsonb_array_length(l->'rows')<>2 or (select count(*) from public.transactions where coalesce("transferGroupId",transfer_group_id)=gid)<>2 then raise exception 'Unsupported whole transfer group only';end if;groups:=array_append(groups,gid);pair_amount:=0;
  for raw in select value from jsonb_array_elements(l->'rows') loop
   tid:=(raw->>'id')::uuid;select * into t from public.transactions where id=tid and user_id=u;
   if not found or to_jsonb(t) is distinct from raw or tid=any(ids) or tid=any(legacy_ids) or t.status<>'Approved' or t.category<>'Transfer' or coalesce(t."transferGroupId",t.transfer_group_id)<>gid or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or t.reconciliation_adjustment_id is not null or not exists(select 1 from jsonb_array_elements(p->'documents')d where d->>'account_id'=t."accountId"::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(t.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.recovered_complete_bank_economic_members where transaction_id=tid) or exists(select 1 from public.recovered_rajhi_card_peer_members where transaction_id=tid) or public.rajhi_card_peer_claim_conflict(tid,null,null,null,false) or exists(select 1 from jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')r where d->>'account_id'=t."accountId"::text and r->>'kind' in('repayment','card_to_bank') and (r->>'signed_minor')::numeric=t.amount*100) then raise exception 'Unsupported source group not independently absent or linked/locked';end if;
   legacy_ids:=array_append(legacy_ids,tid);pair_amount:=pair_amount+t.amount;
  end loop;
  if pair_amount<>0 or not exists(select 1 from jsonb_array_elements(l->'rows')r where r->>'accountId'=bank::text) or (select count(distinct x->>'accountId') from jsonb_array_elements(l->'rows')x)<>2 then raise exception 'Legacy group must be whole balanced bank/card transfer';end if;
 end loop;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_rajhi_card_peers(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_rajhi_card_peer_review(p_id uuid,p_user uuid,p_plan jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=p_user or not coalesce(public.rajhi_card_peer_source_docs(p_plan,p_docs),false) then raise exception 'Independent source custody bytes required';end if;s:=public.validate_rajhi_card_peers(p_user,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_user,p_plan,s)::text,'UTF8')),'hex');insert into public.recovered_rajhi_card_peer_reviews values(p_id,p_user,actor,p_plan,s,d);return d;end$$;
revoke all on function public.retain_rajhi_card_peer_review(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_rajhi_card_peer_review(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.confirm_rajhi_card_peer_review(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare r public.recovered_rajhi_card_peer_reviews%rowtype;actor uuid:=auth.uid();begin select * into r from public.recovered_rajhi_card_peer_reviews where id=p_id;if not found or actor is null or actor in(r.user_id,r.intake_actor) or p_digest is distinct from r.digest or not coalesce(public.rajhi_card_peer_source_docs(r.plan,p_docs),false) or public.validate_rajhi_card_peers(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact source review required';end if;insert into public.recovered_rajhi_card_peer_confirmations values(p_id,actor,p_digest);end$$;
revoke all on function public.confirm_rajhi_card_peer_review(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_rajhi_card_peer_review(uuid,text,bytea[]) to finova_source_reviewer;
create function public.read_rajhi_card_peer_ledger(p_bank uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();c public.recovered_rajhi_card_peer_commits%rowtype;actual int;begin if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_bank and user_id=u) then raise exception 'Owner scoped peer ledger required';end if;select * into c from public.recovered_rajhi_card_peer_commits where user_id=u and bank_account_id=p_bank order by committed_at desc limit 1;if not found then return null;end if;select count(*) into actual from public.recovered_rajhi_card_peer_members m where review_id=c.review_id and public.rajhi_card_peer_member_current(m);if actual<>2*(c.repayment_count+c.refund_count) or exists(select 1 from public.recovered_rajhi_card_peer_legacy l join public.transactions t on t.id=l.transaction_id where l.review_id=c.review_id and to_jsonb(t) is distinct from l.rejected_book) then return jsonb_build_object('status','held_stale_peer_ledger');end if;return jsonb_build_object('status','complete_exact_reciprocal_source_peers','review_id',c.review_id,'bank_account_id',p_bank,'repayment_count',c.repayment_count,'repayment_minor',c.repayment_minor::text,'refund_count',c.refund_count,'refund_minor',c.refund_minor::text,'source_member_count',actual,'legacy_count',(select count(*) from public.recovered_rajhi_card_peer_legacy where review_id=c.review_id),'rows',(select jsonb_agg(jsonb_build_object('transaction_id',m.transaction_id,'account_id',m.account_id,'account_name',(select a.name from public.accounts a where a.id=m.account_id and a.user_id=u),'document_sha256',m.document_sha256,'source_ordinal',m.source_ordinal,'source_hash',m.source_hash,'transfer_group_id',m.transfer_group_id,'side',m.side,'direction',m.direction,'signed_minor',m.source_row->>'signed_minor','economic_date',m.source_row->>'economic_date','posting_date',m.source_row->>'posting_date','original_book_date',m.applied_book->>'date') order by m.source_row->>'economic_date',m.transfer_group_id,m.side) from public.recovered_rajhi_card_peer_members m where review_id=c.review_id));end$$;
revoke all on function public.read_rajhi_card_peer_ledger(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_rajhi_card_peer_ledger(uuid) to authenticated;
create function public.apply_rajhi_card_peer_review(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare u uuid:=auth.uid();r public.recovered_rajhi_card_peer_reviews%rowtype;p jsonb;s jsonb;post jsonb;g jsonb;m jsonb;src jsonb;raw jsonb;l jsonb;tid uuid;gid uuid;amount numeric;book jsonb;ids uuid[]:='{}';bank uuid;repay_count int:=0;refund_count int:=0;repay numeric:=0;refund numeric:=0;result jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_rajhi_card_peer_commits,public.recovered_rajhi_card_peer_members in share row exclusive mode;
 select * into r from public.recovered_rajhi_card_peer_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.recovered_rajhi_card_peer_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Owner independent reviewed peer plan required';end if;p:=r.plan;bank:=(p->>'bank_account_id')::uuid;if exists(select 1 from public.recovered_rajhi_card_peer_commits where review_id=p_id) then return public.read_rajhi_card_peer_ledger(bank);end if;s:=public.validate_rajhi_card_peers(u,p);if s is distinct from r.snapshot then raise exception 'Reviewed peer financial graph stale';end if;
 for g in select value from jsonb_array_elements(p->'pairs') loop select abs((y.x->>'signed_minor')::numeric) into amount from jsonb_array_elements(g->'members')m join lateral (select x from jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where x->>'document_sha256'=m->>'document_sha256' and x->>'source_ordinal'=m->>'source_ordinal')y on true where m->>'side'='bank';if g->>'direction'='repayment' then repay_count:=repay_count+1;repay:=repay+amount;else refund_count:=refund_count+1;refund:=refund+amount;end if;end loop;
 insert into public.recovered_rajhi_card_peer_commits(review_id,user_id,bank_account_id,repayment_count,refund_count,repayment_minor,refund_minor) values(p_id,u,bank,repay_count,refund_count,repay,refund);
 for l in select value from jsonb_array_elements(p->'legacy') loop gid:=(l->>'transfer_group_id')::uuid;for raw in select value from jsonb_array_elements(l->'rows') loop tid:=(raw->>'id')::uuid;ids:=array_append(ids,tid);update public.transactions set status='Rejected',rejection_reason='Reviewed absent whole bank/card source transfer; original retained',updated_at=now() where id=tid and user_id=u;select to_jsonb(t) into book from public.transactions t where id=tid;insert into public.recovered_rajhi_card_peer_legacy values(p_id,tid,gid,raw,book);end loop;end loop;
 for g in select value from jsonb_array_elements(p->'pairs') loop gid:=(g->>'transfer_group_id')::uuid;for m in select value from jsonb_array_elements(g->'members') loop tid:=(m->>'transaction_id')::uuid;select x into src from jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where x->>'document_sha256'=m->>'document_sha256' and x->>'source_ordinal'=m->>'source_ordinal';amount:=(src->>'signed_minor')::numeric/100;
 if not (g->>'existing')::boolean then ids:=array_append(ids,tid);insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,status,"transferGroupId",transfer_group_id,"transferRole",transfer_role,note,created_at,updated_at) values(tid,u,(m->>'account_id')::uuid,(src->>'economic_date')::date,'Independently reviewed native bank/card transfer',amount,case when amount<0 then 'expense' else 'income' end,'Transfer','Approved',gid,gid,case when amount<0 then 'principal_out' else 'principal_in' end,case when amount<0 then 'principal_out' else 'principal_in' end,'Exact reciprocal source pair; no cash balance posting',now(),now());end if;
 select to_jsonb(t) into book from public.transactions t where id=tid and user_id=u;insert into public.recovered_rajhi_card_peer_members values(p_id,(m->>'account_id')::uuid,m->>'document_sha256',(m->>'source_ordinal')::int,m->>'source_hash',tid,src,m->'original_book',book,gid,m->>'side',g->>'direction');end loop;end loop;
 post:=public.recovered_bank_scope_snapshot(u);if s-'bank' is distinct from post-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'bank')x where (x->>'id')::uuid<>all(ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post->'bank')x where (x->>'id')::uuid<>all(ids)) then raise exception 'Unrelated balances, wealth, physical history or shares changed; rollback';end if;
 result:=public.read_rajhi_card_peer_ledger(bank);if result->>'status'<>'complete_exact_reciprocal_source_peers' then raise exception 'Exact source peer readback differs';end if;return result;
end$$;
revoke all on function public.apply_rajhi_card_peer_review(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_rajhi_card_peer_review(uuid,text) to authenticated;
create function public.guard_rajhi_card_peer_history() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_rajhi_card_peer_members where transaction_id=old.id) or exists(select 1 from public.recovered_rajhi_card_peer_legacy where transaction_id=old.id) then raise exception 'Reviewed bank/card peer source requires independent successor';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
revoke all on function public.guard_rajhi_card_peer_history() from public,anon,authenticated,service_role;
create trigger immutable_rajhi_card_peer_history before update or delete on public.transactions for each row execute function public.guard_rajhi_card_peer_history();

create function public.guard_rajhi_card_peer_other_claim() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;begin if exists(select 1 from public.recovered_rajhi_card_peer_members m where m.transaction_id=tid or (m.document_sha256=j->>'document_sha256' and m.source_ordinal::text=j->>'source_ordinal') or m.source_hash=j->>'source_hash') or exists(select 1 from public.recovered_rajhi_card_peer_legacy where transaction_id=tid) then raise exception 'Reviewed joint peer source already claimed; use existing peer member';end if;return new;end$$;
revoke all on function public.guard_rajhi_card_peer_other_claim() from public,anon,authenticated,service_role;
do $$declare tbl text;begin foreach tbl in array array['recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','third_party_reimbursement_claims'] loop if to_regclass('public.'||tbl) is not null then execute format('create trigger joint_peer_no_duplicate_claim before insert on public.%I for each row execute function public.guard_rajhi_card_peer_other_claim()',tbl);end if;end loop;end$$;


-- 052 recovered_credit_card_export_ledger
-- TEST ONLY. Source-complete dated credit-card export with an independently
-- attested zero closing exposure. Opening is an accounting identity, not an
-- observed issuer opening, cash transaction, fee, or adjustment. The reciprocal
-- bank/card source membership is owned by the independent joint peer module.
create table public.recovered_card_export_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 intake_actor uuid not null references auth.users(id),plan jsonb not null,preimage_hash text not null check(preimage_hash~'^[a-f0-9]{64}$'),
 digest text not null check(digest~'^[a-f0-9]{64}$'),created_at timestamptz default now(),check(intake_actor<>user_id));
create table public.recovered_card_export_confirmations(
 review_id uuid primary key references public.recovered_card_export_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,created_at timestamptz default now());
create table public.recovered_card_export_commits(
 review_id uuid primary key references public.recovered_card_export_reviews(id),user_id uuid not null references auth.users(id),
 account_id uuid not null unique references public.accounts(id),before_account jsonb not null,after_account jsonb not null,receipt jsonb not null,created_at timestamptz default now());
create table public.recovered_card_export_members(
 review_id uuid not null references public.recovered_card_export_commits(review_id),user_id uuid not null references auth.users(id),
 document_sha256 text not null,source_ordinal int not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),
 source_row jsonb not null,original_book jsonb,applied_book jsonb not null,primary key(document_sha256,source_ordinal));
create table public.recovered_card_export_legacy(
 review_id uuid not null references public.recovered_card_export_commits(review_id),user_id uuid not null references auth.users(id),
 transaction_id uuid primary key references public.transactions(id),reason text not null,original_book jsonb not null,rejected_book jsonb not null,prior_adjustment jsonb);
do $$declare t text;begin foreach t in array array['recovered_card_export_reviews','recovered_card_export_confirmations','recovered_card_export_commits','recovered_card_export_members','recovered_card_export_legacy'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_card_export before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);
end loop;end$$;
create function public.recovered_card_export_minor(p jsonb,k text) returns bigint language plpgsql immutable set search_path='' as $$
begin if jsonb_typeof(p->k) is distinct from 'number' or coalesce(p->>k,'')!~'^-?(0|[1-9][0-9]{0,12})$' then raise exception 'Exact integer minor unit required: %',k;end if;return (p->>k)::bigint;end$$;
revoke all on function public.recovered_card_export_minor(jsonb,text) from public,anon,authenticated,service_role;
create function public.recovered_card_export_math(p jsonb) returns jsonb language plpgsql immutable set search_path='' as $$
declare r jsonb;g jsonb;o jsonb:=p->'owner_observation';n int:=0;ord int;amt bigint;net bigint:=0;run bigint;opening bigint;credits bigint:=0;debits bigint:=0;rep bigint:=0;out_amt bigint:=0;merchant_credit bigint:=0;charges bigint:=0;vat bigint:=0;peer_n int:=0;refund_n int:=0;matched int:=0;held int:=0;fee_count int:=0;used int[]:='{}';source_ids int[]:='{}';source_hashes text[]:='{}';physical text[]:='{}';group_ids uuid[]:='{}';raw jsonb;m text;category text;
begin
 if jsonb_typeof(p) is distinct from 'object' or p->>'scope' is distinct from 'complete_credit_card_export_owner_zero_derived_opening' or p->>'issuer_sha256'!~'^[a-f0-9]{64}$' or p->>'issuer_start'!~'^\d{4}-01-01$' or p->>'issuer_cutoff'!~'^\d{4}-\d{2}-\d{2}$' or p->>'owner_cutoff' is distinct from p->>'issuer_cutoff' or p->>'card_suffix'!~'^[0-9]{4}$' or p->>'bank_sha256'!~'^[a-f0-9]{64}$'
 or jsonb_typeof(p->'issuer_rows') is distinct from 'array' or jsonb_array_length(p->'issuer_rows') not between 1 and 3000 or jsonb_typeof(p->'groups') is distinct from 'array' or jsonb_typeof(p->'legacy') is distinct from 'array' or jsonb_typeof(p->'owner_documents') is distinct from 'array' or jsonb_array_length(p->'owner_documents')<2
 or o->>'basis' is distinct from 'owner_explicit_fully_paid_no_amount_owed_and_complete_export_no_unreported_card_activity' or o->'source_export_complete' is distinct from 'true'::jsonb or o->'owner_confirmed_fully_paid' is distinct from 'true'::jsonb or o->'no_unreported_card_activity_after_export' is distinct from 'true'::jsonb or public.recovered_card_export_minor(o,'signed_current_minor')<>0 or public.recovered_card_export_minor(o,'pending_minor')<>0 or public.recovered_card_export_minor(p,'credit_limit_minor')<=0
 then raise exception 'Exact complete issuer export and explicit zero owner anchor required';end if;
 for r in select value from jsonb_array_elements(p->'issuer_rows') loop
  n:=n+1;ord:=public.recovered_card_export_minor(r,'ordinal');amt:=public.recovered_card_export_minor(r,'amount_minor');m:=r->>'merchant';
  if ord<>n or amt=0 or public.recovered_card_export_minor(r,'page')<1 or public.recovered_card_export_minor(r,'line')<1 or r->>'physical_sha'!~'^[a-f0-9]{64}$' or r->>'source_hash'!~'^[a-f0-9]{64}$' or r->>'source_hash'=any(source_hashes)
   or ((r->>'page')||':'||(r->>'line'))=any(physical) or (r->>'source_hash_basis')::jsonb is distinct from r-array['source_hash_basis','source_hash','running_minor'] or encode(sha256(convert_to(r->>'source_hash_basis','UTF8')),'hex') is distinct from r->>'source_hash'
   or r->>'underlying'!~'^\d{4}-\d{2}-\d{2}$' or r->>'posted'!~'^\d{4}-\d{2}-\d{2}$' or (r->>'posted')::date not between (p->>'issuer_start')::date and (p->>'issuer_cutoff')::date or (r->>'underlying')::date>(r->>'posted')::date or coalesce(m,'')='' or r->>'source_currency'!~'^[A-Z]{3}$' or r->>'source_amount'!~'^-?\d+[.]\d{2}$'
   then raise exception 'Exact unique issuer export physical source occurrence required';end if;
  if (r->>'kind'='repayment') is distinct from (m like 'Advance Payment%') or (r->>'kind'='transfer_to_bank') is distinct from (m='Transfer to Account') or (r->>'kind'='vat_charge') is distinct from (m='VAT on Markup') or not((r->>'kind' in('merchant_charge','vat_charge','transfer_to_bank') and amt<0) or (r->>'kind' in('repayment','merchant_credit') and amt>0)) then raise exception 'Issuer movement kind/sign differs';end if;
  if r ? 'joint_peer_source_hash' and (r->>'kind' not in('repayment','transfer_to_bank') or coalesce(r->>'joint_peer_source_hash','')!~'^[a-f0-9]{64}$') then raise exception 'Explicit distinct peer source identity must be valid and confined to a peer movement';end if;
  source_ids:=array_append(source_ids,ord);source_hashes:=array_append(source_hashes,r->>'source_hash');physical:=array_append(physical,((r->>'page')||':'||(r->>'line')));
  net:=net+amt;if amt>0 then credits:=credits+amt;else debits:=debits-amt;end if;
  case r->>'kind' when 'repayment' then rep:=rep+amt;peer_n:=peer_n+1;when 'transfer_to_bank' then out_amt:=out_amt-amt;refund_n:=refund_n+1;when 'merchant_credit' then merchant_credit:=merchant_credit+amt;when 'vat_charge' then vat:=vat-amt;fee_count:=fee_count+1;else charges:=charges-amt;end case;
 end loop;
 opening:=-net;run:=opening;
 if n<>public.recovered_card_export_minor(p,'expected_source_count') or public.recovered_card_export_minor(p,'derived_signed_opening_minor')<>opening or credits-debits<>net or credits<>rep+merchant_credit or debits<>charges+vat+out_amt then raise exception 'Exact accounting-derived opening/source movement totals differ';end if;
 for r in select value from jsonb_array_elements(p->'issuer_rows') order by (value->>'posted')::date,(value->>'ordinal')::int desc loop run:=run+public.recovered_card_export_minor(r,'amount_minor');if run<>public.recovered_card_export_minor(r,'running_minor') then raise exception 'Exact accounting-derived running balance differs';end if;end loop;
 if run<>0 then raise exception 'Owner zero closing does not reconcile';end if;
 for g in select value from jsonb_array_elements(p->'groups') loop
  ord:=(g->>'source_ordinal')::int;select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ord;
  if not found or ord=any(used) or r->>'kind' in('repayment','transfer_to_bank') or jsonb_typeof(g->'existing') is distinct from 'boolean' or (g->>'transaction_id')::uuid=any(group_ids) or coalesce(g->>'category','')='' or coalesce(g->>'description','')='' then raise exception 'Unique approved nonpeer issuer economic group required';end if;
  used:=array_append(used,ord);group_ids:=array_append(group_ids,(g->>'transaction_id')::uuid);amt:=public.recovered_card_export_minor(r,'amount_minor');
  if (g->'existing')::boolean then
   raw:=g->'prior_book';matched:=matched+1;
   if jsonb_typeof(raw) is distinct from 'object' or raw->>'id'<>g->>'transaction_id' or raw->>'accountId'<>p->>'account_id' or raw->>'status'<>'Approved' or raw->>'type'<>'expense' or r->>'kind'<>'merchant_charge' or (raw->>'amount')::numeric*100<>amt or g->>'category' is distinct from raw->>'category' or g->>'description' is distinct from raw->>'description' or lower(r->>'merchant') not like lower(raw->>'description')||'%' or least(abs((raw->>'date')::date-(r->>'underlying')::date),abs((raw->>'date')::date-(r->>'posted')::date))>7 then raise exception 'Exact original unique issuer merchant/amount/date identity and category required';end if;
   if (select count(*) from jsonb_array_elements(p->'issuer_rows') z where z->>'kind'='merchant_charge' and (z->>'amount_minor')::bigint=amt and lower(z->>'merchant') like lower(raw->>'description')||'%')<>1 then raise exception 'Ambiguous issuer merchant association';end if;
  else
   if g->'prior_book' is distinct from 'null'::jsonb or g->>'description' is distinct from r->>'merchant' or g->>'category' is distinct from (case when r->>'kind'='vat_charge' then 'Fee' else 'Source movement (classification held)' end) then raise exception 'Unclassified new source purpose must not be invented';end if;
   if r->>'kind'<>'vat_charge' then held:=held+1;end if;
  end if;
 end loop;
 if cardinality(used)+peer_n+refund_n<>n then raise exception 'Complete issuer nonpeer and peer coverage required';end if;
 return jsonb_build_object('opening_minor',-opening,'opening_basis','accounting_derived_from_complete_export_owner_zero','issuer_closing_basis','owner_attested_zero_not_issuer_printed_closing','issuer_closing_minor',0,'issuer_cycles',1,'issuer_rows',n,'issuer_charge_minor',charges+vat,'issuer_payment_minor',rep,'issuer_credit_minor',merchant_credit,'issuer_transfer_out_minor',out_amt,'post_completed_authorized_minor',0,'post_pending_minor',0,'post_payment_minor',0,'post_payment_groups',0,'computed_completed_minor',0,'completed_exposure_minor',0,'pending_exposure_minor',0,'credit_limit_minor',public.recovered_card_export_minor(p,'credit_limit_minor'),'available_minor',public.recovered_card_export_minor(p,'credit_limit_minor'),'available_basis','calculated_from_printed_limit_and_owner_zero','utilized_minor',0,'unclassified_observed_difference_minor',0,'canonical_groups',n,'peer_payment_groups',peer_n,'peer_transfer_out_groups',refund_n,'owner_observation_rows',0,'legacy_superseded_count',jsonb_array_length(p->'legacy'),'matched_existing_groups',matched,'classification_held_groups',held,'approved_ledger_net_minor',net,'budget_classification_complete',held=0,'neutral_observation_is_transaction',false);
end$$;
revoke all on function public.recovered_card_export_math(jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Joint registry is created by the independent peer scope. No extra economic
-- occurrence is created or claimed here for repayments or card-to-bank refunds.
create function public.recovered_card_export_peer_read(u uuid,a uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare r jsonb;m jsonb;card public.transactions%rowtype;bank public.transactions%rowtype;gid uuid;outv jsonb:='[]';amt numeric;peer_a uuid:=(p->>'peer_bank_id')::uuid;
begin
 if to_regclass('public.recovered_rajhi_card_peer_members') is null then raise exception 'Independently verified joint peer registry required';end if;
 for r in select value from jsonb_array_elements(p->'issuer_rows') where value->>'kind' in('repayment','transfer_to_bank') loop
  execute 'select to_jsonb(x) from public.recovered_rajhi_card_peer_members x where x.account_id=$1 and x.document_sha256=$2 and x.source_ordinal=$3 and x.source_hash=$4' into m using a,p->>'issuer_sha256',(r->>'ordinal')::int,coalesce(r->>'joint_peer_source_hash',r->>'source_hash');
  if m is null then raise exception 'Exact independently reviewed card peer source membership missing';end if;
  -- The independently reviewed joint registry can use a separate canonical
  -- hash encoding. Bind both immutable digests to the same physical issuer
  -- occurrence, never rely on amount/date similarity or a fallback hash.
  if r ? 'joint_peer_source_hash' then
   if m->>'source_hash' is distinct from r->>'joint_peer_source_hash' or encode(sha256(convert_to(m->'source_row'->>'source_hash_basis','UTF8')),'hex') is distinct from m->>'source_hash' or (m->'source_row'->>'source_hash_basis')::jsonb is distinct from (m->'source_row')-array['source_hash_basis','source_hash'] or m->'source_row'->>'source_hash' is distinct from m->>'source_hash' or m->'source_row'->>'document_sha256' is distinct from p->>'issuer_sha256' or m->'source_row'->>'account_id' is distinct from a::text or m->'source_row'->>'source_ordinal' is distinct from r->>'ordinal' or m->'source_row'->>'signed_minor' is distinct from r->>'amount_minor' or m->'source_row'->>'source_kind' is distinct from r->>'merchant' or m->'source_row'->>'physical_page' is distinct from r->>'page' or m->'source_row'->>'physical_line' is distinct from r->>'line' or m->'source_row'->>'kind' is distinct from (case when r->>'kind'='repayment' then 'repayment' else 'card_to_bank' end) then raise exception 'Independent joint source physical identity or digest differs';end if;
  end if;
  select * into card from public.transactions where id=(m->>'transaction_id')::uuid and user_id=u and "accountId"=a;
  amt:=(r->>'amount_minor')::numeric/100;gid:=coalesce(card."transferGroupId",card.transfer_group_id);
  if not found or to_jsonb(card) is distinct from m->'applied_book' or card.amount<>amt or card.status<>'Approved' or card.category<>'Transfer' or gid is null or card.type<>(case when amt>0 then 'income' else 'expense' end) or coalesce(card."transferRole",card.transfer_role)<>(case when amt>0 then 'principal_in' else 'principal_out' end) or m->'source_row'->>'economic_date' is distinct from r->>'underlying' or m->'source_row'->>'posting_date' is distinct from r->>'posted' then raise exception 'Active exact card peer leg differs';end if;
  select * into bank from public.transactions where user_id=u and "accountId"=peer_a and coalesce("transferGroupId",transfer_group_id)=gid and status='Approved' and amount=-amt and category='Transfer' and coalesce("transferRole",transfer_role)<>(coalesce(card."transferRole",card.transfer_role));
  if not found or (select count(*) from public.transactions where user_id=u and coalesce("transferGroupId",transfer_group_id)=gid and status='Approved' and coalesce("transferRole",transfer_role) in('principal_in','principal_out'))<>2 then raise exception 'Exact two-leg reciprocal peer required';end if;
  if not exists(select 1 from public.accounts where id=peer_a and user_id=u and type='Checking' and currency='SAR') then raise exception 'Owned bank peer required';end if;
  execute 'select to_jsonb(x) from public.recovered_rajhi_card_peer_members x where x.account_id=$1 and x.transaction_id=$2 and x.document_sha256=$3 and x.review_id=$4' into m using peer_a,bank.id,p->>'bank_sha256',(m->>'review_id')::uuid;
  if m is null or to_jsonb(bank) is distinct from m->'applied_book' then raise exception 'Active exact original bank peer source differs';end if;
  outv:=outv||jsonb_build_array(jsonb_build_object('card_transaction_id',card.id,'bank_transaction_id',bank.id,'source_ordinal',r->>'ordinal','card_book',to_jsonb(card),'bank_book',to_jsonb(bank)));
 end loop;return outv;
end$$;
revoke all on function public.recovered_card_export_peer_read(uuid,uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_card_export_assert_free(tid uuid,d text,ord int,h text) returns void language plpgsql security definer set search_path='' as $$
declare busy boolean;
begin
 perform public.recovered_card_assert_source_free(null,tid,d,ord,h);
 if exists(select 1 from public.recovered_card_export_members where transaction_id=tid or (document_sha256=d and source_ordinal=ord) or source_hash=h) or exists(select 1 from public.recovered_card_export_legacy where transaction_id=tid) then raise exception 'Existing export source claim';end if;
 if to_regclass('public.recovered_rajhi_card_peer_members') is not null then execute 'select exists(select 1 from public.recovered_rajhi_card_peer_members where transaction_id=$1 or (document_sha256=$2 and source_ordinal=$3) or source_hash=$4)' into busy using tid,d,ord,h;if busy then raise exception 'Existing joint peer source claim';end if;end if;
end$$;
revoke all on function public.recovered_card_export_assert_free(uuid,text,int,text) from public,anon,authenticated,service_role;
create function public.recovered_card_export_preimage(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;acc public.accounts%rowtype;g jsonb;l jsonb;r jsonb;tx public.transactions%rowtype;tid uuid;ids uuid[]:='{}';peer_ids uuid[];actual_ids uuid[];expected_ids uuid[];peer jsonb;prior_adj jsonb;calc jsonb;why text;competing int;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(role)='admin') then raise exception 'Approved owner-only export scope required';end if;
 calc:=public.recovered_card_export_math(p);
 select * into acc from public.accounts where user_id=u and id=a and type='Credit' and currency='SAR' and balance=0 and nullif(trim(coalesce(owner,'')),'') is null and platform_details->>'cardLast4'=p->>'card_suffix';
 if not found or to_jsonb(acc) is distinct from p->'account_before' or exists(select 1 from public.account_shares where account_id=a) or exists(select 1 from public.recovered_card_issuer_commits where account_id=a) or exists(select 1 from public.recovered_card_export_commits where account_id=a) then raise exception 'Exact unshared card zero anchor/preimage required';end if;
 peer:=public.recovered_card_export_peer_read(u,a,p);select coalesce(array_agg((z->>'card_transaction_id')::uuid),'{}') into peer_ids from jsonb_array_elements(peer) z;
 for g in select value from jsonb_array_elements(p->'groups') loop
  tid:=(g->>'transaction_id')::uuid;select value into r from jsonb_array_elements(p->'issuer_rows') where value->>'ordinal'=g->>'source_ordinal';
  if tid=any(ids) or tid=any(peer_ids) then raise exception 'Duplicate export transaction membership';end if;
  if (g->>'existing')::boolean then
   select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
   if not found or to_jsonb(tx) is distinct from g->'prior_book' or tx.status<>'Approved' or coalesce(tx."transferGroupId",tx.transfer_group_id) is not null or tx.reconciliation_adjustment_id is not null or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null or coalesce(tx."recurringId",tx.recurring_id) is not null then raise exception 'Existing exact nonpeer export source preimage differs';end if;
   select count(*) into competing from public.transactions q where q.user_id=u and q."accountId"=a and q.status='Approved' and q.amount=tx.amount and lower(q.description)=lower(tx.description) and least(abs(q.date-(r->>'underlying')::date),abs(q.date-(r->>'posted')::date))<=7;
   if competing<>1 then raise exception 'Ambiguous current merchant identity';end if;ids:=array_append(ids,tid);
  elsif exists(select 1 from public.transactions where id=tid) then raise exception 'New issuer occurrence identity already exists';end if;
  if exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month in(to_char((r->>'underlying')::date,'YYYY-MM'),coalesce(to_char(tx.date,'YYYY-MM'),'!'))) then raise exception 'Linked owner group requires separate review';end if;
  perform public.recovered_card_export_assert_free(tid,p->>'issuer_sha256',(r->>'ordinal')::int,r->>'source_hash');
 end loop;
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;why:=l->>'reason';select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
  if not found or tid=any(ids) or tid=any(peer_ids) or to_jsonb(tx) is distinct from l->'prior_book' or tx.status<>'Approved' or coalesce(tx."transferGroupId",tx.transfer_group_id) is not null and why<>'historical_non_cash_basis' or coalesce(tx."recurringId",tx.recurring_id) is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(tx.date,'YYYY-MM')) then raise exception 'Original card legacy preimage/linkage differs';end if;
  if why='prior_adjustment_observation' then
   select to_jsonb(z) into prior_adj from public.reconciliation_adjustments z where z.id=tx.reconciliation_adjustment_id and z.user_id=u and z.entity_id=a and z.entity_type='account' and z.mechanism='reconcile_balance' and z.status='applied' and z.generated_transaction_id=tid and z.reversed_by_adjustment_id is null;
   if not found or prior_adj is distinct from l->'prior_adjustment' or (prior_adj->>'delta')::numeric<>tx.amount then raise exception 'Exact prior adjustment observation differs';end if;
  elsif why='historical_non_cash_basis' then
   if tx.historical_transfer_restoration_id is null or tx.category<>'Reconciliation Adjustment' or tx.description<>'Historical transfer basis — not actual cash movement' or tx.amount>=0 or not exists(select 1 from public.historical_transfer_restorations h join public.transactions q on q.id=h.credit_principal_id where h.id=tx.historical_transfer_restoration_id and h.user_id=u and h.reversed_at is null and h.credit_account_id=a and h.credit_basis_id=tid and h.amount=-tx.amount and h.currency='SAR' and not h.credit_is_investment and q.id=any(peer_ids) and q.user_id=u and q."accountId"=a and q.historical_transfer_restoration_id=h.id and q.amount=h.amount) then raise exception 'Exact original noncash basis and source peer required';end if;
  elsif why='unsupported_issuer_occurrence' then
   if tx.reconciliation_adjustment_id is not null or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null then raise exception 'Unsupported old occurrence has independent linked audit';end if;
  else raise exception 'Unsupported legacy disposition';end if;
  perform public.recovered_card_export_assert_free(tid,'-',0,encode(sha256(convert_to('export-legacy:'||tid::text,'UTF8')),'hex'));ids:=array_append(ids,tid);
 end loop;
 select coalesce(array_agg(id order by id),'{}') into actual_ids from public.transactions where user_id=u and "accountId"=a and status='Approved';
 select coalesce(array_agg(x order by x),'{}') into expected_ids from unnest(ids||peer_ids) x;
 if actual_ids is distinct from expected_ids then raise exception 'Complete approved old card population differs; unknown prior records held';end if;
 return jsonb_build_object('account',to_jsonb(acc),'peer',peer,'math',calc,'unrelated_hash',encode(sha256(convert_to(public.recovered_card_unrelated_snapshot(u,a)::text,'UTF8')),'hex'),'shared_hash',encode(sha256(convert_to(public.recovered_card_shared_spend(u)::text,'UTF8')),'hex'));
end$$;
revoke all on function public.recovered_card_export_preimage(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_card_export_document_custody(p jsonb,issuer bytea,bank bytea,owner_docs bytea[]) returns boolean language plpgsql immutable set search_path='' as $$
declare h text;i int:=0;seen text[]:='{}';
begin
 if issuer is null or bank is null or encode(sha256(issuer),'hex') is distinct from p->>'issuer_sha256' or encode(sha256(bank),'hex') is distinct from p->>'bank_sha256' or cardinality(owner_docs) is distinct from jsonb_array_length(p->'owner_documents') then return false;end if;
 for h in select value from jsonb_array_elements_text(p->'owner_documents') loop i:=i+1;if h=any(seen) or owner_docs[i] is null or encode(sha256(owner_docs[i]),'hex') is distinct from h then return false;end if;seen:=array_append(seen,h);end loop;return true;
end$$;
revoke all on function public.recovered_card_export_document_custody(jsonb,bytea,bytea,bytea[]) from public,anon,authenticated,service_role;
create function public.retain_recovered_card_export(p_id uuid,p_owner uuid,p_plan jsonb,p_issuer bytea,p_bank bytea,p_owner_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();pre text;h text;
begin if actor is null or actor=p_owner or not public.recovered_card_export_document_custody(p_plan,p_issuer,p_bank,p_owner_docs) then raise exception 'Original issuer/bank and owner evidence bytes required';end if;
 pre:=encode(sha256(convert_to(public.recovered_card_export_preimage(p_owner,p_plan)::text,'UTF8')),'hex');h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,pre)::text,'UTF8')),'hex');
 insert into public.recovered_card_export_reviews(id,user_id,account_id,intake_actor,plan,preimage_hash,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,actor,p_plan,pre,h);return h;
end$$;
revoke all on function public.retain_recovered_card_export(uuid,uuid,jsonb,bytea,bytea,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_card_export(uuid,uuid,jsonb,bytea,bytea,bytea[]) to finova_source_custodian;
create function public.confirm_recovered_card_export(p_id uuid,p_digest text,p_issuer bytea,p_bank bytea,p_owner_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_card_export_reviews%rowtype;actor uuid:=auth.uid();h text;
begin select * into r from public.recovered_card_export_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or not public.recovered_card_export_document_custody(r.plan,p_issuer,p_bank,p_owner_docs) then raise exception 'Independent identical original source confirmation required';end if;
 h:=encode(sha256(convert_to(public.recovered_card_export_preimage(r.user_id,r.plan)::text,'UTF8')),'hex');if h is distinct from r.preimage_hash or r.digest is distinct from encode(sha256(convert_to(jsonb_build_array(r.user_id,r.plan,h)::text,'UTF8')),'hex') then raise exception 'Source reviewed preimage changed';end if;
 insert into public.recovered_card_export_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_recovered_card_export(uuid,text,bytea,bytea,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_card_export(uuid,text,bytea,bytea,bytea[]) to finova_source_reviewer;
create function public.read_my_recovered_card_export_ledger(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_card_export_commits%rowtype;r public.recovered_card_export_reviews%rowtype;acc public.accounts%rowtype;math jsonb;peer jsonb;actual uuid[];expected uuid[];net numeric;outrows jsonb;stale boolean;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(role)='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only card export ledger required';end if;
 select * into c from public.recovered_card_export_commits where account_id=p_account and user_id=u;
 if not found then return jsonb_build_object('status','not_reviewed','account_id',p_account);end if;
 select * into r from public.recovered_card_export_reviews where id=c.review_id;math:=public.recovered_card_export_math(r.plan);
 begin peer:=public.recovered_card_export_peer_read(u,p_account,r.plan);exception when others then return jsonb_build_object('status','source_identity_stale','account_id',p_account);end;
 select * into acc from public.accounts where id=p_account and user_id=u;
 select coalesce(array_agg(id order by id),'{}'),coalesce(sum(amount),0) into actual,net from public.transactions where user_id=u and "accountId"=p_account and status='Approved' and id not in(select transaction_id from public.recovered_card_export_legacy where review_id=r.id and reason in('historical_non_cash_basis','prior_adjustment_observation'));
 select coalesce(array_agg(x order by x),'{}') into expected from (select transaction_id x from public.recovered_card_export_members where review_id=r.id union all select (z->>'card_transaction_id')::uuid from jsonb_array_elements(peer)z) q;
 stale:=actual is distinct from expected or net*100<>public.recovered_card_export_minor(math,'approved_ledger_net_minor') or acc.balance<>0 or acc.type<>'Credit' or acc.currency<>'SAR' or acc.platform_details->>'cardLast4' is distinct from r.plan->>'card_suffix'
 or exists(select 1 from public.account_shares where account_id=p_account) or not exists(select 1 from public.recovered_card_export_confirmations where review_id=r.id and digest=r.digest and reviewer_actor not in(r.intake_actor,u))
 or exists(select 1 from public.recovered_card_export_members m left join public.transactions t on t.id=m.transaction_id where m.review_id=r.id and to_jsonb(t) is distinct from m.applied_book)
 or exists(select 1 from public.recovered_card_export_legacy l left join public.transactions t on t.id=l.transaction_id where l.review_id=r.id and (to_jsonb(t) is distinct from l.rejected_book or (l.reason='historical_non_cash_basis' and not exists(select 1 from public.historical_transfer_restorations h where h.id=t.historical_transfer_restoration_id and h.credit_basis_id=t.id and h.reversed_at is null)) or (l.reason='prior_adjustment_observation' and not exists(select 1 from public.reconciliation_adjustments ra where ra.id=t.reconciliation_adjustment_id and to_jsonb(ra)=l.prior_adjustment))))
 or cardinality(expected)<>public.recovered_card_export_minor(math,'canonical_groups');
 select jsonb_agg(jsonb_build_object('source_ordinal',z->'ordinal','type',z->'kind','date',z->'underlying','posting_date',z->'posted','description',z->'merchant','amount_minor',z->'amount_minor','running_exposure_minor',-(z->>'running_minor')::bigint) order by (z->>'posted')::date,(z->>'ordinal')::int desc) into outrows from jsonb_array_elements(r.plan->'issuer_rows')z;
 return math||jsonb_build_object('status',case when stale then 'historical_source_ledger_current_mark_changed' else 'complete_source_card_economic_ledger' end,'account_id',p_account,'account_name',acc.name,'issuer_cutoff',r.plan->>'issuer_cutoff','issuer_start',r.plan->>'issuer_start','owner_cutoff',r.plan->>'owner_cutoff','current_balance_minor',acc.balance*100,'no_cash_plug',true,'peer_current_balances_changed',false,'excluded_observation_ids',(select coalesce(jsonb_agg(transaction_id order by transaction_id),'[]') from public.recovered_card_export_legacy where review_id=r.id and reason in('historical_non_cash_basis','prior_adjustment_observation')),'source_rows',outrows,'post_rows','[]'::jsonb,'post_payment_rows','[]'::jsonb);
end$$;
revoke all on function public.read_my_recovered_card_export_ledger(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_card_export_ledger(uuid) to authenticated;
-- Keep old monthly-cycle read route and existing consumer contract unchanged.
alter function public.read_my_recovered_card_issuer_ledger(uuid) rename to read_my_recovered_card_issuer_cycle_ledger;
alter function public.read_my_recovered_card_issuer_ledgers() rename to read_my_recovered_card_issuer_cycle_ledgers;
revoke all on function public.read_my_recovered_card_issuer_cycle_ledger(uuid),public.read_my_recovered_card_issuer_cycle_ledgers() from public,anon,authenticated,service_role;
create function public.read_my_recovered_card_issuer_ledger(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
begin if exists(select 1 from public.recovered_card_export_commits where account_id=p_account and user_id=auth.uid()) then return public.read_my_recovered_card_export_ledger(p_account);end if;return public.read_my_recovered_card_issuer_cycle_ledger(p_account);end$$;
create function public.read_my_recovered_card_issuer_ledgers() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;acc uuid;
begin result:=public.read_my_recovered_card_issuer_cycle_ledgers();for acc in select account_id from public.recovered_card_export_commits where user_id=auth.uid() loop result:=result||jsonb_build_array(public.read_my_recovered_card_export_ledger(acc)-'source_rows'-'post_rows'-'post_payment_rows');end loop;return result;end$$;
revoke all on function public.read_my_recovered_card_issuer_ledger(uuid),public.read_my_recovered_card_issuer_ledgers() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_card_issuer_ledger(uuid),public.read_my_recovered_card_issuer_ledgers() to authenticated;
create function public.apply_recovered_card_export(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare rv public.recovered_card_export_reviews%rowtype;u uuid:=auth.uid();p jsonb;a uuid;pre jsonb;g jsonb;l jsonb;r jsonb;tid uuid;applied jsonb;result jsonb;amt numeric;
begin
 select * into rv from public.recovered_card_export_reviews where id=p_id and user_id=u;
 if not found or rv.digest is distinct from p_digest or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(role)='admin') or not exists(select 1 from public.recovered_card_export_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,rv.intake_actor)) then raise exception 'Independent owner-approved source export required';end if;
 p:=rv.plan;a:=rv.account_id;perform pg_advisory_xact_lock(hashtextextended('finova:complete-bank-economic:'||u::text,0));
 lock table public.accounts,public.transactions,public.reconciliation_adjustments,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.period_locks,public.recovered_complete_bank_economic_members,public.recovered_bank_scope_rows in share row exclusive mode;
 if exists(select 1 from public.recovered_card_export_commits where review_id=p_id) then return public.read_my_recovered_card_export_ledger(a)||jsonb_build_object('idempotent',true);end if;
 pre:=public.recovered_card_export_preimage(u,p);
 if rv.preimage_hash is distinct from encode(sha256(convert_to(pre::text,'UTF8')),'hex') then raise exception 'Reviewed export preimage changed';end if;
 -- Current card balance is already independently confirmed zero. No account or
 -- cash write is needed, and no opening or offset transaction is inserted.
 insert into public.recovered_card_export_commits(review_id,user_id,account_id,before_account,after_account,receipt) values(p_id,u,a,pre->'account',pre->'account',pre->'math');
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;if l->>'reason' in('historical_non_cash_basis','prior_adjustment_observation') then select to_jsonb(t) into applied from public.transactions t where id=tid and user_id=u and status='Approved';else update public.transactions set status='Rejected',rejection_reason='Superseded from approved economic ledger by complete independently reviewed issuer export; original retained.',updated_at=now() where id=tid and user_id=u and status='Approved' returning to_jsonb(transactions) into applied;end if;
  if not found then raise exception 'Original legacy disposition failed';end if;
  insert into public.recovered_card_export_legacy values(p_id,u,tid,l->>'reason',l->'prior_book',applied,case when l->'prior_adjustment'='null'::jsonb then null else l->'prior_adjustment' end);
 end loop;
 for g in select value from jsonb_array_elements(p->'groups') loop
  tid:=(g->>'transaction_id')::uuid;select value into r from jsonb_array_elements(p->'issuer_rows') where value->>'ordinal'=g->>'source_ordinal';amt:=(r->>'amount_minor')::numeric/100;
  if (g->>'existing')::boolean then
   update public.transactions set date=(r->>'underlying')::date,updated_at=now() where id=tid and user_id=u and date is distinct from (r->>'underlying')::date;
  else insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,status,note,created_at,updated_at) values(tid,u,a,(r->>'underlying')::date,g->>'description',amt,case when amt>0 then 'income' else 'expense' end,g->>'category','Approved','Independently reviewed issuer export physical source',now(),now());end if;
  select to_jsonb(t) into applied from public.transactions t where id=tid and user_id=u and status='Approved' and amount=amt and "accountId"=a and date=(r->>'underlying')::date;
  if not found then raise exception 'Issuer source economic readback failed';end if;
  perform public.recovered_card_export_assert_free(tid,p->>'issuer_sha256',(r->>'ordinal')::int,r->>'source_hash');
  insert into public.recovered_card_export_members values(p_id,u,p->>'issuer_sha256',(r->>'ordinal')::int,r->>'source_hash',tid,r,case when g->'prior_book'='null'::jsonb then null else g->'prior_book' end,applied);
 end loop;
 if pre->>'unrelated_hash' is distinct from encode(sha256(convert_to(public.recovered_card_unrelated_snapshot(u,a)::text,'UTF8')),'hex') or pre->>'shared_hash' is distinct from encode(sha256(convert_to(public.recovered_card_shared_spend(u)::text,'UTF8')),'hex') then raise exception 'Unrelated cash/wealth/peer row or shared budget changed';end if;
 result:=public.read_my_recovered_card_export_ledger(a);if result->>'status'<>'complete_source_card_economic_ledger' then raise exception 'Applied complete issuer export readback failed';end if;return result;
end$$;
revoke all on function public.apply_recovered_card_export(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_card_export(uuid,text) to authenticated;
create function public.guard_card_export_member_raw() returns trigger language plpgsql security definer set search_path='' as $$
begin if exists(select 1 from public.recovered_card_export_members where transaction_id=old.id) or exists(select 1 from public.recovered_card_export_legacy where transaction_id=old.id) then raise exception 'Reviewed card export requires an independently audited successor';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger guard_card_export_member_raw before update or delete on public.transactions for each row execute function public.guard_card_export_member_raw();
create function public.guard_card_export_cross_claim() returns trigger language plpgsql security definer set search_path='' as $$
declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;h text:=j->>'source_hash';
begin if exists(select 1 from public.recovered_card_export_members where transaction_id=tid or source_hash=h or (document_sha256=j->>'document_sha256' and source_ordinal::text=j->>'source_ordinal')) or exists(select 1 from public.recovered_card_export_legacy where transaction_id=tid) then raise exception 'Reviewed card export duplicate economic source claim';end if;return new;end$$;
do $$declare t text;begin foreach t in array array['recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','recovered_rajhi_card_peer_members','third_party_reimbursement_claims'] loop
 if to_regclass('public.'||t) is not null then execute format('create trigger guard_card_export_cross_claim before insert on public.%I for each row execute function public.guard_card_export_cross_claim()',t);end if;
end loop;end$$;
revoke all on function public.guard_card_export_member_raw(),public.guard_card_export_cross_claim() from public,anon,authenticated,service_role;


-- 053 recovered_card_merchant_reattribution
-- TEST ONLY: reattribute an existing unlinked expense to the independently
-- identified issuer card account without creating or duplicating cash movement.
-- Authoritative source membership is immutable; original book and both labels retained.
create table public.recovered_card_merchant_reattribution_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),joint_review_id uuid not null references public.recovered_rajhi_card_peer_commits(review_id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_card_merchant_reattribution_confirmations(review_id uuid primary key references public.recovered_card_merchant_reattribution_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_card_merchant_reattribution_commits(review_id uuid primary key references public.recovered_card_merchant_reattribution_reviews(id),user_id uuid not null references auth.users(id),bank_account_id uuid not null references public.accounts(id),card_account_id uuid not null references public.accounts(id),source_count int not null,signed_minor bigint not null,committed_at timestamptz not null default now());
create table public.recovered_card_merchant_reattribution_members(review_id uuid not null references public.recovered_card_merchant_reattribution_commits(review_id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),document_sha256 text not null,source_ordinal int not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),source_row jsonb not null,original_book jsonb not null,applied_book jsonb not null,merchant_basis text not null,primary key(document_sha256,source_ordinal));
do $$declare t text;begin foreach t in array array['reviews','confirmations','commits','members'] loop execute format('alter table public.recovered_card_merchant_reattribution_%I enable row level security',t);execute format('revoke all on public.recovered_card_merchant_reattribution_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_card_merchant_reattribution before update or delete on public.recovered_card_merchant_reattribution_%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.card_merchant_same_family(a text,b text) returns boolean language sql immutable set search_path='' as $$select length(x)>=3 and length(y)>=3 and (x like y||'%' or y like x||'%' or (x like 'amazon%' and y like 'amazon%') or ((x='ubr' or x like 'uber%') and (y like 'ubr%' or y like 'uber%'))) from (select regexp_replace(lower(coalesce(a,'')),'[^a-z0-9]','','g') x,regexp_replace(lower(coalesce(b,'')),'[^a-z0-9]','','g') y)q$$;
revoke all on function public.card_merchant_same_family(text,text) from public,anon,authenticated,service_role;
create function public.card_merchant_reparent_conflict(tid uuid,d text,o int,h text) returns boolean language plpgsql stable security definer set search_path='' as $$
declare tbl text;hit boolean;begin
 foreach tbl in array array['recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_atm_duplicate_members','recovered_atm_duplicate_legacy','recovered_merged_expense_legacy','recovered_merged_expense_new_members','recovered_merged_expense_transitions','recovered_native_bank_payroll_components','recovered_native_bank_payroll_legacy','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy','recovered_card_issuer_occurrences','recovered_card_issuer_groups','recovered_card_issuer_legacy','recovered_card_export_members','recovered_card_export_legacy','third_party_reimbursement_claims','recovered_card_merchant_reattribution_members'] loop
  if to_regclass('public.'||tbl) is not null then execute format('select exists(select 1 from public.%I z where to_jsonb(z)->>''transaction_id''=$1::text or (to_jsonb(z)->>''document_sha256''=$2 and to_jsonb(z)->>''source_ordinal''=$3::text) or to_jsonb(z)->>''source_hash''=$4 or to_jsonb(z)->>''obligation_hash''=$4)',tbl) into hit using tid,d,o,h;if hit then return true;end if;end if;
 end loop;return false;
end$$;
revoke all on function public.card_merchant_reparent_conflict(uuid,text,int,text) from public,anon,authenticated,service_role;
create function public.validate_card_merchant_reattribution(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare c public.recovered_rajhi_card_peer_commits%rowtype;r public.recovered_rajhi_card_peer_reviews%rowtype;bank uuid:=(p->>'bank_account_id')::uuid;card uuid:=(p->>'card_account_id')::uuid;g jsonb;s jsonb;t public.transactions%rowtype;tid uuid;ids uuid[]:='{}';ords int[]:='{}';doc jsonb;amt numeric;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or bank is null or card is null or bank=card or jsonb_typeof(p->'members') is distinct from 'array' or jsonb_array_length(p->'members') not between 1 and 300 or not exists(select 1 from public.accounts where user_id=u and id=bank and type='Checking' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null) or not exists(select 1 from public.accounts where user_id=u and id=card and type='Credit' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null) then raise exception 'Exact owned card and bank account scope required';end if;
 select * into c from public.recovered_rajhi_card_peer_commits where review_id=(p->>'joint_review_id')::uuid and user_id=u and bank_account_id=bank;select * into r from public.recovered_rajhi_card_peer_reviews where id=c.review_id and user_id=u;
 if not found or not exists(select 1 from public.recovered_rajhi_card_peer_confirmations where review_id=r.id and digest=r.digest and reviewer_actor not in(r.intake_actor,u)) or exists(select 1 from public.recovered_rajhi_card_peer_members m where m.review_id=c.review_id and not public.rajhi_card_peer_member_current(m)) or (select count(*) from public.recovered_rajhi_card_peer_members where review_id=c.review_id)<>2*(c.repayment_count+c.refund_count) then raise exception 'Existing exact independently reviewed full bank and all card source documents required';end if;
 select value into doc from jsonb_array_elements(r.plan->'documents') where value->>'account_id'=card::text and value->>'side'='card';if not found then raise exception 'Exact issuer card source document required';end if;
 for g in select value from jsonb_array_elements(p->'members') loop
  tid:=(g->>'transaction_id')::uuid;select * into t from public.transactions where id=tid and user_id=u and "accountId"=bank;
  if not found or tid=any(ids) or to_jsonb(t) is distinct from g->'original_book' or t.status<>'Approved' or t.type<>'expense' or t.amount>=0 or coalesce(t."transferGroupId",t.transfer_group_id) is not null or coalesce(t."transferRole",t.transfer_role) is not null or coalesce(t."recurringId",t.recurring_id) is not null or t.reconciliation_adjustment_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(t.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Exact unlinked, approved original source book preimage required';end if;
  select value into s from jsonb_array_elements(doc->'rows') where value->>'source_ordinal'=g->>'source_ordinal';amt:=t.amount*100;
  if not found or (g->>'source_ordinal')::int=any(ords) or s is distinct from g->'source_row' or s->>'document_sha256' is distinct from g->>'document_sha256' or s->>'source_hash' is distinct from g->>'source_hash' or s->>'kind'<>'other' or (s->>'signed_minor')::numeric<>amt or (s->>'economic_date')::date<>t.date or not public.card_merchant_same_family(t.description,s->>'source_kind') or g->>'merchant_basis' not in('same_merchant_family_exact_native_occurrence','exact_native_truncated_merchant_identity') then raise exception 'Exact same-date merchant issuer source membership required';end if;
  if (select count(*) from jsonb_array_elements(doc->'rows')z where (z->>'signed_minor')::numeric=amt and (z->>'economic_date')::date=t.date and public.card_merchant_same_family(t.description,z->>'source_kind'))<>1 or exists(select 1 from jsonb_array_elements(r.plan->'documents')d cross join lateral jsonb_array_elements(d->'rows')z where d->>'account_id'<>card::text and (z->>'signed_minor')::numeric=amt) or exists(select 1 from public.transactions x where user_id=u and "accountId"=card and status='Approved' and amount=t.amount and date between t.date-7 and t.date+7) or (select count(*) from public.transactions x where x.user_id=u and x."accountId"=bank and x.status='Approved' and x.amount=t.amount and x.date=t.date)<>1 then raise exception 'Native origin, competing issuer, or destination book identity ambiguous';end if;
  if public.card_merchant_reparent_conflict(tid,g->>'document_sha256',(g->>'source_ordinal')::int,g->>'source_hash') then raise exception 'Existing independent source claim conflict';end if;
  ids:=array_append(ids,tid);ords:=array_append(ords,(g->>'source_ordinal')::int);
 end loop;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_card_merchant_reattribution(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_card_merchant_reattribution(p_id uuid,p_user uuid,p_plan jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();s jsonb;d text;r public.recovered_rajhi_card_peer_reviews%rowtype;begin select * into r from public.recovered_rajhi_card_peer_reviews where id=(p_plan->>'joint_review_id')::uuid and user_id=p_user;if not found or actor is null or actor=p_user or not coalesce(public.rajhi_card_peer_source_docs(r.plan,p_docs),false) then raise exception 'Independent original complete bank/card bytes required';end if;s:=public.validate_card_merchant_reattribution(p_user,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_user,p_plan,s,r.digest)::text,'UTF8')),'hex');insert into public.recovered_card_merchant_reattribution_reviews values(p_id,p_user,actor,r.id,p_plan,s,d);return d;end$$;
revoke all on function public.retain_card_merchant_reattribution(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_card_merchant_reattribution(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.confirm_card_merchant_reattribution(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare rv public.recovered_card_merchant_reattribution_reviews%rowtype;r public.recovered_rajhi_card_peer_reviews%rowtype;actor uuid:=auth.uid();begin select * into rv from public.recovered_card_merchant_reattribution_reviews where id=p_id;select * into r from public.recovered_rajhi_card_peer_reviews where id=rv.joint_review_id and user_id=rv.user_id;if not found or actor is null or actor in(rv.user_id,rv.intake_actor) or rv.digest is distinct from p_digest or not coalesce(public.rajhi_card_peer_source_docs(r.plan,p_docs),false) or public.validate_card_merchant_reattribution(rv.user_id,rv.plan) is distinct from rv.snapshot then raise exception 'Independent identical merchant source review required';end if;insert into public.recovered_card_merchant_reattribution_confirmations values(p_id,actor,p_digest);end$$;
revoke all on function public.confirm_card_merchant_reattribution(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_card_merchant_reattribution(uuid,text,bytea[]) to finova_source_reviewer;
create function public.read_my_card_merchant_reattributions() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_card_merchant_reattribution_commits%rowtype;result jsonb:='[]';rows_out jsonb;n int;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only merchant source review required';end if;
 for c in select * from public.recovered_card_merchant_reattribution_commits where user_id=u loop
  select count(*)::int,jsonb_agg(jsonb_build_object('transaction_id',m.transaction_id,'source_ordinal',m.source_ordinal,'original_description',m.original_book->>'description','issuer_description',m.source_row->>'source_kind','economic_date',m.source_row->>'economic_date','posting_date',m.source_row->>'posting_date','amount_minor',(m.source_row->>'signed_minor')::bigint,'category',m.original_book->>'category','budget_category',coalesce(m.original_book->>'budget_category',m.original_book->>'budgetCategory')) order by m.source_ordinal) into n,rows_out from public.recovered_card_merchant_reattribution_members m join public.transactions t on t.id=m.transaction_id and to_jsonb(t)=m.applied_book where m.review_id=c.review_id;
  result:=result||jsonb_build_array(jsonb_build_object('status',case when n=c.source_count then 'exact_same_id_card_merchant_reattribution' else 'held_stale_card_merchant_reattribution' end,'source_count',n,'signed_minor',c.signed_minor,'bank_account_id',c.bank_account_id,'card_account_id',c.card_account_id,'bank_account_name',(select name from public.accounts where id=c.bank_account_id),'card_account_name',(select name from public.accounts where id=c.card_account_id),'rows',rows_out,'balance_changed',false,'new_cash_posting',false));
 end loop;return result;
end$$;
revoke all on function public.read_my_card_merchant_reattributions() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_card_merchant_reattributions() to authenticated;
create function public.apply_card_merchant_reattribution(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_card_merchant_reattribution_reviews%rowtype;pre jsonb;post jsonb;p jsonb;g jsonb;tid uuid;book jsonb;bank uuid;card uuid;ids uuid[]:='{}';net bigint:=0;result jsonb;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_card_merchant_reattribution_members in share row exclusive mode;
 select * into r from public.recovered_card_merchant_reattribution_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.recovered_card_merchant_reattribution_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent owner merchant review required';end if;
 if exists(select 1 from public.recovered_card_merchant_reattribution_commits where review_id=p_id) then return public.read_my_card_merchant_reattributions();end if;
 p:=r.plan;bank:=(p->>'bank_account_id')::uuid;card:=(p->>'card_account_id')::uuid;pre:=public.validate_card_merchant_reattribution(u,p);if pre is distinct from r.snapshot then raise exception 'Reviewed exact financial preimage changed';end if;
 select sum((z->'source_row'->>'signed_minor')::bigint) into net from jsonb_array_elements(p->'members')z;
 insert into public.recovered_card_merchant_reattribution_commits(review_id,user_id,bank_account_id,card_account_id,source_count,signed_minor) values(p_id,u,bank,card,jsonb_array_length(p->'members'),net);
 for g in select value from jsonb_array_elements(p->'members') loop
  tid:=(g->>'transaction_id')::uuid;ids:=array_append(ids,tid);update public.transactions set "accountId"=card,updated_at=now() where id=tid and user_id=u and "accountId"=bank returning to_jsonb(transactions) into book;
  if not found or (book-'accountId'-'updated_at') is distinct from ((g->'original_book')-'accountId'-'updated_at') then raise exception 'Same-ID card attribution changed other financial/category fields';end if;
  insert into public.recovered_card_merchant_reattribution_members values(p_id,u,card,g->>'document_sha256',(g->>'source_ordinal')::int,g->>'source_hash',tid,g->'source_row',g->'original_book',book,g->>'merchant_basis');
 end loop;
 post:=public.recovered_bank_scope_snapshot(u);if pre-'bank' is distinct from post-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(pre->'bank')x where (x->>'id')::uuid<>all(ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post->'bank')x where (x->>'id')::uuid<>all(ids)) then raise exception 'Unrelated account balance, budget, investment, or raw transaction changed';end if;
 result:=public.read_my_card_merchant_reattributions();if not exists(select 1 from jsonb_array_elements(result)z where z->>'status'='exact_same_id_card_merchant_reattribution' and (z->>'source_count')::int=cardinality(ids) and (z->>'signed_minor')::bigint=net) then raise exception 'Exact merchant reattribution readback failed';end if;return result;
end$$;
revoke all on function public.apply_card_merchant_reattribution(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_card_merchant_reattribution(uuid,text) to authenticated;
create function public.guard_card_merchant_reattribution_raw() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_card_merchant_reattribution_members where transaction_id=old.id) then raise exception 'Reviewed merchant issuer source requires jointly audited successor';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger guard_card_merchant_reattribution_raw before update or delete on public.transactions for each row execute function public.guard_card_merchant_reattribution_raw();
create function public.guard_card_merchant_reattribution_claim() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);begin if exists(select 1 from public.recovered_card_merchant_reattribution_members m where m.transaction_id::text=j->>'transaction_id' or m.source_hash=j->>'source_hash' or m.source_hash=j->>'obligation_hash' or (m.document_sha256=j->>'document_sha256' and m.source_ordinal::text=j->>'source_ordinal')) then raise exception 'Reviewed merchant issuer source already has exact membership';end if;return new;end$$;
do $$declare t text;begin foreach t in array array['recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','recovered_card_export_members','recovered_card_export_legacy','third_party_reimbursement_claims'] loop if to_regclass('public.'||t) is not null then execute format('create trigger guard_card_merchant_reattribution_claim before insert on public.%I for each row execute function public.guard_card_merchant_reattribution_claim()',t);end if;end loop;end$$;
revoke all on function public.guard_card_merchant_reattribution_raw(),public.guard_card_merchant_reattribution_claim() from public,anon,authenticated,service_role;


-- 054 recovered_nonzero_card_export_ledger
-- TEST ONLY: complete issuer transaction export and two independent owner observations.
-- Derived opening is based on the earlier observed exposure, never a cash posting;
-- a separately observed neutral difference is not a fee, expense or transaction.
create table public.recovered_nonzero_card_reviews(id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,preimage_hash text not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_nonzero_card_confirmations(review_id uuid primary key references public.recovered_nonzero_card_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_nonzero_card_commits(review_id uuid primary key references public.recovered_nonzero_card_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null unique references public.accounts(id),receipt jsonb not null,account_book jsonb not null,committed_at timestamptz not null default now());
create table public.recovered_nonzero_card_groups(review_id uuid not null references public.recovered_nonzero_card_commits(review_id),transaction_id uuid primary key references public.transactions(id),user_id uuid not null references auth.users(id),group_plan jsonb not null,original_book jsonb,applied_book jsonb not null);
create table public.recovered_nonzero_card_occurrences(review_id uuid not null references public.recovered_nonzero_card_commits(review_id),user_id uuid not null references auth.users(id),transaction_id uuid not null references public.recovered_nonzero_card_groups(transaction_id),document_sha256 text not null,source_ordinal int not null,source_hash text not null unique,source_row jsonb not null,primary key(document_sha256,source_ordinal));
create table public.recovered_nonzero_card_legacy(review_id uuid not null references public.recovered_nonzero_card_commits(review_id),transaction_id uuid primary key references public.transactions(id),user_id uuid not null references auth.users(id),reason text not null,original_book jsonb not null,applied_book jsonb not null,prior_adjustment jsonb);
do $$declare t text;begin foreach t in array array['reviews','confirmations','commits','groups','occurrences','legacy'] loop execute format('alter table public.recovered_nonzero_card_%I enable row level security',t);execute format('revoke all on public.recovered_nonzero_card_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_nonzero_card_review before update or delete on public.recovered_nonzero_card_%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.nonzero_card_source_rows(p jsonb) returns jsonb language sql immutable set search_path='' as $$select coalesce(jsonb_agg(r order by r->>'key'),'[]'::jsonb) from (
 select x||jsonb_build_object('key','issuer:'||(x->>'ordinal'),'source_document',p->>'issuer_sha256','source_ordinal',(x->>'ordinal')::int,'economic_date',x->>'underlying','posting_date',x->>'posted') r from jsonb_array_elements(p->'issuer_rows')x
 union all select x||jsonb_build_object('key','owner:'||(x->>'ordinal'),'source_document',x->>'document_sha256','source_ordinal',(x->>'ordinal')::int,'economic_date',x->>'authorized_date','posting_date',x->>'authorized_date','kind','owner_authorization') from jsonb_array_elements(p->'post_rows')x
 union all select (p->'explicit_fee')||jsonb_build_object('key','fee:1','source_document',p->'explicit_fee'->>'document_sha256','source_ordinal',jsonb_array_length(p->'post_rows')+1,'economic_date',p->'explicit_fee'->>'authorized_date','posting_date',p->'explicit_fee'->>'authorized_date','kind','explicit_owner_fee')
)q$$;
revoke all on function public.nonzero_card_source_rows(jsonb) from public,anon,authenticated,service_role;
create function public.nonzero_card_match_merchant(a text,b text) returns boolean language sql immutable set search_path='' as $$select public.card_merchant_same_family(a,b) or (length(x)>=4 and length(y)>=4 and (position(x in y)>0 or position(y in x)>0)) or exists(select 1 from unnest(array['amazon','uber','careem','keeta','panda','hungerstation','hungersta','openai','applecom','roknmosh','gibranqa','tamara','noon','aljazira','ninja','mafcarr'])k where position(k in x)>0 and position(k in y)>0) from (select replace(regexp_replace(lower(coalesce(a,'')),'[^a-z0-9]','','g'),'hungerstqtion','hungerstation') x,regexp_replace(lower(coalesce(b,'')),'[^a-z0-9]','','g')y)q$$;
revoke all on function public.nonzero_card_match_merchant(text,text) from public,anon,authenticated,service_role;
create function public.nonzero_card_export_math(p jsonb) returns jsonb language plpgsql immutable set search_path='' as $$
#variable_conflict use_column
declare r jsonb;o jsonb:=p->'owner_observation';n int:=0;raw bigint:=0;native bigint:=0;prior_pending bigint:=0;prior_completed_delta bigint:=0;prior_owner bigint:=0;later_owner bigint:=0;fee bigint;opening bigint;gap bigint;net bigint;run bigint;limitv bigint;source_posted_net bigint;u bigint;pp int[]:='{}';seen text[]:='{}';physical text[]:='{}';h text;ord int;source_rows jsonb;g jsonb;l jsonb;k text;x jsonb;amt bigint;keys text[]:='{}';ids uuid[]:='{}';known int:=0;held int:=0;unsupported int:=0;refunds int:=0;legacy_basis int:=0;legacy_held_minor bigint:=0;group_sum bigint:=0;post_count int:=0;peer_n int:=0;rep_n int:=0;peer_amt bigint:=0;reparent_amt bigint:=0;principal jsonb;prior jsonb;old_ref jsonb;original_amt bigint;dt date;origdate date;annual boolean;
begin
 if p->>'scope'<>'complete_nonzero_credit_card_export_prior_independent_snapshot' or p->>'issuer_sha256'!~'^[a-f0-9]{64}$' or p->>'issuer_start'!~'^\d{4}-01-01$' or p->>'issuer_cutoff'!~'^\d{4}-\d{2}-\d{2}$' or p->>'owner_cutoff'!~'^\d{4}-\d{2}-\d{2}$' or p->>'card_suffix'!~'^[0-9]{4}$' or p->>'issuer_cutoff' is distinct from o->>'prior_date' or p->>'owner_cutoff' is distinct from o->>'current_date' or (p->>'owner_cutoff')::date<(p->>'issuer_cutoff')::date or p->'owner_documents' is distinct from o->'owner_documents' or jsonb_array_length(p->'owner_documents')<3 then raise exception 'Exact earlier and current owner observations with complete issuer export required';end if;
 limitv:=public.recovered_card_export_minor(o,'credit_limit_minor');u:=public.recovered_card_export_minor(o,'current_utilized_minor');gap:=public.recovered_card_export_minor(o,'neutral_difference_minor');
 if limitv<=0 or gap<0 or public.recovered_card_export_minor(o,'prior_available_minor')+public.recovered_card_export_minor(o,'prior_utilized_minor')<>limitv or public.recovered_card_export_minor(o,'prior_completed_minor')+public.recovered_card_export_minor(o,'prior_pending_minor')<>public.recovered_card_export_minor(o,'prior_utilized_minor') or public.recovered_card_export_minor(o,'current_available_minor')+u<>limitv or public.recovered_card_export_minor(o,'current_completed_minor')+public.recovered_card_export_minor(o,'current_pending_minor')<>u or public.recovered_card_export_minor(o,'current_completed_minor')-public.recovered_card_export_minor(o,'prior_utilized_minor')<>gap or public.recovered_card_export_minor(o,'prior_available_minor')-public.recovered_card_export_minor(o,'latest_dec19_sms_available_minor')<>gap then raise exception 'Independent neutral source difference and exact owner exposure bridge differ';end if;
 for r in select value from jsonb_array_elements(p->'issuer_rows') loop
  n:=n+1;ord:=public.recovered_card_export_minor(r,'ordinal');raw:=public.recovered_card_export_minor(r,'issuer_posted_minor');amt:=public.recovered_card_export_minor(r,'amount_minor');
  if ord<>n or amt=0 or r->>'source_hash'!~'^[a-f0-9]{64}$' or r->>'source_hash'=any(seen) or (r->>'source_hash_basis')::jsonb is distinct from r-array['source_hash_basis','source_hash','joint_peer_source_hash'] or encode(sha256(convert_to(r->>'source_hash_basis','UTF8')),'hex')<>r->>'source_hash' or r->>'physical_sha'!~'^[a-f0-9]{64}$' or public.recovered_card_export_minor(r,'page')<1 or public.recovered_card_export_minor(r,'line')<1 or ((r->>'page')||':'||(r->>'line'))=any(physical) or (r->>'posted')::date not between (p->>'issuer_start')::date and (p->>'issuer_cutoff')::date or (r->>'underlying')::date>(r->>'posted')::date or r->>'source_currency'!~'^[A-Z]{3}$' or r->>'source_amount'!~'^-?\d+[.]\d{2}$' or coalesce(r->>'merchant','')='' then raise exception 'Distinct physical issuer source row invalid';end if;
  if raw=0 then
   if r->>'kind'<>'authorization' or amt>=0 or r->>'source_currency'<>'SAR' or (r->>'source_amount')::numeric*100<>amt then raise exception 'Zero-posted source observation must preserve exact authorized amount';end if;
   if exists(select 1 from jsonb_array_elements_text(p->'prior_pending_issuer_ordinals')v where v::int=ord) then prior_pending:=prior_pending-amt;pp:=array_append(pp,ord);else prior_completed_delta:=prior_completed_delta+amt;end if;
  elsif amt<>raw or r->>'kind'='authorization' or (r->>'kind'='repayment') is distinct from (r->>'merchant' like 'Advance Payment%') or (r->>'kind'='transfer_to_bank') is distinct from (r->>'merchant'='Transfer to Account') or (r->>'kind' in('vat_charge','vat_credit')) is distinct from (r->>'merchant'='VAT on Markup') or not((r->>'kind' in('merchant_charge','vat_charge','transfer_to_bank') and amt<0) or (r->>'kind' in('repayment','merchant_credit','vat_credit') and amt>0)) then raise exception 'Exact native posted movement amount or kind differs';end if;
  if r->>'kind' in('repayment','transfer_to_bank') and r->>'joint_peer_source_hash'!~'^[a-f0-9]{64}$' then raise exception 'Original peer source identity required';end if;
  seen:=array_append(seen,r->>'source_hash');physical:=array_append(physical,(r->>'page')||':'||(r->>'line'));native:=native+raw;group_sum:=group_sum+amt;
 end loop;
 if n<>public.recovered_card_export_minor(p,'expected_source_count') or cardinality(pp)<>jsonb_array_length(p->'prior_pending_issuer_ordinals') or jsonb_array_length(p->'issuer_rows')<>n then raise exception 'Complete physical source count required';end if;
 source_posted_net:=native;
 for r in select value from jsonb_array_elements(p->'post_rows') loop
  post_count:=post_count+1;amt:=public.recovered_card_export_minor(r,'amount_minor');if public.recovered_card_export_minor(r,'ordinal')<>post_count or amt>=0 or r->>'source_hash'=any(seen) or r->>'source_hash'!~'^[a-f0-9]{64}$' or (r->>'source_hash_basis')::jsonb is distinct from r-array['source_hash_basis','source_hash'] or encode(sha256(convert_to(r->>'source_hash_basis','UTF8')),'hex')<>r->>'source_hash' or not exists(select 1 from jsonb_array_elements_text(p->'owner_documents')d where d=r->>'document_sha256') or (r->>'authorized_date')::date not between (p->>'issuer_cutoff')::date and (p->>'owner_cutoff')::date or coalesce(r->>'message_id','')='' or r->>'card_suffix'!~'^[0-9]{4}$' then raise exception 'Exact unique later owner authorization required';end if;
  seen:=array_append(seen,r->>'source_hash');if r->>'authorized_date'=p->>'issuer_cutoff' then if r->>'state_at_current_cutoff'<>'settled_in_aggregate_by_snapshot' then raise exception 'Prior authorization state not independently observed';end if;prior_owner:=prior_owner-amt;else if r->>'state_at_current_cutoff'<>'pending_in_aggregate_by_snapshot' then raise exception 'Later authorization state not independently observed';end if;later_owner:=later_owner-amt;end if;
 end loop;
 r:=p->'explicit_fee';fee:=public.recovered_card_export_minor(r,'amount_minor');select value into x from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=(r->>'source_ordinal')::int;
 if not found or fee>=0 or x->>'kind'<>'authorization' or x->>'underlying' is distinct from r->>'authorized_date' or public.recovered_card_export_minor(x,'amount_minor')<>public.recovered_card_export_minor(r,'source_native_original_authorization_minor') or public.recovered_card_export_minor(x,'amount_minor')+fee<>public.recovered_card_export_minor(r,'source_native_total_authorized_minor') or (r->>'source_ordinal')::int=any(pp) or r->>'state'<>'explicit_fee_and_vat_no_inferred_split' or r->>'source_hash'!~'^[a-f0-9]{64}$' or (r->>'source_hash_basis')::jsonb is distinct from r-array['source_hash_basis','source_hash'] or encode(sha256(convert_to(r->>'source_hash_basis','UTF8')),'hex')<>r->>'source_hash' or not exists(select 1 from jsonb_array_elements_text(p->'owner_documents')d where d=r->>'document_sha256') then raise exception 'Explicit owner-sent fee and VAT authorization component required';end if;
 if prior_pending+prior_owner<>public.recovered_card_export_minor(o,'prior_pending_minor') or later_owner<>public.recovered_card_export_minor(o,'current_pending_minor') then raise exception 'Exact observed aggregate pending partition differs';end if;
 opening:=-public.recovered_card_export_minor(o,'prior_completed_minor')-(native+prior_completed_delta+fee);net:=group_sum-prior_owner-later_owner+fee;
 if opening>=0 or opening<>public.recovered_card_export_minor(o,'derived_opening_signed_minor') or net<>public.recovered_card_export_minor(o,'source_total_economic_net_minor') or opening+net-gap<>-u then raise exception 'Earlier snapshot derived opening and independent latest owner exposure do not reconcile';end if;
 source_rows:=public.nonzero_card_source_rows(p);group_sum:=0;
 for g in select value from jsonb_array_elements(p->'groups') loop
  if (g->>'transaction_id')::uuid=any(ids) or jsonb_typeof(g->'source_keys') is distinct from 'array' or jsonb_array_length(g->'source_keys') not between 1 and 3 or jsonb_typeof(g->'existing') is distinct from 'boolean' or coalesce(g->>'description','')='' or coalesce(g->>'category','')='' then raise exception 'Exact unique card economic group required';end if;ids:=array_append(ids,(g->>'transaction_id')::uuid);amt:=0;principal:=null;
  for k in select value from jsonb_array_elements_text(g->'source_keys') loop select value into x from jsonb_array_elements(source_rows) where value->>'key'=k;if not found or k=any(keys) or x->>'kind' in('repayment','transfer_to_bank') then raise exception 'Distinct nonpeer source occurrence required';end if;keys:=array_append(keys,k);amt:=amt+public.recovered_card_export_minor(x,'amount_minor');if principal is null then principal:=x;end if;end loop;
  if amt=0 or amt<>public.recovered_card_export_minor(g,'amount_minor') or g->>'type' is distinct from (case when amt<0 then 'expense' else 'income' end) then raise exception 'Canonical exact signed economic amount differs';end if;group_sum:=group_sum+amt;
  if (g->>'existing')::boolean then
   prior:=g->'prior_book';known:=known+1;original_amt:=(prior->>'amount')::numeric*100;dt:=(principal->>'economic_date')::date;origdate:=(prior->>'date')::date;
   if prior->>'id'<>g->>'transaction_id' or prior->>'accountId'<>p->>'account_id' or prior->>'status'<>'Approved' or prior->>'type'<>g->>'type' or prior->>'description' is distinct from g->>'description' or prior->>'category' is distinct from g->>'category' or prior->>'budgetCategory' is distinct from g->>'budgetCategory' or prior->>'budget_category' is distinct from g->>'budget_category' or prior->>'subcategory' is distinct from g->>'subcategory' or least(abs(origdate-dt),abs(origdate-(principal->>'posting_date')::date))>7 or (g->>'date')::date not in(dt,(principal->>'posting_date')::date) then raise exception 'Preserved exact original booking purpose and source date required';end if;
   case g->>'basis' when 'exact_original_authorization_and_refund_net_source' then
    select value into l from jsonb_array_elements(p->'legacy') where value->>'transaction_id'=g->>'old_refund_id';old_ref:=l->'prior_book';if not found or l->>'reason'<>'original_authorization_refund_net_source' or l->>'expense_id'<>g->>'transaction_id' or l->>'source_key'<>principal->>'key' or (old_ref->>'amount')::numeric<=0 or original_amt+(old_ref->>'amount')::numeric*100<>amt or origdate<>dt or abs((old_ref->>'date')::date-dt)>7 or not public.nonzero_card_match_merchant(prior->>'description',principal->>'merchant') or not public.nonzero_card_match_merchant(old_ref->>'description',principal->>'merchant') or jsonb_array_length(g->'source_keys')<>1 then raise exception 'Original authorization and refund net does not prove exact issuer source';end if;
   when 'exact_explicit_annual_fee_plus_vat' then
    if original_amt<>amt or jsonb_array_length(g->'source_keys')<>2 or not exists(select 1 from jsonb_array_elements(source_rows)z where z->>'key' in(select value from jsonb_array_elements_text(g->'source_keys')) and z->>'merchant'='ANNUAL FEE' and z->>'economic_date'=principal->>'economic_date') or not exists(select 1 from jsonb_array_elements(source_rows)z where z->>'key' in(select value from jsonb_array_elements_text(g->'source_keys')) and z->>'merchant'='VAT on Annual Fee' and z->>'economic_date'=principal->>'economic_date') then raise exception 'Exact principal and annual fee VAT source differs';end if;
   when 'native_merchant_plus_explicit_fee' then
    if original_amt<>amt or jsonb_array_length(g->'source_keys')<>2 or not public.nonzero_card_match_merchant(prior->>'description',principal->>'merchant') or not exists(select 1 from jsonb_array_elements(source_rows)z where z->>'key' in(select value from jsonb_array_elements_text(g->'source_keys')) and z->>'kind'='explicit_owner_fee' and z->>'economic_date'=principal->>'economic_date' and (z->>'source_ordinal') is not null) then raise exception 'Exact source and owner explicit fee group differs';end if;
   else
    if g->>'basis' not in('native_exact_merchant_amount_date','native_unique_amount_date','native_unique_merchant_nearest_date','native_unique_merchant_review_date_alias','native_exact_reviewed_merchant_abbreviation') or original_amt<>amt or jsonb_array_length(g->'source_keys')<>1 or not public.nonzero_card_match_merchant(prior->>'description',principal->>'merchant') then raise exception 'Exact original merchant, source amount and date required';end if;
   end case;
  else
   if g->'prior_book' is distinct from 'null'::jsonb or g->>'basis'<>'new_independent_issuer_source' or jsonb_array_length(g->'source_keys')<>1 or g->>'description'<>principal->>'merchant' or g->>'date'<>principal->>'economic_date' or g->>'budgetCategory' is not null or g->>'budget_category' is not null or g->>'subcategory' is not null or g->>'category' is distinct from (case when principal->>'merchant' in('VAT on Markup','VAT on Annual Fee','ANNUAL FEE') then 'Fee' else 'Source movement (classification held)' end) then raise exception 'New unknown source purpose cannot be guessed';end if;
  end if;
  if g->>'classification_state'='classification_held' then held:=held+1;end if;
 end loop;
 for g in select value from jsonb_array_elements(p->'peers') loop peer_n:=peer_n+1;k:='issuer:'||(g->>'source_ordinal');select value into x from jsonb_array_elements(source_rows) where value->>'key'=k;if not found or k=any(keys) or (g->>'transaction_id')::uuid=any(ids) or x->>'kind' not in('repayment','transfer_to_bank') or g->>'source_hash'<>x->>'joint_peer_source_hash' or g->>'document_sha256'<>p->>'issuer_sha256' or public.recovered_card_export_minor(g,'amount_minor')<>public.recovered_card_export_minor(x,'amount_minor') then raise exception 'Exact independently owned issuer peer source differs';end if;keys:=array_append(keys,k);ids:=array_append(ids,(g->>'transaction_id')::uuid);peer_amt:=peer_amt+public.recovered_card_export_minor(g,'amount_minor');end loop;
 for g in select value from jsonb_array_elements(p->'reparent_refs') loop rep_n:=rep_n+1;k:='issuer:'||(g->>'source_ordinal');select value into x from jsonb_array_elements(source_rows) where value->>'key'=k;if not found or k=any(keys) or (g->>'transaction_id')::uuid=any(ids) or x->>'kind'<>'merchant_charge' or g->>'document_sha256'<>p->>'issuer_sha256' or public.recovered_card_export_minor(g,'amount_minor')<>public.recovered_card_export_minor(x,'amount_minor') then raise exception 'Exact existing same-ID merchant source reference differs';end if;keys:=array_append(keys,k);ids:=array_append(ids,(g->>'transaction_id')::uuid);reparent_amt:=reparent_amt+public.recovered_card_export_minor(g,'amount_minor');end loop;
 if cardinality(keys)<>n+post_count+1 or group_sum+peer_amt+reparent_amt<>net then raise exception 'Every issuer and owner source occurrence must have exactly one economic membership';end if;
 for l in select value from jsonb_array_elements(p->'legacy') loop prior:=l->'prior_book';if (l->>'transaction_id')::uuid=any(ids) or prior->>'id'<>l->>'transaction_id' or prior->>'accountId'<>p->>'account_id' or prior->>'status'<>'Approved' or l->>'reason' not in('historical_non_cash_basis','prior_adjustment_observation','original_authorization_refund_net_source','unsupported_issuer_account_membership_preserve_purpose') then raise exception 'Distinct immutable prior legacy audit required';end if;ids:=array_append(ids,(l->>'transaction_id')::uuid);
  if l->>'reason'='unsupported_issuer_account_membership_preserve_purpose' then unsupported:=unsupported+1;legacy_held_minor:=legacy_held_minor+(prior->>'amount')::numeric*100;if exists(select 1 from jsonb_array_elements(source_rows) z where (z->>'amount_minor')::numeric=(prior->>'amount')::numeric*100 and public.nonzero_card_match_merchant(prior->>'description',z->>'merchant') and least(abs((prior->>'date')::date-(z->>'economic_date')::date),abs((prior->>'date')::date-(z->>'posting_date')::date))<=7) then raise exception 'Unsupported legacy expense still has exact card source candidate';end if;
  elsif l->>'reason'='original_authorization_refund_net_source' then refunds:=refunds+1;if not exists(select 1 from jsonb_array_elements(p->'groups')g where g->>'old_refund_id'=l->>'transaction_id' and g->>'transaction_id'=l->>'expense_id') then raise exception 'Exact net refund economic source group missing';end if;else legacy_basis:=legacy_basis+1;end if;
 end loop;
 return jsonb_build_object('opening_minor',-opening,'opening_basis','accounting_derived_from_independent_earlier_owner_completed_snapshot','issuer_closing_basis','prior_owner_snapshot_total','issuer_closing_minor',public.recovered_card_export_minor(o,'prior_utilized_minor'),'prior_completed_minor',public.recovered_card_export_minor(o,'prior_completed_minor'),'prior_pending_minor',public.recovered_card_export_minor(o,'prior_pending_minor'),'issuer_cycles',1,'issuer_rows',n,'issuer_posted_net_minor',source_posted_net,'issuer_payment_minor',peer_amt,'post_payment_minor',0,'post_payment_groups',0,'completed_exposure_minor',public.recovered_card_export_minor(o,'current_completed_minor'),'pending_exposure_minor',later_owner,'credit_limit_minor',limitv,'available_minor',public.recovered_card_export_minor(o,'current_available_minor'),'utilized_minor',u,'unclassified_observed_difference_minor',gap,'canonical_groups',jsonb_array_length(p->'groups')+peer_n+rep_n,'peer_payment_groups',peer_n,'previous_merchant_reattribution_groups',rep_n,'owner_observation_rows',post_count+1,'legacy_superseded_count',jsonb_array_length(p->'legacy'),'legacy_account_attribution_held_count',unsupported,'legacy_account_attribution_held_minor',legacy_held_minor,'source_net_refund_groups',refunds,'matched_existing_groups',known,'classification_held_groups',held,'approved_ledger_net_minor',net,'budget_classification_complete',held=0 and unsupported=0,'neutral_observation_is_transaction',false);
end$$;
revoke all on function public.nonzero_card_export_math(jsonb) from public,anon,authenticated,service_role;

create function public.nonzero_card_validate_source_membership(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
#variable_conflict use_column
declare c public.recovered_rajhi_card_peer_commits%rowtype;r public.recovered_rajhi_card_peer_reviews%rowtype;doc jsonb;s jsonb;x jsonb;g jsonb;m public.recovered_rajhi_card_peer_members%rowtype;rm public.recovered_card_merchant_reattribution_members%rowtype;peer_ids uuid[]:='{}';reparent_ids uuid[]:='{}';card uuid:=(p->>'account_id')::uuid;outv jsonb:='[]';
begin
 select * into c from public.recovered_rajhi_card_peer_commits where review_id=(p->>'joint_review_id')::uuid and user_id=u and bank_account_id=(p->>'bank_account_id')::uuid;select * into r from public.recovered_rajhi_card_peer_reviews where id=c.review_id and user_id=u;
 if not found or not exists(select 1 from public.recovered_rajhi_card_peer_confirmations where review_id=r.id and digest=r.digest and reviewer_actor not in(u,r.intake_actor)) or exists(select 1 from public.recovered_rajhi_card_peer_members m where m.review_id=c.review_id and not public.rajhi_card_peer_member_current(m)) or (select count(*) from public.recovered_rajhi_card_peer_members where review_id=c.review_id)<>2*(c.repayment_count+c.refund_count) then raise exception 'Complete current independent joint source review required';end if;
 select value into doc from jsonb_array_elements(r.plan->'documents') where value->>'account_id'=card::text and value->>'sha256'=p->>'issuer_sha256' and value->>'side'='card';
 if not found or jsonb_array_length(doc->'rows')<>jsonb_array_length(p->'issuer_rows') then raise exception 'Complete matching original issuer source identity required';end if;
 for x in select value from jsonb_array_elements(p->'issuer_rows') loop
  select value into s from jsonb_array_elements(doc->'rows') where value->>'source_ordinal'=x->>'ordinal';
  if not found or (s->>'signed_minor')::numeric<>public.recovered_card_export_minor(x,'issuer_posted_minor') or s->>'source_kind'<>x->>'merchant' or s->>'economic_date'<>x->>'underlying' or s->>'posting_date'<>x->>'posted' or s->>'document_sha256'<>p->>'issuer_sha256' or (x->>'kind' in('repayment','transfer_to_bank') and x->>'joint_peer_source_hash'<>s->>'source_hash') then raise exception 'Native original full issuer occurrence differs from independently reviewed source';end if;
 end loop;
 for g in select value from jsonb_array_elements(p->'peers') loop
  select * into m from public.recovered_rajhi_card_peer_members where review_id=c.review_id and account_id=card and document_sha256=g->>'document_sha256' and source_ordinal=(g->>'source_ordinal')::int and source_hash=g->>'source_hash' and transaction_id=(g->>'transaction_id')::uuid;
  if not found or not public.rajhi_card_peer_member_current(m) or (m.source_row->>'signed_minor')::numeric<>public.recovered_card_export_minor(g,'amount_minor') or m.transaction_id=any(peer_ids) then raise exception 'Existing reviewed peer occurrence missing or stale';end if;peer_ids:=array_append(peer_ids,m.transaction_id);outv:=outv||jsonb_build_array(jsonb_build_object('kind','peer','transaction_id',m.transaction_id,'applied_book',m.applied_book));
 end loop;
 if cardinality(peer_ids)<>(select count(*) from public.recovered_rajhi_card_peer_members where review_id=c.review_id and account_id=card) then raise exception 'Complete independently reviewed card peer source membership required';end if;
 for g in select value from jsonb_array_elements(p->'reparent_refs') loop
  select * into rm from public.recovered_card_merchant_reattribution_members where account_id=card and user_id=u and document_sha256=g->>'document_sha256' and source_ordinal=(g->>'source_ordinal')::int and source_hash=g->>'source_hash' and transaction_id=(g->>'transaction_id')::uuid;
  if not found or rm.transaction_id=any(reparent_ids) or not exists(select 1 from public.transactions where id=rm.transaction_id and to_jsonb(transactions)=rm.applied_book) or (rm.source_row->>'signed_minor')::numeric<>public.recovered_card_export_minor(g,'amount_minor') or not exists(select 1 from jsonb_array_elements(doc->'rows')z where z=rm.source_row) then raise exception 'Exact independently reviewed same-ID merchant source missing or changed';end if;reparent_ids:=array_append(reparent_ids,rm.transaction_id);outv:=outv||jsonb_build_array(jsonb_build_object('kind','reattribution','transaction_id',rm.transaction_id,'applied_book',rm.applied_book));
 end loop;return outv;
end$$;
revoke all on function public.nonzero_card_validate_source_membership(uuid,jsonb) from public,anon,authenticated,service_role;
create function public.nonzero_card_document_custody(u uuid,p jsonb,joint_docs bytea[],owner_docs bytea[]) returns boolean language plpgsql stable security definer set search_path='' as $$
#variable_conflict use_column
declare r public.recovered_rajhi_card_peer_reviews%rowtype;i int:=0;h text;seen text[]:='{}';begin select * into r from public.recovered_rajhi_card_peer_reviews where id=(p->>'joint_review_id')::uuid and user_id=u;if not found or not coalesce(public.rajhi_card_peer_source_docs(r.plan,joint_docs),false) or cardinality(owner_docs)<>jsonb_array_length(p->'owner_documents') then return false;end if;for h in select value from jsonb_array_elements_text(p->'owner_documents')loop i:=i+1;if h!~'^[a-f0-9]{64}$' or h=any(seen) or owner_docs[i] is null or encode(sha256(owner_docs[i]),'hex')<>h then return false;end if;seen:=array_append(seen,h);end loop;return true;end$$;
revoke all on function public.nonzero_card_document_custody(uuid,jsonb,bytea[],bytea[]) from public,anon,authenticated,service_role;
create function public.nonzero_card_assert_free(tid uuid,d text,o int,h text,review uuid default null) returns void language plpgsql security definer set search_path='' as $$begin
 if public.card_merchant_reparent_conflict(tid,d,o,h) or exists(select 1 from public.recovered_nonzero_card_occurrences where (transaction_id=tid and review_id is distinct from review) or (document_sha256=d and source_ordinal=o) or source_hash=h) or exists(select 1 from public.recovered_nonzero_card_legacy where transaction_id=tid) then raise exception 'Existing independent card economic source claim';end if;end$$;
revoke all on function public.nonzero_card_assert_free(uuid,text,int,text,uuid) from public,anon,authenticated,service_role;
create function public.nonzero_card_preimage(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare a uuid:=(p->>'account_id')::uuid;acc public.accounts%rowtype;math jsonb;peers jsonb;g jsonb;l jsonb;x jsonb;rows_all jsonb;k text;tid uuid;tx public.transactions%rowtype;ids uuid[]:='{}';actual uuid[];expected uuid[];adj jsonb;reason text;orig jsonb;
begin
 if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner-only card source required';end if;
 math:=public.nonzero_card_export_math(p);peers:=public.nonzero_card_validate_source_membership(u,p);
 select * into acc from public.accounts where id=a and user_id=u and type='Credit' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null and platform_details->>'cardLast4'=p->>'card_suffix';
 if not found or to_jsonb(acc) is distinct from p->'account_before' or acc.balance*100<>-public.recovered_card_export_minor(math,'utilized_minor') or exists(select 1 from public.recovered_nonzero_card_commits where account_id=a) or exists(select 1 from public.recovered_card_export_commits where account_id=a) or exists(select 1 from public.recovered_card_issuer_commits where account_id=a) then raise exception 'Current exact independently observed card exposure/preimage required';end if;
 select coalesce(array_agg((z->>'transaction_id')::uuid),'{}') into ids from jsonb_array_elements(peers)z;rows_all:=public.nonzero_card_source_rows(p);
 for g in select value from jsonb_array_elements(p->'groups') loop tid:=(g->>'transaction_id')::uuid;if tid=any(ids) then raise exception 'Existing source member must not be posted again';end if;
  if (g->>'existing')::boolean then
   select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
   if not found or to_jsonb(tx) is distinct from g->'prior_book' or tx.status<>'Approved' or coalesce(tx."transferGroupId",tx.transfer_group_id) is not null or coalesce(tx."transferRole",tx.transfer_role) is not null or coalesce(tx."recurringId",tx.recurring_id) is not null or tx.reconciliation_adjustment_id is not null or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null then raise exception 'Original exact approved unlinked card preimage changed';end if;ids:=array_append(ids,tid);
  elsif exists(select 1 from public.transactions where id=tid) then raise exception 'New economic source identity already exists';end if;
  if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char((g->>'date')::date,'YYYY-MM'),to_char(tx.date,'YYYY-MM'))) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Linked or locked source group needs separate review';end if;
  for k in select value from jsonb_array_elements_text(g->'source_keys')loop select value into x from jsonb_array_elements(rows_all) where value->>'key'=k;perform public.nonzero_card_assert_free(tid,x->>'source_document',(x->>'source_ordinal')::int,x->>'source_hash');end loop;
 end loop;
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;reason:=l->>'reason';select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
  if not found or tid=any(ids) or to_jsonb(tx) is distinct from l->'prior_book' or tx.status<>'Approved' or coalesce(tx."recurringId",tx.recurring_id) is not null or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(tx.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Original immutable source-held history differs or linked';end if;
  if reason='historical_non_cash_basis' then if tx.historical_transfer_restoration_id is null or tx.category<>'Reconciliation Adjustment' or tx.description<>'Historical transfer basis — not actual cash movement' or not exists(select 1 from public.historical_transfer_restorations h join public.transactions q on q.id=h.credit_principal_id where h.id=tx.historical_transfer_restoration_id and h.user_id=u and h.reversed_at is null and h.credit_account_id=a and h.credit_basis_id=tid and h.amount=-tx.amount and h.currency='SAR' and not h.credit_is_investment and exists(select 1 from jsonb_array_elements(peers)z where z->>'kind'='peer' and (z->>'transaction_id')::uuid=q.id)) then raise exception 'Original historical noncash basis linkage differs';end if;
  elsif reason='prior_adjustment_observation' then select to_jsonb(z) into adj from public.reconciliation_adjustments z where z.id=tx.reconciliation_adjustment_id and z.user_id=u and z.entity_id=a and z.entity_type='account' and z.mechanism='reconcile_balance' and z.status='applied' and z.generated_transaction_id=tid and z.reversed_by_adjustment_id is null;if not found or adj is distinct from l->'prior_adjustment' or (adj->>'delta')::numeric<>tx.amount then raise exception 'Exact original dated adjustment observation required';end if;
  elsif coalesce(tx."transferGroupId",tx.transfer_group_id) is not null or coalesce(tx."transferRole",tx.transfer_role) is not null or tx.reconciliation_adjustment_id is not null or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null then raise exception 'Unsupported source expense with independent link must be reviewed separately';end if;
  if reason not in('historical_non_cash_basis','prior_adjustment_observation') then perform public.nonzero_card_assert_free(tid,'-',0,encode(sha256(convert_to('nonzero-card-legacy:'||tid::text,'UTF8')),'hex'));end if;
  ids:=array_append(ids,tid);
 end loop;
 select coalesce(array_agg(id order by id),'{}') into actual from public.transactions where user_id=u and "accountId"=a and status='Approved';select coalesce(array_agg(z order by z),'{}') into expected from unnest(ids)z;if actual is distinct from expected then raise exception 'Complete actual approved card population differs';end if;
 return jsonb_build_object('math',math,'account',to_jsonb(acc),'peer',peers,'snapshot',public.recovered_bank_scope_snapshot(u),'shared',public.recovered_card_shared_spend(u));
end$$;
revoke all on function public.nonzero_card_preimage(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_nonzero_card_export(p_id uuid,p_owner uuid,p_plan jsonb,p_joint_docs bytea[],p_owner_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;h text;d text;begin if actor is null or actor=p_owner or not public.nonzero_card_document_custody(p_owner,p_plan,p_joint_docs,p_owner_docs) then raise exception 'Original independent complete native issuer and owner observation bytes required';end if;s:=public.nonzero_card_preimage(p_owner,p_plan);h:=encode(sha256(convert_to(s::text,'UTF8')),'hex');d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,h)::text,'UTF8')),'hex');insert into public.recovered_nonzero_card_reviews values(p_id,p_owner,(p_plan->>'account_id')::uuid,actor,p_plan,h,d);return d;end$$;
revoke all on function public.retain_nonzero_card_export(uuid,uuid,jsonb,bytea[],bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_nonzero_card_export(uuid,uuid,jsonb,bytea[],bytea[]) to finova_source_custodian;
create function public.confirm_nonzero_card_export(p_id uuid,p_digest text,p_joint_docs bytea[],p_owner_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.recovered_nonzero_card_reviews%rowtype;h text;begin select * into r from public.recovered_nonzero_card_reviews where id=p_id;if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or not public.nonzero_card_document_custody(r.user_id,r.plan,p_joint_docs,p_owner_docs) then raise exception 'Independent same original issuer and owner source confirmation required';end if;h:=encode(sha256(convert_to(public.nonzero_card_preimage(r.user_id,r.plan)::text,'UTF8')),'hex');if h<>r.preimage_hash then raise exception 'Reviewed exact card preimage changed';end if;insert into public.recovered_nonzero_card_confirmations values(p_id,actor,p_digest);end$$;
revoke all on function public.confirm_nonzero_card_export(uuid,text,bytea[],bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_nonzero_card_export(uuid,text,bytea[],bytea[]) to finova_source_reviewer;
create function public.read_my_nonzero_card_export(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
#variable_conflict use_column
declare u uuid:=auth.uid();c public.recovered_nonzero_card_commits%rowtype;r public.recovered_nonzero_card_reviews%rowtype;acc public.accounts%rowtype;math jsonb;peer jsonb;actual uuid[];expected uuid[];n numeric;stale boolean;rows_out jsonb;post_out jsonb;legacy_out jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where user_id=u and id=p_account) then raise exception 'Owner-only complete card source required';end if;
 select * into c from public.recovered_nonzero_card_commits where account_id=p_account and user_id=u;if not found then return jsonb_build_object('status','not_reviewed','account_id',p_account);end if;select * into r from public.recovered_nonzero_card_reviews where id=c.review_id;math:=public.nonzero_card_export_math(r.plan);
 begin peer:=public.nonzero_card_validate_source_membership(u,r.plan);exception when others then return jsonb_build_object('status','source_identity_stale','account_id',p_account);end;
 select * into acc from public.accounts where id=p_account and user_id=u;
 select coalesce(array_agg(id order by id),'{}'),coalesce(sum(amount),0) into actual,n from public.transactions where user_id=u and "accountId"=p_account and status='Approved' and id not in(select transaction_id from public.recovered_nonzero_card_legacy where review_id=r.id and reason in('historical_non_cash_basis','prior_adjustment_observation'));
 select coalesce(array_agg(z order by z),'{}') into expected from (select transaction_id z from public.recovered_nonzero_card_groups where review_id=r.id union all select (x->>'transaction_id')::uuid z from jsonb_array_elements(peer)x)q;
 stale:=actual is distinct from expected or n*100<>public.recovered_card_export_minor(math,'approved_ledger_net_minor') or acc.balance*100<>-public.recovered_card_export_minor(math,'utilized_minor') or acc.type<>'Credit' or acc.currency<>'SAR' or acc.platform_details->>'cardLast4'<>r.plan->>'card_suffix' or cardinality(expected)<>public.recovered_card_export_minor(math,'canonical_groups') or not exists(select 1 from public.recovered_nonzero_card_confirmations where review_id=r.id and digest=r.digest and reviewer_actor not in(r.intake_actor,u)) or exists(select 1 from public.recovered_nonzero_card_groups g left join public.transactions t on t.id=g.transaction_id where g.review_id=r.id and to_jsonb(t) is distinct from g.applied_book) or exists(select 1 from public.recovered_nonzero_card_legacy l left join public.transactions t on t.id=l.transaction_id where l.review_id=r.id and (to_jsonb(t) is distinct from l.applied_book or (l.reason='historical_non_cash_basis' and not exists(select 1 from public.historical_transfer_restorations h where h.credit_basis_id=t.id and h.id=t.historical_transfer_restoration_id and h.reversed_at is null)) or (l.reason='prior_adjustment_observation' and not exists(select 1 from public.reconciliation_adjustments z where z.id=t.reconciliation_adjustment_id and to_jsonb(z)=l.prior_adjustment)))) or (select count(*) from public.recovered_nonzero_card_occurrences where review_id=r.id)+jsonb_array_length(peer)<>jsonb_array_length(r.plan->'issuer_rows')+jsonb_array_length(r.plan->'post_rows')+1;
 -- Source running exposure is the signed economic authorization-as-observed replay,
 -- not a claim that all zero-posted source lines settled at their printed date.
 select jsonb_agg(jsonb_build_object('source_ordinal',z->'ordinal','type',z->'kind','date',z->'underlying','posting_date',z->'posted','description',z->'merchant','amount_minor',z->'amount_minor','issuer_posted_minor',z->'issuer_posted_minor','source_state',case when z->>'kind'='authorization' then 'zero_posted_export_authorization_observed' else 'issuer_posted' end,'running_exposure_minor',-( -public.recovered_card_export_minor(math,'opening_minor') + v)) order by (z->>'posted')::date,(z->>'ordinal')::int desc) into rows_out from (select z,sum((z->>'amount_minor')::bigint) over(order by (z->>'posted')::date,(z->>'ordinal')::int desc rows unbounded preceding) v from jsonb_array_elements(r.plan->'issuer_rows')z)q;
 select jsonb_agg(jsonb_build_object('post_ordinal',z->'ordinal','authorized_date',z->'authorized_date','completed_or_pending_observed_date',r.plan->>'owner_cutoff','description',z->'merchant','amount_minor',z->'amount_minor','state',z->'state_at_current_cutoff') order by (z->>'ordinal')::int) into post_out from jsonb_array_elements(r.plan->'post_rows')z;
 post_out:=coalesce(post_out,'[]')||jsonb_build_array(jsonb_build_object('post_ordinal',jsonb_array_length(r.plan->'post_rows')+1,'authorized_date',r.plan->'explicit_fee'->'authorized_date','completed_or_pending_observed_date',r.plan->>'owner_cutoff','description',r.plan->'explicit_fee'->'merchant','amount_minor',r.plan->'explicit_fee'->'amount_minor','state','explicit_fee_and_vat_no_inferred_split'));
 select coalesce(jsonb_agg(jsonb_build_object('transaction_id',transaction_id,'date',original_book->'date','description',original_book->'description','category',original_book->'category','budget_category',coalesce(original_book->>'budgetCategory',original_book->>'budget_category'),'amount_minor',((original_book->>'amount')::numeric*100)::bigint,'reason',reason) order by original_book->>'date',transaction_id),'[]') into legacy_out from public.recovered_nonzero_card_legacy where review_id=r.id and reason in('unsupported_issuer_account_membership_preserve_purpose','original_authorization_refund_net_source');
 return math||jsonb_build_object('status',case when stale then 'historical_source_ledger_current_mark_changed' else 'complete_source_card_economic_ledger' end,'account_id',p_account,'account_name',acc.name,'issuer_start',r.plan->>'issuer_start','issuer_cutoff',r.plan->>'issuer_cutoff','owner_cutoff',r.plan->>'owner_cutoff','current_balance_minor',acc.balance*100,'no_cash_plug',true,'peer_current_balances_changed',false,'excluded_observation_ids',(select coalesce(jsonb_agg(transaction_id order by transaction_id),'[]') from public.recovered_nonzero_card_legacy where review_id=r.id and reason in('historical_non_cash_basis','prior_adjustment_observation')),'source_rows',rows_out,'post_rows',post_out,'post_payment_rows','[]'::jsonb,'legacy_scope_rows',legacy_out);
end$$;
revoke all on function public.read_my_nonzero_card_export(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_nonzero_card_export(uuid) to authenticated;
-- Existing exact Signature and Infinity readers remain unchanged behind a new owner-only router.
alter function public.read_my_recovered_card_issuer_ledger(uuid) rename to read_my_recovered_card_issuer_prior_union;
alter function public.read_my_recovered_card_issuer_ledgers() rename to read_my_recovered_card_issuer_prior_union_list;
revoke all on function public.read_my_recovered_card_issuer_prior_union(uuid),public.read_my_recovered_card_issuer_prior_union_list() from public,anon,authenticated,service_role;
create function public.read_my_recovered_card_issuer_ledger(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$begin if exists(select 1 from public.recovered_nonzero_card_commits where account_id=p_account and user_id=auth.uid()) then return public.read_my_nonzero_card_export(p_account);end if;return public.read_my_recovered_card_issuer_prior_union(p_account);end$$;
create function public.read_my_recovered_card_issuer_ledgers() returns jsonb language plpgsql stable security definer set search_path='' as $$declare v jsonb;a uuid;begin v:=public.read_my_recovered_card_issuer_prior_union_list();for a in select account_id from public.recovered_nonzero_card_commits where user_id=auth.uid() loop v:=v||jsonb_build_array(public.read_my_nonzero_card_export(a)-'source_rows'-'post_rows'-'post_payment_rows'-'legacy_scope_rows');end loop;return v;end$$;
revoke all on function public.read_my_recovered_card_issuer_ledger(uuid),public.read_my_recovered_card_issuer_ledgers() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_card_issuer_ledger(uuid),public.read_my_recovered_card_issuer_ledgers() to authenticated;
create function public.apply_nonzero_card_export(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare u uuid:=auth.uid();r public.recovered_nonzero_card_reviews%rowtype;p jsonb;a uuid;pre jsonb;post jsonb;g jsonb;l jsonb;x jsonb;k text;tid uuid;ids uuid[]:='{}';book jsonb;rows_all jsonb;result jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_nonzero_card_occurrences in share row exclusive mode;
 select * into r from public.recovered_nonzero_card_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.recovered_nonzero_card_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent reviewed exact owner card source required';end if;p:=r.plan;a:=r.account_id;
 if exists(select 1 from public.recovered_nonzero_card_commits where review_id=p_id) then return public.read_my_nonzero_card_export(a)||jsonb_build_object('idempotent',true);end if;
 pre:=public.nonzero_card_preimage(u,p);if encode(sha256(convert_to(pre::text,'UTF8')),'hex')<>r.preimage_hash then raise exception 'Reviewed exact card preimage changed';end if;rows_all:=public.nonzero_card_source_rows(p);
 insert into public.recovered_nonzero_card_commits(review_id,user_id,account_id,receipt,account_book) values(p_id,u,a,pre->'math',pre->'account');
 for l in select value from jsonb_array_elements(p->'legacy')loop tid:=(l->>'transaction_id')::uuid;
  if l->>'reason' in('historical_non_cash_basis','prior_adjustment_observation') then select to_jsonb(t) into book from public.transactions t where id=tid;else
   ids:=array_append(ids,tid);update public.transactions set status='Rejected',rejection_reason=case when l->>'reason'='original_authorization_refund_net_source' then 'Reviewed original authorization/refund nets exactly to separate native issuer movement; retained audit.' else 'Issuer account membership unsupported by full native source; original purpose and global attribution held, not asserted never occurred.' end,updated_at=now() where id=tid and user_id=u and "accountId"=a returning to_jsonb(transactions) into book;
  end if;if not found then raise exception 'Original card source legacy audit missing';end if;
  insert into public.recovered_nonzero_card_legacy values(p_id,tid,u,l->>'reason',l->'prior_book',book,case when l->'prior_adjustment'='null'::jsonb then null else l->'prior_adjustment' end);
 end loop;
 for g in select value from jsonb_array_elements(p->'groups')loop tid:=(g->>'transaction_id')::uuid;ids:=array_append(ids,tid);
  if (g->>'existing')::boolean then update public.transactions set amount=(g->>'amount_minor')::numeric/100,date=(g->>'date')::date,updated_at=now() where id=tid and user_id=u and "accountId"=a and (amount<>(g->>'amount_minor')::numeric/100 or date<>(g->>'date')::date);else insert into public.transactions(id,user_id,"accountId",date,amount,type,category,description,status,note,created_at,updated_at) values(tid,u,a,(g->>'date')::date,(g->>'amount_minor')::numeric/100,g->>'type',g->>'category',g->>'description','Approved','Independently reviewed exact issuer source; unknown purpose is held.',now(),now());end if;
  select to_jsonb(t) into book from public.transactions t where t.id=tid and t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=(g->>'amount_minor')::numeric;if not found then raise exception 'Applied exact source economic amount missing';end if;
  insert into public.recovered_nonzero_card_groups values(p_id,tid,u,g,case when g->'prior_book'='null'::jsonb then null else g->'prior_book' end,book);
  for k in select value from jsonb_array_elements_text(g->'source_keys')loop select value into x from jsonb_array_elements(rows_all) where value->>'key'=k;perform public.nonzero_card_assert_free(tid,x->>'source_document',(x->>'source_ordinal')::int,x->>'source_hash',p_id);insert into public.recovered_nonzero_card_occurrences values(p_id,u,tid,x->>'source_document',(x->>'source_ordinal')::int,x->>'source_hash',x);end loop;
 end loop;
 post:=public.recovered_bank_scope_snapshot(u);if (pre->'snapshot')-'bank' is distinct from post-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(pre->'snapshot'->'bank')x where (x->>'id')::uuid<>all(ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post->'bank')x where (x->>'id')::uuid<>all(ids)) or pre->'shared' is distinct from public.recovered_card_shared_spend(u) then raise exception 'Other financial, shared budget, or account scope changed; rollback';end if;
 result:=public.read_my_nonzero_card_export(a);if result->>'status'<>'complete_source_card_economic_ledger' then raise exception 'Applied exact current card source failed readback';end if;return result;
end$$;
revoke all on function public.apply_nonzero_card_export(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_nonzero_card_export(uuid,text) to authenticated;
create function public.guard_nonzero_card_source_raw() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_nonzero_card_groups where transaction_id=old.id) or exists(select 1 from public.recovered_nonzero_card_legacy where transaction_id=old.id) then raise exception 'Reviewed exact card source requires jointly audited successor';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger guard_nonzero_card_source_raw before update or delete on public.transactions for each row execute function public.guard_nonzero_card_source_raw();
create function public.guard_nonzero_card_source_claim() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);begin if exists(select 1 from public.recovered_nonzero_card_occurrences m where m.transaction_id::text=j->>'transaction_id' or m.source_hash=j->>'source_hash' or m.source_hash=j->>'obligation_hash' or (m.document_sha256=j->>'document_sha256' and m.source_ordinal::text=j->>'source_ordinal')) or exists(select 1 from public.recovered_nonzero_card_legacy where transaction_id::text=j->>'transaction_id') then raise exception 'Reviewed exact card source duplicate economic identity';end if;return new;end$$;
do $$declare t text;begin foreach t in array array['recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','recovered_card_export_members','recovered_card_export_legacy','recovered_card_merchant_reattribution_members','third_party_reimbursement_claims']loop if to_regclass('public.'||t) is not null then execute format('create trigger guard_nonzero_card_source_claim before insert on public.%I for each row execute function public.guard_nonzero_card_source_claim()',t);end if;end loop;end$$;
revoke all on function public.guard_nonzero_card_source_raw(),public.guard_nonzero_card_source_claim() from public,anon,authenticated,service_role;


-- 055 recovered_bnpl_historical_card_links
-- TEST ONLY. Read already-admitted native card membership; no payment, plan,
-- liability, cash, budget, category or raw transaction changes.
create function public.read_my_bnpl_historical_card_links() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();r jsonb:='[]';x record;m record;n int;source_n int;old_id uuid;source_id uuid;amt numeric;merchant text;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then return r;end if;
 for x in select l.*,c.account_id old_account from public.recovered_nonzero_card_legacy l join public.recovered_nonzero_card_commits c on c.review_id=l.review_id and c.user_id=l.user_id where l.user_id=u and l.reason='unsupported_issuer_account_membership_preserve_purpose' and lower(trim(l.original_book->>'description')) in('tamara','tabby') and (l.original_book->>'amount')::numeric<0 loop
  merchant:=lower(trim(x.original_book->>'description'));amt:=(x.original_book->>'amount')::numeric*100;
  select count(*) into n from public.recovered_card_export_members m0 join public.recovered_card_export_commits c0 on c0.review_id=m0.review_id and c0.user_id=m0.user_id join public.transactions t on t.id=m0.transaction_id and t.user_id=m0.user_id where m0.user_id=u and c0.account_id<>x.old_account and m0.source_row->>'kind'='merchant_charge' and lower(trim(m0.source_row->>'merchant'))=merchant and (m0.source_row->>'amount_minor')::numeric=amt and abs((m0.source_row->>'underlying')::date-(x.original_book->>'date')::date)<=1 and t.status='Approved' and to_jsonb(t)=m0.applied_book;
  if n<>1 then continue;end if;
  select m0.*,c0.account_id source_account into m from public.recovered_card_export_members m0 join public.recovered_card_export_commits c0 on c0.review_id=m0.review_id and c0.user_id=m0.user_id join public.transactions t on t.id=m0.transaction_id and t.user_id=m0.user_id where m0.user_id=u and c0.account_id<>x.old_account and m0.source_row->>'kind'='merchant_charge' and lower(trim(m0.source_row->>'merchant'))=merchant and (m0.source_row->>'amount_minor')::numeric=amt and abs((m0.source_row->>'underlying')::date-(x.original_book->>'date')::date)<=1 and t.status='Approved' and to_jsonb(t)=m0.applied_book;
  if (select count(*) from public.recovered_nonzero_card_legacy l0 where l0.user_id=u and l0.reason=x.reason and lower(trim(l0.original_book->>'description'))=merchant and (l0.original_book->>'amount')::numeric*100=amt and abs((l0.original_book->>'date')::date-(m.source_row->>'underlying')::date)<=1)<>1 then continue;end if;
  if not exists(select 1 from public.transactions t where t.id=x.transaction_id and t.user_id=u and to_jsonb(t)=x.applied_book and t.status='Rejected') then continue;end if;
  r:=r||jsonb_build_array(jsonb_build_object('historical_old_transaction_id',x.transaction_id,'source_transaction_id',m.transaction_id,'provider',upper(merchant),'amount_minor',amt::bigint::text,'old_date',x.original_book->>'date','issuer_transaction_date',m.source_row->>'underlying','issuer_posting_date',m.source_row->>'posted','old_account_id',x.old_account,'source_account_id',m.source_account,'original_category',x.original_book->>'category','canonical_category',m.applied_book->>'category','document_sha256',m.document_sha256,'source_ordinal',m.source_ordinal,'source_hash',m.source_hash,'date_alias',x.original_book->>'date'<>m.source_row->>'underlying','classification_preserved_in_audit',true,'original_order_identity_known',false,'payment_allocation_known',false,'no_new_financial_posting',true));
 end loop;return r;end$$;
revoke all on function public.read_my_bnpl_historical_card_links() from public,anon,service_role;
grant execute on function public.read_my_bnpl_historical_card_links() to authenticated;


-- 056 recovered_broker_cash_display_review
-- TEST ONLY. Reconcile dated customer-level displayed cash components, never post capital or duplicate managed NAV.
create table public.recovered_broker_cash_display_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,source_payload jsonb not null,projection jsonb not null,digest text not null unique,created_at timestamptz default now(),check(user_id<>intake_actor));
create table public.recovered_broker_cash_display_confirms(review_id uuid primary key references public.recovered_broker_cash_display_reviews(id),reviewer uuid not null references auth.users(id),digest text not null,created_at timestamptz default now());
do $$declare t text;begin foreach t in array array['recovered_broker_cash_display_reviews','recovered_broker_cash_display_confirms'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_broker_cash_display before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);
end loop;end$$;
create function public.broker_cash_display_project(u uuid,m jsonb,src jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare k text; total numeric;available numeric;reserved numeric;local_minor numeric;managed numeric;primary_minor numeric;fund_minor numeric;crowd_minor numeric;local_free numeric;native_usd numeric;loc jsonb;fund jsonb;intl jsonb;loc_rows jsonb:='[]';fund_rows jsonb:='[]';x jsonb;cost numeric:=0;mark numeric:=0;fcost numeric:=0;fmark numeric:=0;names text[]:='{}';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin')
 or m->>'scope' is distinct from 'broker_customer_displayed_cash_reconciliation'
 or m->>'currency' is distinct from 'SAR' or m->>'managed_owner_confirmed' is distinct from 'true'
 or m->>'managed_attribution_is_derived_displayed_residual' is distinct from 'true'
 or coalesce(m->>'displayed_observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$'
 then raise exception 'Exact owner-confirmed displayed broker cash scope required';end if;
 foreach k in array array['screenshot_sha','owner_attestation_sha','connector_sha'] loop if coalesce(m->>k,'')!~'^[a-f0-9]{64}$' then raise exception 'Distinct original evidence hashes required';end if;end loop;
 foreach k in array array['displayed_total_minor','displayed_transferable_minor','displayed_order_reserved_minor','displayed_primary_minor','displayed_local_minor','displayed_fund_minor','displayed_crowdfunding_minor','displayed_international_usd_minor'] loop if coalesce(m->>k,'')!~'^(0|[1-9][0-9]{0,25})$' then raise exception 'Exact displayed minor units required';end if;end loop;
 total:=(m->>'displayed_total_minor')::numeric;available:=(m->>'displayed_transferable_minor')::numeric;reserved:=(m->>'displayed_order_reserved_minor')::numeric;local_minor:=(m->>'displayed_local_minor')::numeric;primary_minor:=(m->>'displayed_primary_minor')::numeric;fund_minor:=(m->>'displayed_fund_minor')::numeric;crowd_minor:=(m->>'displayed_crowdfunding_minor')::numeric;managed:=total-primary_minor-local_minor-fund_minor-crowd_minor;local_free:=local_minor-reserved;
 if total<>available+reserved or managed<0 or local_free<0 or available<>primary_minor+local_free+fund_minor+crowd_minor+managed or (m->>'displayed_international_usd_minor')::numeric<>0 then raise exception 'Displayed cash amounts do not reconcile without unsupported FX';end if;
 loc:=src->'local';fund:=src->'funds';intl:=src->'international';
 if loc->>'source' is distinct from 'local_brokerage' or fund->>'source' is distinct from 'asset_management' or intl->>'source' is distinct from 'international_brokerage'
 or loc->>'found' is distinct from 'true' or fund->>'found' is distinct from 'true' or intl->>'found' is distinct from 'true'
 or jsonb_typeof(loc->'portfolios') is distinct from 'array' or jsonb_array_length(loc->'portfolios')<>1
 or jsonb_typeof(fund->'portfolios') is distinct from 'array' or jsonb_array_length(fund->'portfolios')<>1
 or jsonb_typeof(intl->'positions') is distinct from 'array' or jsonb_array_length(intl->'positions')<>0
 or (loc->'summary'->>'cashBalance')::numeric*100 is distinct from local_minor
 or (loc->'summary'->>'blockedAmount')::numeric*100 is distinct from reserved
 or (fund->'summary'->>'cashBalance')::numeric*100 is distinct from fund_minor
 then raise exception 'Authorized provider source current observation differs from displayed local/fund cash';end if;
 if jsonb_typeof(loc->'portfolios'->0->'holdings') is distinct from 'array' or jsonb_typeof(fund->'portfolios'->0->'holdings') is distinct from 'array' then raise exception 'Original current holdings required';end if;
 for x in select value from jsonb_array_elements(loc->'portfolios'->0->'holdings') loop
  if coalesce(x->>'securityCode','')='' or x->>'securityCode'=any(names) or x->>'currency' is distinct from 'SAR' or coalesce((x->>'quantity')::numeric,0)<=0 or coalesce((x->>'costValue')::numeric,-1)<0 or coalesce((x->>'marketValue')::numeric,-1)<0 then raise exception 'Invalid native equity source holding';end if;
  names:=array_append(names,x->>'securityCode');cost:=cost+(x->>'costValue')::numeric;mark:=mark+(x->>'marketValue')::numeric;
  loc_rows:=loc_rows||jsonb_build_array(jsonb_build_object('symbol',x->>'securityCode','label',x->>'name','quantity',x->>'quantity','cost',x->>'costValue','market_value',x->>'marketValue'));
 end loop;
 if cost is distinct from (loc->'summary'->>'totalCost')::numeric or mark is distinct from (loc->'summary'->>'totalMarketValue')::numeric or mark+local_minor/100 is distinct from (loc->'summary'->>'totalValue')::numeric then raise exception 'Exact native local holding totals differ';end if;
 names:='{}';
 for x in select value from jsonb_array_elements(fund->'portfolios'->0->'holdings') loop
  if coalesce(x->>'symbol','')='' or x->>'symbol'=any(names) or x->>'currency' is distinct from 'SAR' or coalesce((x->>'units')::numeric,0)<=0 or coalesce((x->>'totalCost')::numeric,-1)<0 or coalesce((x->>'marketValue')::numeric,-1)<0 then raise exception 'Invalid native fund source holding';end if;
  names:=array_append(names,x->>'symbol');fcost:=fcost+(x->>'totalCost')::numeric;fmark:=fmark+(x->>'marketValue')::numeric;
  fund_rows:=fund_rows||jsonb_build_array(jsonb_build_object('symbol',x->>'symbol','label',x->>'productName','quantity',x->>'units','cost',x->>'totalCost','market_value',x->>'marketValue'));
 end loop;
 if fcost is distinct from (fund->'summary'->>'totalCost')::numeric or fmark is distinct from (fund->'summary'->>'totalMarketValue')::numeric then raise exception 'Exact native fund holding totals differ';end if;
 if (select count(*) from jsonb_array_elements(intl->'accounts') where value->>'currency'='USD')<>1 then raise exception 'Native international USD cash source missing';end if;
 select (value->>'balance')::numeric into native_usd from jsonb_array_elements(intl->'accounts') where value->>'currency'='USD';
 if native_usd<0 or exists(select 1 from jsonb_array_elements(intl->'accounts') where value->>'currency'<>'USD' and coalesce((value->>'balance')::numeric,0)<>0) then raise exception 'Unreviewed international currency cash source';end if;
 return jsonb_build_object('status','reviewed_broker_customer_cash_and_current_native_positions','displayed_observed_at',m->>'displayed_observed_at','total_minor',total::text,'transferable_minor',available::text,'reserved_minor',reserved::text,'local_minor',local_minor::text,'local_free_minor',local_free::text,'primary_minor',primary_minor::text,'fund_minor',fund_minor::text,'crowdfunding_displayed_minor',crowd_minor::text,'managed_attributed_displayed_minor',managed::text,'managed_attribution','owner_confirmed_displayed_residual','managed_cash_non_additive_to_provider_valuation',true,'international_usd_displayed_minor',m->>'displayed_international_usd_minor','international_usd_exact',native_usd::text,'local_cost',cost::text,'local_mark',mark::text,'fund_cost',fcost::text,'fund_mark',fmark::text,'local_rows',loc_rows,'fund_rows',fund_rows,'local_source_asof',loc->>'asOf','fund_source_asof',fund->>'asOf','international_source_asof',intl->>'asOf','historical_acquisition_units_complete',false,'annual_roi',null,'global_aggregation_authority',false,'financial_posting',false);
end$$;
create function public.broker_cash_display_retain(i uuid,u uuid,m jsonb,screenshot bytea,att bytea,connector bytea) returns text language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();src jsonb;v jsonb;d text;
begin
 if a is null or a=u or i is null or screenshot is null or att is null or connector is null
 or encode(sha256(screenshot),'hex') is distinct from m->>'screenshot_sha'
 or encode(sha256(att),'hex') is distinct from m->>'owner_attestation_sha'
 or encode(sha256(connector),'hex') is distinct from m->>'connector_sha'
 then raise exception 'Exact screenshot, owner attestation and authorized provider response required';end if;
 src:=convert_from(connector,'UTF8')::jsonb;v:=public.broker_cash_display_project(u,m,src);d:=encode(sha256(convert_to(jsonb_build_array(u,m,src,v)::text,'UTF8')),'hex');insert into public.recovered_broker_cash_display_reviews values(i,u,a,m,src,v,d,now());return d;
end$$;
create function public.broker_cash_display_confirm(i uuid,d text,screenshot bytea,att bytea,connector bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();r public.recovered_broker_cash_display_reviews%rowtype;v jsonb;
begin
 select * into r from public.recovered_broker_cash_display_reviews where id=i for update;
 if not found or a is null or a in(r.user_id,r.intake_actor) or d is distinct from r.digest or screenshot is null or att is null or connector is null
 or encode(sha256(screenshot),'hex') is distinct from r.manifest->>'screenshot_sha' or encode(sha256(att),'hex') is distinct from r.manifest->>'owner_attestation_sha'
 or encode(sha256(connector),'hex') is distinct from r.manifest->>'connector_sha' or convert_from(connector,'UTF8')::jsonb is distinct from r.source_payload
 then raise exception 'Independent exact original source confirmation required';end if;
 v:=public.broker_cash_display_project(r.user_id,r.manifest,r.source_payload);if v is distinct from r.projection then raise exception 'Original source projection changed';end if;
 insert into public.recovered_broker_cash_display_confirms values(i,a,d,now());return v;
end$$;
create function public.read_my_broker_cash_display_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();r record;v jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;
 for r in select z.* from public.recovered_broker_cash_display_reviews z join public.recovered_broker_cash_display_confirms c on c.review_id=z.id and c.digest=z.digest and c.reviewer not in(z.user_id,z.intake_actor) where z.user_id=u order by z.created_at desc loop
 v:=public.broker_cash_display_project(u,r.manifest,r.source_payload);if v is distinct from r.projection then v:=jsonb_build_object('status','held_changed_cash_display_review','financial_posting',false);end if;
 outrows:=outrows||jsonb_build_array(v||jsonb_build_object('review_id',r.id));
 end loop;return outrows;
end$$;
revoke all on function public.broker_cash_display_project(uuid,jsonb,jsonb),public.broker_cash_display_retain(uuid,uuid,jsonb,bytea,bytea,bytea),public.broker_cash_display_confirm(uuid,text,bytea,bytea,bytea),public.read_my_broker_cash_display_reviews() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.broker_cash_display_retain(uuid,uuid,jsonb,bytea,bytea,bytea) to finova_source_custodian;
grant execute on function public.broker_cash_display_confirm(uuid,text,bytea,bytea,bytea) to finova_source_reviewer;
grant execute on function public.read_my_broker_cash_display_reviews() to authenticated;


-- 057 recovered_source_gross_projection
-- Test-only independent source gross replay; full source custody is the authority.
-- Prior canonical crosswalk is retained as an independent reference, not activated as a ledger correction.
create table public.recovered_source_gross_reviews(
 id uuid primary key,owner_id uuid not null references auth.users(id),reviewer_actor uuid not null references auth.users(id),
 source_review_id uuid not null unique references public.recovered_broker_source_reviews(id),
 crosswalk jsonb not null,crosswalk_sha256 text not null check(crosswalk_sha256~'^[a-f0-9]{64}$'),gross_receipt jsonb not null,created_at timestamptz not null default now(),
 check(owner_id<>reviewer_actor)
);
create table public.recovered_source_gross_activations(
 review_id uuid primary key references public.recovered_source_gross_reviews(id),owner_id uuid not null references auth.users(id),
 receipt_sha256 text not null check(receipt_sha256~'^[a-f0-9]{64}$'),created_at timestamptz not null default now()
);
alter table public.recovered_source_gross_reviews enable row level security;alter table public.recovered_source_gross_activations enable row level security;
revoke all on public.recovered_source_gross_reviews,public.recovered_source_gross_activations from public,anon,authenticated,service_role,finova_source_reviewer,finova_source_custodian;
create trigger immutable_recovered_source_gross_review before update or delete on public.recovered_source_gross_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_recovered_source_gross_activation before update or delete on public.recovered_source_gross_activations for each row execute function public.deny_exact_execution_evidence_mutation();

create function public.recovered_gross_replay(p_rows jsonb,p_manifest jsonb,p_disposition jsonb)
returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare r jsonb;action jsonb;rev jsonb;alias jsonb;z jsonb:='{"n":"0","d":"1"}';q jsonb;px jsonb;cost jsonb;take jsonb;left_q jsonb;lots jsonb:='{}';arr jsonb;next_arr jsonb;lot jsonb;state jsonb:='{}';executions jsonb:='{}';sym text;currency text;g jsonb;basis jsonb;qty jsonb;prior jsonb;item record;rows jsonb:='[]';gross_usd jsonb:=z;native_sar jsonb:=z;basis_usd jsonb:=z;basis_sar jsonb:=z;
 trades int:=0;reversals int:=0;usd_count int:=0;sar_count int:=0;open_count int:=0;raw_sha text[]:='{}';reversal_sha text[]:='{}';before_qty jsonb;
begin
 for r in select value from jsonb_array_elements(p_rows) order by (value->>'sequence')::int loop
  if r->>'kind'='reversal' then if p_disposition->>'status' is distinct from 'verified_canonical_economic_disposition' or r->>'symbol' is distinct from p_disposition->>'symbol' or r->>'quantity' is not null or r->>'price' is not null or (r->>'amount_sar')::numeric is distinct from (p_disposition->>'raw_reversal_cash_sar')::numeric then raise exception 'Unreviewed exact cash-only corporate reversal';end if;reversals:=reversals+1;raw_sha:=array_append(raw_sha,r->>'extraction_hash');reversal_sha:=array_append(reversal_sha,r->>'extraction_hash');continue;end if;
  if r->>'kind' not in('buy','sell') then continue; end if;
  trades:=trades+1;raw_sha:=array_append(raw_sha,r->>'extraction_hash');
  sym:=r->>'symbol';select value into alias from jsonb_array_elements(p_manifest->'aliases') where value->>'raw_symbol'=sym;if found then sym:=alias->>'canonical_symbol';end if;
  currency:=r->>'currency';q:=public.rbr_decimal(r->>'quantity');px:=public.rbr_decimal(r->>'price');
  if public.rbr_cmp(q,z)<=0 or public.rbr_cmp(px,z)<=0 or currency not in('USD','SAR') then raise exception 'Exact positive source execution required';end if;
  prior:=coalesce(state->sym,jsonb_build_object('currency',currency,'gross',z));if prior->>'currency'<>currency then raise exception 'Mixed execution currency in symbol';end if;
  for action in select value from jsonb_array_elements(p_manifest->'split_commits') where value->'action'->>'symbol'=sym or value->>'symbol'=sym loop
   -- Current source manifest action may carry symbol in outer member, or source action itself.
   if left(r->>'datetime',10)::date<(action->'action'->>'adjusted_trading_date')::date then q:=public.rbr_op(q,public.rbr_rat((action->'action'->>'numerator')::numeric,(action->'action'->>'denominator')::numeric),'*');px:=public.rbr_op(px,public.rbr_rat((action->'action'->>'denominator')::numeric,(action->'action'->>'numerator')::numeric),'*');end if;
  end loop;
  arr:=coalesce(lots->sym,'[]'::jsonb);
  if p_disposition->>'status'='verified_canonical_economic_disposition' and sym=p_disposition->>'symbol' then
   action:=p_disposition->'action';
   if left(r->>'datetime',10)::date<(action->>'adjusted_trading_date')::date then q:=public.rbr_op(q,public.rbr_rat((action->>'numerator')::numeric,(action->>'denominator')::numeric),'*');px:=public.rbr_op(px,public.rbr_rat((action->>'denominator')::numeric,(action->>'numerator')::numeric),'*');
   elsif (r->>'sequence')::int=(p_manifest->'disposition'->>'sale_sequence')::int then
    before_qty:=z;for lot in select value from jsonb_array_elements(arr) loop before_qty:=public.rbr_op(before_qty,lot->'q','+');end loop;
    if r->>'kind'<>'sell' or public.rbr_cmp(before_qty,public.rbr_decimal(p_disposition->>'derived_post_split_quantity'))<>0 or public.rbr_cmp(q,before_qty)<=0 then raise exception 'Exact derived corporate inventory differs';end if;q:=before_qty;
   else raise exception 'Unexpected post-reverse corporate trade';end if;
  end if;
  executions:=jsonb_set(executions,array[sym],coalesce(executions->sym,'[]'::jsonb)||jsonb_build_array(jsonb_build_object('sequence',(r->>'sequence')::int,'source_hash',r->>'extraction_hash','type',r->>'kind','quantity',q,'price',px)),true);
  if r->>'kind'='buy' then lots:=jsonb_set(lots,array[sym],arr||jsonb_build_array(jsonb_build_object('q',q,'p',px)),true);state:=jsonb_set(state,array[sym],prior,true);continue;end if;
  left_q:=q;g:=prior->'gross';next_arr:='[]';
  for lot in select value from jsonb_array_elements(arr) loop
   take:=case when public.rbr_cmp(left_q,lot->'q')<0 then left_q else lot->'q' end;
   g:=public.rbr_op(g,public.rbr_op(take,public.rbr_op(px,lot->'p','-'),'*'),'+');left_q:=public.rbr_op(left_q,take,'-');
   if public.rbr_cmp(take,lot->'q')<>0 then next_arr:=next_arr||jsonb_build_array(jsonb_build_object('q',public.rbr_op(lot->'q',take,'-'),'p',lot->'p'));end if;
  end loop;
  if public.rbr_cmp(left_q,z)<>0 then raise exception 'Incomplete source gross FIFO inventory';end if;
  lots:=jsonb_set(lots,array[sym],next_arr,true);state:=jsonb_set(state,array[sym],prior||jsonb_build_object('gross',g),true);
 end loop;
 if cardinality(raw_sha)<>trades+reversals or (select count(distinct h) from unnest(raw_sha) h)<>cardinality(raw_sha) or reversals<>1 then raise exception 'Complete distinct original execution/reversal custody required';end if;
 for item in select key,value from jsonb_each(state) order by key loop
  sym:=item.key;currency:=item.value->>'currency';g:=item.value->'gross';qty:=z;basis:=z;
  for lot in select value from jsonb_array_elements(lots->sym) loop qty:=public.rbr_op(qty,lot->'q','+');basis:=public.rbr_op(basis,public.rbr_op(lot->'q',lot->'p','*'),'+');end loop;
  if public.rbr_cmp(qty,z)>0 then open_count:=open_count+1;end if;
  if currency='USD' then gross_usd:=public.rbr_op(gross_usd,g,'+');basis_usd:=public.rbr_op(basis_usd,basis,'+');usd_count:=usd_count+1;else native_sar:=public.rbr_op(native_sar,g,'+');basis_sar:=public.rbr_op(basis_sar,basis,'+');sar_count:=sar_count+1;end if;
  rows:=rows||jsonb_build_array(jsonb_build_object('symbol',sym,'currency',currency,'gross',g,'basis',basis,'quantity',qty,'executions',executions->sym));
 end loop;
 return jsonb_build_object('status','verified_recovered_source_gross_only','rows',rows,'gross_usd',gross_usd,'gross_native_sar',native_sar,'open_fifo_basis_usd',basis_usd,'open_fifo_basis_native_sar',basis_sar,'trade_count',trades,'reversal_count',reversals,'reversal_source_hashes',to_jsonb(reversal_sha),'distinct_source_claims',cardinality(raw_sha),'historical_symbol_count',usd_count+sar_count,'usd_symbols',usd_count,'native_sar_symbols',sar_count,'current_position_count',open_count,'net_realized','unavailable','roi','unavailable','ledger_mutated',false,'canonical_legacy_reader_restored',false);
end;$$;
revoke all on function public.recovered_gross_replay(jsonb,jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_reviewer,finova_source_custodian;

create function public.calculate_recovered_source_gross(p_source_review uuid,p_crosswalk jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare s public.recovered_broker_source_reviews%rowtype;facts jsonb;c jsonb;disp jsonb;d_action jsonb;d_ref uuid;checked jsonb;m jsonb;raw jsonb;canonical text;seen text[]:='{}';canonical_seen text[]:='{}';count_rows int;rank int;acts jsonb:='[]';split_row record;res jsonb;row_state jsonb;source_qty record;prev_seq int:=0;
begin
 select * into s from public.recovered_broker_source_reviews where id=p_source_review;
 if not found or not exists(select 1 from public.recovered_broker_source_confirmations a where a.review_id=s.id and a.manifest_hash=s.manifest_hash and a.reviewer_actor<>s.intake_actor and a.reviewer_actor<>s.user_id) or s.manifest_hash is distinct from encode(sha256(convert_to(jsonb_build_array(s.manifest,s.source_rows)::text,'UTF8')),'hex') then raise exception 'Confirmed immutable whole source required';end if;
 checked:=public.rbr_project(s.user_id,s.account_id,s.portfolio_id,s.manifest,s.source_rows);if checked is distinct from s.result then raise exception 'Confirmed source became stale';end if;
 if jsonb_typeof(p_crosswalk) is distinct from 'array' or jsonb_array_length(p_crosswalk)<>(select count(*) from jsonb_array_elements(s.source_rows) x where x->>'kind' in('buy','sell','reversal')) then raise exception 'Complete exact source crosswalk required';end if;
 for m in select value from jsonb_array_elements(p_crosswalk) loop
  if jsonb_typeof(m) is distinct from 'object' or exists(select 1 from jsonb_object_keys(m) k where k not in('sequence','source_hash','date','kind','symbol','raw_symbol','quantity','price','price_currency','signed_sar','source_day_rank','canonical_source_hash','canonical_execution_id','authority')) or coalesce(m->>'source_hash','')!~'^[a-f0-9]{64}$' or coalesce(m->>'canonical_source_hash','')!~'^[a-f0-9]{64}$' or m->>'source_hash'=any(seen) or m->>'canonical_source_hash'=any(canonical_seen) or (m->>'sequence')::int<=prev_seq then raise exception 'Distinct ordered raw and prior canonical reference identities required';end if;
  prev_seq:=(m->>'sequence')::int;seen:=array_append(seen,m->>'source_hash');canonical_seen:=array_append(canonical_seen,m->>'canonical_source_hash');
  select value into raw from jsonb_array_elements(s.source_rows) where (value->>'sequence')::int=prev_seq;
  if not found or raw->>'extraction_hash' is distinct from m->>'source_hash' or raw->>'symbol' is distinct from m->>'raw_symbol' or raw->>'datetime' is distinct from m->>'date' or raw->>'kind' is distinct from m->>'kind' or (raw->>'amount_sar')::numeric is distinct from (m->>'signed_sar')::numeric or (raw->>'quantity')::numeric is distinct from (m->>'quantity')::numeric or (raw->>'price')::numeric is distinct from (m->>'price')::numeric or raw->>'currency' is distinct from m->>'price_currency' then raise exception 'Raw source crosswalk exact occurrence differs';end if;
  canonical:=raw->>'symbol';select value into facts from jsonb_array_elements(s.manifest->'aliases') where value->>'raw_symbol'=canonical;if found then canonical:=facts->>'canonical_symbol';end if;
  if canonical is distinct from m->>'symbol' then raise exception 'Canonical symbol only through independently reviewed listing alias';end if;
  if raw->>'kind' in('buy','sell') then select count(*) into rank from jsonb_array_elements(p_crosswalk) z where z->>'symbol'=m->>'symbol' and left(z->>'date',10)=left(m->>'date',10) and z->>'kind' in('buy','sell') and (z->>'sequence')::int<prev_seq;
   if rank is distinct from (m->>'source_day_rank')::int or coalesce(m->>'canonical_execution_id','')='' then raise exception 'Original chronological occurrence/canonical reference differs';end if;
  elsif m ? 'quantity' or m ? 'price' or m ? 'price_currency' or m ? 'source_day_rank' or m ? 'canonical_execution_id' then raise exception 'Cash-only reversal cannot acquire a raw quantity';end if;
 end loop;
 -- Existing confirmed split evidence was independently validated again by rbr_project.
 for m in select value from jsonb_array_elements(s.manifest->'split_commits') loop
  select symbol,action into split_row from public.exact_split_source_evidence where id=(m->>'id')::uuid and user_id=s.user_id and portfolio_id=s.portfolio_id and action=m->'action';
  if not found then raise exception 'Verified split action no longer available';end if;acts:=acts||jsonb_build_array(m||jsonb_build_object('symbol',split_row.symbol));
 end loop;
 -- Recompute the separately activated original immutable AIIO source disposition.
 select d.id,d.plan,d.result into d_ref,d_action,disp from public.exact_corporate_reversal_dispositions d join public.exact_corporate_reversal_activations a on a.disposition_id=d.id and a.owner_id=d.owner_id where d.owner_id=s.user_id and d.statement_proof_id=s.id and d.source_id=(s.manifest->'disposition'->>'cash_evidence_id')::uuid and a.result_hash=encode(sha256(convert_to(d.result::text,'UTF8')),'hex');
 if not found or disp is distinct from public.calculate_recovered_corporate_reversal((s.manifest->'disposition'->>'cash_evidence_id')::uuid,s.id,d_action) then raise exception 'Verified canonical source disposition unavailable';end if;
 res:=public.recovered_gross_replay(s.source_rows,jsonb_set(s.manifest,'{split_commits}',acts),disp);
 if (res->>'historical_symbol_count')::int is distinct from (checked->>'historical_symbol_count')::int or (res->>'current_position_count')::int is distinct from (checked->>'current_position_count')::int or (res->>'trade_count')::int is distinct from (checked->>'trade_count')::int or (res->>'reversal_count')::int is distinct from (checked->>'reversal_count')::int then raise exception 'Independent gross source/holding coverage differs';end if;
 for row_state in select value from jsonb_array_elements(res->'rows') loop
  if checked->'quantities'->(row_state->>'symbol') is null or public.rbr_cmp(row_state->'quantity',checked->'quantities'->(row_state->>'symbol'))<>0 then raise exception 'Gross source quantity differs from independently verified actual holdings';end if;
 end loop;
 return res||jsonb_build_object('source_review_id',s.id,'portfolio_id',s.portfolio_id,'statement_manifest_hash',s.manifest_hash,'prior_canonical_reference_crosswalk_sha256',encode(sha256(convert_to(p_crosswalk::text,'UTF8')),'hex'),'prior_canonical_reference_count',cardinality(canonical_seen),'source_through',s.manifest->>'source_end','prior_reference_is_not_legacy_activation',true);
end;$$;
revoke all on function public.calculate_recovered_source_gross(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_reviewer,finova_source_custodian;
create function public.review_recovered_source_gross(p_id uuid,p_source_review uuid,p_crosswalk jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s public.recovered_broker_source_reviews%rowtype;actor uuid:=auth.uid();r jsonb;h text;old public.recovered_source_gross_reviews%rowtype;
begin
 select * into s from public.recovered_broker_source_reviews where id=p_source_review;
 if not found or p_id is null or actor is null or actor in(s.user_id,s.intake_actor) or not exists(select 1 from public.users where id=actor and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Independent approved source reviewer required';end if;
 r:=public.calculate_recovered_source_gross(p_source_review,p_crosswalk);h:=encode(sha256(convert_to(p_crosswalk::text,'UTF8')),'hex');
 select * into old from public.recovered_source_gross_reviews where id=p_id;
 if found then if old.source_review_id<>p_source_review or old.reviewer_actor<>actor or old.crosswalk_sha256<>h or old.gross_receipt is distinct from r then raise exception 'Conflicting source gross review';end if;
 else insert into public.recovered_source_gross_reviews(id,owner_id,reviewer_actor,source_review_id,crosswalk,crosswalk_sha256,gross_receipt) values(p_id,s.user_id,actor,p_source_review,p_crosswalk,h,r);end if;
 return jsonb_build_object('status','reviewed_not_activated','id',p_id,'crosswalk_sha256',h);
end;$$;
revoke all on function public.review_recovered_source_gross(uuid,uuid,jsonb) from public,anon,authenticated,service_role,finova_source_reviewer,finova_source_custodian;
grant execute on function public.review_recovered_source_gross(uuid,uuid,jsonb) to finova_source_reviewer;
create function public.activate_recovered_source_gross(p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j public.recovered_source_gross_reviews%rowtype;r jsonb;h text;old public.recovered_source_gross_activations%rowtype;f jsonb;
begin
 select * into j from public.recovered_source_gross_reviews where id=p_id and owner_id=auth.uid() for share;
 if not found or not exists(select 1 from public.users where id=auth.uid() and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owned reviewed source gross scope required';end if;
 f:=public.native_nontrade_financial_snapshot(j.owner_id);r:=public.calculate_recovered_source_gross(j.source_review_id,j.crosswalk);
 if r is distinct from j.gross_receipt or j.crosswalk_sha256 is distinct from encode(sha256(convert_to(j.crosswalk::text,'UTF8')),'hex') then raise exception 'Source-only gross scope changed';end if;
 h:=encode(sha256(convert_to(r::text,'UTF8')),'hex');select * into old from public.recovered_source_gross_activations where review_id=p_id;
 if found then if old.receipt_sha256<>h or old.owner_id<>j.owner_id then raise exception 'Source gross activation conflict';end if;else insert into public.recovered_source_gross_activations(review_id,owner_id,receipt_sha256) values(p_id,j.owner_id,h);end if;
 if f is distinct from public.native_nontrade_financial_snapshot(j.owner_id) then raise exception 'Source-only gross changed financial state';end if;return r;
end;$$;
revoke all on function public.activate_recovered_source_gross(uuid) from public,anon,authenticated,service_role;
grant execute on function public.activate_recovered_source_gross(uuid) to authenticated;
create function public.read_recovered_source_gross(p_portfolio uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare j record;r jsonb;
begin
 select d.*,a.receipt_sha256 into j from public.recovered_source_gross_reviews d join public.recovered_source_gross_activations a on a.review_id=d.id and a.owner_id=d.owner_id join public.recovered_broker_source_reviews s on s.id=d.source_review_id where d.owner_id=auth.uid() and s.portfolio_id=p_portfolio;
 if not found then return jsonb_build_object('status','not_reviewed');end if;
 begin r:=public.calculate_recovered_source_gross(j.source_review_id,j.crosswalk);if r is distinct from j.gross_receipt or j.receipt_sha256 is distinct from encode(sha256(convert_to(r::text,'UTF8')),'hex') then raise exception 'Stale recovered source gross';end if;return r;exception when others then return jsonb_build_object('status','stale_review_required');end;
end;$$;
revoke all on function public.read_recovered_source_gross(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_recovered_source_gross(uuid) to authenticated;


-- 058 recovered_corporate_snapshot_proof
-- Read-only proof of unchanged historical canonical split/ordinary lot corrections
-- against complete recovered source gross and owner-verified corporate disposition.
-- No correction, action application, cash post or lot update is introduced.
create function public.recovered_exact_wac(p_executions jsonb)
returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare e jsonb;z jsonb:='{"n":"0","d":"1"}';qty jsonb:=z;basis jsonb:=z;q jsonb;p jsonb;prev_seq int:=0;
begin
 for e in select value from jsonb_array_elements(p_executions) loop
  if (e->>'sequence')::int<=prev_seq or e->>'type' not in('buy','sell') then raise exception 'Complete exact source order required';end if;
  prev_seq:=(e->>'sequence')::int;q:=e->'quantity';p:=e->'price';
  if public.rbr_cmp(q,z)<=0 or public.rbr_cmp(p,z)<=0 then raise exception 'Positive exact source trade required';end if;
  if e->>'type'='buy' then qty:=public.rbr_op(qty,q,'+');basis:=public.rbr_op(basis,public.rbr_op(q,p,'*'),'+');
  else if public.rbr_cmp(q,qty)>0 then raise exception 'Source sale exceeds quantity';end if;
   basis:=public.rbr_op(basis,public.rbr_op(q,public.rbr_op(basis,qty,'/'),'*'),'-');qty:=public.rbr_op(qty,q,'-');
  end if;
 end loop;
 return jsonb_build_object('quantity',qty,'wac_basis',basis,'wac_average',case when public.rbr_cmp(qty,z)=0 then z else public.rbr_op(basis,qty,'/') end);
end;$$;
revoke all on function public.recovered_exact_wac(jsonb) from public,anon,authenticated,service_role;

create function public.read_recovered_corporate_snapshot_proof(p_portfolio uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid();g jsonb;s public.recovered_broker_source_reviews%rowtype;split_item jsonb;src public.exact_split_source_evidence%rowtype;c public.exact_split_ledger_corrections%rowtype;o public.exact_ordinary_lot_cache_repairs%rowtype;
 st jsonb;gr jsonb;w jsonb;corporate jsonb;r jsonb;rows jsonb:='[]';fifo_qty numeric;fifo_basis numeric;action_count int;split_count int:=0;ordinary_count int:=0;disp_count int:=0;avg_authoritative boolean;prior_wac jsonb;prior_basis jsonb;prior_average jsonb;
begin
 if uid is null then return jsonb_build_object('status','not_reviewed');end if;
 g:=public.read_recovered_source_gross(p_portfolio);
 if g->>'status' is distinct from 'verified_recovered_source_gross_only' then return jsonb_build_object('status','not_reviewed');end if;
 select * into s from public.recovered_broker_source_reviews where id=(g->>'source_review_id')::uuid and user_id=uid and portfolio_id=p_portfolio;
 if not found then return jsonb_build_object('status','not_reviewed');end if;
 for split_item in select value from jsonb_array_elements(s.manifest->'split_commits') loop
  select * into src from public.exact_split_source_evidence where id=(split_item->>'id')::uuid and user_id=uid and portfolio_id=p_portfolio and action=split_item->'action' and not exists(select 1 from public.exact_split_source_revocations v where v.commit_id=exact_split_source_evidence.id);
  if not found then raise exception 'Current exact source split authority required';end if;
  select * into c from public.exact_split_ledger_corrections where user_id=uid and portfolio_id=p_portfolio and source_commit_id=src.id and not exists(select 1 from public.exact_split_ledger_reversals v where v.correction_id=exact_split_ledger_corrections.id);
  if not found or c.symbol is distinct from src.symbol or c.account_id is distinct from s.account_id or c.exact_basis->>'corporate_action_reapplied' is distinct from 'false' then raise exception 'Active prior canonical split correction not established';end if;
  st:=public.split_ledger_state(uid,c.account_id,p_portfolio,c.symbol);
  if st->'rows' is distinct from c.after_state->'rows' or st->'lots' is distinct from c.after_state->'lots' or st->'actions' is distinct from c.after_state->'actions' or ((st->'holding'->>'quantity')::numeric,(st->'holding'->>'avg_cost')::numeric,(st->'holding'->>'realized_pnl')::numeric) is distinct from ((c.after_state->'holding'->>'quantity')::numeric,(c.after_state->'holding'->>'avg_cost')::numeric,(c.after_state->'holding'->>'realized_pnl')::numeric) then raise exception 'Canonical split correction snapshot stale';end if;
  select value into gr from jsonb_array_elements(g->'rows') where value->>'symbol'=src.symbol;
  if not found or gr->>'currency'<>'USD' then raise exception 'Complete independently reviewed gross source split row missing';end if;
  w:=public.recovered_exact_wac(gr->'executions');prior_average:=c.exact_basis->'wac_average';prior_basis:=c.exact_basis->'wac_basis';
  if public.rbr_cmp(w->'wac_average',public.rbr_rat((prior_average->>'numerator')::numeric,(prior_average->>'denominator')::numeric))<>0 or public.rbr_cmp(w->'wac_basis',public.rbr_rat((prior_basis->>'numerator')::numeric,(prior_basis->>'denominator')::numeric))<>0 or public.rbr_cmp(w->'quantity',gr->'quantity')<>0 then raise exception 'Exact split source WAC differs from canonical rational';end if;
  select coalesce(sum(quantity_remaining),0),coalesce(sum(quantity_remaining*cost_per_share),0) into fifo_qty,fifo_basis from public.investment_cost_lots where user_id=uid and portfolio_id=p_portfolio and symbol=c.symbol and book_currency='USD';
  if exists(select 1 from public.investment_cost_lots where user_id=uid and portfolio_id=p_portfolio and symbol=c.symbol and book_currency is distinct from 'USD') or public.rbr_cmp(gr->'quantity',public.rbr_decimal(fifo_qty::text))<>0 or public.rbr_cmp(gr->'basis',public.rbr_decimal(fifo_basis::text))<>0 or public.rbr_cmp(gr->'quantity',public.rbr_decimal(st->'holding'->>'quantity'))<>0 or public.rbr_cmp(gr->'gross',public.rbr_decimal(c.exact_basis->>'fifo_realized_exact_usd'))<>0 then raise exception 'Actual split lots/basis/quantity differs from independent source';end if;
  avg_authoritative:=(c.exact_basis->>'numeric_avg_cache_authoritative')::boolean;
  if avg_authoritative and public.rbr_cmp(w->'wac_average',public.rbr_decimal(st->'holding'->>'avg_cost'))<>0 then raise exception 'Authoritative exact finite WAC differs';end if;
  action_count:=coalesce(jsonb_array_length(nullif(st->'actions','null'::jsonb)),0);
  rows:=rows||jsonb_build_array(jsonb_build_object('symbol',c.symbol,'kind','prior_split_ledger_correction','source_commit_id',src.id,'correction_id',c.id,'action',src.action,'quantity',gr->'quantity','fifo_basis',gr->'basis','gross_fifo',gr->'gross','wac_basis',w->'wac_basis','wac_average',w->'wac_average','legacy_average_display',st->'holding'->>'avg_cost','numeric_average_authoritative',avg_authoritative,'source_trade_count',jsonb_array_length(gr->'executions'),'canonical_lot_count',jsonb_array_length(st->'lots'),'canonical_action_count',action_count,'canonical_snapshot_exact',true,'action_reapplied',false));split_count:=split_count+1;
 end loop;
 for o in select * from public.exact_ordinary_lot_cache_repairs k where user_id=uid and portfolio_id=p_portfolio and account_id=s.account_id and not exists(select 1 from public.exact_ordinary_lot_cache_reversals v where v.repair_id=k.id) order by symbol loop
  if not exists(select 1 from public.exact_execution_evidence_commits ec where ec.id=o.source_commit_id and ec.user_id=uid and ec.portfolio_id=p_portfolio and ec.symbol=o.symbol and not exists(select 1 from public.exact_execution_evidence_revocations v where v.commit_id=ec.id)) then raise exception 'Original ordinary source authority unavailable';end if;
  st:=public.split_ledger_state(uid,o.account_id,p_portfolio,o.symbol);
  if st->'rows' is distinct from o.after_state->'rows' or st->'lots' is distinct from o.after_state->'lots' or st->'actions' is distinct from o.after_state->'actions' or ((st->'holding'->>'quantity')::numeric,(st->'holding'->>'avg_cost')::numeric,(st->'holding'->>'realized_pnl')::numeric) is distinct from ((o.after_state->'holding'->>'quantity')::numeric,(o.after_state->'holding'->>'avg_cost')::numeric,(o.after_state->'holding'->>'realized_pnl')::numeric) then raise exception 'Ordinary lot correction snapshot stale';end if;
  select value into gr from jsonb_array_elements(g->'rows') where value->>'symbol'=o.symbol;
  if not found or gr->>'currency'<>'USD' then raise exception 'Ordinary source gross unavailable';end if;
  w:=public.recovered_exact_wac(gr->'executions');
  select coalesce(sum(quantity_remaining),0),coalesce(sum(quantity_remaining*cost_per_share),0) into fifo_qty,fifo_basis from public.investment_cost_lots where user_id=uid and portfolio_id=p_portfolio and symbol=o.symbol and book_currency='USD';
  if exists(select 1 from public.investment_cost_lots where user_id=uid and portfolio_id=p_portfolio and symbol=o.symbol and book_currency is distinct from 'USD') or public.rbr_cmp(gr->'basis',public.rbr_decimal(fifo_basis::text))<>0 or public.rbr_cmp(gr->'quantity',public.rbr_decimal(fifo_qty::text))<>0 or public.rbr_cmp(gr->'quantity',public.rbr_decimal(st->'holding'->>'quantity'))<>0 or public.rbr_cmp(gr->'gross',public.rbr_decimal(st->'holding'->>'realized_pnl'))<>0 or public.rbr_cmp(w->'wac_average',public.rbr_decimal(st->'holding'->>'avg_cost'))<>0 then raise exception 'Ordinary canonical lots, holding or WAC differ from independent source';end if;
  rows:=rows||jsonb_build_array(jsonb_build_object('symbol',o.symbol,'kind','prior_ordinary_lot_correction','source_commit_id',o.source_commit_id,'correction_id',o.id,'quantity',gr->'quantity','fifo_basis',gr->'basis','gross_fifo',gr->'gross','wac_basis',w->'wac_basis','wac_average',w->'wac_average','legacy_average_display',st->'holding'->>'avg_cost','numeric_average_authoritative',true,'source_trade_count',jsonb_array_length(gr->'executions'),'canonical_lot_count',jsonb_array_length(st->'lots'),'canonical_action_count',coalesce(jsonb_array_length(nullif(st->'actions','null'::jsonb)),0),'canonical_snapshot_exact',true,'action_reapplied',false));ordinary_count:=ordinary_count+1;
 end loop;
 corporate:=public.read_exact_corporate_reversal_dispositions();
 for r in select value from jsonb_array_elements(corporate) where value->>'portfolio_id'=p_portfolio::text loop
  if r->>'status'<>'verified_canonical_economic_disposition' or r->>'final_quantity'<>'0' or r->>'cash_posted'<>'false' or r->>'raw_reversal_quantity'<>'not_quoted' then raise exception 'Exact corporate source disposition stale';end if;
  select value into gr from jsonb_array_elements(g->'rows') where value->>'symbol'=r->>'symbol';
  if not found or public.rbr_cmp(gr->'quantity',public.rbr_rat(0))<>0 or public.rbr_cmp(gr->'basis',public.rbr_rat(0))<>0 or public.rbr_cmp(gr->'gross',public.rbr_decimal(r->>'gross_realized_usd'))<>0 then raise exception 'Independent corporate gross result differs';end if;
  rows:=rows||jsonb_build_array(jsonb_build_object('symbol',r->>'symbol','kind','verified_source_only_corporate_disposition','action',r->'action','quantity',gr->'quantity','fifo_basis',gr->'basis','gross_fifo',gr->'gross','derived_disposition_quantity',r->>'derived_post_split_quantity','raw_reversal_quantity','not_quoted','source_trade_count',r->'raw_trade_count','canonical_snapshot_exact',false,'action_reapplied',false));disp_count:=disp_count+1;
 end loop;
 if split_count<>jsonb_array_length(s.manifest->'split_commits') or disp_count<>1 or ordinary_count=0 then raise exception 'Complete independently recovered corporate and prior lot proof scope not established';end if;
 return jsonb_build_object('status','verified_current_corporate_source_and_prior_lot_proof','portfolio_id',p_portfolio,'rows',rows,'split_count',split_count,'ordinary_count',ordinary_count,'source_disposition_count',disp_count,'ledger_mutated',false,'action_reapplied',false,'net_realized','unavailable','roi','unavailable');
exception when others then return jsonb_build_object('status','stale_or_incomplete_review_required');end;$$;
revoke all on function public.read_recovered_corporate_snapshot_proof(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_recovered_corporate_snapshot_proof(uuid) to authenticated;


-- 059 recovered_cross_scope_refund_authority
-- TEST ONLY: distinct native shared/SAR or private explicitly settled FX refund authority.
-- Raw documents stay outside Finova. Two trusted roles independently attest original-byte SHA manifests.
-- This grants only scoped read-only original-period allocation authority, never cash, mirror or raw book mutation.
create table public.cross_refund_reviews(id uuid primary key,source_owner uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,projection jsonb not null,digest text not null,created_at timestamptz not null default clock_timestamp(),check(source_owner<>intake_actor));
create table public.cross_refund_confirmations(id uuid primary key references public.cross_refund_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.cross_refund_approvals(review_id uuid not null references public.cross_refund_reviews(id),actor uuid not null references auth.users(id),digest text not null,approved_at timestamptz not null default clock_timestamp(),primary key(review_id,actor));
create table public.cross_refund_withdrawals(review_id uuid not null,actor uuid not null references auth.users(id),withdrawn_at timestamptz not null default clock_timestamp(),reason text not null check(length(trim(reason)) between 1 and 200),primary key(review_id,actor));
alter table public.cross_refund_withdrawals add foreign key(review_id,actor) references public.cross_refund_approvals(review_id,actor);
create table public.cross_refund_authorities(id uuid primary key references public.cross_refund_reviews(id),source_owner uuid not null references auth.users(id),purchase_id uuid not null references public.transactions(id),receipt_id uuid not null unique references public.transactions(id),receipt_doc_sha text not null,receipt_ordinal text not null,receipt_source_sha text not null,receipt_settlement_ref text,digest text not null,authorized_at timestamptz not null default clock_timestamp(),unique(source_owner,receipt_doc_sha,receipt_ordinal),unique(source_owner,receipt_source_sha),unique(source_owner,receipt_settlement_ref));
do $$declare t text;begin foreach t in array array['cross_refund_reviews','cross_refund_confirmations','cross_refund_approvals','cross_refund_withdrawals','cross_refund_authorities'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_cross_refund before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.cross_refund_user(u uuid) returns boolean language sql stable security definer set search_path='' as $$select u is not null and exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role)) in('admin','restricted'))$$;
create function public.cross_refund_minor(s text) returns bigint language plpgsql immutable set search_path='' as $$begin if coalesce(s,'')!~'^(0|[1-9][0-9]{0,14})$' then raise exception 'Exact integer native minor units required';end if;return s::bigint;end$$;
create function public.cross_refund_hash(v jsonb) returns text language sql immutable set search_path='' as $$select encode(sha256(convert_to(v::text,'UTF8')),'hex')$$;
create function public.cross_refund_manifest(p jsonb,p_hashes text[]) returns void language plpgsql immutable set search_path='' as $$declare a text[];begin if jsonb_typeof(p->'documents') is distinct from 'array' or jsonb_array_length(p->'documents') not between 2 and 12 then raise exception 'Original source and independent relationship proof hashes required';end if;select array_agg(x order by x) into a from jsonb_array_elements_text(p->'documents') x;if exists(select 1 from unnest(a) x where x!~'^[a-f0-9]{64}$') or cardinality(a)<>(select count(distinct x) from unnest(a)x) or a is distinct from (select array_agg(x order by x) from unnest(p_hashes)x) then raise exception 'Independently computed document manifest mismatch';end if;end$$;
create function public.cross_refund_native_allocations(t public.transactions,cur text) returns jsonb language plpgsql immutable set search_path='' as $$declare j jsonb;x jsonb;k text;n numeric;total numeric:=0;out jsonb:='{}';begin
 if coalesce(t.note,'') like '%__FINOVA_SPLITS__%' then if length(t.note)-length(replace(t.note,'__FINOVA_SPLITS__',''))<>length('__FINOVA_SPLITS__') then raise exception 'Ambiguous original split';end if;j:=trim(split_part(t.note,'__FINOVA_SPLITS__',2))::jsonb;if jsonb_typeof(j->'lines') is distinct from 'array' or jsonb_array_length(j->'lines')=0 then raise exception 'Original split missing';end if;for x in select value from jsonb_array_elements(j->'lines') loop k:=trim(coalesce(x->>'category',''));n:=(x->>'amount')::numeric*100;if k='' or n<=0 or n<>trunc(n) or coalesce(x->>'currency',cur)<>cur then raise exception 'Exact original native split required';end if;total:=total+n;out:=out||jsonb_build_object(k,(coalesce((out->>k)::numeric,0)+n)::bigint::text);end loop;
 else k:=trim(coalesce(t."budgetCategory",t.budget_category,t.category,''));if k='' then raise exception 'Original category unresolved';end if;total:=-t.amount*100;out:=jsonb_build_object(k,total::bigint::text);end if;
 if total<=0 or total<>trunc(total) or total<>-t.amount*100 then raise exception 'Original native allocation does not balance';end if;return out;end$$;
create function public.cross_refund_project(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare ta public.transactions%rowtype;tb public.transactions%rowtype;aa public.accounts%rowtype;ab public.accounts%rowtype;mode text:=p->>'mode';pn bigint;rn bigint;ps bigint;rs bigint;native jsonb;sar jsonb;refund jsonb;docs text[];x record;owners uuid[]:=array[u];m record;mi bigint;mr bigint:=0;mg bigint:=0;gross bigint:=0;reduction bigint:=0;mirror jsonb:='[]';scope jsonb:='[]';shares jsonb;acctshares jsonb;mirror_count int:=0;owner_id uuid;settlement jsonb;fingerprint jsonb;mirror_by_category jsonb:='{}';mirror_gross_by_category jsonb:='{}';category_key text;setting_bad boolean:=false;
begin
 if not public.cross_refund_user(u) or jsonb_typeof(p) is distinct from 'object' or exists(select 1 from jsonb_object_keys(p) k where k not in('mode','policy','purchase_id','receipt_id','purchase_native_minor','receipt_native_minor','purchase_settled_sar_minor','receipt_settled_sar_minor','purchase_document_sha','purchase_ordinal','purchase_source_sha','receipt_document_sha','receipt_ordinal','receipt_source_sha','relationship_document_sha','documents','purchase_settlement','receipt_settlement','purchase_budget_allocations_sar','refund_allocations_sar','mirror_allocations')) or coalesce(mode,'') not in('shared_native_sar','private_settled_fx') or p->>'policy' is distinct from 'original_purchase_cycle_28' then raise exception 'Exact original cycle scope required';end if;
 select array_agg(v) into docs from jsonb_array_elements_text(p->'documents') v;
 if coalesce(p->>'purchase_document_sha','') !~ '^[a-f0-9]{64}$' or coalesce(p->>'receipt_document_sha','') !~ '^[a-f0-9]{64}$' or coalesce(p->>'purchase_source_sha','') !~ '^[a-f0-9]{64}$' or coalesce(p->>'receipt_source_sha','') !~ '^[a-f0-9]{64}$' or coalesce(p->>'relationship_document_sha','') !~ '^[a-f0-9]{64}$' or not (p->>'purchase_document_sha')=any(docs) or not (p->>'receipt_document_sha')=any(docs) or not (p->>'relationship_document_sha')=any(docs) or p->>'relationship_document_sha' in(p->>'purchase_document_sha',p->>'receipt_document_sha') or p->>'purchase_source_sha'=p->>'receipt_source_sha' or coalesce(length(p->>'purchase_ordinal'),0) not between 1 and 80 or coalesce(length(p->>'receipt_ordinal'),0) not between 1 and 80 or (p->>'purchase_document_sha'=p->>'receipt_document_sha' and p->>'purchase_ordinal'=p->>'receipt_ordinal') then raise exception 'Distinct original source and relationship evidence required';end if;
 select * into ta from public.transactions where user_id=u and id=(p->>'purchase_id')::uuid;select * into tb from public.transactions where user_id=u and id=(p->>'receipt_id')::uuid;
 if ta.id is null or tb.id is null or ta.id=tb.id or ta.status is distinct from 'Approved' or tb.status is distinct from 'Approved' or ta.type is distinct from 'expense' or tb.type is distinct from 'income' or ta.amount>=0 or tb.amount<=0 or ta.date>tb.date then raise exception 'Exact approved owner purchase and actual receipt required';end if;
 select * into aa from public.accounts where user_id=u and id=ta."accountId";select * into ab from public.accounts where user_id=u and id=tb."accountId";
 if aa.id is null or ab.id is null or coalesce(aa.currency,'') not in('SAR','USD') or coalesce(ab.currency,'') not in('SAR','USD') or lower(trim(coalesce(to_jsonb(aa)->>'owner',''))) not in('','null','undefined') or lower(trim(coalesce(to_jsonb(ab)->>'owner',''))) not in('','null','undefined') or aa.type not in('Checking','Savings','Cash','Credit') or ab.type not in('Checking','Savings','Cash','Credit') then raise exception 'Owned native cash or credit account required';end if;
 if ta."transferGroupId" is not null or ta.transfer_group_id is not null or tb."transferGroupId" is not null or tb.transfer_group_id is not null or ta.reconciliation_adjustment_id is not null or tb.reconciliation_adjustment_id is not null or ta.historical_transfer_restoration_id is not null or tb.historical_transfer_restoration_id is not null or ta.historical_false_transfer_reclassification_id is not null or tb.historical_false_transfer_reclassification_id is not null or coalesce(ta.note,'') ilike '%installment%' or coalesce(tb.note,'') ilike '%installment%' or coalesce(tb.note,'') like '%__FINOVA_SPLITS__%' or public.exception_economic_reserved(ta.category) or public.exception_economic_reserved(tb.category) or public.original_refund_category(tb.category) or lower(trim(ta.category)) in('transfer','transfers','third-party outlay','third-party reimbursement') or lower(trim(tb.category)) in('transfer','transfers','third-party outlay','third-party reimbursement') then raise exception 'Special economic lifecycle required';end if;
 -- Already admitted exceptional source facts may be reused for a read projection only when they assert the exact same transaction and occurrence; never attach an existing source event to another book row.
 if exists(select 1 from public.exceptional_movement_evidence e where e.user_id=u and not exists(select 1 from public.exceptional_movement_evidence_voids z where z.id=e.id) and ((e.transaction_id=ta.id or e.source_hash=p->>'purchase_source_sha' or (e.document_sha=p->>'purchase_document_sha' and e.ordinal=p->>'purchase_ordinal')) and (e.transaction_id is distinct from ta.id or e.kind<>'outlay' or e.source_hash is distinct from p->>'purchase_source_sha' or e.document_sha is distinct from p->>'purchase_document_sha' or e.ordinal is distinct from p->>'purchase_ordinal') or (e.transaction_id=tb.id or e.source_hash=p->>'receipt_source_sha' or (e.document_sha=p->>'receipt_document_sha' and e.ordinal=p->>'receipt_ordinal')) and (e.transaction_id is distinct from tb.id or e.kind<>'return' or e.source_hash is distinct from p->>'receipt_source_sha' or e.document_sha is distinct from p->>'receipt_document_sha' or e.ordinal is distinct from p->>'receipt_ordinal'))) then raise exception 'Conflicting already admitted source occurrence';end if;
 if exists(select 1 from public.original_refund_commits where purchase_id=ta.id or receipt_id=tb.id) or exists(select 1 from public.exception_economic_members where transaction_id in(ta.id,tb.id)) or exists(select 1 from public.rewards_tx_links where financial_tx_id in(ta.id::text,tb.id::text)) or exists(select 1 from public.third_party_reimbursement_claims c where to_jsonb(c)->>'transaction_id' in(ta.id::text,tb.id::text)) then raise exception 'Conflicting refund, rewards or exceptional recognition';end if;
 pn:=public.cross_refund_minor(p->>'purchase_native_minor');rn:=public.cross_refund_minor(p->>'receipt_native_minor');ps:=public.cross_refund_minor(p->>'purchase_settled_sar_minor');rs:=public.cross_refund_minor(p->>'receipt_settled_sar_minor');
 if pn<=0 or rn<=0 or ps<=0 or rs<=0 or pn<>-ta.amount*100 or rn<>tb.amount*100 or rs>ps or (aa.currency=ab.currency and rn>pn) or (aa.currency='SAR' and ps<>pn) or (ab.currency='SAR' and rs<>rn) then raise exception 'Native booked or exact settlement amount mismatch';end if;
 if mode='shared_native_sar' and (aa.currency<>'SAR' or ab.currency<>'SAR' or p->'purchase_settlement' is distinct from 'null'::jsonb or p->'receipt_settlement' is distinct from 'null'::jsonb) then raise exception 'Combined shared and FX is held';end if;
 if mode='private_settled_fx' then
   if aa.currency='SAR' and ab.currency='SAR' then raise exception 'Foreign native settlement required';end if;
   for x in select * from (values(aa.currency,p->'purchase_settlement',pn,ps,ta.date),(ab.currency,p->'receipt_settlement',rn,rs,tb.date)) v(cur,fact,native_n,sar_n,dt) loop
     settlement:=x.fact;if x.cur='SAR' then if settlement is distinct from 'null'::jsonb then raise exception 'SAR side needs no invented FX';end if;continue;end if;
     if jsonb_typeof(settlement) is distinct from 'object' or exists(select 1 from jsonb_object_keys(settlement) k where k not in('document_sha','reference_sha','native_currency','native_minor','settled_sar_minor','settlement_date','basis')) or coalesce(settlement->>'document_sha','')!~'^[a-f0-9]{64}$' or not (settlement->>'document_sha')=any(docs) or coalesce(settlement->>'reference_sha','')!~'^[a-f0-9]{64}$' or settlement->>'basis' is distinct from 'issuer_settled_sar_not_display_fx' or settlement->>'native_currency' is distinct from x.cur or public.cross_refund_minor(settlement->>'native_minor')<>x.native_n or public.cross_refund_minor(settlement->>'settled_sar_minor')<>x.sar_n or (settlement->>'settlement_date')::date is distinct from x.dt then raise exception 'Documented actual issuer settled SAR required, never inferred FX';end if;
   end loop;
   if aa.currency<>'SAR' and ab.currency<>'SAR' and (p->'purchase_settlement'->>'reference_sha')=(p->'receipt_settlement'->>'reference_sha') then raise exception 'Distinct actual issuer settlement occurrence required';end if;
 end if;
 native:=public.cross_refund_native_allocations(ta,aa.currency);sar:=p->'purchase_budget_allocations_sar';refund:=p->'refund_allocations_sar';
 if jsonb_typeof(sar) is distinct from 'object' or jsonb_typeof(refund) is distinct from 'object' then raise exception 'Explicit original settled category allocation required';end if;
 if aa.currency='SAR' and native is distinct from sar then raise exception 'Native SAR split cannot change';end if;
 if exists(select 1 from jsonb_object_keys(native) k where not sar?k) or exists(select 1 from jsonb_object_keys(sar) k where not native?k) then raise exception 'Settled category split differs from original category identities';end if;
 for x in select key,value from jsonb_each_text(sar) loop mi:=public.cross_refund_minor(x.value);if mi<=0 then raise exception 'Positive exact settled original split required';end if;gross:=gross+mi;end loop;
 for x in select key,value from jsonb_each_text(refund) loop mi:=public.cross_refund_minor(x.value);if not sar?x.key or mi<=0 or mi>public.cross_refund_minor(sar->>x.key) then raise exception 'Refund exceeds original allocation';end if;reduction:=reduction+mi;scope:=scope||jsonb_build_array(jsonb_build_object('owner',u,'category',x.key,'minor',mi::text,'basis','source_owner_original_category'));end loop;
 if gross<>ps or reduction<>rs then raise exception 'Settled original and refund categories must balance exact source';end if;
 select coalesce(jsonb_agg(to_jsonb(z) order by to_jsonb(z)::text),'[]') into acctshares from public.account_shares z where z.account_id in(aa.id,ab.id);
 select coalesce(jsonb_agg(to_jsonb(z) order by to_jsonb(z)::text),'[]') into shares from public.budget_shares z where (z.owner_user_id=u or z.shared_with_user_id=u) and (z.category is null or lower(trim(z.category))='all' or lower(trim(z.category)) in(select lower(k) from jsonb_object_keys(sar) k));
 if jsonb_typeof(p->'mirror_allocations') is distinct from 'object' then raise exception 'Explicit mirror allocation map required';end if;
 if exists(select 1 from public.budget_shared_transactions where source_transaction_id=tb.id) then raise exception 'Receipt has an unexpected shared expense mirror';end if;
 for m in select * from public.budget_shared_transactions where source_transaction_id=ta.id order by id loop
   if m.status is distinct from 'Approved' or m.contributor_user_id is distinct from u or m.owner_user_id=u or not public.cross_refund_user(m.owner_user_id) or m.transaction_date is distinct from ta.date or m.description is distinct from ta.description or m.amount<=0 or m.amount*100<>trunc(m.amount*100) or not exists(select 1 from public.budget_shares z where z.owner_user_id=m.owner_user_id and z.shared_with_user_id=u and (z.category is null or lower(trim(z.category)) in('all',lower(trim(m.budget_category))))) or not (p->'mirror_allocations')?m.id::text then raise exception 'Current exact shared mirror and per-owner authorization required';end if;
   select k into category_key from jsonb_object_keys(sar) k where lower(trim(k))=lower(trim(m.budget_category));if category_key is null or (select count(*) from jsonb_object_keys(sar) k where lower(trim(k))=lower(trim(m.budget_category)))<>1 then raise exception 'Shared mirror category must match an exact original category';end if;
   mi:=public.cross_refund_minor(p->'mirror_allocations'->>m.id::text);if mi>m.amount*100 or coalesce((mirror_by_category->>category_key)::numeric,0)+mi>coalesce((refund->>category_key)::numeric,0) or coalesce((mirror_gross_by_category->>category_key)::numeric,0)+m.amount*100>(sar->>category_key)::numeric then raise exception 'Refund or gross shared mirrors exceed exact original category';end if;
   mirror_by_category:=mirror_by_category||jsonb_build_object(category_key,(coalesce((mirror_by_category->>category_key)::numeric,0)+mi)::text);mirror_gross_by_category:=mirror_gross_by_category||jsonb_build_object(category_key,(coalesce((mirror_gross_by_category->>category_key)::numeric,0)+m.amount*100)::text);mirror_count:=mirror_count+1;mr:=mr+mi;mg:=mg+(m.amount*100)::bigint;owners:=array_append(owners,m.owner_user_id);mirror:=mirror||jsonb_build_array(jsonb_build_object('id',m.id,'hash',public.cross_refund_hash(to_jsonb(m)),'owner',m.owner_user_id,'category',m.budget_category,'gross_minor',(m.amount*100)::bigint::text,'minor',mi::text));scope:=scope||jsonb_build_array(jsonb_build_object('owner',m.owner_user_id,'category',m.budget_category,'minor',mi::text,'basis','shared_owner_mirror'));
 end loop;
 if mirror_count<>(select count(*) from jsonb_object_keys(p->'mirror_allocations')) or mr>rs or mg>ps then raise exception 'Shared original or refund allocations exceed source';end if;
 if mode='shared_native_sar' and mirror_count=0 then raise exception 'Exact active shared mirror required';end if;
 if mode='private_settled_fx' and (mirror_count<>0 or jsonb_array_length(shares)<>0 or jsonb_array_length(acctshares)<>0) then raise exception 'Combined shared and FX remains held';end if;
 select array_agg(distinct o order by o) into owners from unnest(owners)o;
 foreach owner_id in array owners loop if to_regclass('public.settings') is not null then execute 'select exists(select 1 from public.settings s where s.user_id=$1 and coalesce(to_jsonb(s)->>''month_start_day'',to_jsonb(s)->>''monthStartDay'',''28'')<>''28'')' into setting_bad using owner_id;if setting_bad then raise exception 'Affected owner uses a different financial cycle; allocation held';end if;end if;if exists(select 1 from public.period_locks where user_id=owner_id and year_month in(public.original_refund_cycle(tb.date),to_char(tb.date,'YYYY-MM'),public.original_refund_cycle(timezone('Asia/Riyadh',now())::date))) then raise exception 'Affected owner receipt/current scope locked';end if;end loop;
 fingerprint:=jsonb_build_object('purchase_hash',public.cross_refund_hash(to_jsonb(ta)),'receipt_hash',public.cross_refund_hash(to_jsonb(tb)),'purchase_account',jsonb_build_array(aa.id,aa.user_id,aa.currency,aa.type,to_jsonb(aa)->>'owner'),'receipt_account',jsonb_build_array(ab.id,ab.user_id,ab.currency,ab.type,to_jsonb(ab)->>'owner'),'account_shares_hash',public.cross_refund_hash(acctshares),'budget_shares_hash',public.cross_refund_hash(shares),'mirror',mirror,'period_locks_hash',public.cross_refund_hash((select coalesce(jsonb_agg(to_jsonb(z) order by to_jsonb(z)::text),'[]') from public.period_locks z where z.user_id=any(owners) and z.year_month in(public.original_refund_cycle(ta.date),to_char(ta.date,'YYYY-MM')))));
 return jsonb_build_object('mode',mode,'purchase_id',ta.id,'receipt_id',tb.id,'purchase_date',ta.date,'receipt_date',tb.date,'purchase_cycle',public.original_refund_cycle(ta.date),'receipt_cycle',public.original_refund_cycle(tb.date),'purchase_currency',aa.currency,'receipt_currency',ab.currency,'purchase_native_minor',pn::text,'receipt_native_minor',rn::text,'purchase_settled_sar_minor',ps::text,'receipt_settled_sar_minor',rs::text,'purchase_basis_sar',sar,'refund_allocations_sar',refund,'required_owners',to_jsonb(owners),'scope_allocations',scope,'fingerprint',fingerprint,'no_cash_posting',true,'no_mirror_mutation',true,'read_projection_only',true);
end$$;
create function public.cross_refund_retain(p_id uuid,p_owner uuid,p_plan jsonb,p_hashes text[]) returns text language plpgsql security definer set search_path='' as $$declare v jsonb;d text;a uuid:=auth.uid();begin
 if a is null or a=p_owner then raise exception 'Independent source custodian required';end if;perform public.cross_refund_manifest(p_plan,p_hashes);v:=public.cross_refund_project(p_owner,p_plan);if v->'required_owners' ? a::text then raise exception 'Custodian cannot be an affected owner';end if;d:=public.cross_refund_hash(jsonb_build_array(p_plan,v));insert into public.cross_refund_reviews(id,source_owner,intake_actor,plan,projection,digest) values(p_id,p_owner,a,p_plan,v,d) on conflict(id) do nothing;if not exists(select 1 from public.cross_refund_reviews where id=p_id and source_owner=p_owner and intake_actor=a and digest=d) then raise exception 'Review identity collision';end if;return d;end$$;
create function public.cross_refund_confirm(p_id uuid,p_digest text,p_hashes text[]) returns void language plpgsql security definer set search_path='' as $$declare r public.cross_refund_reviews%rowtype;a uuid:=auth.uid();begin select * into r from public.cross_refund_reviews where id=p_id;if r.id is null or a is null or a=r.intake_actor or r.projection->'required_owners'?a::text or r.digest is distinct from p_digest then raise exception 'Independent source reviewer required';end if;perform public.cross_refund_manifest(r.plan,p_hashes);if public.cross_refund_project(r.source_owner,r.plan) is distinct from r.projection then raise exception 'Source preimage stale';end if;insert into public.cross_refund_confirmations values(r.id,a,r.digest) on conflict(id) do nothing;if not exists(select 1 from public.cross_refund_confirmations where id=r.id and reviewer_actor=a and digest=r.digest) then raise exception 'Reviewer identity collision';end if;end$$;
create function public.approve_my_cross_refund(p_id uuid,p_digest text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare r public.cross_refund_reviews%rowtype;u uuid:=auth.uid();begin select * into r from public.cross_refund_reviews where id=p_id;if not public.cross_refund_user(u) or p_confirm is distinct from true or r.id is null or not (r.projection->'required_owners'?u::text) or r.digest is distinct from p_digest or not exists(select 1 from public.cross_refund_confirmations where id=r.id and digest=r.digest) then raise exception 'Explicit authenticated affected-owner approval required';end if;perform pg_advisory_xact_lock(hashtextextended('cross-refund:'||(r.projection->>'purchase_id'),0));if exists(select 1 from public.cross_refund_withdrawals where review_id=r.id) or public.cross_refund_project(r.source_owner,r.plan) is distinct from r.projection then raise exception 'Review withdrawn or source preimage stale';end if;insert into public.cross_refund_approvals(review_id,actor,digest) values(r.id,u,r.digest) on conflict(review_id,actor) do nothing;return jsonb_build_object('status','approved_by_current_actor','financial_posting',false);end$$;
create function public.authorize_my_cross_refund(p_id uuid,p_digest text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare r public.cross_refund_reviews%rowtype;u uuid:=auth.uid();x record;y record;prior numeric;v jsonb;begin select * into r from public.cross_refund_reviews where id=p_id;
 if not public.cross_refund_user(u) or p_confirm is distinct from true or r.id is null or r.source_owner<>u or r.digest is distinct from p_digest or not exists(select 1 from public.cross_refund_confirmations where id=r.id and digest=r.digest) then raise exception 'Explicit source owner authorization required';end if;
 perform pg_advisory_xact_lock(hashtextextended('cross-refund:'||(r.projection->>'purchase_id'),0));if exists(select 1 from public.cross_refund_withdrawals where review_id=r.id) or public.cross_refund_project(r.source_owner,r.plan) is distinct from r.projection then raise exception 'Review withdrawn or source preimage stale';end if;
 if exists(select 1 from jsonb_array_elements_text(r.projection->'required_owners') a where not public.cross_refund_user(a::uuid) or not exists(select 1 from public.cross_refund_approvals z where z.review_id=r.id and z.actor=a::uuid and z.digest=r.digest)) then raise exception 'Every affected owner must explicitly approve the unchanged scope';end if;
 if exists(select 1 from public.cross_refund_authorities where id=r.id and digest=r.digest) then return jsonb_build_object('status','already_authorized_projection_only','financial_posting',false);end if;
 for x in select key,value from jsonb_each_text(r.projection->'refund_allocations_sar') loop
  select coalesce(sum((q.projection->'refund_allocations_sar'->>x.key)::numeric),0) into prior from public.cross_refund_authorities a join public.cross_refund_reviews q on q.id=a.id where a.purchase_id=(r.projection->>'purchase_id')::uuid and not exists(select 1 from public.cross_refund_withdrawals w where w.review_id=a.id);
  if prior+x.value::numeric>(r.projection->'purchase_basis_sar'->>x.key)::numeric then raise exception 'Cumulative authorized refund exceeds original category';end if;
 end loop;
 for y in select value from jsonb_array_elements(r.projection->'fingerprint'->'mirror') loop
  select coalesce(sum((j->>'minor')::numeric),0) into prior from public.cross_refund_authorities a join public.cross_refund_reviews q on q.id=a.id cross join lateral jsonb_array_elements(q.projection->'fingerprint'->'mirror') j where a.purchase_id=(r.projection->>'purchase_id')::uuid and j->>'id'=y.value->>'id' and not exists(select 1 from public.cross_refund_withdrawals w where w.review_id=a.id);
  if prior+(y.value->>'minor')::numeric>(y.value->>'gross_minor')::numeric then raise exception 'Cumulative authorized refund exceeds actual shared mirror';end if;
 end loop;
 -- Same purchase across prior review may not use a different original settled amount, mode or source document basis.
 if exists(select 1 from public.cross_refund_authorities a join public.cross_refund_reviews q on q.id=a.id where a.purchase_id=(r.projection->>'purchase_id')::uuid and (q.projection->'purchase_basis_sar' is distinct from r.projection->'purchase_basis_sar' or q.projection->>'mode' is distinct from r.projection->>'mode' or q.plan->>'purchase_source_sha' is distinct from r.plan->>'purchase_source_sha' or q.plan->>'purchase_document_sha' is distinct from r.plan->>'purchase_document_sha' or q.plan->>'purchase_ordinal' is distinct from r.plan->>'purchase_ordinal')) then raise exception 'Original purchase authority basis changed';end if;
 insert into public.cross_refund_authorities(id,source_owner,purchase_id,receipt_id,receipt_doc_sha,receipt_ordinal,receipt_source_sha,receipt_settlement_ref,digest) values(r.id,u,(r.projection->>'purchase_id')::uuid,(r.projection->>'receipt_id')::uuid,r.plan->>'receipt_document_sha',r.plan->>'receipt_ordinal',r.plan->>'receipt_source_sha',r.plan->'receipt_settlement'->>'reference_sha',r.digest);
 return jsonb_build_object('status','authorized_projection_only','financial_posting',false,'mirror_mutation',false,'global_budget_application',false);
end$$;
create function public.withdraw_my_cross_refund(p_id uuid,p_reason text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.cross_refund_reviews%rowtype;begin select * into r from public.cross_refund_reviews where id=p_id;if not public.cross_refund_user(u) or p_confirm is distinct from true or not exists(select 1 from public.cross_refund_approvals where review_id=p_id and actor=u) or coalesce(length(trim(p_reason)),0) not between 1 and 200 then raise exception 'Authenticated participant withdrawal required';end if;perform pg_advisory_xact_lock(hashtextextended('cross-refund:'||(r.projection->>'purchase_id'),0));insert into public.cross_refund_withdrawals(review_id,actor,reason) values(p_id,u,trim(p_reason)) on conflict(review_id,actor) do nothing;return jsonb_build_object('status','withdrawn','financial_posting',false);end$$;
create function public.read_my_cross_refund_authority() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;status text;scopes jsonb;out jsonb:='[]';stale boolean;approval_count int;required_count int;self_approved boolean;sealed boolean;begin if not public.cross_refund_user(u) then return out;end if;
 for r in select q.* from public.cross_refund_reviews q join public.cross_refund_confirmations c on c.id=q.id and c.digest=q.digest where q.projection->'required_owners'?u::text order by q.created_at,q.id loop
   stale:=false;begin stale:=public.cross_refund_project(r.source_owner,r.plan) is distinct from r.projection;exception when others then stale:=true;end;
   select count(*) into approval_count from public.cross_refund_approvals a where a.review_id=r.id and a.digest=r.digest;required_count:=jsonb_array_length(r.projection->'required_owners');self_approved:=exists(select 1 from public.cross_refund_approvals a where a.review_id=r.id and a.actor=u);sealed:=exists(select 1 from public.cross_refund_authorities a where a.id=r.id and a.digest=r.digest);
   status:=case when exists(select 1 from public.cross_refund_withdrawals w where w.review_id=r.id) then 'withdrawn' when stale or exists(select 1 from jsonb_array_elements_text(r.projection->'required_owners') a where not public.cross_refund_user(a::uuid)) then 'stale' when sealed then 'authorized_projection_only' when approval_count=required_count then 'ready_for_source_owner_authorization' else 'requires_affected_owner_approval' end;
   select coalesce(jsonb_agg(x-'owner'),'[]') into scopes from jsonb_array_elements(r.projection->'scope_allocations') x where x->>'owner'=u::text;
   out:=out||jsonb_build_array(jsonb_build_object('review_id',r.id,'digest',r.digest,'mode',r.projection->>'mode','status',status,'your_role',case when r.source_owner=u then 'source_owner' else 'shared_budget_owner' end,'you_approved',self_approved,'approvals_received',approval_count,'approvals_required',required_count,'purchase_cycle',r.projection->>'purchase_cycle','purchase_date',r.projection->>'purchase_date','receipt_date',case when r.source_owner=u then r.projection->>'receipt_date' else null end,'your_allocations',case when status in('stale','withdrawn') then '[]'::jsonb else scopes end,'settlement_basis',case when r.source_owner=u and status not in('stale','withdrawn') then jsonb_build_object('purchase_currency',r.projection->>'purchase_currency','receipt_currency',r.projection->>'receipt_currency','purchase_native_minor',r.projection->>'purchase_native_minor','receipt_native_minor',r.projection->>'receipt_native_minor','purchase_settled_sar_minor',r.projection->>'purchase_settled_sar_minor','receipt_settled_sar_minor',r.projection->>'receipt_settled_sar_minor') else null end,'financial_posting',false,'mirror_mutation',false,'global_budget_application',false));
 end loop;return out;end$$;
-- Affected-consumer guard returns only the current participant's categories, never source detail or other owners.
create function public.read_my_cross_refund_hold() returns jsonb language sql stable security definer set search_path='' as $$with scoped as (select distinct x->>'category' category from public.cross_refund_reviews r join public.cross_refund_confirmations c on c.id=r.id and c.digest=r.digest cross join lateral jsonb_array_elements(r.projection->'scope_allocations') x where public.cross_refund_user(auth.uid()) and x->>'owner'=auth.uid()::text and (x->>'minor')::numeric>0 and not exists(select 1 from public.cross_refund_withdrawals w where w.review_id=r.id)) select jsonb_build_object('held',count(*)>0,'categories',coalesce(jsonb_agg(category order by category),'[]')) from scoped$$;
revoke all on function public.read_my_cross_refund_hold() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_cross_refund_hold() to authenticated;
-- The authority only grants a read projection. Keep original private economic write route and shared mirror unchanged.
-- Prevent later competing refund attribution over an authorized receipt without explicit withdrawal.
create function public.guard_cross_refund_competing_original() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.cross_refund_authorities a where (a.purchase_id=new.purchase_id or a.receipt_id=new.receipt_id) and not exists(select 1 from public.cross_refund_withdrawals w where w.review_id=a.id)) then raise exception 'Cross-scope receipt authority requires explicit withdrawal before competing attribution';end if;return new;end$$;
create trigger guard_cross_refund_competing_original before insert on public.original_refund_commits for each row execute function public.guard_cross_refund_competing_original();
do $$declare f text;begin foreach f in array array['cross_refund_user(uuid)','cross_refund_minor(text)','cross_refund_hash(jsonb)','cross_refund_manifest(jsonb,text[])','cross_refund_native_allocations(public.transactions,text)','cross_refund_project(uuid,jsonb)','cross_refund_retain(uuid,uuid,jsonb,text[])','cross_refund_confirm(uuid,text,text[])','approve_my_cross_refund(uuid,text,boolean)','authorize_my_cross_refund(uuid,text,boolean)','withdraw_my_cross_refund(uuid,text,boolean)','read_my_cross_refund_authority()','guard_cross_refund_competing_original()'] loop execute format('revoke all on function public.%s from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',f);end loop;end$$;
grant execute on function public.cross_refund_retain(uuid,uuid,jsonb,text[]) to finova_source_custodian;
grant execute on function public.cross_refund_confirm(uuid,text,text[]) to finova_source_reviewer;
grant execute on function public.approve_my_cross_refund(uuid,text,boolean),public.authorize_my_cross_refund(uuid,text,boolean),public.withdraw_my_cross_refund(uuid,text,boolean),public.read_my_cross_refund_authority() to authenticated;


-- 060 recovered_distribution_finite_reinvestment
-- TEST ONLY. Current native reinvestment only where complete source lot membership and
-- exact finite legacy unit/quantity/WAC fields reconcile. Rational or historical cases held.
create table public.distribution_finite_reinvestment_postings(id uuid primary key references public.distribution_source_commits(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),holding_id uuid not null references public.holdings(id),cash_transaction_id uuid not null unique references public.investment_transactions(id),buy_transaction_id uuid not null unique references public.investment_transactions(id),new_lot_id uuid not null unique references public.investment_cost_lots(id),before_state jsonb not null,after_state jsonb not null,result jsonb not null,created_at timestamptz not null default clock_timestamp());
alter table public.distribution_finite_reinvestment_postings enable row level security;
revoke all on public.distribution_finite_reinvestment_postings from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_finite_reinvestment before update or delete on public.distribution_finite_reinvestment_postings for each row execute function public.deny_exception_movement_mutation();
create function public.distribution_finite_reinvestment_preflight(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare pid uuid:=(p->>'portfolio_id')::uuid;a public.accounts%rowtype;h public.holdings%rowtype;st jsonb;l jsonb;f jsonb;seen text[]:='{}';oldq numeric:=0;oldb numeric:=0;q numeric;buy numeric;fee numeric;credit numeric;retained numeric;beforecash numeric;aftercash numeric;newbasis numeric;newq numeric;unitcost numeric;avg numeric;mark numeric;markprice numeric;markts timestamptz;dt date;newunrealized numeric;begin
 if p->>'posting_mode' is distinct from 'new_current_reinvest' or p->>'kind' is distinct from 'reinvested' or p->>'cash_transaction_id' is not null or p->>'buy_transaction_id' is not null or p->>'supersedes_id' is not null or p->>'posted_date' is null then raise exception 'Current native source reinvestment only';end if;
 perform public.distribution_economics(p);if not public.distribution_owner_portfolio(u,pid) then raise exception 'Private owner portfolio required';end if;select x.* into a from public.accounts x join public.investment_portfolios y on y.account_id=x.id where y.id=pid and x.user_id=u;
 if a.id is null or a.type<>'Investment' or a.currency<>p->>'credited_currency' or a.currency not in('SAR','USD') or public.distribution_cash_authority_held(a.id) or (select count(*) from public.investment_portfolios where account_id=a.id)<>1 or not exists(select 1 from public.investment_portfolios where id=pid and currency=a.currency) then raise exception 'Existing canonical source or unsupported sleeve/currency';end if;
 dt:=(p->>'posted_date')::date;if dt<>timezone('Asia/Riyadh',now())::date or p->>'observed_date'<>dt::text or coalesce(p->>'reinvestment_posted_date',dt::text)<>dt::text or p->>'mark_as_of' is distinct from dt::text then raise exception 'Exact same-date current cash, buy and mark only';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(dt,'YYYY-MM'),to_char(dt+case when extract(day from dt)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM'))) then raise exception 'Locked source date';end if;
 select * into h from public.holdings where portfolio_id=pid and user_id=u and symbol=p->>'instrument';
 if not found or exists(select 1 from public.corporate_action_events e where e.user_id=u and e.portfolio_id=pid and (e.symbol=h.symbol or e.linked_symbol=h.symbol)) then raise exception 'Existing holding required; corporate-action successor remains held';end if;
 st:=public.finova_ca_state(u,pid,a.id,h.symbol);
 if st is distinct from p->'exact_before_state' or p->>'cash_book_digest' is distinct from public.distribution_cash_book_digest(a.id) or jsonb_typeof(p->'source_open_lots') is distinct from 'array' or jsonb_array_length(p->'source_open_lots')<>jsonb_array_length(st->'lots') or jsonb_array_length(st->'lots')=0 then raise exception 'Complete exact source lot and cash/symbol book preimages required';end if;
 for l in select value from jsonb_array_elements(st->'lots') loop
 if l->>'book_currency' is distinct from a.currency or (l->>'acquisition_date')::date>=dt or (select count(*) from jsonb_array_elements(p->'source_open_lots') x where x->>'id'=l->>'id')<>1 then raise exception 'Prior exact FIFO source dates and currency required';end if;
 select value into f from jsonb_array_elements(p->'source_open_lots') where value->>'id'=l->>'id';
 if public.distribution_decimal(f,'quantity')<>(l->>'quantity_remaining')::numeric or public.distribution_decimal(f,'unit_cost')<>(l->>'cost_per_share')::numeric or coalesce(f->>'lot_source_hash','') !~ '^[a-f0-9]{64}$' or f->>'lot_source_hash'=any(seen) then raise exception 'Exact independent lot membership differs';end if;
 seen:=array_append(seen,f->>'lot_source_hash');oldq:=oldq+(l->>'quantity_remaining')::numeric;oldb:=oldb+(l->>'quantity_remaining')::numeric*(l->>'cost_per_share')::numeric;
 end loop;
 if h.quantity<>oldq or h.avg_cost*oldq<>oldb or oldq<=0 or public.distribution_decimal(p,'source_before_quantity')<>oldq or public.distribution_decimal(p,'source_before_fifo_basis')<>oldb then raise exception 'Existing FIFO/WAC and source quantity/basis differ';end if;
 q:=public.distribution_decimal(p,'reinvestment_units');buy:=public.distribution_decimal(p,'reinvestment_purchase');fee:=public.distribution_decimal(p,'reinvestment_fee');credit:=public.distribution_decimal(p,'credited');retained:=public.distribution_decimal(p,'retained_cash');beforecash:=public.distribution_decimal(p,'source_before_cash');aftercash:=public.distribution_decimal(p,'source_after_cash');newq:=oldq+q;newbasis:=oldb+buy+fee;
 unitcost:=trunc((buy+fee)/q,4);avg:=trunc(newbasis/newq,4);
 if q<>trunc(q,6) or newq<>trunc(newq,6) or unitcost*q<>buy+fee or avg*newq<>newbasis or public.distribution_decimal(p,'reinvestment_price')<>trunc(public.distribution_decimal(p,'reinvestment_price'),4) or public.distribution_decimal(p,'reinvestment_price')*q<>buy or public.distribution_decimal(p,'source_after_quantity')<>newq or public.distribution_decimal(p,'source_after_fifo_basis')<>newbasis then raise exception 'Nonrepresentable exact rational lot/WAC or display-price residual; successor required';end if;
 if p->>'market' is null or p->>'market' not in('US','Tadawul','Other') or p->>'mark_currency' is distinct from a.currency or coalesce(p->>'mark_observed_at','') !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' then raise exception 'Explicit source quote timestamp and native currency required';end if;markts:=(p->>'mark_observed_at')::timestamptz;if timezone('Asia/Riyadh',markts)::date<>dt or markts>clock_timestamp() or (h.price_updated_at is not null and h.price_updated_at>markts) then raise exception 'Dated source mark is stale or future';end if;mark:=public.distribution_decimal(p,'source_after_mark');markprice:=public.distribution_decimal(p,'source_after_mark_price');if mark<>markprice*newq then raise exception 'Exact dated after valuation required';end if;newunrealized:=mark-newbasis;
 if a.balance<>beforecash or aftercash<>beforecash+retained or credit<>buy+fee+retained or exists(select 1 from public.investment_transactions t where t.account_id=a.id and t.date::date>=dt) then raise exception 'Current source cash opening/after or duplicate/later same-day activity differs';end if;
 return jsonb_build_object('account_id',a.id,'holding_id',h.id,'symbol',h.symbol,'currency',a.currency,'old_quantity',trim_scale(oldq)::text,'new_quantity',trim_scale(newq)::text,'old_fifo_basis',trim_scale(oldb)::text,'new_fifo_basis',trim_scale(newbasis)::text,'lot_unit_cost',trim_scale(unitcost)::text,'new_average',trim_scale(avg)::text,'before_cash',trim_scale(beforecash)::text,'after_cash',trim_scale(aftercash)::text,'mark_as_of',dt,'dated_mark',trim_scale(mark)::text,'dated_mark_price',trim_scale(markprice)::text,'mark_observed_at',p->>'mark_observed_at','dated_unrealized',trim_scale(newunrealized)::text,'before_state',st,'financial_posting',false,'external_capital','0');
end$$;
create function public.distribution_post_finite_reinvestment(p_id uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.distribution_source_reviews%rowtype;c public.distribution_source_commits%rowtype;v jsonb;st jsonb;after_ jsonb;aid uuid;hid uuid;tid uuid;bid uuid;lid uuid;cashbook jsonb;buybook jsonb;p jsonb;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.investment_portfolios,public.investment_transactions,public.holdings,public.investment_cost_lots,public.corporate_action_events,public.account_shares,public.period_locks,public.distribution_source_commits,public.distribution_source_book_members,public.distribution_finite_reinvestment_postings in share row exclusive mode;
 select * into c from public.distribution_source_commits where id=p_id and user_id=u;if not found or exists(select 1 from public.distribution_source_reversals z where z.id=p_id) then raise exception 'Active source required';end if;if exists(select 1 from public.distribution_finite_reinvestment_postings where id=p_id) then return jsonb_build_object('status','already_posted','financial_posting',false);end if;
 select * into r from public.distribution_source_reviews where id=p_id and user_id=u;if not found or not exists(select 1 from public.distribution_source_confirmations k where k.id=r.id and k.digest=r.digest and k.reviewer not in(r.user_id,r.intake_actor)) then raise exception 'Independent reviewed source required';end if;
 p:=r.manifest;v:=public.distribution_finite_reinvestment_preflight(u,p);st:=v->'before_state';aid:=(v->>'account_id')::uuid;hid:=(v->>'holding_id')::uuid;tid:=(p->>'cash_new_transaction_id')::uuid;bid:=(p->>'buy_new_transaction_id')::uuid;lid:=(p->>'new_lot_id')::uuid;if tid is null or bid is null or lid is null or tid=bid then raise exception 'Exact reviewed new receipt, buy and lot identities required';end if;
 insert into public.investment_transactions(id,user_id,account_id,portfolio_id,type,symbol,date,currency,total,quantity,price,fees,note,idempotency_key) values
 (tid,u,aid,c.portfolio_id,'dividend',p->>'instrument',p->>'posted_date',v->>'currency',(p->>'credited')::numeric,0,0,0,'Independent native reinvestment source receipt','reviewed-distribution-reinvest-cash:'||p_id),
 (bid,u,aid,c.portfolio_id,'buy',p->>'instrument',p->>'posted_date',v->>'currency',(p->>'reinvestment_purchase')::numeric+(p->>'reinvestment_fee')::numeric,(p->>'reinvestment_units')::numeric,(p->>'reinvestment_price')::numeric,(p->>'reinvestment_fee')::numeric,'Independent native reinvestment source order '||(p->>'reinvestment_order'),'reviewed-distribution-reinvest-buy:'||p_id);
 insert into public.investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values(lid,u,c.portfolio_id,p->>'instrument',p->>'market',(p->>'posted_date')::date,(p->>'reinvestment_units')::numeric,(v->>'lot_unit_cost')::numeric,v->>'currency',bid);
 update public.accounts set balance=(v->>'after_cash')::numeric where id=aid and user_id=u and balance=(v->>'before_cash')::numeric;if not found then raise exception 'Cash CAS failed';end if;
 update public.holdings set quantity=(v->>'new_quantity')::numeric,avg_cost=(v->>'new_average')::numeric,current_value=(v->>'dated_mark')::numeric,current_price=(v->>'dated_mark_price')::numeric,price_updated_at=(v->>'mark_observed_at')::timestamptz,unrealized_pnl=(v->>'dated_unrealized')::numeric where id=hid and user_id=u;
 after_:=public.finova_ca_state(u,c.portfolio_id,aid,v->>'symbol');
 if (after_->'account'->>'balance')::numeric<>(v->>'after_cash')::numeric or (after_->'holding'->>'quantity')::numeric<>(v->>'new_quantity')::numeric or (after_->'holding'->>'avg_cost')::numeric<>(v->>'new_average')::numeric or (after_->'holding'->>'current_value')::numeric<>(v->>'dated_mark')::numeric or (after_->'holding'->>'current_price')::numeric<>(v->>'dated_mark_price')::numeric or (after_->'holding'->>'price_updated_at')::timestamptz<>(v->>'mark_observed_at')::timestamptz or (after_->'holding'->>'unrealized_pnl')::numeric<>(v->>'dated_unrealized')::numeric or ((after_->'account')-'balance'-'updated_at') is distinct from ((st->'account')-'balance'-'updated_at') or ((after_->'holding')-array['quantity','avg_cost','current_value','current_price','price_updated_at','unrealized_pnl','updated_at']) is distinct from ((st->'holding')-array['quantity','avg_cost','current_value','current_price','price_updated_at','unrealized_pnl','updated_at']) or after_->'events' is distinct from st->'events' or after_->'portfolio' is distinct from st->'portfolio' or jsonb_array_length(after_->'lots')<>jsonb_array_length(st->'lots')+1 or jsonb_array_length(after_->'trades')<>jsonb_array_length(st->'trades')+2 or exists(select 1 from jsonb_array_elements(st->'lots') x where not after_->'lots' @> jsonb_build_array(x.value)) or exists(select 1 from jsonb_array_elements(st->'trades') x where not after_->'trades' @> jsonb_build_array(x.value)) then raise exception 'Exact atomic finite reinvestment persistence failed';end if;
 select to_jsonb(t)-'updated_at' into cashbook from public.investment_transactions t where id=tid;select to_jsonb(t)-'updated_at' into buybook from public.investment_transactions t where id=bid;
 if (cashbook->>'total')::numeric<>(p->>'credited')::numeric or (buybook->>'total')::numeric<>(p->>'reinvestment_purchase')::numeric+(p->>'reinvestment_fee')::numeric or not exists(select 1 from public.investment_cost_lots where id=lid and quantity_remaining=(p->>'reinvestment_units')::numeric and cost_per_share=(v->>'lot_unit_cost')::numeric and source_transaction_id=bid) then raise exception 'Exact receipt, trade or lot not persisted';end if;
 insert into public.distribution_finite_reinvestment_postings values(p_id,u,aid,hid,tid,bid,lid,st,after_,v-'before_state',clock_timestamp());insert into public.distribution_source_book_members values(tid,p_id,cashbook,'cash_credit'),(bid,p_id,buybook,'reinvest_buy');return v-'before_state'||jsonb_build_object('status','posted_exact_finite_reinvestment','financial_posting',true);
end$$;
create function public.guard_distribution_reinvest_review_reversal() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.distribution_finite_reinvestment_postings where id=new.id) then raise exception 'Posted reinvestment requires exact independent economic successor, no attribution-only undo';end if;return new;end$$;
create trigger guard_distribution_reinvest_review_reversal before insert on public.distribution_source_reversals for each row execute function public.guard_distribution_reinvest_review_reversal();
create function public.read_my_distribution_finite_reinvestment() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;v jsonb;out jsonb:='[]';begin if not public.exception_owner(u) then return out;end if;
 for r in select c.id,c.portfolio_id,s.manifest from public.distribution_source_commits c join public.distribution_source_reviews s on s.id=c.id where c.user_id=u and s.manifest->>'posting_mode'='new_current_reinvest' and not exists(select 1 from public.distribution_source_reversals z where z.id=c.id) and public.distribution_owner_portfolio(u,c.portfolio_id) loop
 if exists(select 1 from public.distribution_finite_reinvestment_postings where id=r.id) then select result into v from public.distribution_finite_reinvestment_postings where id=r.id;out:=out||jsonb_build_array(v||jsonb_build_object('id',r.id,'status','posted','financial_posting',false));else begin v:=public.distribution_finite_reinvestment_preflight(u,r.manifest);out:=out||jsonb_build_array(v-'before_state'||jsonb_build_object('id',r.id,'status','ready','financial_posting',false));exception when others then out:=out||jsonb_build_array(jsonb_build_object('id',r.id,'status','held_rational_or_source','financial_posting',false));end;end if;end loop;return out;end$$;
revoke all on function public.distribution_finite_reinvestment_preflight(uuid,jsonb),public.guard_distribution_reinvest_review_reversal() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.distribution_post_finite_reinvestment(uuid,boolean),public.read_my_distribution_finite_reinvestment() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.distribution_post_finite_reinvestment(uuid,boolean),public.read_my_distribution_finite_reinvestment() to authenticated;
-- Reinvestment order is a second occurrence identity; different notice references
-- or document filenames may not create a second independently accepted order.
create function public.guard_distribution_reinvestment_order() returns trigger language plpgsql security definer set search_path='' as $$declare ord text;begin select manifest->>'reinvestment_order' into ord from public.distribution_source_reviews where id=new.id;if ord is not null and exists(select 1 from public.distribution_source_commits c join public.distribution_source_reviews r on r.id=c.id where c.user_id=new.user_id and c.portfolio_id=new.portfolio_id and r.manifest->>'reinvestment_order'=ord and not exists(select 1 from public.distribution_source_reversals z where z.id=c.id)) then raise exception 'Duplicate reinvestment order source';end if;return new;end$$;
create trigger guard_distribution_reinvestment_order before insert on public.distribution_source_commits for each row execute function public.guard_distribution_reinvestment_order();
revoke all on function public.guard_distribution_reinvestment_order() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;


-- 061 recovered_dividend_economic_reversal
-- TEST ONLY: exact independently reviewed current native dividend reversal.
alter table public.investment_transactions drop constraint if exists investment_transactions_type_check;
alter table public.investment_transactions add constraint investment_transactions_type_check check(type in('buy','sell','dividend','dividend_reversal','deposit','withdrawal','fee','vat'));
create table public.distribution_reversal_reviews(id uuid primary key,user_id uuid not null references auth.users(id),original_commit_id uuid not null references public.distribution_source_commits(id),observer uuid not null references auth.users(id),manifest jsonb not null,digest text not null unique,created_at timestamptz not null default clock_timestamp());
create table public.distribution_reversal_confirmations(id uuid primary key references public.distribution_reversal_reviews(id),reviewer uuid not null references auth.users(id),digest text not null);
create table public.distribution_reversal_postings(id uuid primary key references public.distribution_reversal_reviews(id),user_id uuid not null references auth.users(id),original_commit_id uuid not null references public.distribution_source_commits(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),transaction_id uuid not null unique references public.investment_transactions(id),reference text not null,document_sha text not null,ordinal text not null,source_hash text not null unique,currency text not null check(currency in('SAR','USD')),amount numeric not null check(amount>0),source_date date not null,source_settled_sar numeric,before_account jsonb not null,after_account jsonb not null,book_snapshot jsonb not null,created_at timestamptz not null default clock_timestamp(),unique(document_sha,ordinal),unique(user_id,portfolio_id,reference));
create table public.distribution_reversal_write_gate(txid bigint primary key,user_id uuid not null,transaction_id uuid not null unique);
do $$declare t text;begin foreach t in array array['distribution_reversal_reviews','distribution_reversal_confirmations','distribution_reversal_postings','distribution_reversal_write_gate'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);if t<>'distribution_reversal_write_gate' then execute format('create trigger immutable_distribution_reversal before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end if;end loop;end$$;
create function public.guard_distribution_reversal_type() returns trigger language plpgsql security definer set search_path='' as $$begin
 if tg_op='INSERT' and new.type='dividend_reversal' and not exists(select 1 from public.distribution_reversal_write_gate g where g.txid=txid_current() and g.user_id=new.user_id and g.transaction_id=new.id) then raise exception 'Independent source reversal RPC required';end if;
 if tg_op='UPDATE' and (old.type='dividend_reversal' or new.type='dividend_reversal') and to_jsonb(new)-'updated_at' is distinct from to_jsonb(old)-'updated_at' then raise exception 'Immutable source reversal';end if;
 if tg_op='DELETE' and old.type='dividend_reversal' then raise exception 'Immutable source reversal';end if;
 if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger guard_distribution_reversal_type before insert or update or delete on public.investment_transactions for each row execute function public.guard_distribution_reversal_type();
create function public.distribution_reversal_preflight(u uuid,cid uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare c public.distribution_source_commits%rowtype;m public.distribution_source_book_members%rowtype;t public.investment_transactions%rowtype;a public.accounts%rowtype;amt numeric;bc numeric;ac numeric;used numeric;sar numeric;dt date;begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['reference','document_sha','ordinal','source_date','observed_date','currency','amount','source_settled_sar','source_before_cash','source_after_cash','cash_account_snapshot','cash_book_digest','new_transaction_id']<>'{}'::jsonb or coalesce(p->>'document_sha','') !~ '^[a-f0-9]{64}$' or coalesce(p->>'ordinal','') !~ '^[0-9]{1,12}$' or nullif(trim(p->>'reference'),'') is null or p->>'new_transaction_id' is null then raise exception 'Exact independently reviewed reversal source identity required';end if;
 select * into c from public.distribution_source_commits where id=cid and user_id=u;if not found or exists(select 1 from public.distribution_source_reversals where id=cid) or not public.distribution_owner_portfolio(u,c.portfolio_id) then raise exception 'Active private original distribution required';end if;
 if not exists(select 1 from public.distribution_current_cash_postings where id=cid) and not exists(select 1 from public.distribution_finite_reinvestment_postings where id=cid) then raise exception 'Original source must be economically posted by exact approved native route';end if;
 select * into m from public.distribution_source_book_members where commit_id=cid and kind='cash_credit';if not found then raise exception 'Original receipt missing';end if;
 select * into t from public.investment_transactions where id=m.id and user_id=u and type='dividend';if not found or to_jsonb(t)-'updated_at' is distinct from m.snapshot then raise exception 'Original immutable source receipt changed';end if;
 select * into a from public.accounts where id=t.account_id and user_id=u;if not found or a.type<>'Investment' or a.currency not in('SAR','USD') or a.currency is distinct from p->>'currency' or t.currency is distinct from a.currency or public.distribution_cash_authority_held(a.id) or (select count(*) from public.investment_portfolios where account_id=a.id)<>1 then raise exception 'Existing account authority or currency requires canonical source successor';end if;
 dt:=(p->>'source_date')::date;if dt is null or dt<>timezone('Asia/Riyadh',now())::date or p->>'observed_date' is distinct from dt::text or dt<t.date::date or exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(dt,'YYYY-MM'),to_char(dt+case when extract(day from dt)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM'))) then raise exception 'Explicit current unlocked source debit required';end if;
 amt:=public.distribution_decimal(p,'amount');bc:=public.distribution_decimal(p,'source_before_cash');ac:=public.distribution_decimal(p,'source_after_cash');sar:=public.distribution_decimal(p,'source_settled_sar',false);
 if (a.currency='SAR' and sar is not null and sar<>amt) or (a.currency='USD' and sar is not null and sar<=0) then raise exception 'Source settled SAR comparison differs';end if;
 select coalesce(sum(amount),0) into used from public.distribution_reversal_postings where original_commit_id=cid;
 if amt<=0 or used+amt>t.total then raise exception 'Reversal exceeds unreversed original native receipt';end if;
 if a.balance<>bc or bc-amt<>ac or p->'cash_account_snapshot' is distinct from to_jsonb(a)-'updated_at' or p->>'cash_book_digest' is distinct from public.distribution_cash_book_digest(a.id) or exists(select 1 from public.investment_transactions x where x.account_id=a.id and x.date::date>dt) then raise exception 'Exact current native reversal cash preimage / after balance differs';end if;
 if exists(select 1 from public.distribution_reversal_postings z where (z.document_sha=p->>'document_sha' and z.ordinal=p->>'ordinal') or (z.user_id=u and z.portfolio_id=c.portfolio_id and z.reference=p->>'reference')) or exists(select 1 from public.distribution_source_commits z where z.document_sha=p->>'document_sha' and z.ordinal=p->>'ordinal') then raise exception 'Duplicate source debit/reference';end if;
 return jsonb_build_object('original_commit_id',cid,'account_id',a.id,'portfolio_id',c.portfolio_id,'original_transaction_id',t.id,'symbol',t.symbol,'currency',a.currency,'amount',trim_scale(amt)::text,'source_settled_sar',case when a.currency='SAR' then trim_scale(amt)::text when sar is not null then trim_scale(sar)::text else null end,'before_cash',trim_scale(bc)::text,'after_cash',trim_scale(ac)::text,'already_reversed',trim_scale(used)::text,'remaining_after',trim_scale(t.total-used-amt)::text,'source_date',dt,'external_capital','0','financial_posting',false);
end$$;
create function public.distribution_reversal_retain(p_id uuid,p_owner uuid,p_original uuid,p_manifest jsonb,p_document bytea) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();d text;begin if current_setting('role',true)<>'finova_source_custodian' or a is null or a=p_owner or encode(sha256(p_document),'hex') is distinct from p_manifest->>'document_sha' then raise exception 'Independent original debit source required';end if;perform public.distribution_reversal_preflight(p_owner,p_original,p_manifest);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_original,p_manifest)::text,'UTF8')),'hex');insert into public.distribution_reversal_reviews(id,user_id,original_commit_id,observer,manifest,digest) values(p_id,p_owner,p_original,a,p_manifest,d);return d;end$$;
create function public.distribution_reversal_confirm(p_id uuid,p_digest text,p_document bytea) returns jsonb language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.distribution_reversal_reviews%rowtype;begin select * into r from public.distribution_reversal_reviews where id=p_id;if current_setting('role',true)<>'finova_source_reviewer' or a is null or a in(r.user_id,r.observer) or r.digest is distinct from p_digest or encode(sha256(p_document),'hex') is distinct from r.manifest->>'document_sha' then raise exception 'Independent reversal source reviewer required';end if;perform public.distribution_reversal_preflight(r.user_id,r.original_commit_id,r.manifest);insert into public.distribution_reversal_confirmations values(p_id,a,p_digest);return jsonb_build_object('status','confirmed','financial_posting',false);end$$;
create function public.distribution_post_economic_reversal(p_id uuid,p_digest text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.distribution_reversal_reviews%rowtype;v jsonb;p jsonb;aid uuid;tid uuid;before_ jsonb;after_ jsonb;book_ jsonb;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.investment_portfolios,public.investment_transactions,public.account_shares,public.period_locks,public.distribution_source_commits,public.distribution_source_book_members,public.distribution_reversal_postings in share row exclusive mode;
 select * into r from public.distribution_reversal_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.distribution_reversal_confirmations k where k.id=r.id and k.digest=r.digest and k.reviewer not in(r.user_id,r.observer)) then raise exception 'Exact independent source debit required';end if;
 if exists(select 1 from public.distribution_reversal_postings where id=p_id) then return jsonb_build_object('status','already_posted','financial_posting',false);end if;
 p:=r.manifest;v:=public.distribution_reversal_preflight(u,r.original_commit_id,p);aid:=(v->>'account_id')::uuid;tid:=(p->>'new_transaction_id')::uuid;select to_jsonb(a)-'updated_at' into before_ from public.accounts a where id=aid;
 insert into public.distribution_reversal_write_gate values(txid_current(),u,tid);
 insert into public.investment_transactions(id,user_id,account_id,portfolio_id,type,symbol,date,currency,total,quantity,price,fees,note,idempotency_key) values(tid,u,aid,(v->>'portfolio_id')::uuid,'dividend_reversal',v->>'symbol',p->>'source_date',v->>'currency',(v->>'amount')::numeric,0,0,0,'Independently reviewed native distribution debit; original receipt retained; not external capital','reviewed-distribution-reversal:'||p_id);
 delete from public.distribution_reversal_write_gate where txid=txid_current();
 update public.accounts set balance=(v->>'after_cash')::numeric where id=aid and user_id=u and balance=(v->>'before_cash')::numeric;if not found then raise exception 'Current native cash CAS failed';end if;
 select to_jsonb(a)-'updated_at' into after_ from public.accounts a where id=aid;select to_jsonb(t)-'updated_at' into book_ from public.investment_transactions t where id=tid;
 if (after_->>'balance')::numeric<>(v->>'after_cash')::numeric or (book_->>'total')::numeric<>(v->>'amount')::numeric or (after_-'balance') is distinct from (before_-'balance') then raise exception 'Exact native debit persistence failed';end if;
 insert into public.distribution_reversal_postings(id,user_id,original_commit_id,account_id,portfolio_id,transaction_id,reference,document_sha,ordinal,source_hash,currency,amount,source_date,source_settled_sar,before_account,after_account,book_snapshot) values(p_id,u,r.original_commit_id,aid,(v->>'portfolio_id')::uuid,tid,p->>'reference',p->>'document_sha',p->>'ordinal',encode(sha256(convert_to((p->>'document_sha')||':'||(p->>'ordinal'),'UTF8')),'hex'),v->>'currency',(v->>'amount')::numeric,(v->>'source_date')::date,(v->>'source_settled_sar')::numeric,before_,after_,book_);
 return v||jsonb_build_object('status','posted_exact_source_reversal','financial_posting',true,'native_signed_cash',trim_scale(-(v->>'amount')::numeric)::text);end$$;
create function public.read_my_distribution_posted_cash_facts() returns jsonb language sql stable security definer set search_path='' as $$select case when public.exception_owner(auth.uid()) then coalesce(jsonb_agg(jsonb_build_object('transactionId',t.id,'accountId',t.account_id,'portfolioId',t.portfolio_id,'sourceHash',encode(sha256(convert_to(c.document_sha||':'||c.ordinal,'UTF8')),'hex'),'date',t.date,'type','dividend','currency',t.currency,'signedAmount',trim_scale(t.total)::text,'authority','immutable_statement_cash_event','financial_posting',false)),'[]'::jsonb) else '[]'::jsonb end from public.distribution_source_commits c join public.distribution_source_book_members m on m.commit_id=c.id and m.kind='cash_credit' join public.investment_transactions t on t.id=m.id and t.type='dividend' and to_jsonb(t)-'updated_at'=m.snapshot where c.user_id=auth.uid() and public.distribution_owner_portfolio(auth.uid(),c.portfolio_id) and (exists(select 1 from public.distribution_current_cash_postings p where p.id=c.id) or exists(select 1 from public.distribution_finite_reinvestment_postings p where p.id=c.id)) and not exists(select 1 from public.distribution_source_reversals z where z.id=c.id)$$;
revoke all on function public.read_my_distribution_posted_cash_facts() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_distribution_posted_cash_facts() to authenticated;
create function public.read_my_distribution_economic_reversals() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;v jsonb;out jsonb:='[]';begin if not public.exception_owner(u) then return out;end if;
 for r in select z.* from public.distribution_reversal_reviews z join public.distribution_reversal_confirmations k on k.id=z.id and k.digest=z.digest and k.reviewer not in(z.user_id,z.observer) join public.distribution_source_commits c on c.id=z.original_commit_id where z.user_id=u and public.distribution_owner_portfolio(u,c.portfolio_id) loop
 select jsonb_build_object('transactionId',p.transaction_id,'accountId',p.account_id,'portfolioId',p.portfolio_id,'sourceHash',p.source_hash,'date',p.source_date,'type','dividend_reversal','currency',p.currency,'signedAmount',trim_scale(-p.amount)::text,'sourceSettledSar',case when p.source_settled_sar is null then null else trim_scale(-p.source_settled_sar)::text end,'authority','immutable_statement_cash_event','amount',trim_scale(p.amount)::text,'status',case when t.id is not null and to_jsonb(t)-'updated_at'=p.book_snapshot then 'posted' else 'stale' end,'financial_posting',false,'originalReceipt',orig.total::text,'totalReversed',(select trim_scale(sum(z.amount))::text from public.distribution_reversal_postings z where z.original_commit_id=p.original_commit_id),'remainingAfterAll',trim_scale(orig.total-(select sum(z.amount) from public.distribution_reversal_postings z where z.original_commit_id=p.original_commit_id))::text,'settlementStatus',case when orig.total=(select sum(z.amount) from public.distribution_reversal_postings z where z.original_commit_id=p.original_commit_id) then 'fully_reversed' else 'partially_reversed' end) into v from public.distribution_reversal_postings p left join public.investment_transactions t on t.id=p.transaction_id join public.distribution_source_book_members m on m.commit_id=p.original_commit_id and m.kind='cash_credit' join public.investment_transactions orig on orig.id=m.id where p.id=r.id;
 if v is null then begin v:=public.distribution_reversal_preflight(u,r.original_commit_id,r.manifest)||jsonb_build_object('status','ready','digest',r.digest);exception when others then v:=jsonb_build_object('status','held_source_or_cash','financial_posting',false);end;end if;
 out:=out||jsonb_build_array(v||jsonb_build_object('id',r.id,'original_commit_id',r.original_commit_id,'reference',r.manifest->>'reference'));end loop;return out;end$$;
revoke all on function public.guard_distribution_reversal_type(),public.distribution_reversal_preflight(uuid,uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.distribution_reversal_retain(uuid,uuid,uuid,jsonb,bytea),public.distribution_reversal_confirm(uuid,text,bytea),public.distribution_post_economic_reversal(uuid,text,boolean),public.read_my_distribution_economic_reversals() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.distribution_reversal_retain(uuid,uuid,uuid,jsonb,bytea) to finova_source_custodian;
grant execute on function public.distribution_reversal_confirm(uuid,text,bytea) to finova_source_reviewer;
grant execute on function public.distribution_post_economic_reversal(uuid,text,boolean),public.read_my_distribution_economic_reversals() to authenticated;


commit;
