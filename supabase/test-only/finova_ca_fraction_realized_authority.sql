-- TEST ONLY. Independent cumulative realized-source and cash offset review.
-- No cash, cache, holding, event or lot mutation; candidate is not activation.
begin;
create table public.finova_ca_fraction_authority(
 id uuid primary key, action_id uuid not null references public.finova_ca_source_confirmations(intake_id),
 user_id uuid not null references auth.users(id), custodian uuid not null references auth.users(id),
 manifest jsonb not null, preimage jsonb not null, projection jsonb not null, digest text not null unique,
 check(user_id<>custodian));
create unique index finova_ca_fraction_document_once on public.finova_ca_fraction_authority(action_id,(manifest->>'document_sha'));
create table public.finova_ca_fraction_authority_confirmations(
 authority_id uuid primary key references public.finova_ca_fraction_authority(id),
 reviewer uuid not null references auth.users(id), digest text not null);
create table public.finova_ca_fraction_offset_members(
 authority_id uuid not null references public.finova_ca_fraction_authority_confirmations(authority_id),
 receipt_id uuid not null unique references public.finova_ca_receipt_members(transaction_id),
 offset_id uuid primary key references public.investment_transactions(id),
 document_sha text not null, ordinal int not null, source_hash text not null unique, original_row jsonb not null,
 unique(document_sha,ordinal));
do $$declare t text;begin foreach t in array array['finova_ca_fraction_authority','finova_ca_fraction_authority_confirmations','finova_ca_fraction_offset_members'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_authority before update or delete on public.%I for each row execute function public.finova_ca_immutable()',t);
 end loop;end$$;
create function public.finova_ca_fraction_authority_projection(action uuid,m jsonb,st jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare x public.finova_ca_source_intake; c public.finova_ca_source_confirmations; r public.finova_ca_receipt_members;
 p jsonb; f jsonb; prior jsonb; total jsonb; gain jsonb; raw jsonb; z jsonb:='[]'; offsets jsonb:='[]';
 h text; oid uuid; finite text; basis text; match_cache boolean; seen text[]:='{}'; ords text[]:='{}'; num_receipt int:=0;
begin
 select * into x from public.finova_ca_source_intake where id=action;
 select * into c from public.finova_ca_source_confirmations where intake_id=action;
 p:=c.result->'exact_action_result';
 if x.id is null or c.intake_id is null or p->>'state'<>'verified_fraction_preview_only'
 or c.result->>'receipt_recognition'<>'existing_posted_receipt_linked_no_new_cash'
 or m->>'action_ref' is distinct from x.manifest->>'event_ref'
 or m->>'currency' is distinct from x.manifest->>'currency'
 or m->>'symbol' is distinct from x.manifest->>'symbol'
 or coalesce(m->>'document_sha','')!~'^[0-9a-f]{64}$'
 or m->>'document_sha' in (x.manifest->>'issuer_sha',x.manifest->>'broker_sha')
 or ((st->'holding')-'updated_at') is distinct from ((x.preimage->'holding')-'updated_at')
 or st->'lots' is distinct from x.preimage->'lots' or st->'events' is distinct from x.preimage->'events'
 then raise exception 'Exact independently reviewed fraction scope required';end if;
 -- Broker-native all-time cumulative summary before effective date, not a cache
 -- amount or successor-only realized subtotal. Source review must be independent.
 f:=m->'prior_realized';
 if f->>'coverage' is distinct from 'cumulative_fifo_since_inception'
 or f->>'cutoff' is distinct from ((x.manifest->>'action_date')::date-1)::text
 or f->>'currency' is distinct from x.manifest->>'currency'
 or coalesce(f->>'amount','')!~'^-?[0-9]{1,18}([.][0-9]{1,18})?$'
 or coalesce(f->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or coalesce(f->>'page','')!~'^[1-9][0-9]{0,8}$'
 or f->>'source_hash' is distinct from public.finova_ca_hash(jsonb_build_array(m->>'document_sha',f-'source_hash'))
 then raise exception 'Independent cumulative native prior cutoff/basis required';end if;
 prior:=public.rbr_decimal(f->>'amount'); ords:=array_append(ords,f->>'ordinal');
 gain:=public.rbr_rat((p->'realized'->>'numerator')::numeric,(p->'realized'->>'denominator')::numeric);
 total:=public.rbr_op(prior,gain,'+');
 match_cache:=coalesce(public.rbr_cmp(prior,public.rbr_decimal(st->'holding'->>'realized_pnl'))=0,false);
 finite:=case when (total->>'n')::numeric=0 then '0' when (total->>'n')::numeric<0 then '-'||public.finova_ca_finite(1,abs((total->>'n')::numeric),(total->>'d')::numeric,18) else public.finova_ca_finite(1,(total->>'n')::numeric,(total->>'d')::numeric,18) end;
 for r in select * from public.finova_ca_receipt_members where intake_id=action order by transaction_id loop
  num_receipt:=num_receipt+1;
  select to_jsonb(t) into raw from public.investment_transactions t where t.id=r.transaction_id;
  if raw is distinct from r.original_row then raise exception 'Confirmed native receipt changed';end if;
  z:=z||jsonb_build_array(r.transaction_id);
 end loop;
 if num_receipt=0 then raise exception 'Native receipt membership required';end if;
 -- A positive original receipt and a separately posted withdrawal in same
 -- native currency. Source physical record must name original receipt/hash.
 for f in select value from jsonb_array_elements(coalesce(m->'offsets','[]')) loop
  select * into r from public.finova_ca_receipt_members where intake_id=action and transaction_id=(f->>'receipt_id')::uuid;
  oid:=(f->>'offset_id')::uuid;
  select to_jsonb(t) into raw from public.investment_transactions t where t.id=oid and t.user_id=x.user_id and t.portfolio_id=x.portfolio_id and t.account_id=x.account_id;
  if r.transaction_id is null or raw is null or oid=r.transaction_id or r.transaction_id::text=any(seen)
  or f->>'receipt_source_hash' is distinct from r.source_hash
  or coalesce(f->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or f->>'ordinal'=any(ords) or coalesce(f->>'page','')!~'^[1-9][0-9]{0,8}$'
  or f->>'source_hash' is distinct from public.finova_ca_hash(jsonb_build_array(m->>'document_sha',f-'source_hash'))
  or f->>'currency' is distinct from r.currency or raw->>'currency' is distinct from r.currency
  or (f->>'amount')::numeric is distinct from r.amount or (raw->>'total')::numeric is distinct from r.amount
  or raw->>'symbol' is distinct from x.manifest->>'symbol' or raw->>'type' is distinct from 'withdrawal'
  or raw->>'idempotency_key' is distinct from f->>'idempotency_key' or coalesce(raw->>'idempotency_key','')!~'^reverse-split-fraction\\|'
  or raw->>'date' is distinct from f->>'posting_date' or (raw->>'date')::date<=(r.original_row->>'date')::date
  or (raw->>'quantity')::numeric is distinct from 0 or (raw->>'price')::numeric is distinct from 0 or (raw->>'fees')::numeric is distinct from 0
  or coalesce(raw->>'linked_cash_account_id','')<>'' or coalesce(raw->>'historical_transfer_restoration_id','')<>'' or coalesce(raw->>'historical_dividend_restoration_id','')<>''
  or exists(select 1 from public.finova_ca_fraction_offset_members q where q.offset_id=oid or q.receipt_id=r.transaction_id or q.source_hash=f->>'source_hash' or (q.document_sha=m->>'document_sha' and q.ordinal=(f->>'ordinal')::int))
  or exists(select 1 from jsonb_array_elements(offsets) q where q->>'offset_id'=oid::text)
  or exists(select 1 from public.finova_ca_receipt_members q where q.transaction_id=oid or q.source_hash=f->>'source_hash' or (q.document_sha=m->>'document_sha' and q.source_ordinal=(f->>'ordinal')::int))
  or exists(select 1 from public.finova_ca_successor_members q where q.book_id=oid or q.source_hash=f->>'source_hash' or (q.document_sha=m->>'document_sha' and q.source_ordinal=(f->>'ordinal')::int))
  then raise exception 'Exact original receipt-linked native offset required';end if;
  seen:=array_append(seen,r.transaction_id::text);ords:=array_append(ords,f->>'ordinal');
  offsets:=offsets||jsonb_build_array(f||jsonb_build_object('original_row',raw));
 end loop;
 if exists(select 1 from jsonb_array_elements(st->'trades') t where t->>'type' in('buy','sell') and (t->>'date')::date >= (x.manifest->>'action_date')::date)
 or (select coalesce(jsonb_agg(t order by t->>'id'),'[]'::jsonb) from jsonb_array_elements(st->'trades') t where not exists(select 1 from jsonb_array_elements(offsets) o where o->>'offset_id'=t->>'id')) is distinct from x.preimage->'trades' then
  raise exception 'Later trade requires independently reviewed successor replay';end if;
 return jsonb_build_object('state',case when cardinality(seen)>0 then 'offset_source_linked_corporate_cancellation_held' when not match_cache then 'prior_cache_mismatch_held' when (st->'holding'->>'avg_cost')::numeric*(st->'holding'->>'quantity')::numeric is distinct from (select sum((l->>'quantity_remaining')::numeric*(l->>'cost_per_share')::numeric) from jsonb_array_elements(st->'lots') l) or st->'holding'->>'unrealized_pnl' is not null then 'basis_or_mark_held' when finite is null or p->>'avg_finite' is null or exists(select 1 from jsonb_array_elements(p->'lots') q where q->>'finite_qty' is null or q->>'finite_unit' is null) then 'exact_rational_cache_held' else 'finite_cumulative_candidate_not_applied' end,
 'prior_cumulative_realized',prior,'incremental_fraction_realized',gain,'candidate_cumulative_realized',total,'finite_realized_candidate',finite,
 'prior_cache_matches_source',match_cache,'receipt_ids',z,'offset_members',offsets,
 'offset_complete',cardinality(seen)=num_receipt,'posted_cash_mutation',false,'cache_mutation',false,'corporate_reversal_applied',false,'roi','unavailable');
end$$;
create function public.retain_finova_ca_fraction_authority(p_id uuid,p_action uuid,p_manifest jsonb,p_doc bytea) returns text
language plpgsql security definer set search_path='' as $$declare x public.finova_ca_source_intake;st jsonb;proj jsonb;d text; actor uuid:=auth.uid();begin
 select * into x from public.finova_ca_source_intake where id=p_action;
 if x.id is null or actor is null or actor=x.user_id or p_id is null or not coalesce(octet_length(p_doc) between 1 and 20000000 and encode(sha256(p_doc),'hex')=p_manifest->>'document_sha',false) then raise exception 'Independent original cumulative/offset bytes required';end if;
 perform pg_advisory_xact_lock(hashtextextended(x.user_id::text,0));
 st:=public.finova_ca_state(x.user_id,x.portfolio_id,x.account_id,x.manifest->>'symbol');proj:=public.finova_ca_fraction_authority_projection(p_action,p_manifest,st);
 d:=public.finova_ca_hash(jsonb_build_array(p_action,p_manifest,st,proj));
 insert into public.finova_ca_fraction_authority values(p_id,p_action,x.user_id,actor,p_manifest,st,proj,d);return d;end$$;
create function public.confirm_finova_ca_fraction_authority(p_id uuid,p_digest text,p_manifest jsonb,p_doc bytea) returns jsonb
language plpgsql security definer set search_path='' as $$declare a public.finova_ca_fraction_authority;x public.finova_ca_source_intake;st jsonb;proj jsonb;f jsonb; actor uuid:=auth.uid();begin
 select * into a from public.finova_ca_fraction_authority where id=p_id;
 if a.id is null or actor is null or actor in(a.user_id,a.custodian) or not public.finova_job_owner(actor)
 or a.digest is distinct from p_digest or a.manifest is distinct from p_manifest
 or not coalesce(octet_length(p_doc) between 1 and 20000000 and encode(sha256(p_doc),'hex')=p_manifest->>'document_sha',false) then raise exception 'Independent same-byte cumulative/offset review required';end if;
 select * into x from public.finova_ca_source_intake where id=a.action_id;
 perform pg_advisory_xact_lock(hashtextextended(a.user_id::text,0));
 st:=public.finova_ca_state(a.user_id,x.portfolio_id,x.account_id,x.manifest->>'symbol');
 if exists(select 1 from public.finova_ca_fraction_authority_confirmations q where q.authority_id=a.id) then
  if st is distinct from a.preimage then raise exception 'Cumulative/offset review stale';end if;return a.projection||jsonb_build_object('idempotent',true);end if;
 proj:=public.finova_ca_fraction_authority_projection(a.action_id,p_manifest,st);
 if st is distinct from a.preimage or proj is distinct from a.projection or public.finova_ca_hash(jsonb_build_array(a.action_id,p_manifest,st,proj)) is distinct from p_digest then raise exception 'Cumulative/offset review stale';end if;
 insert into public.finova_ca_fraction_authority_confirmations values(a.id,actor,a.digest);
 for f in select value from jsonb_array_elements(proj->'offset_members') loop
 insert into public.finova_ca_fraction_offset_members values(a.id,(f->>'receipt_id')::uuid,(f->>'offset_id')::uuid,p_manifest->>'document_sha',(f->>'ordinal')::int,f->>'source_hash',f->'original_row');
 end loop;return proj;end$$;
create function public.read_my_finova_ca_fraction_authorities() returns jsonb
language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();a record;st jsonb;outv jsonb:='[]';begin
 for a in select f.*,x.portfolio_id,x.account_id,x.manifest->>'symbol' symbol from public.finova_ca_fraction_authority f join public.finova_ca_fraction_authority_confirmations c on c.authority_id=f.id join public.finova_ca_source_intake x on x.id=f.action_id where f.user_id=u order by f.id loop
 st:=public.finova_ca_state(u,a.portfolio_id,a.account_id,a.symbol);
 outv:=outv||jsonb_build_array(case when st is distinct from a.preimage then jsonb_build_object('authority_id',a.id,'state','stale_source_held','cache_mutation',false,'roi','unavailable') else (a.projection-'offset_members')||jsonb_build_object('authority_id',a.id,'action_id',a.action_id,'symbol',a.symbol,'native_currency',a.manifest->>'currency','prior_cutoff',a.manifest->'prior_realized'->>'cutoff','prior_page',a.manifest->'prior_realized'->>'page','prior_ordinal',a.manifest->'prior_realized'->>'ordinal','document_sha',a.manifest->>'document_sha','receipt_count',jsonb_array_length(a.projection->'receipt_ids'),'offset_count',jsonb_array_length(a.projection->'offset_members'),'offset_proof',(select coalesce(jsonb_agg(jsonb_build_object('amount',f->>'amount','currency',f->>'currency','posting_date',f->>'posting_date','page',f->>'page','ordinal',f->>'ordinal') order by (f->>'ordinal')::int),'[]'::jsonb) from jsonb_array_elements(a.projection->'offset_members') f)) end);
 end loop;return outv;end$$;
revoke all on function public.finova_ca_fraction_authority_projection(uuid,jsonb,jsonb),public.retain_finova_ca_fraction_authority(uuid,uuid,jsonb,bytea),public.confirm_finova_ca_fraction_authority(uuid,text,jsonb,bytea),public.read_my_finova_ca_fraction_authorities() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_ca_fraction_authority(uuid,uuid,jsonb,bytea) to finova_source_custodian;
grant execute on function public.confirm_finova_ca_fraction_authority(uuid,text,jsonb,bytea) to finova_source_reviewer;
grant execute on function public.read_my_finova_ca_fraction_authorities() to authenticated;

create function public.finova_ca_offset_cross_claim_guard() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);begin
 if exists(select 1 from public.finova_ca_fraction_offset_members q where q.offset_id=coalesce(j->>'transaction_id',j->>'book_id')::uuid or q.source_hash=j->>'source_hash' or (q.document_sha=j->>'document_sha' and q.ordinal=(j->>'source_ordinal')::int)) then raise exception 'Native corporate offset source already reviewed';end if;return new;end$$;
create trigger offset_receipt_cross_claim before insert on public.finova_ca_receipt_members for each row execute function public.finova_ca_offset_cross_claim_guard();
create trigger offset_successor_cross_claim before insert on public.finova_ca_successor_members for each row execute function public.finova_ca_offset_cross_claim_guard();
revoke all on function public.finova_ca_offset_cross_claim_guard() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
commit;
