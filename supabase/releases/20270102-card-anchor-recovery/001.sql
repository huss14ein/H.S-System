-- Owner-reviewed, pre-anchor missing card debits. No seeded financial data.
-- Original anchor stays immutable; a clearly labelled neutral basis offsets
-- source rows exactly, without new card debt or fictitious economic income.
begin;
create table public.finova_card_anchor_reviews(
 id uuid primary key, user_id uuid not null references auth.users(id),
 account_id uuid not null references public.accounts(id),
 anchor_id uuid not null references public.reconciliation_adjustments(id),
 request jsonb not null, evidence jsonb not null, digest text not null,
 total numeric not null check(total>0), created_at timestamptz not null default now());
create table public.finova_card_anchor_members(
 transaction_id uuid primary key references public.transactions(id),
 review_id uuid not null references public.finova_card_anchor_reviews(id),
 user_id uuid not null references auth.users(id), source_sha text,
 source_ordinal integer, source_row jsonb, posted_row jsonb not null,
 kind text not null check(kind in('issuer_debit','historical_basis')),
 check((kind='issuer_debit' and source_sha~'^[a-f0-9]{64}$' and source_ordinal>0 and source_row is not null)
 or (kind='historical_basis' and source_sha is null and source_ordinal is null and source_row is null)),
 unique(source_sha,source_ordinal));
alter table public.finova_card_anchor_reviews enable row level security;
alter table public.finova_card_anchor_members enable row level security;
revoke all on public.finova_card_anchor_reviews,public.finova_card_anchor_members from public,anon,authenticated,service_role;
create trigger card_anchor_reviews_immutable before update or delete on public.finova_card_anchor_reviews for each row execute function public.finova_manual_immutable();
create trigger card_anchor_members_immutable before update or delete on public.finova_card_anchor_members for each row execute function public.finova_manual_immutable();

create function finova_security.card_anchor_exact(v text) returns numeric language plpgsql immutable set search_path='' as $$begin
 if coalesce(v,'')!~'^[0-9]{1,12}([.][0-9]{1,2})?$' then raise exception 'Exact positive halala amount required'; end if;
 return v::numeric;
end$$;
create function finova_security.preview_card_anchor_recovery(p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a public.accounts;h public.reconciliation_adjustments;t public.transactions;
 r jsonb;d date;p date;v numeric;total numeric:=0;prior numeric;due numeric;pending numeric;ords integer[]:='{}';o integer;bridge numeric;bridge_rows jsonb;receipt jsonb;src text;tbl text;claimed boolean;shared jsonb;
begin
 if not public.finova_job_owner(u) or p_req->'attested' is distinct from 'true'::jsonb then raise exception 'Approved owner and source attestation required';end if;
 if jsonb_typeof(p_req->'rows') is distinct from 'array' or jsonb_array_length(p_req->'rows') not between 1 and 50
 or coalesce(p_req->>'source_sha','')!~'^[a-f0-9]{64}$'
 or length(trim(coalesce(p_req->>'source_ref',''))) not between 8 and 180 then raise exception 'Exact physical statement rows required';end if;
 src:=p_req->>'source_sha';
 select * into h from public.reconciliation_adjustments where id=(p_req->>'anchor_id')::uuid and user_id=u;
 if not found or h.status<>'applied' or h.mechanism<>'reconcile_balance' or h.entity_type<>'account' or h.delta>=0
 or h.actual_value<>h.before_value+h.delta or h.reversed_by_adjustment_id is not null
 or exists(select 1 from public.finova_recon_source_receipts z where z.adjustment_id=h.id) then raise exception 'Eligible unlinked historical debit anchor required';end if;
 select * into a from public.accounts where id=h.entity_id and user_id=u;
 if not found or a.type<>'Credit' or a.currency<>'SAR' or coalesce(trim(a.owner),'')<>'' or a.balance is null
 or a.balance*100<>trunc(a.balance*100) or h.currency<>'SAR' or h.effective_date>=timezone('Asia/Riyadh',now())::date
 or exists(select 1 from public.account_shares where account_id=a.id and owner_user_id<>u)
 or exists(select 1 from public.budget_shares where (owner_user_id=u or shared_with_user_id=u) and lower(trim(coalesce(category,'all'))) in('','all','source movement (classification held)','reconciliation adjustment'))
 then raise exception 'Own SAR credit card without shared classification required';end if;
 if exists(select 1 from public.recovered_card_issuer_commits where account_id=a.id)
 or exists(select 1 from public.recovered_card_export_commits where account_id=a.id)
 or exists(select 1 from public.recovered_nonzero_card_commits where account_id=a.id)
 or exists(select 1 from public.recovered_card_merchant_reattribution_commits where card_account_id=a.id)
 or exists(select 1 from public.reconciliation_adjustments z where z.entity_id=a.id and z.user_id=u and z.effective_date>h.effective_date and z.status='applied')
 then raise exception 'Existing reviewed issuer scope or newer anchor requires its own successor';end if;
 select * into t from public.transactions where id=h.generated_transaction_id and user_id=u and "accountId"=a.id;
 if not found or t.status<>'Approved' or t.amount<>h.delta or t.date<>h.effective_date or t.reconciliation_adjustment_id is distinct from h.id
 or t.category<>'Reconciliation Adjustment' then raise exception 'Original anchor transaction differs';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month=to_char(h.effective_date,'YYYY-MM'))
 or exists(select 1 from public.finova_fiscal_closes where user_id=u and state='closed' and h.effective_date between starts_on and ends_on) then raise exception 'Anchor period locked';end if;
 -- The historical anchor is inclusive. Only later-dated approved rows bridge
 -- to the current card balance; no same-day events are silently assigned.
 select coalesce(sum(amount),0),coalesce(jsonb_agg(to_jsonb(z) order by z.id),'[]') into bridge,bridge_rows
 from public.transactions z where z.user_id=u and z."accountId"=a.id and z.status='Approved' and z.date>h.effective_date;
 due:=finova_security.card_anchor_exact(p_req->>'statement_due');
 pending:=finova_security.card_anchor_exact(p_req->>'reserved');
 if h.actual_value+bridge<>a.balance or -(due+pending)<>a.balance then raise exception 'Anchor bridge and issuer exposure must both equal live balance';end if;
 for r in select value from jsonb_array_elements(p_req->'rows') loop
  if coalesce(r->>'ordinal','')!~'^[1-9][0-9]{0,5}$' or coalesce(r->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(r->>'posted','')!~'^\d{4}-\d{2}-\d{2}$'
  or length(trim(coalesce(r->>'merchant',''))) not between 2 and 160 then raise exception 'Exact statement row identity required';end if;
  o:=(r->>'ordinal')::integer;d:=(r->>'date')::date;p:=(r->>'posted')::date;v:=finova_security.card_anchor_exact(r->>'amount');
  if o=any(ords) or v<=0 or d>p or p>=h.effective_date or p-d>30 or d<h.effective_date-62 then raise exception 'Distinct recent settled pre-anchor debits only';end if;
  if exists(select 1 from public.period_locks where user_id=u and year_month=to_char(d,'YYYY-MM'))
  or exists(select 1 from public.finova_fiscal_closes where user_id=u and state='closed' and d between starts_on and ends_on) then raise exception 'Source period locked';end if;
  -- Conservative candidate detection across owner accounts, not just the card.
  if exists(select 1 from public.transactions z where z.user_id=u and coalesce(z.status,'Approved')<>'Rejected'
   and z.amount=-v and z.date between d-1 and p+1) then raise exception 'Existing amount/date candidate requires separate matching';end if;
  foreach tbl in array array['recovered_card_issuer_occurrences','recovered_card_export_members','recovered_card_merchant_reattribution_members','recovered_nonzero_card_occurrences','recovered_rajhi_card_peer_members','recovered_complete_bank_economic_members'] loop
   execute format('select exists(select 1 from public.%I where document_sha256=$1 and source_ordinal=$2)',tbl) into claimed using src,o;
   if claimed then raise exception 'Existing immutable source claim';end if;
  end loop;
  if exists(select 1 from public.finova_card_anchor_members where source_sha=src and source_ordinal=o) then raise exception 'Source row already restored';end if;
  ords:=array_append(ords,o);total:=total+v;
 end loop;
 select coalesce(sum(z.total),0) into prior from public.finova_card_anchor_reviews z where z.anchor_id=h.id;
 if prior+total> -h.delta then raise exception 'Historical basis exceeds anchor residual';end if;
 select coalesce(jsonb_agg(to_jsonb(s) order by to_jsonb(s)::text),'[]') into shared from public.budget_shared_transactions s where s.owner_user_id=u or s.contributor_user_id=u;
 receipt:=jsonb_build_object('account_id',a.id,'anchor',to_jsonb(h),'anchor_transaction',to_jsonb(t),'current_balance',trim_scale(a.balance)::text,'anchor_bridge',trim_scale(bridge)::text,'later_rows',bridge_rows,'total',trim_scale(total)::text,'residual',trim_scale(h.delta+prior+total)::text,'balance_change','0','economic_income_change','0','issuer_coverage_certified',false,'request',p_req,'shared_digest',md5(shared::text));
 return receipt||jsonb_build_object('digest',encode(sha256(convert_to(jsonb_build_array(u,receipt,to_jsonb(a))::text,'UTF8')),'hex'));
end$$;
create function finova_security.apply_card_anchor_recovery(p_id uuid,p_req jsonb,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();e public.finova_card_anchor_reviews;pv jsonb;r jsonb;rowv public.transactions;aid uuid;anchor uuid;tot numeric;net numeric;shared jsonb;members jsonb:='[]';
begin
 if not public.finova_job_owner(u) or p_id is null then raise exception 'Approved owner required';end if;
 perform public.finova_manual_lock(u);
 lock table public.reconciliation_adjustments,public.account_shares,public.finova_fiscal_closes,public.finova_card_anchor_reviews,public.finova_card_anchor_members,public.recovered_card_issuer_commits,public.recovered_card_export_commits,public.recovered_nonzero_card_commits,public.recovered_card_merchant_reattribution_commits,public.recovered_card_issuer_occurrences,public.recovered_card_export_members,public.recovered_card_merchant_reattribution_members,public.recovered_nonzero_card_occurrences,public.recovered_rajhi_card_peer_members,public.recovered_complete_bank_economic_members in share row exclusive mode;
 select * into e from public.finova_card_anchor_reviews where id=p_id;
 if found then if e.user_id=u and e.request=p_req and e.digest=p_digest then return e.evidence||jsonb_build_object('review_id',p_id,'idempotent',true);end if;raise exception 'Review identity conflict';end if;
 pv:=finova_security.preview_card_anchor_recovery(p_req);
 if pv->>'digest' is distinct from p_digest then raise exception 'Reviewed preimage changed';end if;
 aid:=(pv->>'account_id')::uuid;anchor:=(p_req->>'anchor_id')::uuid;tot:=(pv->>'total')::numeric;
 insert into public.finova_card_anchor_reviews(id,user_id,account_id,anchor_id,request,evidence,digest,total) values(p_id,u,aid,anchor,p_req,pv,p_digest,tot);
 for r in select value from jsonb_array_elements(p_req->'rows') loop
  insert into public.transactions(user_id,"accountId",date,description,amount,type,category,status,note)
  values(u,aid,(r->>'date')::date,r->>'merchant',-(r->>'amount')::numeric,'expense','Source movement (classification held)','Approved',
    'historical_statement: card anchor recovery; issuer posted '||(r->>'posted')) returning * into rowv;
  -- The complete, locked preview has already matched each distinct physical ordinal.
  -- Install memberships together after all its transactions have been inserted:
  -- a repeated genuine purchase in this batch is not a replay of an earlier review.
  members:=members||jsonb_build_array(jsonb_build_object('source',r,'transaction',to_jsonb(rowv)));
 end loop;
 for r in select value from jsonb_array_elements(members) loop
  insert into public.finova_card_anchor_members values((r->'transaction'->>'id')::uuid,p_id,u,p_req->>'source_sha',(r->'source'->>'ordinal')::int,r->'source',r->'transaction','issuer_debit');
 end loop;
 insert into public.transactions(user_id,"accountId",date,description,amount,type,category,status,note)
 values(u,aid,(pv->'anchor'->>'effective_date')::date,'Historical card anchor basis (not an issuer credit)',tot,'income','Reconciliation Adjustment','Approved','reconciliation:historical_card_basis:'||anchor::text) returning * into rowv;
 insert into public.finova_card_anchor_members values(rowv.id,p_id,u,null,null,null,to_jsonb(rowv),'historical_basis');
 select sum(t.amount) into net from public.finova_card_anchor_members m join public.transactions t on t.id=m.transaction_id where m.review_id=p_id;
 select coalesce(jsonb_agg(to_jsonb(s) order by to_jsonb(s)::text),'[]') into shared from public.budget_shared_transactions s where s.owner_user_id=u or s.contributor_user_id=u;
 if net<>0 or (select balance from public.accounts where id=aid)<>(pv->>'current_balance')::numeric or md5(shared::text)<>pv->>'shared_digest' then raise exception 'Balance or shared budget changed';end if;
 return pv||jsonb_build_object('review_id',p_id);
end$$;
create function finova_security.read_card_anchor_recovery() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();outv jsonb;begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 select coalesce(jsonb_agg(jsonb_build_object('review_id',r.id,'evidence',r.evidence,'rows',(select jsonb_agg(jsonb_build_object('kind',m.kind,'source',m.source_row,'row',m.posted_row,'current_match',to_jsonb(t)=m.posted_row) order by m.kind,m.source_ordinal) from public.finova_card_anchor_members m join public.transactions t on t.id=m.transaction_id where m.review_id=r.id)) order by r.created_at),'[]') into outv from public.finova_card_anchor_reviews r where r.user_id=u;
 return outv;
end$$;
create function finova_security.guard_card_anchor_recovery() returns trigger language plpgsql security definer set search_path='' as $$begin
 if tg_table_name='reconciliation_adjustments' then
  if exists(select 1 from public.finova_card_anchor_reviews r where r.anchor_id=old.id) then raise exception 'Immutable reviewed card anchor; audited successor required';end if;
  if tg_op='DELETE' then return old;end if;return new;
 end if;
 if tg_op<>'INSERT' then
  if exists(select 1 from public.finova_card_anchor_members r where r.transaction_id=old.id) or exists(select 1 from public.finova_card_anchor_reviews r join public.reconciliation_adjustments a on a.id=r.anchor_id where a.generated_transaction_id=old.id) then raise exception 'Immutable reviewed card source/basis; audited successor required';end if;
  if tg_op='DELETE' then return old;end if;
  -- An unrelated edit that cannot change the source identity or active status
  -- is not a new replay candidate. Identity-changing edits are checked like inserts.
  if row(new.user_id,new."accountId",new.amount,new.date,coalesce(new.status,'Approved'))
   is not distinct from row(old.user_id,old."accountId",old.amount,old.date,coalesce(old.status,'Approved')) then return new;end if;
 end if;
 if exists(select 1 from public.finova_card_anchor_members m join public.finova_card_anchor_reviews r on r.id=m.review_id
   where m.kind='issuer_debit' and r.user_id=new.user_id and r.account_id=new."accountId"
   and new.amount=-(m.source_row->>'amount')::numeric and new.date between (m.source_row->>'date')::date-1 and (m.source_row->>'posted')::date+1
   and coalesce(new.status,'Approved')<>'Rejected') then raise exception 'Possible replay of restored issuer debit; review exact original source';end if;
 return new;
end$$;
create trigger card_anchor_source_guard before insert or update or delete on public.transactions for each row execute function finova_security.guard_card_anchor_recovery();
create trigger card_anchor_reversal_guard before update or delete on public.reconciliation_adjustments for each row execute function finova_security.guard_card_anchor_recovery();
create function public.preview_my_card_anchor_recovery(p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller();return finova_security.preview_card_anchor_recovery(p_req);end$$;
create function public.apply_my_card_anchor_recovery(p_id uuid,p_req jsonb,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller();return finova_security.apply_card_anchor_recovery(p_id,p_req,p_digest);end$$;
create function public.read_my_card_anchor_recovery() returns jsonb language plpgsql stable security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller();return finova_security.read_card_anchor_recovery();end$$;
revoke all on function finova_security.card_anchor_exact(text),finova_security.preview_card_anchor_recovery(jsonb),finova_security.apply_card_anchor_recovery(uuid,jsonb,text),finova_security.read_card_anchor_recovery(),finova_security.guard_card_anchor_recovery() from public,anon,authenticated,service_role;
revoke all on function public.preview_my_card_anchor_recovery(jsonb),public.apply_my_card_anchor_recovery(uuid,jsonb,text),public.read_my_card_anchor_recovery() from public,anon,authenticated,service_role;
grant execute on function public.preview_my_card_anchor_recovery(jsonb),public.apply_my_card_anchor_recovery(uuid,jsonb,text),public.read_my_card_anchor_recovery() to authenticated;
insert into finova_security.guarded_rpc_inventory(original_signature,original_schema,original_name,result_type,input_arguments,was_service_executable) values
 ('public.preview_my_card_anchor_recovery(p_req jsonb)','public','preview_my_card_anchor_recovery','jsonb','p_req jsonb',false),
 ('public.apply_my_card_anchor_recovery(p_id uuid, p_req jsonb, p_digest text)','public','apply_my_card_anchor_recovery','jsonb','p_id uuid, p_req jsonb, p_digest text',false),
 ('public.read_my_card_anchor_recovery()','public','read_my_card_anchor_recovery','jsonb','',false);
notify pgrst,'reload schema';
commit;
