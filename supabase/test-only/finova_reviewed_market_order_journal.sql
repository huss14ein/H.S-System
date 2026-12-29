-- TEST ONLY. Independent source journal, NOT a broker order API or financial writer.
-- All confirmed source executions without a separately safe financial posting remain held.
begin;
create table public.finova_market_order_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id),custodian uuid not null references auth.users(id),
 manifest jsonb not null,projection jsonb not null,digest text not null unique,
 created_at timestamptz not null default clock_timestamp(),check(user_id<>custodian));
create table public.finova_market_order_confirmations(
 review_id uuid primary key references public.finova_market_order_reviews(id),reviewer uuid not null references auth.users(id),digest text not null);
create table public.finova_market_order_commits(
 review_id uuid primary key references public.finova_market_order_confirmations(review_id),
 user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 provider text not null,order_ref text not null,prior_review uuid unique references public.finova_market_order_commits(review_id),
 revision integer not null,unique(user_id,account_id,provider,order_ref,revision));
create table public.finova_market_order_occurrences(
 review_id uuid not null references public.finova_market_order_commits(review_id),user_id uuid not null references auth.users(id),provider text not null,
 event_ref text not null,document_sha text not null,ordinal int not null,source_hash text not null,
 event jsonb not null,primary key(user_id,provider,event_ref),unique(user_id,document_sha,ordinal),unique(user_id,source_hash));
create table public.finova_market_order_book_observations(
 review_id uuid not null references public.finova_market_order_commits(review_id),book_id uuid primary key references public.investment_transactions(id),
 event_ref text not null,original_book jsonb not null);
create function public.finova_market_order_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Immutable reviewed market order source journal';end$$;
do $$declare n text;begin foreach n in array array['reviews','confirmations','commits','occurrences','book_observations'] loop
 execute format('alter table public.finova_market_order_%I enable row level security',n);
 execute format('revoke all on public.finova_market_order_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',n);
 execute format('create trigger immutable_market_order before update or delete on public.finova_market_order_%I for each row execute function public.finova_market_order_immutable()',n);
 end loop;end$$;
create function public.finova_market_order_hash(v jsonb) returns text language sql immutable strict set search_path='' as $$select encode(sha256(convert_to(v::text,'UTF8')),'hex')$$;
create function public.finova_market_order_decimal(v text,signed boolean default false) returns numeric language plpgsql immutable set search_path='' as $$begin
 if v is null or v!~'^-?[0-9]{1,18}([.][0-9]{1,18})?$' or (not signed and left(v,1)='-') then raise exception 'Exact native decimal required';end if;return v::numeric;end$$;
create function public.finova_market_order_bytes(m jsonb,docs bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare f jsonb;i int:=0;seen text[]:='{}';begin
 if jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents') not between 1 and 20 or cardinality(docs) is distinct from jsonb_array_length(m->'documents') then return false;end if;
 for f in select value from jsonb_array_elements(m->'documents') loop i:=i+1;
 if coalesce(f->>'sha','')!~'^[a-f0-9]{64}$' or f->>'sha'=any(seen) or octet_length(docs[i]) not between 1 and 20000000 or encode(sha256(docs[i]),'hex') is distinct from f->>'sha' then return false;end if;
 seen:=array_append(seen,f->>'sha');end loop;return true;end$$;

-- Reciprocal exact physical-source conflict with fund domain, when installed.
-- Same owner, document digest and canonical numeric source row only. No amount/date inference.
create function public.finova_market_source_claimed_by_fund(u uuid,d text,o text) returns boolean language plpgsql stable security definer set search_path='' as $$
declare hit boolean;
begin
 if d is null or d!~'^[a-f0-9]{64}$' or o is null or o!~'^[1-9][0-9]{0,8}$' then return false;end if;
 if to_regclass('public.finova_fund_economic_members') is not null then
  execute 'select exists(select 1 from public.finova_fund_economic_members where user_id=$1 and source_occurrence=$2)' into hit using u,d||':'||o;if hit then return true;end if;
 end if;
 if to_regclass('public.finova_fund_source_commits') is not null and to_regclass('public.finova_fund_source_reviews') is not null then
  execute 'select exists(select 1 from public.finova_fund_source_commits c join public.finova_fund_source_reviews r on r.id=c.id cross join lateral jsonb_array_elements(r.manifest->''events'') e where c.user_id=$1 and e->>''document_sha''=$2 and e->>''ordinal''=$3)' into hit using u,d,o;if hit then return true;end if;
 end if;
 return false;
end$$;
revoke all on function public.finova_market_source_claimed_by_fund(uuid,text,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.finova_market_order_project(u uuid,a uuid,p uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare arow jsonb;prow jsonb;old public.finova_market_order_commits;prior jsonb;prj jsonb;ev jsonb;ty text;ref text;fill jsonb;settle jsonb;t jsonb;past jsonb;ts timestamptz;prevts timestamptz;
 i int:=0;oldcount int:=0;ordered numeric:=0;filled numeric:=0;qty numeric;price numeric;gross numeric;fee numeric;tax numeric;net numeric;cash numeric;fx numeric;res numeric;rev numeric;
 sourcecash numeric:=0;fees numeric:=0;taxes numeric:=0;reversed numeric:=0;reserved numeric:=0;reservation_seen boolean:=false;sign_ numeric;term text;status text;fxstate text;bookstate text;
 refs text[]:='{}';hashes text[]:='{}';ords text[]:='{}';bookids text[]:='{}';docs_hash text[]:='{}';fills jsonb:='{}';settlements jsonb:='{}';bookobs jsonb:='[]';outputev jsonb:='[]';native text:=m->>'native_currency';cashcur text;bookid_ uuid;book_total numeric;book_fees numeric;
begin
 if jsonb_typeof(m) is distinct from 'object' or coalesce(m->>'provider','')!~'^[A-Za-z0-9_.-]{1,80}$' or length(trim(coalesce(m->>'order_ref',''))) not between 1 and 120 or coalesce(m->>'symbol','')!~'^[A-Za-z0-9._-]{1,40}$'
 or coalesce(m->>'side','') not in('buy','sell') or coalesce(native,'') not in('SAR','USD') or jsonb_typeof(m->'events') is distinct from 'array' or jsonb_array_length(m->'events') not between 1 and 500
 then raise exception 'Exact market order source identity required';end if;
 select to_jsonb(x) into arow from public.accounts x where id=a and user_id=u and type='Investment' and nullif(trim(coalesce(owner,'')),'') is null;
 select to_jsonb(x) into prow from public.investment_portfolios x where id=p and user_id=u and account_id=a and currency=native and nullif(trim(coalesce(owner,'')),'') is null;
 if arow is null or prow is null or coalesce(arow->>'currency','') not in('SAR','USD') then raise exception 'Owned native investment scope required';end if;
 cashcur:=arow->>'currency';sign_:=case when m->>'side'='buy' then -1 else 1 end;
 select * into old from public.finova_market_order_commits where user_id=u and account_id=a and provider=m->>'provider' and order_ref=m->>'order_ref' order by revision desc limit 1;
 if old.review_id::text is distinct from m->>'prior_review' then raise exception 'Exact latest order journal predecessor required';end if;
 if old.review_id is not null then
  select manifest,projection into prior,prj from public.finova_market_order_reviews where id=old.review_id;
  if (prior->>'symbol') is distinct from m->>'symbol' or (prior->>'native_currency') is distinct from native or (prior->>'side') is distinct from m->>'side'
    or not exists(select 1 from public.finova_market_order_reviews where id=old.review_id and portfolio_id=p) then raise exception 'Original order scope immutable';end if;
  oldcount:=jsonb_array_length(prior->'events');if jsonb_array_length(m->'events')<=oldcount then raise exception 'Distinct appended source occurrence required';end if;
 end if;
 select array_agg(value->>'sha') into docs_hash from jsonb_array_elements(m->'documents');
 for ev in select value from jsonb_array_elements(m->'events') loop
 i:=i+1;ty:=ev->>'type';ref:=ev->>'event_ref';
 if coalesce(ref,'')!~'^[A-Za-z0-9_.:/-]{1,140}$' or ref=any(refs) or coalesce(ev->>'document_sha','')!~'^[a-f0-9]{64}$'
  or not coalesce((ev->>'document_sha')=any(docs_hash),false)
  or coalesce(ev->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or coalesce(ev->>'page','')!~'^[1-9][0-9]{0,8}$' or ((ev->>'document_sha')||':'||(ev->>'ordinal'))=any(ords)
  or ev->>'source_hash' is distinct from public.finova_market_order_hash(jsonb_build_array(ev->>'document_sha',ev-'source_hash')) or ev->>'source_hash'=any(hashes)
  or coalesce(ev->>'observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' or coalesce(ev->>'economic_date','')!~'^\d{4}-\d{2}-\d{2}$'
 then raise exception 'Exact physical unique market order source occurrence/date required';end if;
 ts:=(ev->>'observed_at')::timestamptz;perform (ev->>'economic_date')::date;if prevts is not null and ts<prevts then raise exception 'Source occurrences not chronological';end if;prevts:=ts;
 refs:=array_append(refs,ref);ords:=array_append(ords,(ev->>'document_sha')||':'||(ev->>'ordinal'));hashes:=array_append(hashes,ev->>'source_hash');
 if i<=oldcount then
  if ev is distinct from prior->'events'->(i-1) then raise exception 'Original reviewed source prefix immutable';end if;
 else
  if public.finova_market_source_claimed_by_fund(u,ev->>'document_sha',ev->>'ordinal') then raise exception 'Physical source occurrence belongs to a fund source scope';end if;
  if exists(select 1 from public.finova_market_order_occurrences q where q.user_id=u and ((q.provider=m->>'provider' and q.event_ref=ref) or (q.document_sha=ev->>'document_sha' and q.ordinal=(ev->>'ordinal')::int) or q.source_hash=ev->>'source_hash')) then raise exception 'Source occurrence already reviewed';end if;
 end if;
 if i=1 and ty<>'opened' then raise exception 'Original order source required';end if;
 if ty='opened' then
  if i<>1 then raise exception 'Repeated order opening';end if;ordered:=public.finova_market_order_decimal(ev->>'quantity');if ordered<=0 then raise exception 'Positive order quantity required';end if;
  if ev->>'limit_price' is not null and public.finova_market_order_decimal(ev->>'limit_price')<=0 then raise exception 'Positive source limit price required';end if;
 elsif ty='amended' then
  if term is not null or filled>=ordered then raise exception 'Terminal order cannot be amended';end if;qty:=public.finova_market_order_decimal(ev->>'quantity');if qty<filled or qty<=0 then raise exception 'Amended quantity exceeds fill history';end if;ordered:=qty;
 elsif ty='fill' then
  if term is not null or filled>=ordered then raise exception 'Terminal order cannot receive execution';end if;
  qty:=public.finova_market_order_decimal(ev->>'quantity');price:=public.finova_market_order_decimal(ev->>'unit_price');gross:=public.finova_market_order_decimal(ev->>'gross');
  if qty<=0 or price<=0 or qty*price<>gross or filled+qty>ordered then raise exception 'Exact fill quantity/gross mismatch';end if;
  filled:=filled+qty;fills:=fills||jsonb_build_object(ref,ev);
 elsif ty in('cancelled','rejected','expired') then
  if term is not null or filled>=ordered or (ty='rejected' and filled>0) then raise exception 'Invalid terminal remainder disposition';end if;term:=ty;
 elsif ty in('reserved','released') then
  if ev->>'cash_currency' is distinct from cashcur then raise exception 'Reservation currency differs';end if;cash:=public.finova_market_order_decimal(ev->>'amount');if cash<=0 then raise exception 'Positive source reservation amount required';end if;
  if ty='reserved' then if term is not null or filled>=ordered then raise exception 'Terminal reservation not supported';end if;reserved:=reserved+cash;else if not reservation_seen or reserved<cash then raise exception 'Unproven or excessive reservation release';end if;reserved:=reserved-cash;end if;reservation_seen:=true;
 elsif ty='settled' then
  fill:=fills->(ev->>'fill_ref');
  if fill is null or exists(select 1 from jsonb_each(settlements) q where q.value->>'fill_ref'=ev->>'fill_ref') or ev->>'cash_currency' is distinct from cashcur then raise exception 'Unique original execution settlement required';end if;
  gross:=public.finova_market_order_decimal(fill->>'gross');fee:=public.finova_market_order_decimal(ev->>'fee');tax:=public.finova_market_order_decimal(ev->>'tax');net:=public.finova_market_order_decimal(ev->>'native_net');cash:=public.finova_market_order_decimal(ev->>'cash_signed',true);
  if net<>gross+fee+tax and sign_=-1 or net<>gross-fee-tax and sign_=1 or net<=0 or sign(cash)<>sign_ then raise exception 'Exact native settlement differs';end if;
  fxstate:='native_same_currency';bookstate:='financial_posting_held';
  if cashcur=native then
   if cash<>sign_*net or ev->>'fx_rate' is not null then raise exception 'Same currency settlement differs';end if;
  elsif ev->>'fx_rate' is null then fxstate:='fx_source_held';
  else
   fx:=public.finova_market_order_decimal(ev->>'fx_rate');res:=public.finova_market_order_decimal(coalesce(ev->>'fx_residual','0'),true);
   if fx<=0 or length(trim(coalesce(ev->>'fx_ref','')))<3 or (res<>0 and length(trim(coalesce(ev->>'fx_residual_reason','')))<3) or cash<>sign_*net*fx+res then raise exception 'Explicit FX or residual does not reconcile';end if;
   fxstate:='explicit_native_fx_exact';
  end if;
  if ev->>'book_id' is not null then
   bookid_:=(ev->>'book_id')::uuid;
   if cashcur<>native or bookid_::text=any(bookids) then raise exception 'Cross-currency or duplicate book observation held';end if;
   select to_jsonb(b) into t from public.investment_transactions b where id=bookid_ and user_id=u and account_id=a and portfolio_id=p;
   book_total:=case ev->>'book_total_basis' when 'gross' then gross when 'native_net' then net else null end;book_fees:=fee+tax;
   if t is null or book_total is null or t->>'symbol' is distinct from m->>'symbol' or t->>'type' is distinct from m->>'side'
    or t->>'currency' is distinct from native or (t->>'date')::date is distinct from (fill->>'economic_date')::date
    or (t->>'quantity')::numeric is distinct from (fill->>'quantity')::numeric or (t->>'price')::numeric is distinct from (fill->>'unit_price')::numeric
    or (t->>'total')::numeric is distinct from book_total or (t->>'fees')::numeric is distinct from book_fees
    or coalesce(ev->>'book_idempotency_key','')='' or t->>'idempotency_key' is distinct from ev->>'book_idempotency_key'
    or exists(select 1 from public.finova_market_order_book_observations b where b.book_id=bookid_ and (i>oldcount or b.event_ref<>ref or b.original_book is distinct from t))
    then raise exception 'Exact existing trade source/book preimage differs';end if;
   bookids:=array_append(bookids,bookid_::text);bookobs:=bookobs||jsonb_build_array(jsonb_build_object('book_id',bookid_,'event_ref',ref,'original_book',t));bookstate:='existing_native_book_identity_only';
  end if;
  settlements:=settlements||jsonb_build_object(ref,ev||jsonb_build_object('fx_state',fxstate,'book_state',bookstate,'reversed_cash','0'));
  sourcecash:=sourcecash+cash;fees:=fees+fee;taxes:=taxes+tax;
  outputev:=outputev||jsonb_build_array(ev||jsonb_build_object('fx_state',fxstate,'book_state',bookstate));continue;
 elsif ty='cash_reversal' then
  settle:=settlements->(ev->>'settlement_ref');if settle is null or ev->>'cash_currency' is distinct from cashcur then raise exception 'Original source settlement reversal required';end if;
  cash:=public.finova_market_order_decimal(ev->>'cash_signed',true);rev:=public.finova_market_order_decimal(settle->>'reversed_cash');
  if cash=0 or sign(cash)=sign((settle->>'cash_signed')::numeric) or rev+abs(cash)>abs((settle->>'cash_signed')::numeric) then raise exception 'Source reversal exceeds original cash occurrence';end if;
  settlements:=jsonb_set(settlements,array[ev->>'settlement_ref','reversed_cash'],to_jsonb((rev+abs(cash))::text));
  sourcecash:=sourcecash+cash;reversed:=reversed+abs(cash);
 else raise exception 'Unsupported order lifecycle occurrence';end if;
 outputev:=outputev||jsonb_build_array(ev);
 end loop;
 status:=case when term='rejected' then 'rejected' when term is not null and filled>0 then 'partially_filled_'||term when term is not null then term when filled=ordered then 'filled' when filled>0 then 'partially_filled' else 'pending' end;
 return jsonb_build_object('state','reviewed_market_order_source_journal','order_status',status,'ordered_quantity',ordered::text,'executed_quantity',filled::text,'remaining_quantity',case when term is null then (ordered-filled)::text else '0' end,
 'unexecuted_disposed_quantity',case when term is not null then (ordered-filled)::text else '0' end,'reservation_reported',reservation_seen,'observed_unreleased_reservation',case when reservation_seen then reserved::text else null end,'native_currency',native,'cash_currency',cashcur,
 'fill_count',(select count(*) from jsonb_each(fills)),'settlement_count',(select count(*) from jsonb_each(settlements)),'settled_source_cash_signed',sourcecash::text,'source_native_fees',fees::text,'source_native_tax',taxes::text,'source_cash_reversed',reversed::text,'book_observations',bookobs,'events',outputev,
 'financial_posting',false,'aggregate_roi_authority',false,'execution_posting_state','held_no_new_trade_or_cash','reversal_state',case when reversed>0 then 'cash_offset_source_only_execution_reversal_held' else 'no_cash_reversal_observed' end);
end$$;

create function public.retain_finova_market_order(p_id uuid,p_user uuid,p_account uuid,p_portfolio uuid,p_manifest jsonb,p_docs bytea[]) returns text
language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();pr jsonb;d text;begin
 if a is null or a=p_user or p_id is null or not coalesce(public.finova_market_order_bytes(p_manifest,p_docs),false) then raise exception 'Independent original order source bytes required';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_user::text,0));pr:=public.finova_market_order_project(p_user,p_account,p_portfolio,p_manifest);d:=public.finova_market_order_hash(jsonb_build_array(p_user,p_account,p_portfolio,p_manifest,pr));
 insert into public.finova_market_order_reviews values(p_id,p_user,p_account,p_portfolio,a,p_manifest,pr,d,clock_timestamp());return d;end$$;
create function public.confirm_finova_market_order(p_id uuid,p_digest text,p_docs bytea[]) returns void
language plpgsql security definer set search_path='' as $$declare r public.finova_market_order_reviews;a uuid:=auth.uid();begin
 select * into r from public.finova_market_order_reviews where id=p_id;
 if r.id is null or a is null or a in(r.user_id,r.custodian) or r.digest is distinct from p_digest or not coalesce(public.finova_market_order_bytes(r.manifest,p_docs),false) then raise exception 'Independent same-byte order source review required';end if;
 perform pg_advisory_xact_lock(hashtextextended(r.user_id::text,0));if public.finova_market_order_project(r.user_id,r.account_id,r.portfolio_id,r.manifest) is distinct from r.projection then raise exception 'Reviewed order source scope changed';end if;
 insert into public.finova_market_order_confirmations values(r.id,a,r.digest);end$$;
create function public.accept_my_finova_market_order(p_id uuid,p_digest text) returns jsonb
language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();r public.finova_market_order_reviews;c public.finova_market_order_commits;prev public.finova_market_order_commits;pr jsonb;ev jsonb;b jsonb;before_financial jsonb;old_count int:=0;i int:=0;begin
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 select * into r from public.finova_market_order_reviews where id=p_id and user_id=u and digest=p_digest;
 if r.id is null or not exists(select 1 from public.finova_market_order_confirmations x where x.review_id=r.id and x.reviewer not in(u,r.custodian) and x.digest=r.digest) then raise exception 'Independently reviewed owner order scope required';end if;
 select * into c from public.finova_market_order_commits where review_id=r.id;if found then return jsonb_build_object('state','already_accepted_source_only','financial_posting',false);end if;
 perform 1 from public.accounts where id=r.account_id and user_id=u for update;perform 1 from public.investment_portfolios where id=r.portfolio_id and user_id=u for update;perform 1 from public.investment_transactions where user_id=u and account_id=r.account_id and portfolio_id=r.portfolio_id and symbol=r.manifest->>'symbol' order by id for update;
 before_financial:=public.finova_ca_state(u,r.portfolio_id,r.account_id,r.manifest->>'symbol');
 pr:=public.finova_market_order_project(u,r.account_id,r.portfolio_id,r.manifest);if pr is distinct from r.projection or public.finova_market_order_hash(jsonb_build_array(u,r.account_id,r.portfolio_id,r.manifest,pr)) is distinct from p_digest then raise exception 'Reviewed order journal source changed';end if;
 select * into prev from public.finova_market_order_commits where review_id=(r.manifest->>'prior_review')::uuid;
 if prev.review_id is not null then select jsonb_array_length(manifest->'events') into old_count from public.finova_market_order_reviews where id=prev.review_id;end if;
 insert into public.finova_market_order_commits values(r.id,u,r.account_id,r.manifest->>'provider',r.manifest->>'order_ref',prev.review_id,coalesce(prev.revision,0)+1);
 for ev in select value from jsonb_array_elements(r.manifest->'events') loop i:=i+1;if i>old_count then insert into public.finova_market_order_occurrences values(r.id,u,r.manifest->>'provider',ev->>'event_ref',ev->>'document_sha',(ev->>'ordinal')::int,ev->>'source_hash',ev);end if;end loop;
 for b in select value from jsonb_array_elements(pr->'book_observations') loop
  if not exists(select 1 from public.finova_market_order_book_observations x where x.book_id=(b->>'book_id')::uuid) then insert into public.finova_market_order_book_observations values(r.id,(b->>'book_id')::uuid,b->>'event_ref',b->'original_book');end if;
 end loop;
 if public.finova_ca_state(u,r.portfolio_id,r.account_id,r.manifest->>'symbol') is distinct from before_financial then raise exception 'Source journal changed financial rows; rollback';end if;return jsonb_build_object('state','accepted_source_journal_only','financial_posting',false);end$$;
create function public.read_my_finova_market_order_journal() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=public.finova_ca_owner();r record;outv jsonb:='[]';stale boolean;begin
 for r in select x.*,c.revision from public.finova_market_order_reviews x join public.finova_market_order_confirmations f on f.review_id=x.id left join public.finova_market_order_commits c on c.review_id=x.id where x.user_id=u and (c.review_id is null or not exists(select 1 from public.finova_market_order_commits j where j.prior_review=c.review_id)) order by x.created_at,x.id loop
  stale:=exists(select 1 from jsonb_array_elements(r.projection->'book_observations') o where (select to_jsonb(t) from public.investment_transactions t where t.id=(o->>'book_id')::uuid) is distinct from o->'original_book');
  outv:=outv||jsonb_build_array(jsonb_build_object('id',r.id,'digest',r.digest,'symbol',r.manifest->>'symbol','provider',r.manifest->>'provider','order_ref',r.manifest->>'order_ref','side',r.manifest->>'side','review_state',case when r.revision is null and (select j.review_id::text from public.finova_market_order_commits j where j.user_id=u and j.account_id=r.account_id and j.provider=r.manifest->>'provider' and j.order_ref=r.manifest->>'order_ref' order by revision desc limit 1) is distinct from r.manifest->>'prior_review' then 'source_predecessor_held' when stale then 'dated_source_book_link_stale' when r.revision is null then 'independently_reviewed_pending_acceptance' else 'accepted_source_only' end,'revision',r.revision,'projection',r.projection-'book_observations','financial_posting',false));end loop;return outv;end$$;
revoke all on function public.finova_market_order_immutable(),public.finova_market_order_hash(jsonb),public.finova_market_order_decimal(text,boolean),public.finova_market_order_bytes(jsonb,bytea[]),public.finova_market_order_project(uuid,uuid,uuid,jsonb),public.retain_finova_market_order(uuid,uuid,uuid,uuid,jsonb,bytea[]),public.confirm_finova_market_order(uuid,text,bytea[]),public.accept_my_finova_market_order(uuid,text),public.read_my_finova_market_order_journal() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_market_order(uuid,uuid,uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_market_order(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.accept_my_finova_market_order(uuid,text),public.read_my_finova_market_order_journal() to authenticated;
commit;
