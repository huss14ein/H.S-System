-- TEST ONLY: institution-level managed external bank flows. No financial journal or FX allocation.
create table public.recovered_managed_external_flow_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),
 intake_actor uuid not null references auth.users(id), manifest jsonb not null,
 projection jsonb not null,digest text not null unique,created_at timestamptz default now(),
 check(user_id<>intake_actor));
create table public.recovered_managed_external_flow_confirms(
 review_id uuid primary key references public.recovered_managed_external_flow_reviews(id),
 reviewer uuid not null references auth.users(id),digest text not null,created_at timestamptz default now());
do $$declare t text;begin foreach t in array array['recovered_managed_external_flow_reviews','recovered_managed_external_flow_confirms'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_managed_external_flow before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);
end loop;end$$;
create function public.managed_external_flow_project(u uuid,m jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare yr int; c record; x jsonb; n record; seen integer[]:='{}'; actual jsonb:='[]'; total numeric:=0; counted integer:=0; out_total numeric:=0; out_count int:=0; v numeric; withheld text; no_withdrawal boolean;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin')
 or m->>'scope' is distinct from 'managed_institution_external_bank_flows_only'
 or coalesce(m->>'year','')!~'^20[0-9]{2}$'
 or coalesce(m->>'bank_sha','')!~'^[0-9a-f]{64}$'
 or coalesce(m->>'owner_attestation_sha','')!~'^[0-9a-f]{64}$'
 or coalesce(m->>'provider_receipt_sha','')!~'^[0-9a-f]{64}$'
 or m->>'currency' is distinct from 'SAR'
 or coalesce(m->>'owner_confirmed_supplied_flows','')<>'true'
 or jsonb_typeof(m->'flows') is distinct from 'array'
 or jsonb_array_length(m->'flows') not between 1 and 500
 then raise exception 'Exact approved source and owner evidence required'; end if;
 yr:=(m->>'year')::int; no_withdrawal:=coalesce((m->>'owner_attested_no_withdrawal_in_year')::boolean,false);
 select c0.* into c from public.recovered_native_bank_statement_commits c0
 join public.recovered_native_bank_statement_reviews r on r.id=c0.review_id and r.user_id=c0.user_id
 join public.recovered_native_bank_statement_confirmations cf on cf.review_id=r.id and cf.digest=r.digest and cf.reviewer_actor not in(r.user_id,r.intake_actor)
 where c0.user_id=u and c0.issuer_sha256=m->>'bank_sha' and c0.review_id=(m->>'bank_review_id')::uuid
 and c0.from_date=make_date(yr,1,1);
 if not found then raise exception 'Confirmed owner bank source registry required';end if;
 for x in select value from jsonb_array_elements(m->'flows') loop
  if coalesce(x->>'ordinal','')!~'^[1-9][0-9]{0,5}$' or (x->>'ordinal')::int=any(seen)
  or coalesce(x->>'basis','') not in('owner_confirmed_recipient','original_provider_receipt')
  or coalesce(x->>'direction','') not in('deposit','withdrawal')
  or coalesce(x->>'source_hash','')!~'^[a-f0-9]{64}$'
  or coalesce(x->>'signed_minor','')!~'^-?[1-9][0-9]{0,24}$'
  then raise exception 'Distinct dated native source evidence required';end if;
  seen:=array_append(seen,(x->>'ordinal')::int);
  select * into n from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=(x->>'ordinal')::int;
  if not found or n.ordinal>c.issuer_count or n.source_hash is distinct from x->>'source_hash'
    or n.signed_minor<>(x->>'signed_minor')::numeric or (n.source->>'date') is distinct from (x->>'date') or (n.source->>'time') is distinct from (x->>'time')
    or (n.source->>'date')::date not between make_date(yr,1,1) and c.issuer_through
    or (x->>'direction'='deposit' and n.signed_minor>=0) or (x->>'direction'='withdrawal' and n.signed_minor<=0)
  then raise exception 'Native bank occurrence changed';end if;
  v:=abs(n.signed_minor);
  if x->>'direction'='deposit' then total:=total+v;counted:=counted+1;else out_total:=out_total+v;out_count:=out_count+1;end if;
  actual:=actual||jsonb_build_array(jsonb_build_object('ordinal',n.ordinal,'date',n.source->>'date','time',n.source->>'time','minor',v::text,'direction',x->>'direction','basis',x->>'basis','source_hash',n.source_hash));
 end loop;
 if no_withdrawal and out_count<>0 then raise exception 'Owner no-withdrawal attestation contradicts dated source';end if;
 withheld:=case when no_withdrawal then 'Owner confirmed no withdrawal in the reviewed annual list; undated lifetime withdrawals are kept outside this annual source scope.' when out_count=0 then 'No dated withdrawal identified in this bank source; provider lifetime withdrawals require separate date evidence.' else 'Bank-source withdrawals only; provider native settlement and FX require separate evidence.' end;
 return jsonb_build_object('status','reviewed_managed_external_bank_flows','year',yr,'bank_cutoff',c.issuer_through,'owner_confirmed_supplied_flows',true,'owner_attested_no_withdrawal_in_year',no_withdrawal,'bank_rows_reviewed',c.issuer_count,
 'deposit_count',counted,'deposit_minor',total::text,'withdrawal_rows_identified',out_count,'withdrawal_minor_identified',out_total::text,'withdrawal_scope_warning',withheld,
 'rows',actual,'portfolio_allocation',null,'provider_native_withdrawal_total',null,'opening_market_value',null,'annual_roi',null,'global_aggregation_authority',false,'financial_posting',false);
end$$;
create function public.managed_external_flow_retain(i uuid,u uuid,m jsonb,bank bytea,attestation bytea,receipt bytea) returns text
language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();p jsonb;d text;
begin
 if a is null or a=u or i is null or bank is null or attestation is null or receipt is null
  or encode(sha256(bank),'hex') is distinct from m->>'bank_sha'
  or encode(sha256(attestation),'hex') is distinct from m->>'owner_attestation_sha'
  or encode(sha256(receipt),'hex') is distinct from m->>'provider_receipt_sha'
 then raise exception 'Exact original bank, attestation and receipt bytes required';end if;
 p:=public.managed_external_flow_project(u,m); d:=encode(sha256(convert_to(jsonb_build_array(u,m,p)::text,'UTF8')),'hex');
 insert into public.recovered_managed_external_flow_reviews values(i,u,a,m,p,d,now());return d;
end$$;
create function public.managed_external_flow_confirm(i uuid,d text,bank bytea,attestation bytea,receipt bytea) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();r public.recovered_managed_external_flow_reviews%rowtype;p jsonb;
begin
 select * into r from public.recovered_managed_external_flow_reviews where id=i for update;
 if not found or a is null or a in(r.user_id,r.intake_actor) or d is distinct from r.digest
 or bank is null or attestation is null or receipt is null
 or encode(sha256(bank),'hex') is distinct from r.manifest->>'bank_sha'
 or encode(sha256(attestation),'hex') is distinct from r.manifest->>'owner_attestation_sha'
 or encode(sha256(receipt),'hex') is distinct from r.manifest->>'provider_receipt_sha'
 then raise exception 'Independent matching evidence required';end if;
 p:=public.managed_external_flow_project(r.user_id,r.manifest);
 if p is distinct from r.projection then raise exception 'Source scope changed';end if;
 insert into public.recovered_managed_external_flow_confirms values(i,a,d,now());return p;
end$$;
create function public.read_my_managed_external_flows() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();r record;v jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;
 for r in select rr.* from public.recovered_managed_external_flow_reviews rr join public.recovered_managed_external_flow_confirms c on c.review_id=rr.id and c.digest=rr.digest and c.reviewer not in(rr.user_id,rr.intake_actor) where rr.user_id=u order by created_at desc loop
  begin
   v:=public.managed_external_flow_project(u,r.manifest);
   if v is distinct from r.projection then raise exception 'Source scope changed';end if;
   outrows:=outrows||jsonb_build_array(v||jsonb_build_object('review_id',r.id));
  exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',r.id,'status','held_stale_managed_external_flows','financial_posting',false));
  end;
 end loop;
 return outrows;
end$$;
revoke all on function public.managed_external_flow_project(uuid,jsonb),public.managed_external_flow_retain(uuid,uuid,jsonb,bytea,bytea,bytea),public.managed_external_flow_confirm(uuid,text,bytea,bytea,bytea),public.read_my_managed_external_flows() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.managed_external_flow_retain(uuid,uuid,jsonb,bytea,bytea,bytea) to finova_source_custodian;
grant execute on function public.managed_external_flow_confirm(uuid,text,bytea,bytea,bytea) to finova_source_reviewer;
grant execute on function public.read_my_managed_external_flows() to authenticated;
