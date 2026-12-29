-- TEST ONLY. Read-only source authority for hypothetical listed-equity decisions.
-- No financial posting, alert setting, live order, market-data fetch or recommendations.
begin;
create table public.finova_decision_source_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null,portfolio_id uuid not null,
 holding_id uuid not null,custodian uuid not null references auth.users(id),
 manifest jsonb not null,source_book jsonb not null,digest text not null unique,created_at timestamptz not null default clock_timestamp(),check(user_id<>custodian));
create table public.finova_decision_source_confirmations(id uuid primary key references public.finova_decision_source_reviews(id),reviewer uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default clock_timestamp());
alter table public.finova_decision_source_reviews enable row level security;
alter table public.finova_decision_source_confirmations enable row level security;
revoke all on public.finova_decision_source_reviews,public.finova_decision_source_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger finova_decision_source_reviews_immutable before update or delete on public.finova_decision_source_reviews for each row execute function public.finova_market_order_immutable();
create trigger finova_decision_source_confirmations_immutable before update or delete on public.finova_decision_source_confirmations for each row execute function public.finova_market_order_immutable();
create function public.finova_decision_time(v text) returns timestamptz language plpgsql immutable set search_path='' as $$
begin if coalesce(v,'')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' then raise exception 'Exact source timestamp required';end if;return v::timestamptz;end$$;
create function public.finova_decision_doc(m jsonb,r jsonb) returns boolean language sql immutable set search_path='' as $$
select coalesce(jsonb_typeof(r)='object' and (r->>'document_sha')~'^[a-f0-9]{64}$' and (r->>'ordinal')~'^[1-9][0-9]{0,8}$' and (r->>'page')~'^[1-9][0-9]{0,8}$' and exists(select 1 from jsonb_array_elements(m->'documents') x where x->>'sha'=r->>'document_sha'),false)
$$;
create function public.finova_decision_book(u uuid,a uuid,p uuid,hid uuid,complete_lots boolean) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare h jsonb;lots jsonb:='null'::jsonb;currency text;begin
 select to_jsonb(t),f.currency into h,currency from public.holdings t join public.investment_portfolios f on f.id=t.portfolio_id join public.accounts x on x.id=f.account_id
 where t.id=hid and t.user_id=u and f.id=p and f.user_id=u and x.id=a and x.user_id=u and x.type='Investment' and coalesce(f.owner,'')='' and coalesce(x.owner,'')='' and f.currency in('SAR','USD') and coalesce(t.holding_type,'') in('ticker','stock') and not exists(select 1 from public.account_shares s where s.account_id=x.id);
 if h is null then raise exception 'Private owned listed holding required';end if;
 if complete_lots then
  select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'quantity',t.quantity_remaining::text,'unitBasis',t.cost_per_share::text,'acquisitionDate',t.acquisition_date,'rank',t.verified_acquisition_rank,'market',t.market,'nativeCurrency',t.book_currency,'sourceTransactionId',t.source_transaction_id) order by t.acquisition_date,t.verified_acquisition_rank nulls first,t.id),'[]') into lots from public.investment_cost_lots t where t.user_id=u and t.portfolio_id=p and t.symbol=h->>'symbol' and t.quantity_remaining>0;
  if exists(select 1 from public.investment_cost_lots t where t.user_id=u and t.portfolio_id=p and t.symbol=h->>'symbol' and t.quantity_remaining>0 group by t.acquisition_date having count(*)>1 and (count(t.verified_acquisition_rank)<>count(*) or count(distinct t.verified_acquisition_rank)<>count(*))) then raise exception 'Exact same-day lot ordering required';end if;
 end if;
 return jsonb_build_object('holding_id',hid,'symbol',h->>'symbol','quantity',h->>'quantity','average',h->>'avg_cost','currency',currency,'lots',lots);
end$$;
create function public.finova_decision_validate(u uuid,a uuid,p uuid,hid uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare book jsonb;holding jsonb:=m->'position';qt jsonb:=m->'quote';fund jsonb:=m->'fundamentals';fx jsonb:=m->'fx';scope_ jsonb:=m->'concentration';fee jsonb:=m->'fee_reference';at timestamptz;quoted timestamptz;observed timestamptz;fundat timestamptz;qty numeric;avg numeric;px numeric;sum_ numeric:=0;l jsonb;
begin
 if jsonb_typeof(m) is distinct from 'object' or m->>'basis_policy' is distinct from 'gross_native_wac_fifo' or coalesce(m->>'security_id','')='' or length(coalesce(m->>'security_id',''))>160 or coalesce(m->>'symbol','')='' or length(coalesce(m->>'symbol',''))>40
 or not public.finova_decision_doc(m,holding) or not public.finova_decision_doc(m,qt) or holding->>'document_sha'=qt->>'document_sha' or jsonb_typeof(m->'complete_lots') is distinct from 'boolean' then raise exception 'Independent exact position and quote document authority required';end if;
 book:=public.finova_decision_book(u,a,p,hid,(m->>'complete_lots')::boolean);
 qty:=public.finova_market_order_decimal(holding->>'quantity');avg:=public.finova_market_order_decimal(holding->>'average');px:=public.finova_market_order_decimal(qt->>'price');
 at:=public.finova_decision_time(holding->>'as_of');quoted:=public.finova_decision_time(qt->>'source_at');observed:=public.finova_decision_time(qt->>'observed_at');
 if qty<=0 or avg<=0 or px<=0 or m->>'symbol' is distinct from book->>'symbol' or m->>'currency' is distinct from book->>'currency' or qt->>'currency' is distinct from book->>'currency' or qty is distinct from (book->>'quantity')::numeric or avg is distinct from (book->>'average')::numeric or at>quoted or (at<quoted and holding->'confirmed_unchanged_through_quote' is distinct from 'true'::jsonb) or quoted>observed or observed>now()
 or qt->>'kind' is distinct from 'independently_verified_market_quote' or coalesce(qt->>'provider','')='' or length(qt->>'provider')>100 or coalesce(qt->>'session','') not in('regular','pre-market','post-market','closed') or jsonb_typeof(qt->'is_open') is distinct from 'boolean' or ((qt->>'is_open')::boolean and qt->>'session'='closed') then raise exception 'Exact native current position/quote time or session differs';end if;
 if m->>'quantity_step' is not null and public.finova_market_order_decimal(m->>'quantity_step')<=0 then raise exception 'Verified quantity step must be positive';end if;
 if (m->>'complete_lots')::boolean then
  if jsonb_typeof(m->'lots') is distinct from 'array' or m->'lots' is distinct from book->'lots' then raise exception 'Complete independently reviewed lot preimage differs';end if;
  for l in select value from jsonb_array_elements(m->'lots') loop
   if l->>'nativeCurrency' is distinct from book->>'currency' or l->>'sourceTransactionId' is null or not exists(select 1 from public.investment_transactions t where t.id=(l->>'sourceTransactionId')::uuid and t.user_id=u and t.account_id=a and t.portfolio_id=p and t.symbol=book->>'symbol' and t.currency=book->>'currency' and t.type='buy') or (l->>'acquisitionDate')::date>timezone('Asia/Riyadh',at)::date or public.finova_market_order_decimal(l->>'quantity')<=0 or public.finova_market_order_decimal(l->>'unitBasis')<0 then raise exception 'Exact owned native lot source required';end if;
   sum_:=sum_+public.finova_market_order_decimal(l->>'quantity');
  end loop;if sum_<>qty then raise exception 'Lot source quantity does not tie';end if;
 elsif m->'lots' is distinct from 'null'::jsonb then raise exception 'Unverified lots remain unavailable';end if;
 if coalesce(fund->>'status','') not in('reviewed_pass','reviewed_hold','missing') then raise exception 'Fundamentals evidence status required';end if;
 if fund->>'status'<>'missing' then
  fundat:=public.finova_decision_time(fund->>'as_of');
  if not public.finova_decision_doc(m,fund) or fundat>quoted or public.finova_decision_time(fund->>'valid_until')<fundat or length(trim(coalesce(fund->>'review_summary',''))) not between 3 and 500 then raise exception 'No-look-ahead independent fundamental review required';end if;
 end if;
 if scope_ is distinct from 'null'::jsonb then
  if not public.finova_decision_doc(m,scope_) or scope_->'complete_native_equities' is distinct from 'true'::jsonb or public.finova_decision_time(scope_->>'as_of')<>quoted or public.finova_market_order_decimal(scope_->>'equities_total')<>qty*px+public.finova_market_order_decimal(scope_->>'other_equities_value') then raise exception 'Exact same-cutoff complete native equities concentration source required';end if;
 end if;
 if fx is distinct from 'null'::jsonb then
  if not public.finova_decision_doc(m,fx) or book->>'currency'<>'USD' or fx->>'pair' is distinct from 'USD/SAR' or public.finova_decision_time(fx->>'as_of')>quoted or public.finova_market_order_decimal(fx->>'rate')<=0 then raise exception 'Exact dated reference FX only';end if;
 end if;
 if fee is distinct from 'null'::jsonb then
  if not public.finova_decision_doc(m,fee) or fee->>'currency' is distinct from book->>'currency' or public.finova_decision_time(fee->>'as_of')>quoted then raise exception 'Dated native fee reference required';end if;
  perform public.finova_market_order_decimal(fee->>'fee');perform public.finova_market_order_decimal(fee->>'tax');
 end if;
 return book;
end$$;
create function public.retain_finova_decision_source(p_id uuid,p_user uuid,p_account uuid,p_portfolio uuid,p_holding uuid,p_manifest jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();book jsonb;dig text;begin
 if actor is null or actor=p_user or not public.finova_market_order_bytes(p_manifest,p_docs) then raise exception 'Independent exact source custody required';end if;
 book:=public.finova_decision_validate(p_user,p_account,p_portfolio,p_holding,p_manifest);
 dig:=public.finova_market_order_hash(jsonb_build_array(p_user,p_account,p_portfolio,p_holding,p_manifest,book));
 insert into public.finova_decision_source_reviews(id,user_id,account_id,portfolio_id,holding_id,custodian,manifest,source_book,digest) values(p_id,p_user,p_account,p_portfolio,p_holding,actor,p_manifest,book,dig);
 return dig;
end$$;
create function public.confirm_finova_decision_source(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare r public.finova_decision_source_reviews;actor uuid:=auth.uid();begin
 select * into r from public.finova_decision_source_reviews where id=p_id;
 if not found or actor is null or actor in(r.custodian,r.user_id) or r.digest is distinct from p_digest or not public.finova_market_order_bytes(r.manifest,p_docs) then raise exception 'Independent same-byte decision source review required';end if;
 if public.finova_decision_validate(r.user_id,r.account_id,r.portfolio_id,r.holding_id,r.manifest) is distinct from r.source_book then raise exception 'Source position changed before review';end if;
 insert into public.finova_decision_source_confirmations(id,reviewer,digest) values(r.id,actor,r.digest);
end$$;
create function public.read_my_finova_decision_sources() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=public.finova_ca_owner();r record;book jsonb;state_ text;outv jsonb:='[]';freshuntil timestamptz;
begin
 for r in select s.* from public.finova_decision_source_reviews s join public.finova_decision_source_confirmations c on c.id=s.id and c.digest=s.digest and c.reviewer not in(s.user_id,s.custodian) where s.user_id=u
 and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=s.account_id and a.user_id=u and p.id=s.portfolio_id and p.user_id=u and coalesce(a.owner,'')='' and coalesce(p.owner,'')='' and not exists(select 1 from public.account_shares z where z.account_id=a.id))
 order by s.created_at desc limit 100 loop
  begin book:=public.finova_decision_book(u,r.account_id,r.portfolio_id,r.holding_id,(r.manifest->>'complete_lots')::boolean);exception when others then book:=null;end;
  freshuntil:=least(public.finova_decision_time(r.manifest->'quote'->>'source_at'),public.finova_decision_time(r.manifest->'quote'->>'observed_at'))+interval '120 seconds';
  state_:=case when book is distinct from r.source_book then 'historical_only_book_changed' when (r.manifest->'quote'->>'is_open')::boolean and freshuntil>=now() and now()-public.finova_decision_time(r.manifest->'position'->>'as_of')<=interval '24 hours' then 'fresh_independently_reviewed_source' else 'historical_only_quote_stale_or_closed' end;
  outv:=outv||jsonb_build_array(jsonb_build_object('id',r.id,'account_id',r.account_id,'portfolio_id',r.portfolio_id,'holding_id',r.holding_id,'state',state_,'fresh_until',freshuntil,'server_at',now(),'manifest',r.manifest,'financial_posting',false,'alert_activation',false,'aggregate_roi_authority',false));
 end loop;return outv;
end$$;
revoke all on function public.finova_decision_time(text),public.finova_decision_doc(jsonb,jsonb),public.finova_decision_book(uuid,uuid,uuid,uuid,boolean),public.finova_decision_validate(uuid,uuid,uuid,uuid,jsonb),public.retain_finova_decision_source(uuid,uuid,uuid,uuid,uuid,jsonb,bytea[]),public.confirm_finova_decision_source(uuid,text,bytea[]),public.read_my_finova_decision_sources() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_decision_source(uuid,uuid,uuid,uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_decision_source(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.read_my_finova_decision_sources() to authenticated;
commit;
