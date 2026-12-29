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
