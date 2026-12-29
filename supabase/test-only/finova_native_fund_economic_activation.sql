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
