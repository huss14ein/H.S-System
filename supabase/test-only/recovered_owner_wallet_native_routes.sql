-- TEST ONLY. Owner-attested links pair existing immutable wallet and bank native
-- rows. They do not post a bank movement, transfer, fee, income or capital.
create table public.recovered_owner_wallet_route_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),
 plan jsonb not null,projection jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_owner_wallet_route_confirmations(
 review_id uuid primary key references public.recovered_owner_wallet_route_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_owner_wallet_route_commits(
 review_id uuid primary key references public.recovered_owner_wallet_route_reviews(id),user_id uuid not null references auth.users(id),digest text not null);
create table public.recovered_owner_wallet_route_members(
 review_id uuid not null references public.recovered_owner_wallet_route_commits(review_id),user_id uuid not null references auth.users(id),
 report_id uuid not null,wallet_ordinal int not null,wallet_sha text not null,bank_review_id uuid not null,bank_ordinal int not null,
 bank_document_sha text not null,bank_source_sha text not null,wallet_date date not null,bank_date date not null,amount_minor bigint not null check(amount_minor>0),
 primary key(report_id,wallet_ordinal),unique(user_id,bank_document_sha,bank_ordinal),unique(user_id,bank_source_sha),
 foreign key(report_id,wallet_ordinal) references public.source_native_recovery_rows(report_id,ordinal),
 foreign key(bank_review_id,bank_ordinal) references public.recovered_native_bank_statement_rows(review_id,ordinal));
do $$declare t text;begin foreach t in array array['recovered_owner_wallet_route_reviews','recovered_owner_wallet_route_confirmations','recovered_owner_wallet_route_commits','recovered_owner_wallet_route_members'] loop
 execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_owner_wallet_routes before update or delete on public.%I for each row execute function public.deny_source_native_recovery_mutation()',t);
end loop;end$$;
create function public.project_recovered_owner_wallet_routes(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare r public.source_native_recovery_reports%rowtype;b public.recovered_native_bank_statement_commits%rowtype;x jsonb;w public.source_native_recovery_rows%rowtype;n public.recovered_native_bank_statement_rows%rowtype;result jsonb:='[]';ws int[]:='{}';bs int[]:='{}';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or coalesce(p->>'owner_confirmation_ref','')='' or coalesce(p->>'owner_message_sha256','')!~'^[a-f0-9]{64}$' or jsonb_typeof(p->'pairs') is distinct from 'array' or jsonb_array_length(p->'pairs') not between 1 and 100 then raise exception 'Owner-attested wallet source plan required';end if;
 select * into r from public.source_native_recovery_reports where id=(p->>'report_id')::uuid and user_id=u and source_type='wallet';
 if not found or not exists(select 1 from public.source_wallet_account_authority_commits c where c.report_id=r.id and c.user_id=u) then raise exception 'Verified native wallet authority required';end if;
 select * into b from public.recovered_native_bank_statement_commits where review_id=(p->>'bank_review_id')::uuid and user_id=u;
 if not found or b.account_id=r.account_id or not exists(select 1 from public.accounts where id=b.account_id and user_id=u and type='Checking' and currency='SAR') or not exists(select 1 from public.recovered_native_bank_statement_reviews z join public.recovered_native_bank_statement_confirmations c on c.review_id=z.id and c.digest=z.digest and c.reviewer_actor not in(u,z.intake_actor) where z.id=b.review_id and z.user_id=u) then raise exception 'Independently approved distinct personal bank source required';end if;
 for x in select value from jsonb_array_elements(p->'pairs') order by (value->>'wallet_ordinal')::int loop
  select * into w from public.source_native_recovery_rows where report_id=r.id and ordinal=(x->>'wallet_ordinal')::int;
  if not found or w.kind<>'external_deposit' or w.amount_minor<=0 or w.sha is distinct from x->>'wallet_sha' or w.ordinal=any(ws) then raise exception 'Exact distinct wallet deposit source required';end if;
  select * into n from public.recovered_native_bank_statement_rows where review_id=b.review_id and ordinal=(x->>'bank_ordinal')::int;
  if not found or n.ordinal=any(bs) or n.ordinal>b.issuer_count or n.source->>'basis'<>'issuer' or n.source->>'source_class'<>'sukuk_wallet_transfer' or n.source->>'source_kind'<>'Online purchase Apple pay (Domestic)' or jsonb_typeof(n.source->'peer') is distinct from 'null' or n.source_hash is distinct from x->>'bank_source_sha' or n.source_hash is distinct from encode(sha256(convert_to(b.issuer_sha256||':'||n.ordinal::text||':'||n.signed_minor::text||':'||n.running_minor::text,'UTF8')),'hex') or n.signed_minor<>-w.amount_minor or (n.source->>'date')::date-w.event_date not between 0 and 1 or (x->>'wallet_date')::date is distinct from w.event_date or (x->>'bank_date')::date is distinct from (n.source->>'date')::date or (x->>'amount_minor')::bigint is distinct from w.amount_minor then raise exception 'Bank source amount, physical identity, classification or exact one-day alias differs';end if;
  ws:=array_append(ws,w.ordinal);bs:=array_append(bs,n.ordinal);
  result:=result||jsonb_build_array(jsonb_build_object('report_id',r.id,'wallet_ordinal',w.ordinal,'wallet_sha',w.sha,'bank_review_id',b.review_id,'bank_ordinal',n.ordinal,'bank_document_sha',b.issuer_sha256,'bank_source_sha',n.source_hash,'wallet_date',w.event_date,'bank_date',(n.source->>'date')::date,'amount_minor',w.amount_minor::text));
 end loop;
 return result;
end$$;
revoke all on function public.project_recovered_owner_wallet_routes(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.review_recovered_owner_wallet_routes(p_id uuid,p_user uuid,p_plan jsonb,p_owner_message bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();projection jsonb;dg text;
begin
 if actor is null or actor=p_user or p_owner_message is null or encode(sha256(p_owner_message),'hex') is distinct from p_plan->>'owner_message_sha256' then raise exception 'Exact owner confirmation bytes and independent intake required';end if;
 projection:=public.project_recovered_owner_wallet_routes(p_user,p_plan);dg:=encode(sha256(convert_to(jsonb_build_array(p_user,p_plan,projection)::text,'UTF8')),'hex');
 insert into public.recovered_owner_wallet_route_reviews values(p_id,p_user,actor,p_plan,projection,dg);return dg;
end$$;
revoke all on function public.review_recovered_owner_wallet_routes(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.review_recovered_owner_wallet_routes(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_owner_wallet_routes(p_id uuid,p_digest text,p_owner_message bytea) returns void language plpgsql security definer set search_path='' as $$
declare x public.recovered_owner_wallet_route_reviews%rowtype;actor uuid:=auth.uid();
begin
 select * into x from public.recovered_owner_wallet_route_reviews where id=p_id;
 if not found or actor is null or actor in(x.user_id,x.intake_actor) or x.digest is distinct from p_digest or p_owner_message is null or encode(sha256(p_owner_message),'hex') is distinct from x.plan->>'owner_message_sha256' or public.project_recovered_owner_wallet_routes(x.user_id,x.plan) is distinct from x.projection then raise exception 'Independent owner-attested source review required';end if;
 insert into public.recovered_owner_wallet_route_confirmations values(p_id,actor,p_digest);
end$$;
revoke all on function public.confirm_recovered_owner_wallet_routes(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_owner_wallet_routes(uuid,text,bytea) to finova_source_reviewer;
create function public.commit_recovered_owner_wallet_routes(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();x public.recovered_owner_wallet_route_reviews%rowtype;v jsonb;rows jsonb;
begin
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.source_wallet_route_reviews,public.recovered_owner_wallet_route_members in share row exclusive mode;
 select * into x from public.recovered_owner_wallet_route_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.recovered_owner_wallet_route_confirmations c where c.review_id=p_id and c.digest=p_digest and c.reviewer_actor not in(u,x.intake_actor)) then raise exception 'Independent confirmation and owner authorization required';end if;
 rows:=public.project_recovered_owner_wallet_routes(u,x.plan);if rows is distinct from x.projection then raise exception 'Reviewed source relationship stale';end if;
 if exists(select 1 from public.recovered_owner_wallet_route_commits where review_id=p_id) then return jsonb_build_object('status','already_committed','count',jsonb_array_length(rows),'financial_posting',false);end if;
 insert into public.recovered_owner_wallet_route_commits values(p_id,u,p_digest);
 for v in select value from jsonb_array_elements(rows) loop
  if exists(select 1 from public.source_wallet_route_reviews z where (z.report_id=(v->>'report_id')::uuid and z.wallet_ordinal=(v->>'wallet_ordinal')::int) or (z.user_id=u and z.peer_document_sha=v->>'bank_document_sha' and z.peer_ordinal=v->>'bank_ordinal') or (z.user_id=u and z.peer_source_sha=v->>'bank_source_sha')) then raise exception 'Source already has independently reviewed wallet relationship';end if;
  insert into public.recovered_owner_wallet_route_members values(p_id,u,(v->>'report_id')::uuid,(v->>'wallet_ordinal')::int,v->>'wallet_sha',(v->>'bank_review_id')::uuid,(v->>'bank_ordinal')::int,v->>'bank_document_sha',v->>'bank_source_sha',(v->>'wallet_date')::date,(v->>'bank_date')::date,(v->>'amount_minor')::bigint);
 end loop;
 return jsonb_build_object('status','committed','count',jsonb_array_length(rows),'financial_posting',false);
end$$;
revoke all on function public.commit_recovered_owner_wallet_routes(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.commit_recovered_owner_wallet_routes(uuid,text) to authenticated;
create function public.reject_duplicate_owner_wallet_route() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.recovered_owner_wallet_route_members m where (m.report_id=new.report_id and m.wallet_ordinal=new.wallet_ordinal) or (m.user_id=new.user_id and m.bank_document_sha=new.peer_document_sha and m.bank_ordinal::text=new.peer_ordinal) or (m.user_id=new.user_id and m.bank_source_sha=new.peer_source_sha)) then raise exception 'Native wallet relationship already reviewed';end if;return new;end$$;
revoke all on function public.reject_duplicate_owner_wallet_route() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger reject_duplicate_owner_wallet_route before insert on public.source_wallet_route_reviews for each row execute function public.reject_duplicate_owner_wallet_route();
alter function public.read_source_wallet_route_reviews() rename to read_source_wallet_route_reviews_pre_owner_native;
revoke all on function public.read_source_wallet_route_reviews_pre_owner_native() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.read_source_wallet_route_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();r jsonb;z record;prior jsonb;total int;amt bigint;all_results jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then return '[]';end if;
 prior:=public.read_source_wallet_route_reviews_pre_owner_native();
 for r in select value from jsonb_array_elements(prior) loop
  total:=0;amt:=0;
  for z in select x.id,x.plan,x.projection from public.recovered_owner_wallet_route_reviews x join public.recovered_owner_wallet_route_commits c on c.review_id=x.id and c.user_id=u and c.digest=x.digest join public.recovered_owner_wallet_route_confirmations f on f.review_id=x.id and f.digest=x.digest and f.reviewer_actor not in(u,x.intake_actor) join public.source_native_recovery_reports w on w.id=(x.plan->>'report_id')::uuid and w.account_id=(r->>'account_id')::uuid where x.user_id=u loop
    begin
     if public.project_recovered_owner_wallet_routes(u,z.plan) is distinct from z.projection or (select count(*) from public.recovered_owner_wallet_route_members m where m.review_id=z.id)<>jsonb_array_length(z.projection) then continue;end if;
     total:=total+(select count(*) from public.recovered_owner_wallet_route_members m where m.review_id=z.id);
     amt:=amt+(select coalesce(sum(amount_minor),0) from public.recovered_owner_wallet_route_members m where m.review_id=z.id);
    exception when others then null;end;
  end loop;
  all_results:=all_results||jsonb_build_array(r||jsonb_build_object('reviewed_routes',(r->>'reviewed_routes')::int+total,'held_routes',(r->>'held_routes')::int-total,'owner_native_count',total,'owner_native_funding_minor',amt::text));
 end loop;return all_results;
end$$;
revoke all on function public.read_source_wallet_route_reviews() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_source_wallet_route_reviews() to authenticated;
