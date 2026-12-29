-- TEST ONLY: source-native monthly screenshots and owner attestation, read-only projection.
-- Does not create or change any account, trade, cash, dividend, lot or opening balance.
create table public.recovered_provider_cash_activity_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,
 result jsonb not null,digest text not null,created_at timestamptz not null default now(),unique(user_id,digest),check(user_id<>intake_actor));
create table public.recovered_provider_cash_activity_confirmations(
 review_id uuid primary key references public.recovered_provider_cash_activity_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default now());
alter table public.recovered_provider_cash_activity_reviews enable row level security;
alter table public.recovered_provider_cash_activity_confirmations enable row level security;
revoke all on public.recovered_provider_cash_activity_reviews,public.recovered_provider_cash_activity_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_provider_cash_activity_review before update or delete on public.recovered_provider_cash_activity_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_provider_cash_activity_confirmation before update or delete on public.recovered_provider_cash_activity_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();

create function public.rpcar_verify_bytes(m jsonb,b bytea[],att bytea) returns void language plpgsql immutable set search_path='' as $$
declare d jsonb;i int:=0;
begin
 if jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents') not between 1 and 24 or cardinality(b) is distinct from jsonb_array_length(m->'documents') or att is null or encode(sha256(att),'hex') is distinct from m->'attestation'->>'sha256' then raise exception 'Exact original screenshot and owner attestation bytes required';end if;
 for d in select value from jsonb_array_elements(m->'documents') loop
   i:=i+1;if octet_length(b[i]) is distinct from (d->>'size_bytes')::int or encode(sha256(b[i]),'hex') is distinct from d->>'sha256' or substring(b[i] from 1 for 8) is distinct from decode('89504e470d0a1a0a','hex') then raise exception 'Original PNG bytes mismatch';end if;
 end loop;
end$$;
revoke all on function public.rpcar_verify_bytes(jsonb,bytea[],bytea) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.rpcar_project(u uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare yr int:=(m->>'year')::int;obs date:=(m->>'observed_date')::date;d jsonb;r jsonb;sha text;kind text;symbol text;dt date;tm text;amt numeric;scope text;seq int;mn int;key text;seen text[]:='{}';months_local int[]:='{}';months_fund int[]:='{}';empty_months int[]:='{}';rows_out jsonb:='[]';local_count int:=0;fund_count int:=0;local_div_count int:=0;local_div_missing int:=0;local_buy_count int:=0;local_dep_count int:=0;fund_missing int:=0;local_div numeric:=0;local_missing_div numeric:=0;local_buy numeric:=0;local_dep numeric:=0;fund_buy numeric:=0;fund_missing_amount numeric:=0;local_net numeric;local_cash numeric;fund_cash numeric;local_o public.recovered_provider_native_observations%rowtype;fund_o public.recovered_provider_native_observations%rowtype;lc jsonb;fc jsonb;lp uuid;fp uuid;bs text;matches uuid[];buys uuid[];divs uuid[];state text;month_complete boolean;
begin
 if u is null or yr not between 2000 and 2100 or obs is null or extract(year from obs)<>yr or m->>'scope' is distinct from 'monthly_cash_screenshot_review' or m->'attestation'->>'classification' is distinct from 'owner_confirmed_year_scope_and_reinvestment' or m->'attestation'->>'source_ref' is null or coalesce(m->'attestation'->>'sha256','')!~'^[0-9a-f]{64}$' or m->'attestation'->>'local_month_views_complete' is distinct from 'true' or m->'attestation'->>'fund_purchases_all_reinvested' is distinct from 'true' or jsonb_typeof(m->'attestation'->'local_empty_months') is distinct from 'array' or jsonb_typeof(m->'documents') is distinct from 'array' then raise exception 'Explicit owner scope and native monthly source review required';end if;
 select * into local_o from public.recovered_provider_native_observations o where o.id=(m->>'local_current_observation_id')::uuid and o.user_id=u and o.source_type='local_brokerage' and exists(select 1 from public.recovered_provider_native_confirmations c where c.observation_id=o.id and c.digest=o.digest and c.reviewer_actor<>o.intake_actor and c.reviewer_actor<>u);
 if not found then raise exception 'Independent native local current source required';end if;
 select * into fund_o from public.recovered_provider_native_observations o where o.id=(m->>'fund_current_observation_id')::uuid and o.user_id=u and o.source_type='asset_management' and exists(select 1 from public.recovered_provider_native_confirmations c where c.observation_id=o.id and c.digest=o.digest and c.reviewer_actor<>o.intake_actor and c.reviewer_actor<>u);
 if not found then raise exception 'Independent native fund current source required';end if;
 lc:=public.rpn_project(u,local_o.manifest,local_o.payload);fc:=public.rpn_project(u,fund_o.manifest,fund_o.payload);
 if lc is distinct from local_o.result or fc is distinct from fund_o.result or lc->>'status'<>'source_native_dated_observation' or fc->>'status'<>'source_native_dated_observation' or (lc->>'as_of')::timestamptz::date<>obs or (fc->>'as_of')::timestamptz::date<>obs then raise exception 'Current source observation stale or cutoff differs';end if;
 local_cash:=public.rpn_amount(lc,'source_cash')*100;fund_cash:=public.rpn_amount(fc,'source_cash')*100;if local_cash<>trunc(local_cash) or fund_cash<>trunc(fund_cash) then raise exception 'Native source cash precision not representable in minor units';end if;local_cash:=trunc(local_cash);fund_cash:=trunc(fund_cash);
 lp:=(local_o.manifest->>'book_portfolio_id')::uuid;fp:=(fund_o.manifest->>'book_portfolio_id')::uuid;
 for d in select value from jsonb_array_elements(m->'documents') loop
  scope:=d->>'scope';sha:=d->>'sha256';mn:=(d->>'month')::int;if coalesce(sha,'')!~'^[0-9a-f]{64}$' or sha=any(seen) or mn is null or mn not between 1 and 12 or mn>extract(month from obs) or jsonb_typeof(d->'rows') is distinct from 'array' or jsonb_array_length(d->'rows') not between 1 and 500 or coalesce(d->>'library_ref','')='' then raise exception 'Distinct original monthly screenshot source required';end if;seen:=array_append(seen,sha);
  if scope='local_brokerage' then if mn=any(months_local) then raise exception 'Duplicate local month';end if;months_local:=array_append(months_local,mn);
  elsif scope='asset_management' then if mn=any(months_fund) then raise exception 'Duplicate fund month';end if;months_fund:=array_append(months_fund,mn);
  else raise exception 'Unsupported native cash scope';end if;
  seq:=0;for r in select value from jsonb_array_elements(d->'rows') loop
    seq:=seq+1;dt:=(r->>'cash_date')::date;tm:=r->>'display_time';kind:=r->>'kind';symbol:=coalesce(r->>'symbol','');amt:=public.rpn_amount(r,'signed_minor');if dt is null or kind is null or amt=0 or amt<>trunc(amt) or extract(year from dt)<>yr or extract(month from dt)<>mn or dt>obs or coalesce(tm,'')!~'^([01][0-9]|2[0-3]):[0-5][0-9]$' or (r->>'ordinal')::int is distinct from seq then raise exception 'Exact original cash occurrence date/amount/ordinal required';end if;
    key:=sha||':'||seq;if (scope||':'||dt::text||':'||tm||':'||kind||':'||symbol||':'||amt::text)=any(seen) then raise exception 'Duplicate source cash occurrence';end if;seen:=array_append(seen,scope||':'||dt::text||':'||tm||':'||kind||':'||symbol||':'||amt::text);matches:='{}';buys:='{}';divs:='{}';
    if scope='local_brokerage' then
     local_count:=local_count+1;
     if kind in('dividend','purchase') then select z->>'book_symbol' into bs from jsonb_array_elements(local_o.manifest->'book_map') z where z->>'source_key'=symbol;if bs is null then raise exception 'Unmapped source security';end if;
       select coalesce(array_agg(t.id order by t.id),'{}') into matches from public.investment_transactions t where t.user_id=u and t.portfolio_id=lp and t.symbol=bs and t.currency='SAR' and t.type=case when kind='dividend' then 'dividend' else 'buy' end and t.date=dt::text and t.total=abs(amt)/100;
     elsif kind='internal_source_deposit' and symbol='' and amt>0 then select coalesce(array_agg(t.id order by t.id),'{}') into matches from public.investment_transactions t where t.user_id=u and t.portfolio_id=lp and t.currency='SAR' and t.type='deposit' and t.date=dt::text and t.total=amt/100;
     else raise exception 'Unsupported local source cash occurrence';end if;
     if cardinality(matches)>1 then raise exception 'Ambiguous book occurrence';end if;
     state:=case when cardinality(matches)=1 then 'exact_source_cash_book_match' else 'source_cash_only_not_posted' end;
     if kind='dividend' and amt>0 then local_div:=local_div+amt;local_div_count:=local_div_count+1;if cardinality(matches)=0 then local_div_missing:=local_div_missing+1;local_missing_div:=local_missing_div+amt;end if;
     elsif kind='purchase' and amt<0 then local_buy:=local_buy-amt;local_buy_count:=local_buy_count+1;
     elsif kind='internal_source_deposit' and amt>0 then local_dep:=local_dep+amt;local_dep_count:=local_dep_count+1;
     else raise exception 'Source cash sign conflicts with label';end if;
    else
     if kind<>'reinvested_purchase' or amt>=0 or symbol='' then raise exception 'Owner-attested reinvestment purchase debit required';end if;
     select z->>'book_symbol' into bs from jsonb_array_elements(fund_o.manifest->'book_map') z where z->>'source_key'=symbol;if bs is null then raise exception 'Unmapped native fund';end if;
     select coalesce(array_agg(t.id order by t.id) filter(where t.type='buy'),'{}'),coalesce(array_agg(t.id order by t.id) filter(where t.type='dividend'),'{}') into buys,divs from public.investment_transactions t where t.user_id=u and t.portfolio_id=fp and t.symbol=bs and t.currency='SAR' and t.type in('buy','dividend') and substring(t.date from 1 for 7)=substring(dt::text from 1 for 7) and t.total=abs(amt)/100;
     if cardinality(buys)>1 or cardinality(divs)>1 then raise exception 'Ambiguous reinvestment book pair';end if;
     fund_count:=fund_count+1;fund_buy:=fund_buy-amt;state:=case when cardinality(buys)=1 and cardinality(divs)=1 then 'same_month_amount_book_pair_execution_date_unproven' when cardinality(buys)=0 and cardinality(divs)=0 then 'source_reinvestment_cash_pair_missing_book' else 'partial_book_pair_hold' end;
     if state='source_reinvestment_cash_pair_missing_book' then fund_missing:=fund_missing+1;fund_missing_amount:=fund_missing_amount-amt;end if;
    end if;
    rows_out:=rows_out||jsonb_build_array(jsonb_build_object('scope',scope,'source_occurrence',key,'cash_date',dt::text,'display_time',tm,'time_zone',null,'kind',kind,'symbol',symbol,'signed_minor',amt::text,'book_state',state,'book_match_ids',matches,'book_buy_ids',buys,'book_dividend_ids',divs,'execution_date',null,'settlement_date',null,'units',null,'fees',null,'financial_posting',false));
  end loop;
 end loop;
 for r in select value from jsonb_array_elements(m->'attestation'->'local_empty_months') loop mn:=(r#>>'{}')::int;if mn not between 1 and extract(month from obs) or mn=any(months_local) or mn=any(empty_months) then raise exception 'Conflicting owner-attested empty local month';end if;empty_months:=array_append(empty_months,mn);end loop;
 month_complete:=cardinality(months_local)+cardinality(empty_months)=extract(month from obs) and cardinality(months_fund)=extract(month from obs);
 if not month_complete then raise exception 'All elapsed monthly views or owner-attested local empty months required';end if;
 -- A cash row/legacy match is not a trade execution and owner-confirmed reinvestment is not an external contribution.
 local_net:=local_div-local_buy+local_dep;
 return jsonb_build_object('year',yr,'observed_date',obs::text,'status','reviewed_monthly_cash_scope_owner_attested','local_months',months_local,'local_empty_months',empty_months,'fund_months',months_fund,'owner_attested_cash_scope_complete',true,'independent_opening_statement',false,'local_cash_minor',local_cash::text,'local_source_rows',local_count,'local_dividend_count',local_div_count,'local_dividend_minor',local_div::text,'local_missing_dividend_count',local_div_missing,'local_missing_dividend_minor',local_missing_div::text,'local_purchase_count',local_buy_count,'local_purchase_minor',local_buy::text,'local_internal_source_deposit_count',local_dep_count,'local_internal_source_deposit_minor',local_dep::text,'local_source_net_minor',local_net::text,'local_opening_cash_derived_minor',(local_cash-local_net)::text,'opening_cash_independently_verified',false,'fund_cash_minor',fund_cash::text,'fund_source_purchase_count',fund_count,'fund_reinvested_minor',fund_buy::text,'fund_missing_book_pair_count',fund_missing,'fund_missing_book_pair_minor',fund_missing_amount::text,'fund_owner_attested_reinvested_distribution_minor',fund_buy::text,'fund_external_capital_from_reinvestment_minor','0','separate_fund_credit_line_proven',false,'trade_execution_history_complete',false,'cost_lot_basis_complete',false,'annual_roi_available',false,'global_aggregation_authority',false,'financial_posting',false,'rows',rows_out);
end$$;
revoke all on function public.rpcar_project(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.retain_provider_cash_activity_review(p_id uuid,p_owner uuid,p_manifest jsonb,p_source_bytes bytea[],p_attestation_bytes bytea)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;dg text;old public.recovered_provider_cash_activity_reviews%rowtype;
begin
 if actor is null or actor=p_owner then raise exception 'Independent source custodian required';end if;
 perform public.rpcar_verify_bytes(p_manifest,p_source_bytes,p_attestation_bytes);r:=public.rpcar_project(p_owner,p_manifest);dg:=encode(sha256(convert_to(p_manifest::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_manifest->>'year'),871027));
 select * into old from public.recovered_provider_cash_activity_reviews where id=p_id or (user_id=p_owner and digest=dg);
 if found then if old.id=p_id and old.user_id=p_owner and old.intake_actor=actor and old.result=r and old.digest=dg then return jsonb_build_object('status','already_retained','digest',dg);end if;raise exception 'Conflicting review identity';end if;
 insert into public.recovered_provider_cash_activity_reviews(id,user_id,intake_actor,manifest,result,digest) values(p_id,p_owner,actor,p_manifest,r,dg);return jsonb_build_object('status','retained','digest',dg);
end$$;
revoke all on function public.retain_provider_cash_activity_review(uuid,uuid,jsonb,bytea[],bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_provider_cash_activity_review(uuid,uuid,jsonb,bytea[],bytea) to finova_source_custodian;
create function public.confirm_provider_cash_activity_review(p_id uuid,p_digest text,p_source_bytes bytea[],p_attestation_bytes bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();old public.recovered_provider_cash_activity_reviews%rowtype;r jsonb;prior public.recovered_provider_cash_activity_confirmations%rowtype;
begin
 select * into old from public.recovered_provider_cash_activity_reviews where id=p_id for update;
 if not found or actor is null or actor in(old.user_id,old.intake_actor) or old.digest is distinct from p_digest or encode(sha256(convert_to(old.manifest::text,'UTF8')),'hex')<>old.digest then raise exception 'Independent exact reviewer required';end if;
 perform public.rpcar_verify_bytes(old.manifest,p_source_bytes,p_attestation_bytes);r:=public.rpcar_project(old.user_id,old.manifest);
 if r is distinct from old.result then raise exception 'Source/book preimage changed';end if;
 select * into prior from public.recovered_provider_cash_activity_confirmations where review_id=p_id;
 if found and (prior.reviewer_actor<>actor or prior.digest<>p_digest) then raise exception 'Conflicting reviewer';end if;
 if not found then insert into public.recovered_provider_cash_activity_confirmations(review_id,reviewer_actor,digest) values(p_id,actor,p_digest);end if;
 return r;
end$$;
revoke all on function public.confirm_provider_cash_activity_review(uuid,text,bytea[],bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_provider_cash_activity_review(uuid,text,bytea[],bytea) to finova_source_reviewer;
create function public.read_my_provider_cash_activity_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o public.recovered_provider_cash_activity_reviews%rowtype;r jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved owner admin required';end if;
 for o in select distinct on(s.manifest->>'year') s.* from public.recovered_provider_cash_activity_reviews s join public.recovered_provider_cash_activity_confirmations c on c.review_id=s.id and c.digest=s.digest and c.reviewer_actor<>s.intake_actor and c.reviewer_actor<>s.user_id where s.user_id=u order by s.manifest->>'year',s.manifest->>'observed_date' desc,s.created_at desc loop
  begin r:=public.rpcar_project(u,o.manifest);if r is distinct from o.result then raise exception 'Stale source/book review';end if;outrows:=outrows||jsonb_build_array(r||jsonb_build_object('review_id',o.id));exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',o.id,'status','source_review_stale','financial_posting',false));end;
 end loop;return outrows;
end$$;
revoke all on function public.read_my_provider_cash_activity_reviews() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_provider_cash_activity_reviews() to authenticated;
