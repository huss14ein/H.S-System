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
