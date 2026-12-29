-- TEST ONLY. A reviewed source gap is not a matched transfer, new deposit, income, or cash posting.
create table public.recovered_global_route_exception_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,projection jsonb not null,digest text not null unique,created_at timestamptz default now(),check(user_id<>intake_actor));
create table public.recovered_global_route_exception_confirms(review_id uuid primary key references public.recovered_global_route_exception_reviews(id),reviewer uuid not null references auth.users(id),digest text not null,created_at timestamptz default now());
do $$declare t text;begin foreach t in array array['recovered_global_route_exception_reviews','recovered_global_route_exception_confirms'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_global_route_exception before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);
end loop;end$$;
create function public.global_route_exception_bytes(m jsonb,docs bytea[],att bytea) returns boolean language plpgsql immutable set search_path='' as $$
declare v jsonb;i int:=0;seen text[]:='{}';
begin
 if att is null or encode(sha256(att),'hex') is distinct from m->>'owner_evidence_sha'
 or jsonb_typeof(m->'documents') is distinct from 'array' or cardinality(docs) is distinct from jsonb_array_length(m->'documents')
 or cardinality(docs) not between 1 and 30 then return false;end if;
 for v in select value from jsonb_array_elements(m->'documents') loop i:=i+1;
  if docs[i] is null or coalesce(v->>'sha','')!~'^[a-f0-9]{64}$' or v->>'sha'=any(seen)
   or encode(sha256(docs[i]),'hex') is distinct from v->>'sha' then return false;end if;
  seen:=array_append(seen,v->>'sha');
 end loop;return true;
end$$;
create function public.global_route_exception_project(u uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare yr int;v jsonb;allrows jsonb:='[]';seen text[]:='{}';key text;hs text;total numeric:=0;accepted boolean;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin')
 or m->>'scope' is distinct from 'reviewed_unmatched_provider_deposits' or coalesce(m->>'year','')!~'^20[0-9]{2}$'
 or jsonb_typeof(m->'events') is distinct from 'array' or jsonb_array_length(m->'events') not between 1 and 500
 or coalesce(m->>'owner_evidence_sha','')!~'^[a-f0-9]{64}$' then raise exception 'Exact approved exception review required';end if;
 yr:=(m->>'year')::int;accepted:=coalesce((m->>'owner_accepts_review_with_exceptions')::boolean,false);
 if accepted and (coalesce(m->>'exception_followup_reference','')!~'^[a-zA-Z0-9_-]{5,80}$' or coalesce(m->>'approval_observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$') then raise exception 'Approved review requires separate exception follow-up and decision date';end if;
 for v in select value from jsonb_array_elements(m->'events') loop
  if length(coalesce(v->>'provider','')) not between 1 and 80 or coalesce(v->>'document_sha','')!~'^[a-f0-9]{64}$'
   or coalesce(v->>'page','')!~'^[1-9][0-9]*$' or coalesce(v->>'physical_line','')!~'^[1-9][0-9]*$' or coalesce(v->>'ordinal','')!~'^[1-9][0-9]*$'
   or coalesce(v->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or (v->>'date')::date not between make_date(yr,1,1) and make_date(yr,12,31)
   or coalesce(v->>'minor','')!~'^[1-9][0-9]{0,24}$' or v->>'currency' is distinct from 'SAR'
   or coalesce(v->>'channel','') not in('cash_deposit','apple_pay','broker_deposit','other_deposit')
   or v->>'state' is distinct from 'source_origin_unknown_owner_does_not_remember'
   or v->>'source_account_id' is not null or v->>'peer_transaction_id' is not null
   or not exists(select 1 from jsonb_array_elements(m->'documents') d where d->>'sha'=v->>'document_sha' and d->>'role'=v->>'provider')
  then raise exception 'Exact unmatched positive provider occurrence required; no invented peer';end if;
  key:=(v->>'document_sha')||':'||(v->>'page')||':'||(v->>'physical_line');
  hs:=encode(sha256(convert_to(key||':'||(v->>'ordinal')||':'||(v->>'date')||':'||(v->>'minor')||':'||(v->>'channel')||':'||coalesce(v->>'reference',''),'UTF8')),'hex');
  if key=any(seen) or hs is distinct from v->>'source_fingerprint' then raise exception 'Repeated or changed original provider occurrence';end if;
  seen:=array_append(seen,key);total:=total+(v->>'minor')::numeric;
  allrows:=allrows||jsonb_build_array(v||jsonb_build_object('relationship_matched',false,'source_account_id',null,'peer_transaction_id',null,'financial_posting',false));
 end loop;
 return jsonb_build_object('status','reviewed_unmatched_routes','year',yr,'unmatched_count',jsonb_array_length(allrows),'unmatched_source_minor',total::text,'rows',allrows,'source_ledger_amounts_preserved',true,'review_status',case when accepted then 'closed_with_tracked_exceptions' else 'awaiting_owner_decision' end,'review_accepted_with_exceptions',accepted,'approval_observed_at',case when accepted then m->>'approval_observed_at' else null end,'exception_followup_tracked',accepted,'relationship_closure',false,'global_aggregation_authority',false,'financial_posting',false);
end$$;
create function public.global_route_exception_retain(i uuid,u uuid,m jsonb,docs bytea[],att bytea) returns text language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();v jsonb;d text;
begin
 if i is null or a is null or a=u or not public.global_route_exception_bytes(m,docs,att) then raise exception 'Independent original source and owner evidence required';end if;
 v:=public.global_route_exception_project(u,m);d:=encode(sha256(convert_to(jsonb_build_array(u,m,v)::text,'UTF8')),'hex');
 insert into public.recovered_global_route_exception_reviews values(i,u,a,m,v,d,now());return d;
end$$;
create function public.global_route_exception_confirm(i uuid,d text,docs bytea[],att bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();r public.recovered_global_route_exception_reviews%rowtype;v jsonb;
begin
 select * into r from public.recovered_global_route_exception_reviews where id=i for update;
 if not found or a is null or a in(r.user_id,r.intake_actor) or d is distinct from r.digest or not public.global_route_exception_bytes(r.manifest,docs,att) then raise exception 'Independent matching source review required';end if;
 v:=public.global_route_exception_project(r.user_id,r.manifest);if v is distinct from r.projection then raise exception 'Source review changed';end if;
 insert into public.recovered_global_route_exception_confirms values(i,a,d,now());return v;
end$$;
create function public.read_my_global_route_exceptions() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();r record;v jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;
 for r in select z.* from public.recovered_global_route_exception_reviews z join public.recovered_global_route_exception_confirms c on c.review_id=z.id and c.digest=z.digest and c.reviewer not in(z.user_id,z.intake_actor) where z.user_id=u order by z.created_at desc loop
  v:=public.global_route_exception_project(u,r.manifest);if v is distinct from r.projection then v:=jsonb_build_object('status','held_changed_route_review','financial_posting',false);end if;outrows:=outrows||jsonb_build_array(v||jsonb_build_object('review_id',r.id));
 end loop;return outrows;
end$$;
revoke all on function public.global_route_exception_bytes(jsonb,bytea[],bytea),public.global_route_exception_project(uuid,jsonb),public.global_route_exception_retain(uuid,uuid,jsonb,bytea[],bytea),public.global_route_exception_confirm(uuid,text,bytea[],bytea),public.read_my_global_route_exceptions() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.global_route_exception_retain(uuid,uuid,jsonb,bytea[],bytea) to finova_source_custodian;
grant execute on function public.global_route_exception_confirm(uuid,text,bytea[],bytea) to finova_source_reviewer;
grant execute on function public.read_my_global_route_exceptions() to authenticated;
