-- TEST ONLY. Narrow same-native, current-day source-confirmed stock settlements.
-- Financial action records an already executed source, never submits an order.
-- Existing personal ticker holdings only, exact independent marks/FIFO/WAC and cash.
-- Full source bust is archived reversal of the owned generated active row, not inverse trading.
begin;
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
commit;
