-- TEST ONLY. Native source observations from provider holdings or independently reviewed
-- original provider report. No book accounting, capital, valuation or source history mutation.
do $$begin if not exists(select 1 from pg_roles where rolname='finova_source_custodian') then create role finova_source_custodian nologin;end if;if not exists(select 1 from pg_roles where rolname='finova_source_reviewer') then create role finova_source_reviewer nologin;end if;end$$;
grant usage on schema auth to finova_source_custodian,finova_source_reviewer;
grant execute on function auth.uid() to finova_source_custodian,finova_source_reviewer;
create table public.recovered_provider_native_observations(
 id uuid primary key,user_id uuid not null references auth.users(id),source_type text not null,source_identity text not null,source_sha256 text not null,manifest jsonb not null,payload jsonb not null,
 result jsonb not null,digest text not null,intake_actor uuid not null references auth.users(id),created_at timestamptz not null default now(),
 unique(user_id,source_type,source_identity),unique(user_id,digest),check(user_id<>intake_actor));
create table public.recovered_provider_native_confirmations(
 observation_id uuid primary key references public.recovered_provider_native_observations(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
alter table public.recovered_provider_native_observations enable row level security;
alter table public.recovered_provider_native_confirmations enable row level security;
revoke all on public.recovered_provider_native_observations,public.recovered_provider_native_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_recovered_provider_native_observation before update or delete on public.recovered_provider_native_observations for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_recovered_provider_native_confirmation before update or delete on public.recovered_provider_native_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();

create function public.rpn_amount(v jsonb,k text) returns numeric language plpgsql immutable set search_path='' as $$
declare s text:=v->>k;
begin if jsonb_typeof(v->k) is distinct from 'number' and jsonb_typeof(v->k) is distinct from 'string' or coalesce(s,'')!~'^-?[0-9]{1,18}(\.[0-9]{1,18})?$' then raise exception 'Exact native decimal missing: %',k;end if;return s::numeric;end$$;
revoke all on function public.rpn_amount(jsonb,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.rpn_project(u uuid,m jsonb,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare st text:=m->>'source_type';port jsonb;sumv jsonb;rowv jsonb;mapv jsonb;h record;a record;source_symbol text;source_key text;qty numeric;price numeric;avg_price numeric;cost numeric;market numeric;reported numeric;source_total_market numeric;source_total_cost numeric;source_cash numeric;source_total numeric;source_reported numeric;computed numeric;sum_market numeric:=0;sum_cost numeric:=0;sum_reported numeric:=0;count_pos int:=0;seen text[]:='{}';book_ids uuid[]:='{}';book_ports uuid[]:='{}';out_positions jsonb:='[]';cash_rows jsonb:='[]';date_basis text;asof text;disclaimer text;ref text;curr text;blocked numeric;hold_source text;shared_cash numeric;
begin
 if u is null or jsonb_typeof(m) is distinct from 'object' or jsonb_typeof(p) is distinct from 'object' or m->>'scope' is distinct from 'reviewed_native_provider_observation_no_economics' or st not in('local_brokerage','asset_management','international_brokerage','crowdfunding','interactive_brokers','managed_report') or p->>'source' is distinct from st or coalesce(m->>'source_sha256','')!~'^[0-9a-f]{64}$' then raise exception 'Exact native source observation scope required';end if;
 if st='managed_report' then
   asof:=p->>'observed_at';date_basis:='provider_report_observation';ref:=m->>'source_sha256';disclaimer:=p->>'disclaimerAr';
   if coalesce(asof,'')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}\+\d{2}:\d{2}$' or m->>'source_identity' is distinct from m->>'source_sha256' or p->>'currency'<>'SAR' or jsonb_typeof(p->'portfolios') is distinct from 'array' or jsonb_array_length(p->'portfolios') not between 1 and 100 or jsonb_typeof(m->'book_map') is distinct from 'array' or jsonb_array_length(m->'book_map')<>jsonb_array_length(p->'portfolios') then raise exception 'Dated original native managed portfolio report required';end if;
   for rowv in select value from jsonb_array_elements(p->'portfolios') loop
     source_key:=rowv->>'source_row';if coalesce(source_key,'')!~'^[0-9]{1,6}$' or source_key=any(seen) or coalesce(rowv->>'label','')='' or rowv->>'currency'<>'SAR' then raise exception 'Distinct native report portfolio identity required';end if;seen:=array_append(seen,source_key);
     market:=public.rpn_amount(rowv,'value');if market<0 or rowv ? 'quantity' or rowv ? 'cost' or rowv ? 'cash' then raise exception 'Report observation cannot infer fund units, basis or allocated cash';end if;
     if (select count(*) from jsonb_array_elements(m->'book_map') z where z->>'source_key'=source_key)<>1 then raise exception 'Exact reviewed managed portfolio crosswalk required';end if;
     select value into mapv from jsonb_array_elements(m->'book_map') where value->>'source_key'=source_key;
     select h0.id,h0.symbol,h0.quantity,h0.avg_cost,h0.current_value,h0.price_updated_at,h0.updated_at,h0.holding_type,ip.id portfolio_id,ip.name portfolio_name,ip.currency,ac.id account_id,ac.balance into h from public.holdings h0 join public.investment_portfolios ip on ip.id=h0.portfolio_id and ip.user_id=h0.user_id join public.accounts ac on ac.id=ip.account_id and ac.user_id=ip.user_id where h0.id=(mapv->>'holding_id')::uuid and h0.user_id=u and ip.id=(mapv->>'portfolio_id')::uuid and ac.id=(m->>'book_account_id')::uuid and ac.type='Investment' and coalesce(trim(ac.owner),'')='' and coalesce(trim(ip.owner),'')='' and not exists(select 1 from public.account_shares s where s.account_id=ac.id);
     if not found or h.holding_type is distinct from 'manual_fund' or h.symbol is distinct from mapv->>'book_symbol' or h.currency is distinct from mapv->>'book_currency' or h.quantity is distinct from (mapv->>'expected_book_quantity')::numeric or h.updated_at is distinct from (mapv->>'expected_book_version')::timestamptz or h.id=any(book_ids) or h.portfolio_id=any(book_ports) then raise exception 'Managed portfolio source book identity or preimage changed';end if;
     book_ids:=array_append(book_ids,h.id);book_ports:=array_append(book_ports,h.portfolio_id);sum_market:=sum_market+market;count_pos:=count_pos+1;
     out_positions:=out_positions||jsonb_build_array(jsonb_build_object('source_key',source_key,'label',rowv->>'label','native_currency','SAR','source_value',market::text,'book_currency',h.currency,'book_quantity',h.quantity::text,'book_unit_is_manual_placeholder',true,'book_previous_mark',h.current_value::text,'book_mark_timestamp',h.price_updated_at,'capital_available',false,'roi_available',false));
   end loop;
   source_total:=public.rpn_amount(p,'total_value');if source_total<>sum_market then raise exception 'Managed report exact value total mismatch';end if;
   return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_currency','SAR','source_total',source_total::text,'positions',out_positions,'position_count',count_pos,'disclaimer_ar',disclaimer,'cash_allocation_available',false,'capital_available',false,'complete_roi_available',false,'financial_posting',false,'source_history_complete',false,'raw_response_http_signature',false);
 end if;
 asof:=p->>'asOf';ref:=p->>'reference';date_basis:='provider_fetch_time_not_market_timestamp';disclaimer:=p->>'disclaimerAr';
 if coalesce(asof,'')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?Z$' or coalesce(ref,'')!~'^[0-9a-f-]{36}$' or ref is distinct from m->>'source_identity' or coalesce(disclaimer,'')='' or jsonb_typeof(p->'found') is distinct from 'boolean' then raise exception 'Original native connector reference and fetch time required';end if;
 if st='interactive_brokers' and p->>'found'='false' and p->>'reason'='NO_HOLDINGS_FOUND' and p->'positions'='[]'::jsonb and coalesce(p->>'noteAr','')<>'' and p->'ledger' is null then
   return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_reason',p->>'reason','source_note_ar',p->>'noteAr','disclaimer_ar',disclaimer,'account_existence_proven',false,'source_history_complete',false,'complete_roi_available',false,'financial_posting',false);
 end if;
 if st='international_brokerage' and p->>'found'='true' and p->>'reason'='NO_POSITIONS' and p->'positions'='[]'::jsonb and jsonb_typeof(p->'accounts')='array' and jsonb_array_length(p->'accounts') between 1 and 100 and coalesce(p->>'noteAr','')<>'' then
   for rowv in select value from jsonb_array_elements(p->'accounts') loop
     curr:=rowv->>'currency';if coalesce(curr,'')!~'^[A-Z]{3}$' or curr=any(seen) then raise exception 'Unique exact native currency cash observation required';end if;seen:=array_append(seen,curr);
     cash_rows:=cash_rows||jsonb_build_array(jsonb_build_object('currency',curr,'source_cash',public.rpn_amount(rowv,'balance')::text,'source_buying_power',public.rpn_amount(rowv,'buyingPower')::text));
   end loop;
   return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_reason',p->>'reason','source_note_ar',p->>'noteAr','disclaimer_ar',disclaimer,'positions','[]'::jsonb,'position_count',0,'native_cash',cash_rows,'source_history_complete',false,'complete_roi_available',false,'financial_posting',false,'fx_inferred',false);
 end if;
 if st='crowdfunding' and p->>'found'='true' and p->>'reason'='NO_POSITIONS' and coalesce(p->>'noteAr','')<>'' and jsonb_typeof(p->'portfolios')='array' and jsonb_array_length(p->'portfolios')=1 and p->'portfolios'->0->'holdings'='[]'::jsonb and p->'portfolios'->0->>'currency'='SAR' then
   sumv:=p->'summary';port:=p->'portfolios'->0->'totalsSar';
   if public.rpn_amount(sumv,'totalValue')<>0 or public.rpn_amount(sumv,'totalMarketValue')<>0 or public.rpn_amount(sumv,'totalCost')<>0 or public.rpn_amount(sumv,'cashBalance')<>0 or public.rpn_amount(port,'totalValue')<>0 or public.rpn_amount(port,'totalMarketValue')<>0 or public.rpn_amount(port,'totalCost')<>0 or public.rpn_amount(port,'cashBalance')<>0 then raise exception 'Empty portfolio source not zero in all required fields';end if;
   return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_reason',p->>'reason','source_note_ar',p->>'noteAr','disclaimer_ar',disclaimer,'positions','[]'::jsonb,'position_count',0,'source_currency','SAR','source_cash','0','source_total','0','source_history_complete',false,'complete_roi_available',false,'financial_posting',false);
 end if;
 if st not in('local_brokerage','asset_management') or p->>'found'<>'true' or p->>'reason' is not null or jsonb_typeof(p->'portfolios') is distinct from 'array' or jsonb_array_length(p->'portfolios')<>1 or jsonb_typeof(p->'portfolios'->0->'holdings') is distinct from 'array' or jsonb_array_length(p->'portfolios'->0->'holdings') not between 1 and 2000 or jsonb_typeof(m->'book_map') is distinct from 'array' or jsonb_array_length(m->'book_map')<>jsonb_array_length(p->'portfolios'->0->'holdings') then raise exception 'Unsupported or incomplete native provider scope; no book valuation derived';end if;
 port:=p->'portfolios'->0;sumv:=p->'summary';
 source_total_market:=public.rpn_amount(sumv,'totalMarketValue');source_total_cost:=public.rpn_amount(sumv,'totalCost');source_cash:=public.rpn_amount(sumv,'cashBalance');source_total:=public.rpn_amount(sumv,'totalValue');source_reported:=public.rpn_amount(sumv,'unrealizedGainLoss');
 if source_total_market<0 or source_total_cost<0 or source_cash<0 or source_total<>source_total_market+source_cash then raise exception 'Exact provider portfolio total differs';end if;
 if st='local_brokerage' then
   if port->'cash'->>'currency' is distinct from 'SAR' or public.rpn_amount(port->'totals','marketValue')<>source_total_market or public.rpn_amount(port->'totals','totalCost')<>source_total_cost or public.rpn_amount(port->'totals','totalValue')<>source_total or public.rpn_amount(port->'totals','totalCash')<>source_cash or public.rpn_amount(port->'cash','cashBalance')<>source_cash or public.rpn_amount(port->'totals','totalGainLoss')<>source_reported then raise exception 'Local portfolio exact native totals differ';end if;
   blocked:=public.rpn_amount(sumv,'blockedAmount');if blocked<0 or blocked>source_cash or blocked<>public.rpn_amount(port->'cash','blockedAmount') then raise exception 'Provider blocked cash source differs';end if;
 else
   if port->>'currency' is distinct from 'SAR' or port->'totalsSar' is distinct from port->'totalsInPortfolioCurrency' or public.rpn_amount(port->'totalsSar','totalMarketValue')<>source_total_market or public.rpn_amount(port->'totalsSar','totalCost')<>source_total_cost or public.rpn_amount(port->'totalsSar','totalValue')<>source_total or public.rpn_amount(port->'totalsSar','cashBalance')<>source_cash or public.rpn_amount(port->'totalsSar','unrealizedGainLoss')<>source_reported then raise exception 'Exact native fund totals differ';end if;
 end if;
 for rowv in select value from jsonb_array_elements(port->'holdings') loop
   if rowv->>'currency' is distinct from 'SAR' then raise exception 'Native SAR securities only; FX not inferred';end if;
   if st='local_brokerage' then source_symbol:=rowv->>'securityCode';qty:=public.rpn_amount(rowv,'quantity');price:=public.rpn_amount(rowv,'marketPrice');avg_price:=public.rpn_amount(rowv,'averageCostPrice');cost:=public.rpn_amount(rowv,'costValue');reported:=public.rpn_amount(rowv,'gainLoss');hold_source:=rowv->>'name';
   else source_symbol:=rowv->>'symbol';qty:=public.rpn_amount(rowv,'units');price:=public.rpn_amount(rowv,'unitMarketPrice');avg_price:=public.rpn_amount(rowv,'unitCostPrice');cost:=public.rpn_amount(rowv,'totalCost');reported:=public.rpn_amount(rowv,'unrealizedGainLoss');hold_source:=coalesce(rowv->>'arabicProductName',rowv->>'productName');if public.rpn_amount(rowv,'exchangeRate')<>1 then raise exception 'Native SAR fund source exchange rate differs';end if;end if;
   market:=public.rpn_amount(rowv,'marketValue');if coalesce(source_symbol,'')!~'^[A-Za-z0-9.\-]{1,30}$' or source_symbol=any(seen) or qty<0 or price<0 or avg_price<0 or cost<0 or market<0 or qty*price<>market then raise exception 'Distinct exact native position quantity/price/value required';end if;seen:=array_append(seen,source_symbol);
   if (select count(*) from jsonb_array_elements(m->'book_map') z where z->>'source_key'=source_symbol)<>1 then raise exception 'Exact reviewed source position crosswalk required';end if;
   select value into mapv from jsonb_array_elements(m->'book_map') where value->>'source_key'=source_symbol;
   select h0.id,h0.symbol,h0.quantity,h0.avg_cost,h0.updated_at,ip.id portfolio_id,ip.currency,ac.id account_id,ac.balance into h from public.holdings h0 join public.investment_portfolios ip on ip.id=h0.portfolio_id and ip.user_id=h0.user_id join public.accounts ac on ac.id=ip.account_id and ac.user_id=ip.user_id where h0.id=(mapv->>'holding_id')::uuid and h0.user_id=u and ip.id=(m->>'book_portfolio_id')::uuid and ac.id=(m->>'book_account_id')::uuid and ac.type='Investment' and coalesce(trim(ac.owner),'')='' and coalesce(trim(ip.owner),'')='' and ip.currency='SAR' and not exists(select 1 from public.account_shares s where s.account_id=ac.id);
   if not found or h.symbol is distinct from mapv->>'book_symbol' or h.quantity is distinct from (mapv->>'expected_book_quantity')::numeric or h.updated_at is distinct from (mapv->>'expected_book_version')::timestamptz or h.id=any(book_ids) then raise exception 'Source position book crosswalk identity or preimage changed';end if;
   book_ids:=array_append(book_ids,h.id);sum_market:=sum_market+market;sum_cost:=sum_cost+cost;sum_reported:=sum_reported+reported;count_pos:=count_pos+1;
   out_positions:=out_positions||jsonb_build_array(jsonb_build_object('source_key',source_symbol,'label',hold_source,'native_currency','SAR','source_quantity',qty::text,'book_quantity',h.quantity::text,'quantity_difference',(qty-h.quantity)::text,'source_price',price::text,'source_reported_displayed_average_cost',avg_price::text,'source_reported_cost_value',cost::text,'source_market_value',market::text,'source_reported_unrealized',reported::text,'computed_market_less_source_cost',(market-cost)::text,'source_reported_minus_computed',(reported-market+cost)::text));
 end loop;
 if count_pos<>(select count(*) from public.holdings h0 where h0.user_id=u and h0.portfolio_id=(m->>'book_portfolio_id')::uuid) or sum_market<>source_total_market or sum_cost<>source_total_cost then raise exception 'Native source position scope or exact total mismatch';end if;
 select balance into shared_cash from public.accounts where id=(m->>'book_account_id')::uuid and user_id=u;
 computed:=source_total_market-source_total_cost;
 return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_currency','SAR','source_total',source_total::text,'source_market_value',source_total_market::text,'source_reported_cost_value',source_total_cost::text,'source_cash',source_cash::text,'source_blocked_cash',case when blocked is null then null else blocked::text end,'source_reported_unrealized',source_reported::text,'computed_market_less_source_cost',computed::text,'source_reported_minus_computed',(source_reported-computed)::text,'source_position_reported_sum',sum_reported::text,'positions',out_positions,'position_count',count_pos,'disclaimer_ar',disclaimer,'shared_book_cash_observation',shared_cash::text,'shared_book_cash_not_attributed',true,'capital_available',false,'cash_allocation_available',false,'source_history_complete',false,'complete_roi_available',false,'financial_posting',false,'fx_inferred',false);
end$$;
revoke all on function public.rpn_project(uuid,jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.retain_recovered_provider_native_observation(p_id uuid,p_owner uuid,p_manifest jsonb,p_payload jsonb,p_source_bytes bytea,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;digest text;old public.recovered_provider_native_observations%rowtype;
begin
 digest:=encode(sha256(convert_to(jsonb_build_array(p_manifest,p_payload)::text,'UTF8')),'hex');
 if actor is null or actor=p_owner or p_id is null or p_source_bytes is null or octet_length(p_source_bytes) not between 1 and 20000000 or encode(sha256(p_source_bytes),'hex') is distinct from p_manifest->>'source_sha256' or digest is distinct from p_digest then raise exception 'Exact source bytes and reviewed manifest required';end if;
 if p_manifest->>'source_type'<>'managed_report' and convert_from(p_source_bytes,'UTF8')::jsonb is distinct from p_payload then raise exception 'Exact captured connector payload required';end if;
 r:=public.rpn_project(p_owner,p_manifest,p_payload);
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_manifest->>'source_type'),221747));
 select * into old from public.recovered_provider_native_observations where id=p_id or (user_id=p_owner and source_type=p_manifest->>'source_type' and source_identity=p_manifest->>'source_identity');
 if found then if old.id=p_id and old.user_id=p_owner and old.intake_actor=actor and old.digest=digest and old.result=r then return jsonb_build_object('status','already_retained','financial_posting',false);end if;raise exception 'Conflicting provider source reference';end if;
 insert into public.recovered_provider_native_observations(id,user_id,source_type,source_identity,source_sha256,manifest,payload,result,digest,intake_actor) values(p_id,p_owner,p_manifest->>'source_type',p_manifest->>'source_identity',p_manifest->>'source_sha256',p_manifest,p_payload,r,digest,actor);
 return jsonb_build_object('status','retained_native_source_observation','financial_posting',false);
end$$;
revoke all on function public.retain_recovered_provider_native_observation(uuid,uuid,jsonb,jsonb,bytea,text) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_provider_native_observation(uuid,uuid,jsonb,jsonb,bytea,text) to finova_source_custodian;

create function public.confirm_recovered_provider_native_observation(p_id uuid,p_manifest jsonb,p_payload jsonb,p_source_bytes bytea,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();old public.recovered_provider_native_observations%rowtype;r jsonb;prior public.recovered_provider_native_confirmations%rowtype;
begin
 select * into old from public.recovered_provider_native_observations where id=p_id for update;
 if not found or actor is null or actor in(old.user_id,old.intake_actor) or p_source_bytes is null or encode(sha256(p_source_bytes),'hex') is distinct from old.source_sha256 or p_manifest is distinct from old.manifest or p_payload is distinct from old.payload or p_digest is distinct from old.digest or encode(sha256(convert_to(jsonb_build_array(p_manifest,p_payload)::text,'UTF8')),'hex') is distinct from old.digest then raise exception 'Separate exact source confirmation required';end if;
 if old.source_type<>'managed_report' and convert_from(p_source_bytes,'UTF8')::jsonb is distinct from p_payload then raise exception 'Exact captured connector payload required';end if;
 r:=public.rpn_project(old.user_id,p_manifest,p_payload);if r is distinct from old.result then raise exception 'Reviewed source scope changed';end if;
 select * into prior from public.recovered_provider_native_confirmations where observation_id=p_id;
 if found and (prior.reviewer_actor<>actor or prior.digest<>old.digest) then raise exception 'Conflicting source confirmation';end if;
 if not found then insert into public.recovered_provider_native_confirmations values(p_id,actor,old.digest,now());end if;
 return r||jsonb_build_object('persisted',true,'observation_id',p_id);
end$$;
revoke all on function public.confirm_recovered_provider_native_observation(uuid,jsonb,jsonb,bytea,text) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_provider_native_observation(uuid,jsonb,jsonb,bytea,text) to finova_source_reviewer;

create function public.read_my_recovered_provider_native_observations() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o public.recovered_provider_native_observations%rowtype;r jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved owner admin required';end if;
 for o in select distinct on(s.source_type) s.* from public.recovered_provider_native_observations s join public.recovered_provider_native_confirmations c on c.observation_id=s.id and c.digest=s.digest and c.reviewer_actor<>s.intake_actor and c.reviewer_actor<>s.user_id where s.user_id=u order by s.source_type,s.result->>'as_of' desc,s.created_at desc loop
  begin r:=public.rpn_project(o.user_id,o.manifest,o.payload);if r is distinct from o.result then raise exception 'Stale source-book crosswalk';end if;outrows:=outrows||jsonb_build_array(r||jsonb_build_object('observation_id',o.id));
  exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('observation_id',o.id,'source_type',o.source_type,'status','source_observation_scope_stale','financial_posting',false));end;
 end loop;return outrows;
end$$;
revoke all on function public.read_my_recovered_provider_native_observations() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_provider_native_observations() to authenticated;
