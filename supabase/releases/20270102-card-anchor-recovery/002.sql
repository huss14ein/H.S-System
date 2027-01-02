-- A narrow integration of the historical card recovery with the existing
-- reconciliation ledger guard. No ordinary adjustment is authorized here;
-- no independent-source receipt is fabricated. Schema and logic only.
begin;
create table public.finova_card_anchor_basis_intents(
 review_id uuid primary key references public.finova_card_anchor_reviews(id),
 transaction_id uuid unique not null references public.transactions(id) deferrable initially deferred
);
alter table public.finova_card_anchor_basis_intents enable row level security;
revoke all on public.finova_card_anchor_basis_intents from public,anon,authenticated,service_role;
create trigger card_anchor_basis_intents_immutable before update or delete on public.finova_card_anchor_basis_intents for each row execute function public.finova_manual_immutable();

-- Invoked by the existing reconciliation guard only for INSERT. An intent is
-- a single immutable ID, not a description or category exemption. The source
-- debits must already be posted, match their reviewed immutable bytes, and
-- exactly negate this positive basis in the same atomic RPC.
create function finova_security.exact_card_anchor_basis(n public.transactions) returns boolean
language plpgsql stable security invoker set search_path='' as $$
declare r public.finova_card_anchor_reviews; h public.reconciliation_adjustments; c integer; s numeric; valid boolean;
begin
 select v.* into r from public.finova_card_anchor_basis_intents i join public.finova_card_anchor_reviews v on v.id=i.review_id where i.transaction_id=n.id;
 if not found then return false;end if;
 if auth.uid() is distinct from r.user_id or not public.finova_job_owner(auth.uid())
 or n.user_id is distinct from r.user_id or n."accountId" is distinct from r.account_id
 or n.amount is distinct from r.total or n.amount<=0
 or n.type is distinct from 'income' or n.category is distinct from 'Reconciliation Adjustment'
 or n.status is distinct from 'Approved' or n.reconciliation_adjustment_id is not null
 or n.description is distinct from 'Historical card anchor basis (not an issuer credit)'
 or n.note is distinct from 'reconciliation:historical_card_basis:'||r.anchor_id::text
 or n.historical_transfer_restoration_id is not null or n.historical_false_transfer_reclassification_id is not null
 or coalesce(to_jsonb(n)->>'budgetCategory',to_jsonb(n)->>'budget_category','')<>''
 or coalesce(to_jsonb(n)->>'transferGroupId',to_jsonb(n)->>'transfer_group_id',to_jsonb(n)->>'transferRole',to_jsonb(n)->>'transfer_role') is not null
 or coalesce(to_jsonb(n)->>'recurringId',to_jsonb(n)->>'recurring_id') is not null
 then raise exception 'Historical card basis differs from exact reviewed intent';end if;
 select * into h from public.reconciliation_adjustments where id=r.anchor_id;
 if not found or h.user_id is distinct from r.user_id or h.entity_id is distinct from r.account_id
 or to_jsonb(h) is distinct from r.evidence->'anchor' or n.date is distinct from h.effective_date
 or r.evidence->>'balance_change' is distinct from '0' or r.evidence->>'economic_income_change' is distinct from '0'
 or r.evidence->>'issuer_coverage_certified' is distinct from 'false'
 or r.evidence->>'digest' is distinct from r.digest or r.evidence->'request' is distinct from r.request
 or exists(select 1 from public.finova_card_anchor_members m where m.review_id=r.id and m.kind='historical_basis')
 then raise exception 'Historical card basis anchor or review changed';end if;
 select count(*),coalesce(sum(t.amount),0),coalesce(bool_and(
 m.user_id=r.user_id and m.source_sha=r.request->>'source_sha'
 and m.source_ordinal=(m.source_row->>'ordinal')::integer
 and r.request->'rows' @> jsonb_build_array(m.source_row)
 and t.user_id=r.user_id and t."accountId"=r.account_id and t.status='Approved'
 and t.type='expense' and t.category='Source movement (classification held)'
 and t.date=(m.source_row->>'date')::date and t.amount=-(m.source_row->>'amount')::numeric
 and t.description=m.source_row->>'merchant' and to_jsonb(t)=m.posted_row),false)
 into c,s,valid from public.finova_card_anchor_members m join public.transactions t on t.id=m.transaction_id
 where m.review_id=r.id and m.kind='issuer_debit';
 if c<>jsonb_array_length(r.request->'rows') or s<>-n.amount or not valid
 then raise exception 'Historical card basis lacks exact zero-net source members';end if;
 return true;
end$$;
revoke all on function finova_security.exact_card_anchor_basis(public.transactions) from public,anon,authenticated,service_role;
create or replace function finova_security.apply_card_anchor_recovery(p_id uuid,p_req jsonb,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();e public.finova_card_anchor_reviews;pv jsonb;r jsonb;rowv public.transactions;aid uuid;anchor uuid;tot numeric;net numeric;shared jsonb;members jsonb:='[]';basis_id uuid:=gen_random_uuid();
begin
 if not public.finova_job_owner(u) or p_id is null then raise exception 'Approved owner required';end if;
 perform public.finova_manual_lock(u);
 lock table public.reconciliation_adjustments,public.account_shares,public.finova_fiscal_closes,public.finova_card_anchor_reviews,public.finova_card_anchor_members,public.finova_card_anchor_basis_intents,public.recovered_card_issuer_commits,public.recovered_card_export_commits,public.recovered_nonzero_card_commits,public.recovered_card_merchant_reattribution_commits,public.recovered_card_issuer_occurrences,public.recovered_card_export_members,public.recovered_card_merchant_reattribution_members,public.recovered_nonzero_card_occurrences,public.recovered_rajhi_card_peer_members,public.recovered_complete_bank_economic_members in share row exclusive mode;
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
 -- An immutable, deferred intent is issued only after every reviewed negative
 -- source member exists. The existing reconciliation trigger validates the
 -- exact positive basis against these members before admitting it.
 insert into public.finova_card_anchor_basis_intents(review_id,transaction_id) values(p_id,basis_id);
 insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,status,note)
 values(basis_id,u,aid,(pv->'anchor'->>'effective_date')::date,'Historical card anchor basis (not an issuer credit)',tot,'income','Reconciliation Adjustment','Approved','reconciliation:historical_card_basis:'||anchor::text) returning * into rowv;
 insert into public.finova_card_anchor_members values(rowv.id,p_id,u,null,null,null,to_jsonb(rowv),'historical_basis');
 select sum(t.amount) into net from public.finova_card_anchor_members m join public.transactions t on t.id=m.transaction_id where m.review_id=p_id;
 select coalesce(jsonb_agg(to_jsonb(s) order by to_jsonb(s)::text),'[]') into shared from public.budget_shared_transactions s where s.owner_user_id=u or s.contributor_user_id=u;
 if net<>0 or (select balance from public.accounts where id=aid)<>(pv->>'current_balance')::numeric or md5(shared::text)<>pv->>'shared_digest' then raise exception 'Balance or shared budget changed';end if;
 return pv||jsonb_build_object('review_id',p_id);
end$$;
create or replace function public.guard_finova_recon_transaction() returns trigger language plpgsql security invoker set search_path='' as $$declare rr public.finova_recon_source_receipts%rowtype;protected boolean;begin
 if current_user in('authenticated','anon','service_role') then if (tg_op<>'INSERT' and (lower(trim(coalesce(old.category,''))) in('reconciliation adjustment','opening balance') or old.reconciliation_adjustment_id is not null)) or (tg_op<>'DELETE' and (lower(trim(coalesce(new.category,''))) in('reconciliation adjustment','opening balance') or new.reconciliation_adjustment_id is not null)) then raise exception 'Reviewed reconciliation ledger cannot be directly mutated';end if;if tg_op='DELETE' then return old;else return new;end if;end if;
 if tg_op<>'INSERT' then if exists(select 1 from public.finova_recon_source_receipts z where z.transaction_id=old.id) then raise exception 'Reviewed correction transaction is immutable; use independent verified reversal';end if;end if;
 if tg_op='DELETE' then return old;end if;
 protected:=lower(trim(coalesce(new.category,''))) in('reconciliation adjustment','opening balance') or new.reconciliation_adjustment_id is not null;
 -- Dedicated historical restoration/reclassification has its own existing source guards; do not rewrite those lifecycles.
 if new.historical_transfer_restoration_id is not null or new.historical_false_transfer_reclassification_id is not null then return new;end if;
 if tg_op='UPDATE' and not (lower(trim(coalesce(old.category,''))) in('reconciliation adjustment','opening balance') or old.reconciliation_adjustment_id is not null) and protected then raise exception 'Reviewed reconciliation source is required for a reserved category';end if;
 -- Only the exact immutable, zero-net reviewed card recovery basis is a separate
 -- historical source authority. All real reconciliation corrections/reversals
 -- still require the independent receipt below, unchanged.
 if tg_op='INSERT' and protected and finova_security.exact_card_anchor_basis(new) then return new;end if;
 if tg_op='INSERT' and protected then select * into rr from public.finova_recon_source_receipts z where z.transaction_id=new.id and z.disposition in('posted_correction','posted_reversal');if rr.id is null or new.user_id is distinct from rr.user_id or new."accountId" is distinct from rr.account_id or new.date is distinct from rr.source_as_of or new.amount is distinct from rr.delta or new.status is distinct from 'Approved' or new.category is distinct from 'Reconciliation Adjustment' or new.reconciliation_adjustment_id is distinct from rr.adjustment_id then raise exception 'Exact independently reviewed reconciliation receipt required';end if;end if;
 return new;end$$;

-- Deferred group check: even a predeclared intent cannot survive without an
-- immutable verified basis membership and complete zero-net book at commit.
create function finova_security.assert_card_anchor_basis_complete() returns trigger
language plpgsql security definer set search_path='' as $$
declare c integer; s numeric; basis_count integer;
begin
 select count(*),coalesce(sum(t.amount),0),count(*) filter(where m.kind='historical_basis' and m.transaction_id=new.transaction_id and to_jsonb(t)=m.posted_row)
 into c,s,basis_count from public.finova_card_anchor_members m join public.transactions t on t.id=m.transaction_id where m.review_id=new.review_id;
 if basis_count<>1 or s<>0 or c<>(select jsonb_array_length(r.request->'rows')+1 from public.finova_card_anchor_reviews r where r.id=new.review_id)
 then raise exception 'Incomplete historical card recovery group';end if;
 return null;
end$$;
create constraint trigger card_anchor_basis_complete after insert on public.finova_card_anchor_basis_intents
 deferrable initially deferred for each row execute function finova_security.assert_card_anchor_basis_complete();
revoke all on function finova_security.assert_card_anchor_basis_complete() from public,anon,authenticated,service_role;
notify pgrst,'reload schema';
commit;
