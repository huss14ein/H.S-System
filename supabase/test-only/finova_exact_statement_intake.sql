-- TEST ONLY: privacy-preserving owner-attested minimal occurrence custody.
-- No raw PDF/CSV/SMS bytes, filenames, full account numbers, AI extraction or financial posting before confirmation.
begin;
create table public.finova_source_intake_documents(id uuid primary key,user_id uuid not null references auth.users(id),document_sha text not null check(document_sha~'^[0-9a-f]{64}$'),format text not null,request_hash text not null,plan_hash text not null,result jsonb not null,created_at timestamptz not null default clock_timestamp(),unique(user_id,document_sha));
create table public.finova_source_intake_rows(id uuid primary key default gen_random_uuid(),document_id uuid not null references public.finova_source_intake_documents(id),user_id uuid not null references auth.users(id),ordinal int not null,row_sha text not null,account_id uuid references public.accounts(id),reference_sha text,source_status text not null,observation jsonb not null,disposition text not null,reason text not null,manual_receipt_id uuid references public.finova_manual_ledger_receipts(id),prior_observation_id uuid references public.finova_source_intake_rows(id),unique(document_id,ordinal));
create index finova_source_intake_reference_idx on public.finova_source_intake_rows(user_id,account_id,reference_sha) where reference_sha is not null;
alter table public.finova_source_intake_documents enable row level security;alter table public.finova_source_intake_rows enable row level security;
revoke all on public.finova_source_intake_documents,public.finova_source_intake_rows from public,anon,authenticated,service_role;
create function public.finova_source_intake_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Original occurrence custody is immutable';end$$;
create trigger source_intake_document_immutable before update or delete on public.finova_source_intake_documents for each row execute function public.finova_source_intake_immutable();
create trigger source_intake_row_immutable before update or delete on public.finova_source_intake_rows for each row execute function public.finova_source_intake_immutable();
create function public.finova_intake_owner() returns uuid language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();begin if public.finova_manual_actor(u) is distinct from 'admin' then raise exception 'Private statement source is approved-owner only';end if;return u;end$$;
create function public.finova_intake_normalize(p jsonb) returns jsonb language plpgsql immutable set search_path='' as $$
declare ord int;aid uuid;ref text;dt date;posted date;amt numeric;cur text;kind text;st text;label text;reason text;loc text;principal numeric;fee numeric;gross numeric;reported_balance numeric;begin
 if jsonb_typeof(p) is distinct from 'object' or exists(select 1 from jsonb_object_keys(p) k where k not in('ordinal','locator','row_sha','date','posting_date','time','amount','currency','description','reference_sha','kind','source_status','reason','account_id','selected','category','budget_category','account_hint_sha','source_account_kind','source_principal_amount','source_fee_amount','source_total_amount','source_reported_balance')) then raise exception 'Only minimal source observation fields permitted; no raw document/text';end if;
 if coalesce(p->>'ordinal','')!~'^[1-9][0-9]{0,4}$' or coalesce(p->>'row_sha','')!~'^[0-9a-f]{64}$' or coalesce(length(p->>'locator'),0) not between 1 and 60 then raise exception 'Exact source occurrence identity required';end if;
 ord:=(p->>'ordinal')::int;loc:=p->>'locator';ref:=nullif(p->>'reference_sha','');st:=p->>'source_status';kind:=p->>'kind';reason:=nullif(p->>'reason','');label:=nullif(trim(p->>'description'),'');
 if ref is not null and ref!~'^[0-9a-f]{64}$' or st not in('posted','pending','observed','unknown') or kind not in('income','expense','transfer_out','transfer_in','repayment','specialized','unknown') or coalesce(length(label),0)>160 or coalesce(length(reason),0)>100 or (p->>'account_hint_sha' is not null and p->>'account_hint_sha'!~'^[0-9a-f]{64}$') or (p->>'source_account_kind' is not null and p->>'source_account_kind'<>'card') then raise exception 'Invalid minimal source fields';end if;
 aid:=nullif(p->>'account_id','')::uuid;
 if p->>'date' is not null then if p->>'date'!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact original source date required';end if;dt:=(p->>'date')::date;end if;
 if p->>'posting_date' is not null then if p->>'posting_date'!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact posting date required';end if;posted:=(p->>'posting_date')::date;end if;
 if p->>'time' is not null and p->>'time'!~'^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$' then raise exception 'Exact original source time required';end if;
 if p->>'amount' is not null then if p->>'amount'!~'^-?[0-9]{1,14}[.][0-9]{2}$' then raise exception 'Exact signed native source decimal required';end if;amt:=(p->>'amount')::numeric;if amt=0 then raise exception 'Zero not a movement';end if;end if;
 cur:=p->>'currency';if cur is not null and cur not in('SAR','USD') then raise exception 'Unsupported native currency';end if;
 if p->>'source_principal_amount' is not null or p->>'source_fee_amount' is not null or p->>'source_total_amount' is not null then
  if coalesce(p->>'source_principal_amount','')!~'^[0-9]{1,14}[.][0-9]{2}$' or coalesce(p->>'source_fee_amount','')!~'^[0-9]{1,14}[.][0-9]{2}$' or coalesce(p->>'source_total_amount','')!~'^[0-9]{1,14}[.][0-9]{2}$' then raise exception 'Exact complete source principal, fee and total fields required';end if;
  principal:=(p->>'source_principal_amount')::numeric;fee:=(p->>'source_fee_amount')::numeric;gross:=(p->>'source_total_amount')::numeric;
  if principal<=0 or principal+fee<>gross or amt is null or (kind='expense' and abs(amt)<>gross) or (kind in('transfer_out','transfer_in','repayment') and abs(amt)<>principal) or (kind not in('expense','transfer_out','transfer_in','repayment')) then raise exception 'Source principal and fee total mismatch';end if;
 end if;
 if p->>'source_reported_balance' is not null then if p->>'source_reported_balance'!~'^-?[0-9]{1,14}[.][0-9]{2}$' then raise exception 'Exact reported balance observation required';end if;reported_balance:=(p->>'source_reported_balance')::numeric;end if;

 if reason is not null and (p->'selected')='true'::jsonb then raise exception 'Quarantined occurrence cannot be selected for posting';end if;
 return jsonb_build_object('ordinal',ord,'locator',loc,'row_sha',p->>'row_sha','date',dt,'posting_date',posted,'time',p->>'time','amount',case when amt is null then null else amt::numeric(30,2)::text end,'currency',cur,'description',label,'reference_sha',ref,'kind',kind,'source_status',st,'reason',reason,'account_id',aid,'selected',coalesce(p->'selected','false'::jsonb),'category',nullif(trim(p->>'category'),''),'budget_category',nullif(trim(p->>'budget_category'),''),'account_hint_sha',p->>'account_hint_sha','source_account_kind',p->>'source_account_kind','source_principal_amount',case when principal is null then null else principal::numeric(30,2)::text end,'source_fee_amount',case when fee is null then null else fee::numeric(30,2)::text end,'source_total_amount',case when gross is null then null else gross::numeric(30,2)::text end,'source_reported_balance',case when reported_balance is null then null else reported_balance::numeric(30,2)::text end);
end$$;
create function public.finova_intake_plan(p_req jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=public.finova_intake_owner();sha text:=p_req->>'document_sha';fmt text:=p_req->>'format';arr jsonb:='[]';outv jsonb:='[]';r jsonb;z jsonb;peer jsonb;peer_count int;aid uuid;a public.accounts%rowtype;b public.accounts%rowtype;prior public.finova_source_intake_rows%rowtype;old public.finova_source_intake_documents%rowtype;ord int;ids int[]:='{}';amt numeric;dt date;book_date date;why text;disp text;prior_id uuid;ref text;d text;digestv text;existing_count int;bookids jsonb;financial_count int:=0;pending_count int:=0;held_count int:=0;duplicate_count int:=0;
begin
 if jsonb_typeof(p_req) is distinct from 'object' or exists(select 1 from jsonb_object_keys(p_req) k where k not in('document_sha','format','rows')) or coalesce(sha,'')!~'^[0-9a-f]{64}$' or fmt not in('csv','ofx','pdf','sms','native_text','unsupported') or jsonb_typeof(p_req->'rows') is distinct from 'array' or jsonb_array_length(p_req->'rows') not between 1 and 1200 then raise exception 'Minimal original source manifest required';end if;
 select * into old from public.finova_source_intake_documents where user_id=u and document_sha=sha;
 if found then return jsonb_build_object('status','already_retained','document_id',old.id,'result',old.result,'financial_posting',false);end if;
 for z in select value from jsonb_array_elements(p_req->'rows') loop r:=public.finova_intake_normalize(z);ord:=(r->>'ordinal')::int;if ord=any(ids) then raise exception 'Duplicate physical ordinal in source';end if;ids:=array_append(ids,ord);arr:=arr||jsonb_build_array(r);end loop;
 if cardinality(ids)<>(select max(x) from unnest(ids)x) then raise exception 'Physical occurrence sequence incomplete';end if;
 for r in select value from jsonb_array_elements(arr) order by (value->>'ordinal')::int loop
  ord:=(r->>'ordinal')::int;aid:=(r->>'account_id')::uuid;ref:=r->>'reference_sha';amt:=(r->>'amount')::numeric;dt:=(r->>'date')::date;why:='';disp:='held';prior_id:=null;peer:=null;book_date:=null;
  if aid is not null then select * into a from public.accounts where id=aid and user_id=u and nullif(trim(coalesce(owner,'')),'') is null;if not found then raise exception 'Own source account only';end if;end if;
  -- A credit-card purchase belongs to the underlying transaction date; the
  -- immutable source observation retains the distinct settlement/posting date.
  if aid is not null and dt is not null then book_date:=case when a.type='Credit' and r->>'kind'='expense' then dt else coalesce((r->>'posting_date')::date,dt) end;end if;
  if r->>'reason' is not null or dt is null or amt is null or r->>'currency' is null or r->>'description' is null or r->>'kind'='unknown' then why:=coalesce(r->>'reason','unrecognized_native_fields');
  elsif aid is null or a.currency is distinct from r->>'currency' then why:='exact_account_currency_unresolved';
  elsif r->>'source_account_kind'='card' and a.type<>'Credit' then why:='native_card_source_requires_credit_account';
  elsif r->>'account_hint_sha' is not null and coalesce(to_jsonb(a)->'platform_details'->>'cardLast4','')~'^[0-9]{4}$' and encode(sha256(convert_to(to_jsonb(a)->'platform_details'->>'cardLast4','UTF8')),'hex')<>r->>'account_hint_sha' then why:='source_account_suffix_mismatch';
  else
   if ref is not null then
    select * into prior from public.finova_source_intake_rows where user_id=u and account_id=aid and reference_sha=ref and disposition in('posted','paired_posted','observed','held') order by (manual_receipt_id is not null) desc, (source_status='posted') desc,id limit 1;
    if found then prior_id:=prior.id;
      if (prior.observation->>'amount')::numeric is distinct from amt or prior.observation->>'currency' is distinct from r->>'currency' or prior.observation->>'date' is distinct from r->>'date' or prior.observation->>'kind' is distinct from r->>'kind' then why:='same_issuer_reference_conflicts';
      elsif prior.manual_receipt_id is not null or (prior.source_status='posted' and r->>'source_status'='posted' and r->>'selected'<>'true') then disp:='duplicate';why:='same_exact_provider_reference_retained';
      elsif r->>'source_status'<>'posted' then disp:='observed';why:='repeated_nonposted_notice_retained_without_cash';end if;
    end if;
    if why='' and exists(select 1 from jsonb_array_elements(arr) q where (q->>'ordinal')::int<ord and q->>'account_id'=aid::text and q->>'reference_sha'=ref) then why:='same_reference_multiple_occurrences_in_account';end if;
   elsif exists(select 1 from public.finova_source_intake_rows x where x.user_id=u and x.account_id=aid and (x.row_sha=r->>'row_sha' or (x.observation->>'date'=r->>'date' and x.observation->>'amount'=r->>'amount' and x.observation->>'currency'=r->>'currency' and lower(x.observation->>'description')=lower(r->>'description')))) then why:='overlap_without_stable_reference_held';end if;
   if why='' and r->>'source_status'<>'posted' then disp:='observed';why:='not_confirmed_posted_no_cash';
   elsif why='' and r->>'selected'<>'true' then why:='retained_only_not_selected';
   elsif why='' and r->>'kind'='specialized' then why:='specialized_provider_source_review';
   elsif why='' then
    begin perform public.finova_manual_source_window(aid,dt,u);if r->>'posting_date' is not null and (r->>'posting_date')::date<>dt then perform public.finova_manual_source_window(aid,(r->>'posting_date')::date,u);end if;exception when others then why:='original_date_source_or_period_held';end;
    if why='' and exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=aid and t.date in(dt,coalesce((r->>'posting_date')::date,dt)) and t.amount=amt and lower(trim(t.description))=lower(trim(r->>'description')) and t.status='Approved' and (ref is null or not exists(select 1 from public.finova_source_intake_rows sr join public.finova_manual_ledger_members mm on mm.receipt_id=sr.manual_receipt_id where mm.transaction_id=t.id and sr.reference_sha is distinct from ref))) then
     -- An existing exact amount/date is a review *candidate*, never a match.
     why:='existing_book_occurrence_requires_explicit_source_link';
    end if;
    if why='' and r->>'kind' in('income','expense') then
     if (amt>0) is distinct from (r->>'kind'='income') or (a.type='Credit' and amt>0) then why:='native_direction_or_card_settlement_held';
     elsif nullif(r->>'category','') is null or (r->>'kind'='expense' and nullif(r->>'budget_category','') is null) then why:='classification_confirmation_required';
     else
      if r->>'kind'='expense' then begin perform public.finova_manual_lines(jsonb_build_object('date',book_date,'budgetCategory',r->>'budget_category'),abs(amt),u,'admin');exception when others then why:='dated_budget_classification_not_verified';end;end if;
      if why='' then disp:='post_candidate';why:='exact_posted_owner_attested_source';end if;
     end if;
    elsif why='' and r->>'kind' in('transfer_out','transfer_in','repayment') then
     if coalesce((r->>'source_fee_amount')::numeric,0)>0 then why:='paired_principal_and_fee_review_required';
     elsif ref is null then why:='paired_source_reference_required';
     else
      select count(*),max(q::text)::jsonb into peer_count,peer from jsonb_array_elements(arr) q where (q->>'ordinal')::int<>ord and q->>'reference_sha'=ref and q->>'account_id' is distinct from aid::text and q->>'date'=r->>'date' and q->>'source_status'='posted' and q->>'selected'='true' and q->>'reason' is null and q->>'kind' in('transfer_out','transfer_in','repayment') and ((q->>'amount')::numeric>0) is distinct from (amt>0);
      if peer_count<>1 then why:='exact_reciprocal_source_pair_required';
      else
       select * into b from public.accounts where id=(peer->>'account_id')::uuid and user_id=u and nullif(trim(coalesce(owner,'')),'') is null;
       if not found or b.currency is distinct from peer->>'currency' or (a.currency=b.currency and abs(amt)<>abs((peer->>'amount')::numeric)) then why:='reciprocal_account_or_principal_differs';
       else
        begin perform public.finova_manual_source_window(b.id,dt,u);exception when others then why:='peer_source_window_held';end;
        if why='' and exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=b.id and t.date=dt and t.amount=(peer->>'amount')::numeric and lower(trim(t.description))=lower(trim(peer->>'description')) and t.status='Approved') then why:='existing_peer_book_occurrence_held';end if;
        if why='' and exists(select 1 from public.finova_source_intake_rows k where k.user_id=u and k.account_id=b.id and k.reference_sha=ref and k.manual_receipt_id is not null) then why:='peer_reference_already_retained';end if;
        if why='' then disp:=case when amt<0 then 'pair_candidate' else 'paired_secondary' end;why:='exact_reciprocal_source_pair';end if;
       end if;
      end if;
     end if;
    end if;
   end if;
  end if;
  if disp in('post_candidate','pair_candidate') then financial_count:=financial_count+1;elsif disp='observed' then pending_count:=pending_count+1;elsif disp='duplicate' then duplicate_count:=duplicate_count+1;elsif disp='held' then held_count:=held_count+1;end if;
  outv:=outv||jsonb_build_array(jsonb_build_object('ordinal',ord,'disposition',disp,'reason',why,'observation',r,'book_date',case when disp='post_candidate' then book_date else null end,'prior_observation_id',prior_id,'peer_ordinal',case when disp in('pair_candidate','paired_secondary') then (peer->>'ordinal')::int else null end));
 end loop;
 -- Fail closed an asymmetric pair; both physical legs must be approved together.
 select jsonb_agg(case when z2->>'disposition' in('pair_candidate','paired_secondary') and not exists(select 1 from jsonb_array_elements(outv) q where q->>'ordinal'=z2->>'peer_ordinal' and q->>'peer_ordinal'=z2->>'ordinal' and q->>'disposition' in('pair_candidate','paired_secondary')) then z2||jsonb_build_object('disposition','held','reason','reciprocal_source_pair_incompatible','peer_ordinal',null) else z2 end order by (z2->>'ordinal')::int) into outv from jsonb_array_elements(outv) z2;
 select count(*) filter(where q->>'disposition' in('post_candidate','pair_candidate')),count(*) filter(where q->>'disposition'='observed'),count(*) filter(where q->>'disposition'='held'),count(*) filter(where q->>'disposition'='duplicate') into financial_count,pending_count,held_count,duplicate_count from jsonb_array_elements(outv) q;
 select coalesce(jsonb_agg(jsonb_build_object('id',a2.id,'balance',a2.balance::text,'updated_at',a2.updated_at,'type',a2.type,'currency',a2.currency) order by a2.id),'[]') into bookids from public.accounts a2 where a2.user_id=u and a2.id in(select (q->>'account_id')::uuid from jsonb_array_elements(arr) q where q->>'account_id' is not null);
 digestv:=encode(sha256(convert_to(jsonb_build_array(u,sha,fmt,outv,bookids)::text,'UTF8')),'hex');
 return jsonb_build_object('status','preview','digest',digestv,'rows',outv,'source_occurrences',jsonb_array_length(arr),'financial_candidates',financial_count,'observed',pending_count,'held',held_count,'duplicate',duplicate_count,'financial_posting',false);
end$$;
create function public.preview_my_exact_source_intake(p_req jsonb) returns jsonb language sql stable security definer set search_path='' as $$select public.finova_intake_plan(p_req)$$;
create function public.confirm_my_exact_source_intake(p_id uuid,p_req jsonb,p_digest text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=public.finova_intake_owner();plan jsonb;rec public.finova_source_intake_documents%rowtype;rowv jsonb;ob jsonb;peer jsonb;peerob jsonb;receipt jsonb;manual_id uuid;ownsource text:='';result jsonb;processed int:=0;posted_count int:=0;posted_ids jsonb:='{}';ord int;dst public.accounts%rowtype;request_hash text:=encode(sha256(convert_to(p_req::text,'UTF8')),'hex');begin
 if p_id is null or p_confirm is distinct from true or coalesce(p_digest,'')!~'^[0-9a-f]{64}$' then raise exception 'Explicit confirmed reviewed source preview required';end if;
 perform pg_advisory_xact_lock(hashtextextended('source-intake:'||u::text,0));
 perform public.finova_manual_lock(u);lock table public.finova_source_intake_documents,public.finova_source_intake_rows in share row exclusive mode;
 select * into rec from public.finova_source_intake_documents where id=p_id or (user_id=u and document_sha=p_req->>'document_sha') order by (id=p_id) desc limit 1;
 if found then if rec.user_id=u and rec.document_sha=p_req->>'document_sha' and (rec.id<>p_id or rec.request_hash=request_hash and rec.plan_hash=p_digest) then return rec.result||jsonb_build_object('status','already_retained','idempotent',true);end if;raise exception 'Source confirmation identifier conflict';end if;
 plan:=public.finova_intake_plan(p_req);
 if plan->>'status'<>'preview' or plan->>'digest' is distinct from p_digest then raise exception 'Source preview changed; re-review exact occurrences';end if;
 -- All selected valid financial movements and all reviewed custody rows share one DB transaction.
 for rowv in select value from jsonb_array_elements(plan->'rows') where value->>'disposition' in('post_candidate','pair_candidate') order by (value->>'ordinal')::int loop
  ob:=rowv->'observation';ord:=(rowv->>'ordinal')::int;ownsource:='intake:'||(p_req->>'document_sha')||':'||ord;manual_id:=gen_random_uuid();
  if rowv->>'disposition'='post_candidate' then
   receipt:=public.create_my_manual_ledger_event(manual_id,jsonb_build_object('operation',ob->>'kind','date',rowv->>'book_date','description',ob->>'description','account_id',ob->>'account_id','amount',abs((ob->>'amount')::numeric)::numeric(30,2)::text,'category',ob->>'category','budgetCategory',ob->>'budget_category','note','Original source date '||(ob->>'date')||case when ob->>'time' is not null then ' '||(ob->>'time') else '' end,'source_reference',ownsource,'confirmed',true));
   posted_ids:=posted_ids||jsonb_build_object(ord::text,receipt->>'receipt_id');
  else
   select value->'observation' into strict peerob from jsonb_array_elements(plan->'rows') where value->>'ordinal'=rowv->>'peer_ordinal';select * into strict dst from public.accounts where id=(peerob->>'account_id')::uuid and user_id=u;
   receipt:=public.create_my_manual_ledger_event(manual_id,jsonb_build_object('operation',case when dst.type='Credit' then 'repayment' else 'transfer' end,'date',ob->>'date','description',ob->>'description','account_id',ob->>'account_id','to_account_id',peerob->>'account_id','amount',abs((ob->>'amount')::numeric)::numeric(30,2)::text,'inbound_amount',abs((peerob->>'amount')::numeric)::numeric(30,2)::text,'fee','0','source_reference',ownsource,'confirmed',true));
   posted_ids:=posted_ids||jsonb_build_object(ord::text,receipt->>'receipt_id',rowv->>'peer_ordinal',receipt->>'receipt_id');
  end if;
  if receipt->>'status'<>'Approved' then raise exception 'Atomic source posting not approved';end if;posted_count:=posted_count+1;
 end loop;
 result:=jsonb_build_object('status','retained','document_id',p_id,'source_occurrences',plan->'source_occurrences','financial_groups',posted_count,'observed',plan->'observed','held',plan->'held','duplicate',plan->'duplicate','source_authority','owner_attested_minimal_occurrence_not_complete_issuer_statement','financial_posting',posted_count>0);
 insert into public.finova_source_intake_documents(id,user_id,document_sha,format,request_hash,plan_hash,result) values(p_id,u,p_req->>'document_sha',p_req->>'format',request_hash,p_digest,result);
 for rowv in select value from jsonb_array_elements(plan->'rows') loop ob:=rowv->'observation';ord:=(rowv->>'ordinal')::int;
  insert into public.finova_source_intake_rows(document_id,user_id,ordinal,row_sha,account_id,reference_sha,source_status,observation,disposition,reason,manual_receipt_id,prior_observation_id) values(p_id,u,ord,ob->>'row_sha',(ob->>'account_id')::uuid,ob->>'reference_sha',ob->>'source_status',ob,case when rowv->>'disposition'='post_candidate' then 'posted' when rowv->>'disposition' in('pair_candidate','paired_secondary') then 'paired_posted' else rowv->>'disposition' end,rowv->>'reason',(posted_ids->>ord::text)::uuid,(rowv->>'prior_observation_id')::uuid);processed:=processed+1;
 end loop;
 if processed<>(plan->>'source_occurrences')::int then raise exception 'Source occurrence custody incomplete';end if;return result;
end$$;
create function public.read_my_exact_source_intake() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_intake_owner();outv jsonb;begin
 select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'document_sha',d.document_sha,'format',d.format,'created_at',d.created_at,'result',d.result,'rows',(select coalesce(jsonb_agg(jsonb_build_object('ordinal',r.ordinal,'observation',r.observation,'disposition',r.disposition,'reason',r.reason,'manual_receipt_id',r.manual_receipt_id) order by r.ordinal),'[]') from public.finova_source_intake_rows r where r.document_id=d.id and r.user_id=u)) order by d.created_at desc),'[]') into outv from public.finova_source_intake_documents d where d.user_id=u;return outv;
end$$;
revoke all on function public.finova_source_intake_immutable(),public.finova_intake_owner(),public.finova_intake_normalize(jsonb),public.finova_intake_plan(jsonb),public.preview_my_exact_source_intake(jsonb),public.confirm_my_exact_source_intake(uuid,jsonb,text,boolean),public.read_my_exact_source_intake() from public,anon,authenticated,service_role;
grant execute on function public.preview_my_exact_source_intake(jsonb),public.confirm_my_exact_source_intake(uuid,jsonb,text,boolean),public.read_my_exact_source_intake() to authenticated;
commit;
