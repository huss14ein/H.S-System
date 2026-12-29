begin;set local lock_timeout='5s';set local statement_timeout='120s';

-- 062 recovered_effective_broker_ledger
-- TEST ONLY effective broker economic ledger. Raw book remains immutable audit; exact source
-- source occurrences drive the authoritative broker transaction view. No account or ledger mutation.
create table public.recovered_effective_broker_ledger_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),source_review_id uuid not null unique references public.recovered_broker_source_reviews(id),gross_review_id uuid not null references public.recovered_source_gross_reviews(id),
 reviewer_actor uuid not null references auth.users(id),plan jsonb not null,raw_snapshot_hash text not null,digest text not null unique,result jsonb not null,created_at timestamptz not null default now(),check(user_id<>reviewer_actor));
create table public.recovered_effective_broker_ledger_activations(
 review_id uuid primary key references public.recovered_effective_broker_ledger_reviews(id),owner_id uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default now());
create table public.recovered_effective_broker_legacy_exclusions(
 review_id uuid not null references public.recovered_effective_broker_ledger_activations(review_id),transaction_id uuid primary key references public.investment_transactions(id),source_id uuid not null references public.exact_corporate_cash_source_evidence(id),original_book jsonb not null,reason text not null check(reason='unsupported_raw_trade_not_in_complete_corporate_source'));
do $$declare t text;begin foreach t in array array['recovered_effective_broker_ledger_reviews','recovered_effective_broker_ledger_activations','recovered_effective_broker_legacy_exclusions'] loop
 execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_effective_broker_ledger before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);
end loop;end$$;
create function public.effective_broker_raw_trade_hash(u uuid,a uuid) returns text language sql stable security definer set search_path='' as $$
 select encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) order by t.id),'[]'::jsonb)::text,'UTF8')),'hex') from public.investment_transactions t where t.user_id=u and t.account_id=a and t.type in('buy','sell');
$$;
revoke all on function public.effective_broker_raw_trade_hash(uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.project_recovered_effective_broker_ledger(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare s public.recovered_broker_source_reviews%rowtype;g record;corp record;dated record;r jsonb;gr jsonb;rr jsonb;sym text;rawseq int;used_seq int[]:='{}';used_ids uuid[]:='{}';excl uuid[];rawids uuid[];raw_count int;src_n int;src_ids uuid[];t record;sf record;nf record;ce jsonb;sl jsonb;se jsonb;x jsonb;rows jsonb:='[]';norm jsonb;rel jsonb;groupids jsonb;source_trade_count int:=0;cash_close numeric;record_hash text;capital_ids uuid[]:='{}';n int;
begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['scope','source_review_id','gross_review_id','trade_groups','raw_snapshot_hash']<>'{}'::jsonb or p->>'scope' is distinct from 'complete_effective_broker_source_economic_ledger' or jsonb_typeof(p->'trade_groups') is distinct from 'array' or coalesce(p->>'raw_snapshot_hash','')!~'^[0-9a-f]{64}$' then raise exception 'Complete reviewed broker source and raw trade scope required';end if;
 select * into s from public.recovered_broker_source_reviews where id=(p->>'source_review_id')::uuid and user_id=u;
 if not found or not exists(select 1 from public.recovered_broker_source_confirmations c where c.review_id=s.id and c.manifest_hash=s.manifest_hash and c.reviewer_actor not in(s.user_id,s.intake_actor)) or public.rbr_project(s.user_id,s.account_id,s.portfolio_id,s.manifest,s.source_rows) is distinct from s.result then raise exception 'Active complete source economics required';end if;
 select r.*,a.receipt_sha256 into g from public.recovered_source_gross_reviews r join public.recovered_source_gross_activations a on a.review_id=r.id and a.owner_id=r.owner_id where r.id=(p->>'gross_review_id')::uuid and r.owner_id=u and r.source_review_id=s.id;
 if not found or public.calculate_recovered_source_gross(s.id,g.crosswalk) is distinct from g.gross_receipt or g.receipt_sha256 is distinct from encode(sha256(convert_to(g.gross_receipt::text,'UTF8')),'hex') then raise exception 'Active exact gross source crosswalk required';end if;
 select e.*,d.result disposition into corp from public.exact_corporate_cash_source_evidence e join public.exact_corporate_reversal_dispositions d on d.source_id=e.id and d.owner_id=u and d.statement_proof_id=s.id join public.exact_corporate_reversal_activations a on a.disposition_id=d.id and a.owner_id=u where e.id=(s.manifest->'disposition'->>'cash_evidence_id')::uuid and not exists(select 1 from public.exact_corporate_cash_source_revocations v where v.commit_id=e.id);
 if not found or corp.disposition->>'final_quantity'<>'0' then raise exception 'Exact active corporate disposition required';end if;
 select x.id,x.result into dated from public.recovered_broker_owner_dated_dividend_reviews x join public.recovered_broker_owner_dated_dividend_commits c on c.review_id=x.id and c.user_id=u where x.user_id=u and x.account_id=s.account_id and x.portfolio_id=s.portfolio_id and x.result->>'historical_mark_id'=s.manifest->>'mark_id';
 if not found or not public.recovered_owner_dated_dividend_anchor_matches(u,s.account_id,s.portfolio_id,(s.manifest->>'mark_id')::uuid) then raise exception 'Active confirmed later broker cash/receipt anchor required';end if;
 select coalesce(array_agg(id order by id),'{}'),count(*) into rawids,raw_count from public.investment_transactions where user_id=u and account_id=s.account_id and type in('buy','sell');
 record_hash:=public.effective_broker_raw_trade_hash(u,s.account_id);if record_hash is distinct from p->>'raw_snapshot_hash' then raise exception 'Raw book snapshot changed';end if;
 for gr in select value from jsonb_array_elements(p->'trade_groups') loop
  if jsonb_typeof(gr) is distinct from 'object' or gr-array['authority','symbol','sequences','raw_ids']<>'{}'::jsonb or jsonb_typeof(gr->'sequences') is distinct from 'array' or jsonb_typeof(gr->'raw_ids') is distinct from 'array' or jsonb_array_length(gr->'sequences')<>jsonb_array_length(gr->'raw_ids') or jsonb_array_length(gr->'sequences')<1 then raise exception 'Exact source/raw group required';end if;
  sym:=gr->>'symbol';select array_agg(value::uuid) into src_ids from jsonb_array_elements_text(gr->'raw_ids');
  for rawseq in select value::int from jsonb_array_elements_text(gr->'sequences') loop
   select value into r from jsonb_array_elements(s.source_rows) where (value->>'sequence')::int=rawseq;
   if not found or r->>'kind' not in('buy','sell') or rawseq=any(used_seq) then raise exception 'Duplicate or nontrade source execution';end if;
   ce:=null;select value into ce from jsonb_array_elements(g.crosswalk) where (value->>'sequence')::int=rawseq;
   if not found or ce->>'symbol'<>sym then raise exception 'Gross canonical source symbol differs';end if;
   used_seq:=array_append(used_seq,rawseq);
   if gr->>'authority'='exact_source_execution_equivalent_raw_group' then
    if exists(select 1 from jsonb_array_elements(s.manifest->'split_commits') z join public.exact_split_source_evidence e on e.id=(z->>'id')::uuid where e.symbol=sym) or sym=corp.symbol or r->>'currency'<>'USD' then raise exception 'Special source must use specific immutable membership';end if;
    if exists(select 1 from public.investment_transactions i where i.id=any(src_ids) and (i.user_id<>u or i.account_id<>s.account_id or i.portfolio_id<>s.portfolio_id or i.symbol<>sym or i.type<>r->>'kind' or i.date<>left(r->>'datetime',10) or i.quantity<>(r->>'quantity')::numeric or i.price<>(r->>'price')::numeric or i.currency<>r->>'currency')) then raise exception 'Exact equivalent raw book execution differs';end if;
   elsif gr->>'authority'='immutable_exact_split_source_legacy_link' then
    if cardinality(src_ids)<>1 then raise exception 'Distinct split link required';end if;
    select e.* into sf from public.exact_split_source_evidence e where e.user_id=u and e.portfolio_id=s.portfolio_id and e.symbol=sym and not exists(select 1 from public.exact_split_source_revocations v where v.commit_id=e.id);
    if not found then raise exception 'Active split source required';end if;
    select value into se from jsonb_array_elements(sf.source_events) where value->>'source_hash'=ce->>'canonical_source_hash';
    if not found or not exists(select 1 from jsonb_array_elements(sf.legacy_links) z where z->>'source_id'=se->>'id' and (z->>'legacy_id')::uuid=src_ids[1]) then raise exception 'Original split source/book link differs';end if;
   elsif gr->>'authority'='immutable_native_sar_source_legacy_link' then
    if cardinality(src_ids)<>1 or r->>'currency'<>'SAR' then raise exception 'Native source distinct link required';end if;
    select e.* into nf from public.exact_native_sar_source_evidence e where e.user_id=u and e.portfolio_id=s.portfolio_id and e.symbol=sym;
    if not found then raise exception 'Native source required';end if;
    select value into se from jsonb_array_elements(nf.source_events) where value->>'source_hash'=ce->>'canonical_source_hash';
    if not found or not exists(select 1 from jsonb_array_elements(nf.legacy_links) z where z->>'source_id'=se->>'id' and (z->>'legacy_id')::uuid=src_ids[1]) then raise exception 'Original native source/book link differs';end if;
   elsif gr->>'authority'='immutable_corporate_source_legacy_link' then
    if cardinality(src_ids)<>1 or sym<>corp.symbol or not exists(select 1 from jsonb_array_elements(corp.source_events) z where (z->>'sequence')::int=rawseq and z->>'source_hash'=ce->>'canonical_source_hash' and (z->>'legacy_id')::uuid=src_ids[1]) then raise exception 'Original corporate source/book link differs';end if;
   else raise exception 'Unknown source membership authority';end if;
  end loop;
  if exists(select 1 from unnest(src_ids) z where z=any(used_ids) or not(z=any(rawids))) or cardinality(src_ids)<>(select count(distinct z) from unnest(src_ids) z) then raise exception 'Duplicate or missing raw source member';end if;
  used_ids:=used_ids||src_ids;
 end loop;
 if cardinality(used_seq)<>(s.result->>'trade_count')::int or cardinality(used_ids)<>cardinality(used_seq) then raise exception 'Complete source trade membership required';end if;
 select coalesce(array_agg(z order by z),'{}') into excl from unnest(rawids) z where not(z=any(used_ids));
 if excl is distinct from (select coalesce(array_agg(value::uuid order by value::uuid),'{}') from jsonb_array_elements_text(corp.unmatched_legacy_ids)) then raise exception 'Unsupported raw rows differ from complete original corporate evidence';end if;
 if (select count(*) from public.investment_transactions i where i.user_id=u and i.account_id=s.account_id and i.id=any(excl) and exists(select 1 from jsonb_array_elements(corp.original_rows) z where (z->>'id')::uuid=i.id and z=to_jsonb(i)))<>cardinality(excl) then raise exception 'Unsupported raw corporate audit snapshot differs';end if;
 -- rbr_project has already revalidated all native source capital groups + date aliases, holdings, fee/VAT/dividends and historical mark.
 if (s.result->>'capital_members')::int<>(select count(*) from public.investment_transactions i where i.user_id=u and i.account_id=s.account_id and public.is_native_economic_capital(i)) then raise exception 'Current effective capital membership differs';end if;
 for r in select value from jsonb_array_elements(s.source_rows) order by (value->>'sequence')::int loop
  rawseq:=(r->>'sequence')::int;norm:=null;groupids:='[]';
  if r->>'kind' in('buy','sell') then
   select z into norm from jsonb_array_elements(g.gross_receipt->'rows') y cross join lateral jsonb_array_elements(y->'executions') z where (z->>'sequence')::int=rawseq;
   if not found then raise exception 'Effective gross economic execution missing';end if;
   select value->'raw_ids' into groupids from jsonb_array_elements(p->'trade_groups') where value->'sequences'@>jsonb_build_array(rawseq);
   if not found then raise exception 'Effective raw membership missing';end if;
   source_trade_count:=source_trade_count+1;
  end if;
  rows:=rows||jsonb_build_array(jsonb_build_object('sequence',rawseq,'source_hash',r->>'extraction_hash','date',r->>'datetime','kind',r->>'kind','symbol',r->>'symbol','original_qty',r->>'quantity','original_price',r->>'price','original_price_currency',r->>'currency','native_signed_sar',r->>'amount_sar','source_running_sar',r->>'running_sar','effective_execution',norm,'raw_member_ids',groupids,'reversal_is_not_trade',r->>'kind'='reversal'));
 end loop;
 cash_close:=(s.result->>'source_cash')::numeric+(dated.result->>'historic_owner_receipts_sar')::numeric+(dated.result->>'revised_historical_neutral_sar')::numeric+(dated.result->>'later_receipts_sar')::numeric;
 if cash_close<>(dated.result->>'current_observed_cash_sar')::numeric then raise exception 'Full source-native cash bridge does not close';end if;
 return jsonb_build_object('status','verified_complete_effective_broker_source_ledger','source_review_id',s.id,'account_id',s.account_id,'portfolio_id',s.portfolio_id,'source_rows',rows,'new_receipt_rows',dated.result->'receipt_rows','raw_trade_count',raw_count,'canonical_trade_count',source_trade_count,'unsupported_raw_ids',to_jsonb(excl),'unsupported_raw_count',cardinality(excl),'historical_symbols',s.result->'historical_symbol_count','current_positions',s.result->'current_position_count','capital_members',s.result->'capital_members','net_capital_sar',s.result->>'net_capital','gross_usd',g.gross_receipt->'gross_usd','gross_sar',g.gross_receipt->'gross_native_sar','historical_gain',s.result->'gain','historical_roi_percent',s.result->'roi_percent','statement_cash_sar',s.result->>'source_cash','historical_receipts_sar',dated.result->>'historic_owner_receipts_sar','residual_sar',dated.result->>'revised_historical_neutral_sar','later_receipts_sar',dated.result->>'later_receipts_sar','current_cash_sar',cash_close::text,'historical_dividends_sar',dated.result->>'revised_historical_dividends_sar','statement_through',s.manifest->>'source_end','historical_mark_date',s.result->>'as_of_date','current_cash_date',dated.result->>'current_cash_observed_at','current_roi_available',false,'economic_source_ledger_closed',true,'raw_audit_preserved',true,'bank_origin_completeness',false,'financial_posting',false);
end;$$;
revoke all on function public.project_recovered_effective_broker_ledger(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.review_recovered_effective_broker_ledger(p_id uuid,p_owner uuid,p_plan jsonb) returns text language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();r jsonb;d text;o public.recovered_effective_broker_ledger_reviews%rowtype;
begin
 if a is null or a=p_owner then raise exception 'Independent source reviewer required';end if;
 r:=public.project_recovered_effective_broker_ledger(p_owner,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,r)::text,'UTF8')),'hex');
 select * into o from public.recovered_effective_broker_ledger_reviews where id=p_id or source_review_id=(p_plan->>'source_review_id')::uuid;
 if found then if o.id=p_id and o.reviewer_actor=a and o.digest=d then return d;end if;raise exception 'Conflicting effective broker review';end if;
 insert into public.recovered_effective_broker_ledger_reviews(id,user_id,source_review_id,gross_review_id,reviewer_actor,plan,raw_snapshot_hash,digest,result) values(p_id,p_owner,(p_plan->>'source_review_id')::uuid,(p_plan->>'gross_review_id')::uuid,a,p_plan,p_plan->>'raw_snapshot_hash',d,r);return d;
end;$$;
revoke all on function public.review_recovered_effective_broker_ledger(uuid,uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.review_recovered_effective_broker_ledger(uuid,uuid,jsonb) to finova_source_reviewer;
create function public.activate_recovered_effective_broker_ledger(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();o public.recovered_effective_broker_ledger_reviews%rowtype;r jsonb;old public.recovered_effective_broker_ledger_activations%rowtype;rid uuid;sid uuid;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner only';end if;
 select * into o from public.recovered_effective_broker_ledger_reviews where id=p_id and user_id=u for update;if not found or p_digest is distinct from o.digest then raise exception 'Independent reviewed source ledger required';end if;
 r:=public.project_recovered_effective_broker_ledger(u,o.plan);if r is distinct from o.result then raise exception 'Effective source ledger changed';end if;
 select * into old from public.recovered_effective_broker_ledger_activations where review_id=p_id;if found then if old.owner_id=u and old.digest=o.digest then return r;end if;raise exception 'Conflicting effective source activation';end if;
 insert into public.recovered_effective_broker_ledger_activations values(p_id,u,o.digest,now());
 select (s.manifest->'disposition'->>'cash_evidence_id')::uuid into sid from public.recovered_broker_source_reviews s where s.id=o.source_review_id;
 for rid in select value::uuid from jsonb_array_elements_text(r->'unsupported_raw_ids') loop
  insert into public.recovered_effective_broker_legacy_exclusions(review_id,transaction_id,source_id,original_book,reason) select p_id,i.id,sid,to_jsonb(i),'unsupported_raw_trade_not_in_complete_corporate_source' from public.investment_transactions i where i.id=rid and i.user_id=u;
 end loop;return r;
end;$$;
revoke all on function public.activate_recovered_effective_broker_ledger(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.activate_recovered_effective_broker_ledger(uuid,text) to authenticated;
create function public.read_my_recovered_effective_broker_ledger() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o record;r jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner only';end if;
 for o in select a.id,a.plan,a.result from public.recovered_effective_broker_ledger_reviews a join public.recovered_effective_broker_ledger_activations b on b.review_id=a.id and b.digest=a.digest and b.owner_id=a.user_id where a.user_id=u loop
  begin r:=public.project_recovered_effective_broker_ledger(u,o.plan);if r is distinct from o.result or (select count(*) from public.recovered_effective_broker_legacy_exclusions e join public.investment_transactions t on t.id=e.transaction_id and to_jsonb(t)=e.original_book where e.review_id=o.id)<>(r->>'unsupported_raw_count')::int then raise exception 'Raw audit changed';end if;
  outrows:=outrows||jsonb_build_array(r||jsonb_build_object('review_id',o.id,'authoritative_effective_ledger',true));exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',o.id,'status','effective_source_ledger_stale','economic_source_ledger_closed',false));end;
 end loop;return outrows;
end;$$;
revoke all on function public.read_my_recovered_effective_broker_ledger() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_effective_broker_ledger() to authenticated;


-- 063 recovered_existing_account_owner_supersession
-- TEST-ONLY; later explicit owner confirmation supersedes an earlier account-attribution hold.
-- Keep existing three booked rows, no invented original bill, no cash or budget adjustment.
create table public.recovered_bank_scope_supersessions(prior_review_id uuid primary key references public.recovered_bank_scope_holds(review_id),new_review_id uuid unique not null references public.recovered_bank_scope_commits(review_id),before_receipt jsonb not null,after_receipt jsonb not null,created_at timestamptz not null default now());
alter table public.recovered_bank_scope_supersessions enable row level security;
revoke all on public.recovered_bank_scope_supersessions from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_recovered_scope_supersession before update or delete on public.recovered_bank_scope_supersessions for each row execute function public.reject_recovered_bank_scope_mutation();
create function public.validate_existing_account_owner_supersession(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare oldr public.recovered_bank_scope_reviews%rowtype; a public.accounts%rowtype; t public.transactions%rowtype;bankv public.transactions%rowtype; prev jsonb; rr jsonb; rows jsonb:=p->'rows'; old_deposit jsonb; ids uuid[]:='{}'; hs text[]:='{}'; idx integer:=0; run numeric:=0; n numeric; prior_date date; s date; rid uuid;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['prior_review_id','issuer_sha256','owner_attestation_sha256','source_identity_hash','owner_cutoff','rows']<>'{}'::jsonb or coalesce(p->>'issuer_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_attestation_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or jsonb_typeof(rows) is distinct from 'array' or jsonb_array_length(rows)<>3 then raise exception 'Exact existing owner account supersession required';end if;
 select r.* into oldr from public.recovered_bank_scope_reviews r join public.recovered_bank_scope_holds h on h.review_id=r.id where r.id=(p->>'prior_review_id')::uuid and r.user_id=u and h.user_id=u and h.blocks_account_application and h.reason='shared_historical_household_attribution_unresolved' and r.plan->>'mode'='single_owner_deposit_quarantine';
 if not found or oldr.plan->>'issuer_sha256' is distinct from p->>'issuer_sha256' or oldr.plan->>'owner_attestation_sha256'=p->>'owner_attestation_sha256' or (p->>'owner_cutoff')::date<=(oldr.plan->>'owner_cutoff')::date or exists(select 1 from public.recovered_bank_scope_supersessions where prior_review_id=oldr.id) then raise exception 'Distinct later owner evidence for an unresolved prior hold required';end if;
 old_deposit:=oldr.plan->'rows'->0;
 select * into a from public.accounts where id=(oldr.plan->>'account_id')::uuid and user_id=u;
 if not found or a.type<>'Checking' or a.currency<>'SAR' or a.name is distinct from oldr.plan->>'account_name' or a.balance<>(oldr.plan->>'closing')::numeric or coalesce(trim(a.owner),'')<>'' or (select count(*) from public.transactions where "accountId"=a.id)<>3 or exists(select 1 from public.account_shares where account_id=a.id) then raise exception 'Owner account anchor or exact three row scope differs';end if;
 for rr in select value from jsonb_array_elements(rows) loop
  idx:=idx+1;rid:=(rr->>'transaction_id')::uuid;s:=(rr->>'date')::date;n:=(rr->>'amount')::numeric;
  if rr-array['ordinal','transaction_id','source_hash','date','amount','running_balance','basis','kind','description','existing','physical_page','physical_row','time']<>'{}'::jsonb or (rr->>'ordinal')::int<>idx or rr->>'existing' is distinct from 'true' or rid=any(ids) or coalesce(rr->>'source_hash','')!~'^[a-f0-9]{64}$' or rr->>'source_hash'=any(hs) or coalesce(rr->>'amount','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(rr->>'running_balance','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or n=0 or s>(p->>'owner_cutoff')::date or (prior_date is not null and s<prior_date) or exists(select 1 from public.recovered_bank_scope_rows where transaction_id=rid or source_hash=rr->>'source_hash') then raise exception 'Unique ordered existing source rows required';end if;
  ids:=array_append(ids,rid);hs:=array_append(hs,rr->>'source_hash');prior_date:=s;run:=run+n;if run<>(rr->>'running_balance')::numeric then raise exception 'Exact running source balance differs';end if;
  select * into t from public.transactions where id=rid and user_id=u;
  select x into prev from jsonb_array_elements(oldr.snapshot->'bank')x where x->>'id'=rid::text;
  if t.id is null or t."accountId"<>a.id or t.status<>'Approved' or t.amount<>n or t.date<>s or t.description is distinct from rr->>'description' or t.type is distinct from (case when n>0 then 'income' else 'expense' end) or to_jsonb(t) is distinct from prev then raise exception 'Reviewed existing raw row differs';end if;
  if idx=1 then
   if n<=0 or t.category<>'Other Income' or rr->>'kind'<>'owner_confirmed_unmatched_bill_reimbursement' or rr->>'basis'<>'owner_attested' or not (oldr.plan->'legacy_ids' @> jsonb_build_array(rid::text)) or t."transferGroupId" is not null or t.transfer_group_id is not null or t."transferRole" is not null or t.transfer_role is not null or t.reconciliation_adjustment_id is not null or t."statementId" is not null or t."recurringId" is not null or t.recurring_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or coalesce(t.note,'') like '%__FINOVA_SPLITS__%' or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(s,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=rid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=rid::text) then raise exception 'Existing standalone receipt and independent owner purpose required';end if;
  elsif idx=2 then
   if n<>-((rows->0->>'amount')::numeric) or n>=0 or rr->>'kind'<>'owner_confirmed_personal_shared_expense' or rr->>'basis'<>'owner_attested' or not(oldr.plan->'legacy_ids' @> jsonb_build_array(rid::text)) or lower(trim(coalesce(t."budgetCategory",t.budget_category,t.category,'')))<>'dining & entertainment' then raise exception 'Existing personal shared expense must be retained';end if;
  else
   if rid<>(old_deposit->>'transaction_id')::uuid or rr-array['ordinal','kind'] is distinct from old_deposit-array['ordinal','kind'] or rr->>'kind'<>'owner_confirmed_reciprocal_deposit' then raise exception 'Original reciprocal deposit identity must remain exact';end if;
   select * into bankv from public.transactions where id=(oldr.plan->>'reciprocal_bank_id')::uuid and user_id=u;
   if not found or t."transferGroupId" is null or bankv."transferGroupId" is distinct from t."transferGroupId" or t."transferRole"<>'principal_in' or bankv."transferRole"<>'principal_out' or bankv.amount<>-n or bankv.date<>s or bankv.status<>'Approved' or bankv."accountId"=a.id or (select count(*) from public.transactions where "transferGroupId"=t."transferGroupId")<>2 then raise exception 'Actual reciprocal deposit differs';end if;
  end if;
 end loop;
 if run<>a.balance or run<>(oldr.plan->>'closing')::numeric then raise exception 'Whole owner scope not exact';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_existing_account_owner_supersession(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_existing_account_owner_supersession(p_id uuid,p_owner uuid,p_plan jsonb,p_issuer bytea,p_attestation bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();snap jsonb;digestv text;
begin
 if actor is null or actor=p_owner or p_id is null or p_issuer is null or p_attestation is null or encode(sha256(p_issuer),'hex') is distinct from p_plan->>'issuer_sha256' or encode(sha256(p_attestation),'hex') is distinct from p_plan->>'owner_attestation_sha256' then raise exception 'Independent source and latest owner attestation bytes required';end if;
 snap:=public.validate_existing_account_owner_supersession(p_owner,p_plan);digestv:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,snap)::text,'UTF8')),'hex');
 insert into public.recovered_bank_scope_reviews(id,user_id,intake_actor,plan,snapshot,digest) values(p_id,p_owner,actor,p_plan,snap,digestv);return digestv;
end$$;
revoke all on function public.retain_existing_account_owner_supersession(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_existing_account_owner_supersession(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_existing_account_owner_supersession(p_id uuid,p_digest text,p_issuer bytea,p_attestation bytea) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_bank_scope_reviews%rowtype;actor uuid:=auth.uid();
begin
 select * into r from public.recovered_bank_scope_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or p_issuer is null or p_attestation is null or encode(sha256(p_issuer),'hex') is distinct from r.plan->>'issuer_sha256' or encode(sha256(p_attestation),'hex') is distinct from r.plan->>'owner_attestation_sha256' or public.validate_existing_account_owner_supersession(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact supersession review required';end if;
 insert into public.recovered_bank_scope_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_existing_account_owner_supersession(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_existing_account_owner_supersession(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.apply_existing_account_owner_supersession(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); r public.recovered_bank_scope_reviews%rowtype;o public.recovered_bank_scope_reviews%rowtype; before_s jsonb;after_s jsonb;oldrow jsonb;newrow jsonb;rr jsonb;a uuid;receipt uuid; t public.transactions%rowtype;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_bank_scope_commits,public.recovered_bank_scope_rows,public.recovered_bank_scope_holds,public.recovered_bank_scope_supersessions in share row exclusive mode;
 select * into r from public.recovered_bank_scope_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.recovered_bank_scope_confirmations c where review_id=p_id and c.digest=p_digest and c.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent reviewed owner scope required';end if;
 if exists(select 1 from public.recovered_bank_scope_supersessions where new_review_id=p_id) then return jsonb_build_object('status','already_applied','source_count',3,'current_cash_delta','0.00');end if;
 before_s:=public.validate_existing_account_owner_supersession(u,r.plan);if before_s is distinct from r.snapshot then raise exception 'Reviewed owner account graph stale';end if;
 select * into o from public.recovered_bank_scope_reviews where id=(r.plan->>'prior_review_id')::uuid;
 a:=(o.plan->>'account_id')::uuid;receipt:=(r.plan->'rows'->0->>'transaction_id')::uuid;select to_jsonb(x) into oldrow from public.transactions x where id=receipt;

 insert into public.recovered_bank_scope_commits values(p_id,u,a,'existing_owner_confirmed_account_supersession',r.plan->>'source_identity_hash',(o.plan->>'opening')::numeric,(o.plan->>'closing')::numeric,(o.plan->>'issuer_cutoff')::date,(r.plan->>'owner_cutoff')::date,3,now());
 update public.transactions set category='Reimbursement (original bill unmatched)' where id=receipt and user_id=u returning to_jsonb(transactions.*) into newrow;
 if newrow is null or newrow-array['category','updated_at'] is distinct from oldrow-array['category','updated_at'] then raise exception 'Receipt classification unexpectedly changed financial identity';end if;
 for rr in select value from jsonb_array_elements(r.plan->'rows') loop
  select * into t from public.transactions where id=(rr->>'transaction_id')::uuid and user_id=u;
  insert into public.recovered_bank_scope_rows values(p_id,(rr->>'ordinal')::int,rr->>'source_hash',t.id,rr,to_jsonb(t));
 end loop;
 insert into public.recovered_bank_scope_supersessions(prior_review_id,new_review_id,before_receipt,after_receipt) values(o.id,p_id,oldrow,newrow);
 insert into public.recovered_bank_scope_holds(review_id,user_id,account_id,reason,source_count,blocks_account_application) values(p_id,u,a,'owner_reimbursement_original_bill_unlinked',1,false);
 after_s:=public.recovered_bank_scope_snapshot(u);
 if before_s-'bank' is distinct from after_s-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'bank')x where x->>'id'<>receipt::text) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'bank')x where x->>'id'<>receipt::text) then raise exception 'Unexpected unrelated ledger or shared budget change; rollback';end if;
 return jsonb_build_object('status','applied','source_count',3,'current_cash_delta','0.00','source_closing',o.plan->>'closing','whole_account_release',true,'economic_counterpart_claim',false);
end$$;
revoke all on function public.apply_existing_account_owner_supersession(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_existing_account_owner_supersession(uuid,text) to authenticated;

create or replace function public.read_recovered_bank_scope(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only recovered source scope required';end if;
 return jsonb_build_object('scopes',(select coalesce(jsonb_agg(to_jsonb(c) order by committed_at),'[]') from public.recovered_bank_scope_commits c where user_id=u and account_id=p_account),
 'source_count',(select count(*) from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id where c.user_id=u and c.account_id=p_account),
 'current_identity_count',(select count(*) from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id join public.transactions t on t.id=s.transaction_id and t.user_id=u and t."accountId"=p_account and t.amount=(s.source_row->>'amount')::numeric and t.date=(s.source_row->>'date')::date and t.status='Approved' and t.description=s.source_row->>'description' where c.user_id=u and c.account_id=p_account),
 'holds',(select coalesce(jsonb_agg(jsonb_build_object('reason',h.reason,'source_count',h.source_count,'blocks_account_application',h.blocks_account_application) order by h.created_at),'[]') from public.recovered_bank_scope_holds h where h.user_id=u and h.account_id=p_account and not exists(select 1 from public.recovered_bank_scope_supersessions x where x.prior_review_id=h.review_id)),
 'held_source_count',(select coalesce(sum(h.source_count),0) from public.recovered_bank_scope_holds h where h.user_id=u and h.account_id=p_account and h.blocks_account_application and not exists(select 1 from public.recovered_bank_scope_supersessions x where x.prior_review_id=h.review_id)),
 'economic_counterpart_claim',false,'whole_account_release',exists(select 1 from public.recovered_bank_scope_commits c where c.user_id=u and c.account_id=p_account and c.mode='existing_owner_confirmed_account_supersession' and c.source_count=3 and (select count(*) from public.transactions where user_id=u and "accountId"=p_account)=3 and (select sum(amount) from public.transactions where user_id=u and "accountId"=p_account and status='Approved')=c.closing and (select balance from public.accounts where id=p_account and user_id=u)=c.closing and (select count(*) from public.recovered_bank_scope_rows s join public.transactions t on t.id=s.transaction_id where s.review_id=c.review_id and t.user_id=u and t."accountId"=p_account and t.amount=(s.source_row->>'amount')::numeric and t.date=(s.source_row->>'date')::date and t.status='Approved' and t.description=s.source_row->>'description')=3 and exists(select 1 from public.recovered_bank_scope_supersessions x join public.recovered_bank_scope_reviews oldr on oldr.id=x.prior_review_id join public.recovered_bank_scope_rows s on s.review_id=x.new_review_id and s.source_ordinal=3 join public.transactions t on t.id=s.transaction_id join public.transactions b on b.id=(oldr.plan->>'reciprocal_bank_id')::uuid where x.new_review_id=c.review_id and b.user_id=u and b.status='Approved' and b."accountId"<>p_account and t."transferGroupId" is not null and b."transferGroupId"=t."transferGroupId" and b."transferRole"='principal_out' and t."transferRole"='principal_in' and b.amount=-t.amount and b.date=t.date and (select count(*) from public.transactions z where z."transferGroupId"=t."transferGroupId")=2)));
end$$;

create function public.guard_owner_unmatched_bill_reimbursement() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if lower(trim(coalesce(new.category,'')))<>'reimbursement (original bill unmatched)' then return new;end if;
 if tg_op='INSERT' then raise exception 'Unmatched bill reimbursement requires independently reviewed existing source';end if;
 if not exists(select 1 from public.recovered_bank_scope_commits c join public.recovered_bank_scope_reviews r on r.id=c.review_id where c.user_id=new.user_id and c.mode='existing_owner_confirmed_account_supersession' and (r.plan->'rows'->0->>'transaction_id')::uuid=new.id and r.snapshot->'bank' @> jsonb_build_array(to_jsonb(old)) and (to_jsonb(new)-array['category','updated_at'])=(to_jsonb(old)-array['category','updated_at'])) then raise exception 'Unmatched bill reimbursement requires independently reviewed existing source';end if;
 return new;
end$$;
revoke all on function public.guard_owner_unmatched_bill_reimbursement() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_owner_unmatched_bill_reimbursement before insert or update on public.transactions for each row execute function public.guard_owner_unmatched_bill_reimbursement();


-- 064 recovered_global_route_exceptions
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


-- 065 recovered_imported_installment_obligations
create table public.imported_installment_obligations (
 id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id),
 plan_id uuid not null unique references public.installment_plans(id) deferrable initially deferred,
 installment_id uuid not null unique references public.installments(id) deferrable initially deferred,
 liability_id uuid not null unique references public.liabilities(id) deferrable initially deferred,
 provider public.installment_provider not null check(provider in ('TAMARA','TABBY')),
 merchant text not null check(length(merchant) between 1 and 200),
 provider_sequence integer not null check(provider_sequence>0 and provider_sequence<=48),
 observed_minor bigint not null check(observed_minor>0),
 snapshot_date date not null, due_date date not null, due_in_days integer,
 source_sha256 text not null check(source_sha256 ~ '^[0-9a-f]{64}$'),
 source_ordinal integer not null check(source_ordinal>0),
 created_at timestamptz not null default now(),
 unique(user_id,source_sha256,source_ordinal),
 unique(user_id,provider,merchant,provider_sequence,snapshot_date),
 check(due_in_days is null or (due_in_days>=0 and due_date=snapshot_date+due_in_days))
);
create table public.imported_installment_write_permits (
 obligation_id uuid primary key, transaction_id bigint not null
);
alter table public.imported_installment_obligations enable row level security;
alter table public.imported_installment_write_permits enable row level security;
revoke all on public.imported_installment_obligations,public.imported_installment_write_permits from public,anon,authenticated;
create function public.guard_imported_installment_obligation() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
declare target uuid; protected_id uuid; oldrow jsonb; newrow jsonb;
begin
 if TG_OP<>'INSERT' then oldrow:=to_jsonb(old); end if;
 if TG_OP<>'DELETE' then newrow:=to_jsonb(new); end if;
 target:=coalesce((oldrow->>'id')::uuid,(newrow->>'id')::uuid);
 select id into protected_id from imported_installment_obligations
 where case TG_TABLE_NAME when 'installment_plans' then plan_id when 'installments' then installment_id else liability_id end=target
 or (TG_TABLE_NAME='installments' and (plan_id=(newrow->>'plan_id')::uuid or plan_id=(oldrow->>'plan_id')::uuid));
 if protected_id is not null and not exists(select 1 from imported_installment_write_permits where obligation_id=protected_id and transaction_id=txid_current()) then
  raise exception 'Existing source obligation requires the evidence-linked workflow';
 end if;
 if protected_id is null and TG_TABLE_NAME='installment_plans' and newrow->'metadata'->>'mode'='existing_obligation_only' then
  raise exception 'Use existing obligation import';
 end if;
 if TG_OP='DELETE' then return old; end if;
 return new;
end $$;
create trigger guard_imported_plan before insert or update or delete on public.installment_plans for each row execute function public.guard_imported_installment_obligation();
create trigger guard_imported_schedule before insert or update or delete on public.installments for each row execute function public.guard_imported_installment_obligation();
create trigger guard_imported_liability before insert or update or delete on public.liabilities for each row execute function public.guard_imported_installment_obligation();
create function public.import_existing_installment(p_provider text,p_merchant text,p_sequence integer,p_minor text,p_snapshot date,p_due date,p_relative_days integer,p_sha text,p_ordinal integer)
returns uuid language plpgsql security definer set search_path=public,pg_temp as $$
declare uid uuid:=auth.uid(); prior imported_installment_obligations%rowtype;
 oid uuid:=gen_random_uuid(); pid uuid:=gen_random_uuid(); iid uuid:=gen_random_uuid(); lid uuid:=gen_random_uuid(); minor bigint; mer text:=trim(p_merchant);
begin
 if uid is null or not exists(select 1 from users where id=uid and approved and role='Admin') then raise exception 'Owner approval required'; end if;
 if p_provider is null or p_provider not in ('TAMARA','TABBY') or mer is null or length(mer) not between 1 and 200 or p_minor is null or p_minor !~ '^[1-9][0-9]{0,11}$' or p_snapshot is null or p_snapshot>current_date or p_due is null or p_sequence is null or p_sequence not between 1 and 48 or p_sha is null or p_sha !~ '^[0-9a-f]{64}$' or p_ordinal is null or p_ordinal<1 or (p_relative_days is not null and (p_relative_days<0 or p_due<>p_snapshot+p_relative_days)) then raise exception 'Exact source fields required'; end if;
 minor:=p_minor::bigint;
 perform pg_advisory_xact_lock(hashtext(uid::text));
 select * into prior from imported_installment_obligations where user_id=uid and source_sha256=p_sha and source_ordinal=p_ordinal;
 if found then
  if prior.provider::text=p_provider and prior.merchant=mer and prior.provider_sequence=p_sequence and prior.observed_minor=minor and prior.snapshot_date=p_snapshot and prior.due_date=p_due and prior.due_in_days is not distinct from p_relative_days then return prior.id; end if;
  raise exception 'Source occurrence conflicts';
 end if;
 if exists(select 1 from installment_plans p where p.user_id=uid and p.provider::text=p_provider and p.status in ('PENDING_ACTIVATION','ACTIVE','DEFAULTED') and coalesce(p.metadata->>'mode','')<>'existing_obligation_only') then
  raise exception 'Prior provider plan exists; verify source identity before import';
 end if;
 -- Refuse automatic cross-snapshot duplicate when an original order ID is absent.
 if exists(select 1 from imported_installment_obligations where user_id=uid and provider::text=p_provider and lower(merchant)=lower(mer) and provider_sequence=p_sequence) then raise exception 'Possible prior obligation; verify identity before adding'; end if;
 insert into imported_installment_obligations(id,user_id,plan_id,installment_id,liability_id,provider,merchant,provider_sequence,observed_minor,snapshot_date,due_date,due_in_days,source_sha256,source_ordinal)
 values(oid,uid,pid,iid,lid,p_provider::installment_provider,mer,p_sequence,minor,p_snapshot,p_due,p_relative_days,p_sha,p_ordinal);
 insert into imported_installment_write_permits values(oid,txid_current());
 insert into installment_plans(id,user_id,provider,currency,total_amount_minor,installment_count,status,metadata)
 values(pid,uid,p_provider::installment_provider,'SAR',minor,1,'ACTIVE',jsonb_build_object('mode','existing_obligation_only','description',mer,'budgetCategory','Installments','original_purchase_known',false,'provider_sequence',p_sequence));
 insert into installments(id,plan_id,sequence,due_date,amount_minor,status,metadata)
 values(iid,pid,1,p_due,minor,'SCHEDULED',jsonb_build_object('provider_sequence',p_sequence,'source_snapshot',p_snapshot));
 insert into liabilities(id,user_id,name,type,amount,status) values(lid,uid,'Existing '||p_provider||' obligation: '||mer,'Personal Loan',-minor::numeric/100,'Active');
 delete from imported_installment_write_permits where obligation_id=oid;
 return oid;
end $$;
create function public.read_imported_installment_obligations() returns table(id uuid,provider text,merchant text,provider_sequence integer,observed_minor text,remaining_minor text,snapshot_date date,due_date date,due_in_days integer,source_sha256 text,source_ordinal integer)
 language sql stable security definer set search_path=public,pg_temp as $$
 select o.id,o.provider::text,o.merchant,o.provider_sequence,o.observed_minor::text,(-l.amount*100)::bigint::text,o.snapshot_date,o.due_date,o.due_in_days,o.source_sha256,o.source_ordinal
 from imported_installment_obligations o join liabilities l on l.id=o.liability_id
 where o.user_id=auth.uid() and exists(select 1 from users where users.id=auth.uid() and approved and role='Admin') order by o.due_date,o.source_ordinal
 $$;
revoke all on function public.import_existing_installment(text,text,integer,text,date,date,integer,text,integer),public.read_imported_installment_obligations() from public,anon;
grant execute on function public.import_existing_installment(text,text,integer,text,date,date,integer,text,integer),public.read_imported_installment_obligations() to authenticated;


-- 066 recovered_issuer_refund_inventory
-- TEST ONLY source-credit inventory; not an accounting claim, receipt posting,
-- proof of every purchase link, or new refund amount on any account.
create table public.issuer_refund_inventory_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.issuer_refund_inventory_confirmations(id uuid primary key references public.issuer_refund_inventory_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.issuer_refund_inventory_commits(id uuid primary key references public.issuer_refund_inventory_reviews(id),user_id uuid not null references auth.users(id),digest text not null);
create table public.issuer_refund_inventory_members(review_id uuid not null references public.issuer_refund_inventory_commits(id),user_id uuid not null references auth.users(id),document_sha text not null,source_ordinal int not null,row jsonb not null,primary key(user_id,document_sha,source_ordinal));
do $$declare t text;begin foreach t in array array['issuer_refund_inventory_reviews','issuer_refund_inventory_confirmations','issuer_refund_inventory_commits','issuer_refund_inventory_members'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_refund_inventory before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.issuer_refund_inventory_validate(p jsonb) returns void language plpgsql immutable set search_path='' as $$declare r jsonb;d text[];seen text[]:='{}';key text;begin
 if jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows')=0 then raise exception 'Exact issuer inventory rows required';end if;select array_agg(value->>'sha') into d from jsonb_array_elements(p->'documents');
 for r in select value from jsonb_array_elements(p->'rows') loop
  if r->>'document_sha' is null or not (r->>'document_sha')=any(d) or coalesce(r->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or coalesce(r->>'physical_page','')!~'^[1-9][0-9]{0,8}$' or coalesce(r->>'credit_minor','')!~'^[1-9][0-9]{0,14}$' or coalesce(r->>'merchant','')='' or coalesce(r->>'account_label','')='' or r->>'class' not in('explicit_purchase_refund','explicit_purchase_reversal','merchant_credit','retirement_provider_credit','fee_tax_reversal','provider_credit_unknown_purpose') or (r->>'underlying_date')::date>(r->>'posted_date')::date or coalesce(r->>'relationship','')='' or r->>'link_status' not in('source_reversal_pair','candidate_unlinked','original_unavailable','nonmerchant_provider_or_fee') then raise exception 'Exact native observed refund source fields required';end if;
  if r->>'link_status'='source_reversal_pair' and (r->>'class'<>'explicit_purchase_reversal' or r->>'candidate_original_minor' is distinct from r->>'credit_minor' or r->>'candidate_original_ordinal' is null) then raise exception 'Source reversal identity not proven';end if;
  if (r->>'candidate_original_ordinal' is null)<>(r->>'candidate_original_minor' is null) or (r->>'candidate_original_ordinal' is null)<>(r->>'candidate_original_date' is null) or (r->>'candidate_original_ordinal' is not null and (r->>'candidate_original_ordinal'!~'^[1-9][0-9]{0,8}$' or r->>'candidate_original_minor'!~'^[1-9][0-9]{0,14}$' or (r->>'candidate_original_date')::date>(r->>'underlying_date')::date)) then raise exception 'Candidate original facts inconsistent';end if;
  key:=(r->>'document_sha')||':'||(r->>'ordinal');if key=any(seen) then raise exception 'Duplicate issuer credit source occurrence';end if;seen:=array_append(seen,key);
 end loop;
end$$;
create function public.issuer_refund_inventory_retain(p_id uuid,p_owner uuid,p_plan jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();d text;begin if a is null or a=p_owner or not public.exception_owner(p_owner) then raise exception 'Independent source intake required';end if;perform public.exception_economic_check_docs(p_plan,p_docs);perform public.issuer_refund_inventory_validate(p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan)::text,'UTF8')),'hex');insert into public.issuer_refund_inventory_reviews values(p_id,p_owner,a,p_plan,d);return d;end$$;
create function public.issuer_refund_inventory_confirm(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.issuer_refund_inventory_reviews%rowtype;begin select * into r from public.issuer_refund_inventory_reviews where id=p_id;if not found or a is null or a in(r.user_id,r.intake_actor) or r.digest<>p_digest then raise exception 'Independent reviewer required';end if;perform public.exception_economic_check_docs(r.plan,p_docs);perform public.issuer_refund_inventory_validate(r.plan);insert into public.issuer_refund_inventory_confirmations values(p_id,a,p_digest);end$$;
create function public.issuer_refund_inventory_commit(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.issuer_refund_inventory_reviews%rowtype;x jsonb;begin if not public.exception_owner(u) then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.issuer_refund_inventory_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.issuer_refund_inventory_confirmations f where f.id=r.id and f.digest=r.digest and f.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent review required';end if;
 if exists(select 1 from public.issuer_refund_inventory_commits where id=p_id) then return jsonb_build_object('status','already_committed','financial_posting',false);end if;perform public.issuer_refund_inventory_validate(r.plan);insert into public.issuer_refund_inventory_commits values(p_id,u,p_digest);for x in select value from jsonb_array_elements(r.plan->'rows') loop insert into public.issuer_refund_inventory_members values(p_id,u,x->>'document_sha',(x->>'ordinal')::int,x);end loop;return jsonb_build_object('status','committed','rows',jsonb_array_length(r.plan->'rows'),'financial_posting',false);
 end$$;
create function public.read_my_issuer_refund_inventory() returns jsonb language sql stable security definer set search_path='' as $$select case when public.exception_owner(auth.uid()) then coalesce((select jsonb_agg(row||jsonb_build_object('financial_posting',false,'budget_attribution',false) order by row->>'posted_date',document_sha,source_ordinal) from public.issuer_refund_inventory_members where user_id=auth.uid()),'[]') else '[]' end$$;
revoke all on function public.issuer_refund_inventory_validate(jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.issuer_refund_inventory_retain(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.issuer_refund_inventory_retain(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
revoke all on function public.issuer_refund_inventory_confirm(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.issuer_refund_inventory_confirm(uuid,text,bytea[]) to finova_source_reviewer;
revoke all on function public.issuer_refund_inventory_commit(uuid,text),public.read_my_issuer_refund_inventory() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.issuer_refund_inventory_commit(uuid,text),public.read_my_issuer_refund_inventory() to authenticated;


-- 067 recovered_own_bank_peer_ledger
-- TEST ONLY. Independent native own-bank transfer/fee subset. Never asserts complete current account cash.
create table public.recovered_own_bank_peer_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_own_bank_peer_confirmations(review_id uuid primary key references public.recovered_own_bank_peer_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_own_bank_peer_commits(review_id uuid primary key references public.recovered_own_bank_peer_reviews(id),user_id uuid not null references auth.users(id),sender_account_id uuid not null references public.accounts(id),recipient_account_id uuid not null references public.accounts(id),group_count int not null,principal_minor numeric not null,fee_minor numeric not null,committed_at timestamptz not null default now());
create table public.recovered_own_bank_peer_members(review_id uuid not null references public.recovered_own_bank_peer_commits(review_id),account_id uuid not null references public.accounts(id),document_sha256 text not null,source_ordinal int not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),source_row jsonb not null,original_book jsonb,applied_book jsonb not null,transfer_group_id uuid not null,side text not null check(side in('sender','recipient','fee')),primary key(document_sha256,source_ordinal),unique(transfer_group_id,side));
create table public.recovered_own_bank_peer_legacy(review_id uuid not null references public.recovered_own_bank_peer_commits(review_id),transaction_id uuid primary key references public.transactions(id),transfer_group_id uuid not null,disposition text not null,before_book jsonb not null,rejected_book jsonb not null);
do $$declare n text;begin foreach n in array array['reviews','confirmations','commits','members','legacy'] loop execute format('alter table public.recovered_own_bank_peer_%I enable row level security',n);execute format('revoke all on public.recovered_own_bank_peer_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',n);execute format('create trigger immutable_own_bank_peer before update or delete on public.recovered_own_bank_peer_%I for each row execute function public.reject_recovered_bank_scope_mutation()',n);end loop;end$$;
create function public.own_bank_peer_member_current(m public.recovered_own_bank_peer_members) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.transactions t join public.recovered_own_bank_peer_commits c on c.review_id=m.review_id where t.id=m.transaction_id and t.user_id=c.user_id and t."accountId"=m.account_id and t.status='Approved' and to_jsonb(t)=m.applied_book and t.amount*100=(m.source_row->>'signed_minor')::numeric and coalesce(t."transferGroupId",t.transfer_group_id)=m.transfer_group_id)$$;
revoke all on function public.own_bank_peer_member_current(public.recovered_own_bank_peer_members) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.own_bank_peer_conflict(tid uuid,h text,o integer,sha text) returns boolean language sql stable security definer set search_path='' as $$select public.rajhi_card_peer_claim_conflict(tid,h,o,sha,true) or exists(select 1 from public.recovered_complete_bank_economic_members m where m.transaction_id=tid or (m.document_sha256=h and m.source_ordinal=o)) or exists(select 1 from public.recovered_complete_bank_economic_legacy where transaction_id=tid) or exists(select 1 from public.recovered_rajhi_card_peer_members m where m.transaction_id=tid or (m.document_sha256=h and m.source_ordinal=o)) or exists(select 1 from public.recovered_rajhi_card_peer_legacy where transaction_id=tid) or exists(select 1 from public.recovered_own_bank_peer_members m where m.transaction_id=tid or (m.document_sha256=h and m.source_ordinal=o)) or exists(select 1 from public.recovered_own_bank_peer_legacy where transaction_id=tid)$$;
revoke all on function public.own_bank_peer_conflict(uuid,text,integer,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.validate_own_bank_peers(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare sender uuid:=(p->>'sender_account_id')::uuid;recipient uuid:=(p->>'recipient_account_id')::uuid;d jsonb;s jsonb;g jsonb;m jsonb;src jsonb;outsrc jsonb;feesrc jsonb;insrc jsonb;t public.transactions%rowtype;side_ text;tid uuid;gid uuid;account_ uuid;amt numeric;run numeric;ord int;key_ text;used text[]:='{}';ids uuid[]:='{}';groups uuid[]:='{}';oldgroups uuid[]:='{}';oldids uuid[]:='{}';l jsonb;raw jsonb;v numeric;existing_count int;linked_count int;replacement jsonb;
begin
 if sender is null or recipient is null or sender=recipient or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or (select count(*) from public.accounts where id in(sender,recipient) and user_id=u and type='Checking' and currency='SAR')<>2 or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','transfer','fee'))) or jsonb_array_length(p->'documents')<>2 or jsonb_array_length(p->'groups')<1 then raise exception 'Independent owner-bank peer subset required, shared transfer/fee classification held';end if;
 for d in select value from jsonb_array_elements(p->'documents') loop
  if d->>'side' not in('sender','recipient') or (d->>'account_id')::uuid is distinct from (case when d->>'side'='sender' then sender else recipient end) or coalesce(d->>'opening_minor','')!~'^-?(0|[1-9][0-9]{0,24})$' or coalesce(d->>'closing_minor','')!~'^-?(0|[1-9][0-9]{0,24})$' or jsonb_array_length(d->'rows')<>(d->>'row_count')::int then raise exception 'Exact native bank document coverage required';end if;
  run:=(d->>'opening_minor')::numeric;ord:=0;for src in select value from jsonb_array_elements(d->'rows') loop ord:=ord+1;v:=(src->>'signed_minor')::numeric;run:=run+v;if (src->>'source_ordinal')::int<>ord or src->>'account_id' is distinct from d->>'account_id' or src->>'document_sha256' is distinct from d->>'sha256' or coalesce(src->>'signed_minor','')!~'^-?(0|[1-9][0-9]{0,24})$' or run<>(src->>'running_minor')::numeric or src->>'kind' not in('sender','recipient','fee','other') or coalesce(src->>'economic_date','')!~'^\d{4}-\d{2}-\d{2}$' or encode(sha256(convert_to(src->>'source_hash_basis','UTF8')),'hex') is distinct from src->>'source_hash' then raise exception 'Exact native bank occurrence/running chain differs';end if;end loop;
  if run<>(d->>'closing_minor')::numeric then raise exception 'Exact native bank statement closing differs';end if;
 end loop;
 if (select count(distinct d->>'side') from jsonb_array_elements(p->'documents')d)<>2 then raise exception 'Both independent bank source documents required';end if;
 for g in select value from jsonb_array_elements(p->'groups') loop gid:=(g->>'transfer_group_id')::uuid;if gid is null or gid=any(groups) or jsonb_array_length(g->'members')<>3 or (select count(distinct x->>'side') from jsonb_array_elements(g->'members')x)<>3 then raise exception 'Exact sender/fee/recipient group required';end if;groups:=array_append(groups,gid);outsrc:=null;feesrc:=null;insrc:=null;existing_count:=0;linked_count:=0;
  for m in select value from jsonb_array_elements(g->'members') loop
   side_:=m->>'side';tid:=(m->>'transaction_id')::uuid;account_:=(m->>'account_id')::uuid;
   select x into src from jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where x->>'document_sha256'=m->>'document_sha256' and x->>'source_ordinal'=m->>'source_ordinal';key_:=(m->>'document_sha256')||':'||(m->>'source_ordinal');
   if not found or side_ not in('sender','recipient','fee') or tid is null or tid=any(ids) or key_=any(used) or account_ is distinct from (case when side_='recipient' then recipient else sender end) or src->>'account_id' is distinct from m->>'account_id' or src->>'source_hash' is distinct from m->>'source_hash' or src->>'kind' is distinct from side_ or public.own_bank_peer_conflict(tid,m->>'document_sha256',(m->>'source_ordinal')::int,m->>'source_hash') then raise exception 'Distinct exact bank peer source already claimed or differs';end if;ids:=array_append(ids,tid);used:=array_append(used,key_);amt:=(src->>'signed_minor')::numeric;if side_='sender' then outsrc:=src;elsif side_='fee' then feesrc:=src;else insrc:=src;end if;
   if (m->>'existing')::boolean then
    existing_count:=existing_count+1;select * into t from public.transactions where id=tid and user_id=u;
    if not found or to_jsonb(t) is distinct from m->'original_book' or t."accountId"<>account_ or t.status<>'Approved' or t.amount*100<>amt or t.category<>(case when side_='fee' then 'Fee' else 'Transfer' end) or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null then raise exception 'Exact existing peer book preimage differs';end if;
    if coalesce((m->>'link_standalone_fee')::boolean,false) then if side_<>'fee' or coalesce(t."transferGroupId",t.transfer_group_id) is not null or coalesce(t."transferRole",t.transfer_role) is not null or t.date::date<>(src->>'economic_date')::date or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Exact standalone native fee not uniquely linkable';end if;
    elsif coalesce(t."transferGroupId",t.transfer_group_id) is distinct from gid or coalesce(t."transferRole",t.transfer_role) is distinct from (case when side_='sender' then 'principal_out' when side_='recipient' then 'principal_in' else 'fee' end) then raise exception 'Existing reciprocal group differs';else linked_count:=linked_count+1;end if;
   else
    if m->'original_book' is distinct from 'null'::jsonb or exists(select 1 from public.transactions where id=tid) then raise exception 'Missing source occurrence already booked';end if;
   end if;
   if (not (m->>'existing')::boolean or coalesce((m->>'link_standalone_fee')::boolean,false)) and exists(select 1 from public.period_locks where user_id=u and year_month=to_char((src->>'economic_date')::date,'YYYY-MM')) then raise exception 'Native source period locked';end if;
  end loop;
  if outsrc is null or feesrc is null or insrc is null or (outsrc->>'signed_minor')::numeric>=0 or (insrc->>'signed_minor')::numeric<>-(outsrc->>'signed_minor')::numeric or (feesrc->>'signed_minor')::numeric>=0 or (feesrc->>'source_ordinal')::int<>(outsrc->>'source_ordinal')::int+1 or feesrc->>'economic_date' is distinct from outsrc->>'economic_date' or feesrc->>'time' is distinct from outsrc->>'time' or abs((outsrc->>'economic_date')::date-(insrc->>'economic_date')::date)>1 or (select count(*) from public.transactions where coalesce("transferGroupId",transfer_group_id)=gid)<>linked_count then raise exception 'Exact principal/fee/recipient native proof differs';end if;
 end loop;
 if cardinality(used)<>(select count(*) from jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where x->>'kind' in('sender','recipient','fee')) then raise exception 'Every reviewed native peer occurrence must be covered once';end if;
 for l in select value from jsonb_array_elements(p->'legacy') loop
  gid:=(l->>'transfer_group_id')::uuid;if gid=any(groups) or gid=any(oldgroups) or l->>'disposition' not in('duplicate_whole_source_group','unsupported_whole_transfer_group') or jsonb_array_length(l->'rows')<>3 or (select count(*) from public.transactions where coalesce("transferGroupId",transfer_group_id)=gid)<>3 then raise exception 'Exact whole legacy bank transfer only';end if;oldgroups:=array_append(oldgroups,gid);
  for raw in select value from jsonb_array_elements(l->'rows') loop tid:=(raw->>'id')::uuid;select * into t from public.transactions where id=tid and user_id=u;if not found or to_jsonb(t) is distinct from raw or tid=any(ids) or tid=any(oldids) or t.status<>'Approved' or t."accountId" not in(sender,recipient) or coalesce(t."transferGroupId",t.transfer_group_id)<>gid or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or t.reconciliation_adjustment_id is not null or public.own_bank_peer_conflict(tid,null,null,null) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(t.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Legacy bank peer linked or immutable; hold';end if;oldids:=array_append(oldids,tid);end loop;
  if l->>'disposition'='duplicate_whole_source_group' then
   select x into replacement from jsonb_array_elements(p->'groups')x where x->>'transfer_group_id'=l->>'replacement_group_id';if not found or exists(select 1 from jsonb_array_elements(replacement->'members')m where (m->>'existing')::boolean) or exists(select 1 from jsonb_array_elements(l->'rows')z where not exists(select 1 from jsonb_array_elements(replacement->'members')m cross join lateral jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where x->>'document_sha256'=m->>'document_sha256' and x->>'source_ordinal'=m->>'source_ordinal' and x->>'account_id'=z->>'accountId' and (x->>'signed_minor')::numeric=(z->>'amount')::numeric*100 and x->>'economic_date'=z->>'date')) then raise exception 'Duplicate source group not identically supported by replacement';end if;
  else
   if exists(select 1 from jsonb_array_elements(l->'rows')z cross join lateral jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where x->>'account_id'=z->>'accountId' and x->>'kind' in('sender','recipient','fee') and (x->>'signed_minor')::numeric=(z->>'amount')::numeric*100 and abs((x->>'economic_date')::date-(z->>'date')::date)<=1) then raise exception 'Legacy group not independently absent from native source';end if;
  end if;
 end loop;
 -- Every transfer not selected in a raw whole group remains a held blocker; no loose duplicate rows.
 if exists(select 1 from public.transactions t where t.user_id=u and t."accountId" in(sender,recipient) and t.status='Approved' and t.id<>all(ids) and t.id<>all(oldids) and coalesce(t."transferGroupId",t.transfer_group_id) is not null and exists(select 1 from public.transactions q where q.user_id=u and q.status='Approved' and q."accountId"=case when t."accountId"=sender then recipient else sender end and coalesce(q."transferGroupId",q.transfer_group_id)=coalesce(t."transferGroupId",t.transfer_group_id))) then raise exception 'Unclassified existing own-bank whole transfer remains';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_own_bank_peers(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_own_bank_peer_review(p_id uuid,p_user uuid,p_plan jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=p_user or not coalesce(public.rajhi_card_peer_source_docs(p_plan,p_docs),false) then raise exception 'Independent source custody bytes required';end if;s:=public.validate_own_bank_peers(p_user,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_user,p_plan,s)::text,'UTF8')),'hex');insert into public.recovered_own_bank_peer_reviews values(p_id,p_user,actor,p_plan,s,d);return d;end$$;
revoke all on function public.retain_own_bank_peer_review(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_own_bank_peer_review(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.confirm_own_bank_peer_review(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare r public.recovered_own_bank_peer_reviews%rowtype;actor uuid:=auth.uid();begin select * into r from public.recovered_own_bank_peer_reviews where id=p_id;if not found or actor is null or actor in(r.user_id,r.intake_actor) or p_digest is distinct from r.digest or not coalesce(public.rajhi_card_peer_source_docs(r.plan,p_docs),false) or public.validate_own_bank_peers(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact source review required';end if;insert into public.recovered_own_bank_peer_confirmations values(p_id,actor,p_digest);end$$;
revoke all on function public.confirm_own_bank_peer_review(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_own_bank_peer_review(uuid,text,bytea[]) to finova_source_reviewer;
create function public.read_own_bank_peer_ledger(p_sender uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();c public.recovered_own_bank_peer_commits%rowtype;actual int;begin if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_sender and user_id=u) then raise exception 'Owner scoped own-bank peer ledger required';end if;select * into c from public.recovered_own_bank_peer_commits where user_id=u and sender_account_id=p_sender order by committed_at desc limit 1;if not found then return null;end if;select count(*) into actual from public.recovered_own_bank_peer_members m where review_id=c.review_id and public.own_bank_peer_member_current(m);if actual<>3*c.group_count or exists(select 1 from public.recovered_own_bank_peer_legacy l join public.transactions t on t.id=l.transaction_id where l.review_id=c.review_id and to_jsonb(t) is distinct from l.rejected_book) then return jsonb_build_object('status','held_stale_own_bank_peer_ledger');end if;return jsonb_build_object('status','complete_exact_own_bank_source_peer_subset','review_id',c.review_id,'sender_account_id',c.sender_account_id,'recipient_account_id',c.recipient_account_id,'group_count',c.group_count,'principal_minor',c.principal_minor::text,'fee_minor',c.fee_minor::text,'source_member_count',actual,'sender_source_member_count',(select count(*) from public.recovered_own_bank_peer_members m where m.review_id=c.review_id and m.side in('sender','fee')),'legacy_count',(select count(*) from public.recovered_own_bank_peer_legacy where review_id=c.review_id),'whole_account_release',false,'rows',(select jsonb_agg(jsonb_build_object('transaction_id',m.transaction_id,'account_id',m.account_id,'document_sha256',m.document_sha256,'source_ordinal',m.source_ordinal,'source_hash',m.source_hash,'transfer_group_id',m.transfer_group_id,'side',m.side,'signed_minor',m.source_row->>'signed_minor','economic_date',m.source_row->>'economic_date','original_book_date',m.applied_book->>'date') order by m.source_row->>'economic_date',m.transfer_group_id,m.side) from public.recovered_own_bank_peer_members m where review_id=c.review_id));end$$;
revoke all on function public.read_own_bank_peer_ledger(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_own_bank_peer_ledger(uuid) to authenticated;
create function public.apply_own_bank_peer_review(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare u uuid:=auth.uid();r public.recovered_own_bank_peer_reviews%rowtype;p jsonb;s jsonb;post jsonb;g jsonb;m jsonb;src jsonb;raw jsonb;l jsonb;tid uuid;gid uuid;amount numeric;book jsonb;ids uuid[]:='{}';bank uuid;rec uuid;cnt int:=0;principal numeric:=0;fees numeric:=0;result jsonb;side_ text;role_ text;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_own_bank_peer_commits,public.recovered_own_bank_peer_members in share row exclusive mode;
 select * into r from public.recovered_own_bank_peer_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.recovered_own_bank_peer_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Owner independent reviewed own-bank peer plan required';end if;p:=r.plan;bank:=(p->>'sender_account_id')::uuid;rec:=(p->>'recipient_account_id')::uuid;if exists(select 1 from public.recovered_own_bank_peer_commits where review_id=p_id) then return public.read_own_bank_peer_ledger(bank);end if;s:=public.validate_own_bank_peers(u,p);if s is distinct from r.snapshot then raise exception 'Reviewed own-bank peer financial graph stale';end if;
 for g in select value from jsonb_array_elements(p->'groups') loop cnt:=cnt+1;for m in select value from jsonb_array_elements(g->'members') loop select x into src from jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where x->>'document_sha256'=m->>'document_sha256' and x->>'source_ordinal'=m->>'source_ordinal';if m->>'side'='sender' then principal:=principal-(src->>'signed_minor')::numeric;elsif m->>'side'='fee' then fees:=fees-(src->>'signed_minor')::numeric;end if;end loop;end loop;
 insert into public.recovered_own_bank_peer_commits(review_id,user_id,sender_account_id,recipient_account_id,group_count,principal_minor,fee_minor) values(p_id,u,bank,rec,cnt,principal,fees);
 for l in select value from jsonb_array_elements(p->'legacy') loop gid:=(l->>'transfer_group_id')::uuid;for raw in select value from jsonb_array_elements(l->'rows') loop tid:=(raw->>'id')::uuid;ids:=array_append(ids,tid);update public.transactions set status='Rejected',rejection_reason='Reviewed whole own-bank source group superseded; original retained',updated_at=now() where id=tid and user_id=u;select to_jsonb(t) into book from public.transactions t where id=tid;insert into public.recovered_own_bank_peer_legacy values(p_id,tid,gid,l->>'disposition',raw,book);end loop;end loop;
 for g in select value from jsonb_array_elements(p->'groups') loop gid:=(g->>'transfer_group_id')::uuid;for m in select value from jsonb_array_elements(g->'members') loop tid:=(m->>'transaction_id')::uuid;select x into src from jsonb_array_elements(p->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where x->>'document_sha256'=m->>'document_sha256' and x->>'source_ordinal'=m->>'source_ordinal';amount:=(src->>'signed_minor')::numeric/100;side_:=m->>'side';role_:=case when side_='sender' then 'principal_out' when side_='recipient' then 'principal_in' else 'fee' end;
 if (m->>'existing')::boolean then if coalesce((m->>'link_standalone_fee')::boolean,false) then ids:=array_append(ids,tid);update public.transactions set "transferGroupId"=gid,transfer_group_id=gid,"transferRole"='fee',transfer_role='fee',updated_at=now() where id=tid and user_id=u;end if;
 else ids:=array_append(ids,tid);insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,status,"transferGroupId",transfer_group_id,"transferRole",transfer_role,note,created_at,updated_at) values(tid,u,(m->>'account_id')::uuid,(src->>'economic_date')::date,case when side_='fee' then 'Independently reviewed native bank transfer fee' else 'Independently reviewed native own-bank transfer' end,amount,case when amount<0 then 'expense' else 'income' end,case when side_='fee' then 'Fee' else 'Transfer' end,'Approved',gid,gid,role_,role_,'Exact source-backed historical subset; current balances unchanged',now(),now());end if;
 select to_jsonb(t) into book from public.transactions t where id=tid and user_id=u;insert into public.recovered_own_bank_peer_members values(p_id,(m->>'account_id')::uuid,m->>'document_sha256',(m->>'source_ordinal')::int,m->>'source_hash',tid,src,m->'original_book',book,gid,side_);end loop;end loop;
 post:=public.recovered_bank_scope_snapshot(u);if s-'bank' is distinct from post-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'bank')x where (x->>'id')::uuid<>all(ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post->'bank')x where (x->>'id')::uuid<>all(ids)) then raise exception 'Unrelated balances, wealth, history or shares changed; rollback';end if;
 result:=public.read_own_bank_peer_ledger(bank);if result->>'status'<>'complete_exact_own_bank_source_peer_subset' then raise exception 'Exact own-bank source readback differs';end if;return result;
end$$;
revoke all on function public.apply_own_bank_peer_review(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
-- Common candidate uses the complete Alinma source economic registry as the only canonical application path.
-- Retain fallback schema and historical reader to validate previously reconstructed local evidence only; no client can activate a fallback.
revoke all on function public.apply_own_bank_peer_review(uuid,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.guard_own_bank_peer_history() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_own_bank_peer_members where transaction_id=old.id) or exists(select 1 from public.recovered_own_bank_peer_legacy where transaction_id=old.id) then raise exception 'Reviewed own-bank peer source requires independent successor';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
revoke all on function public.guard_own_bank_peer_history() from public,anon,authenticated,service_role;
create trigger immutable_own_bank_peer_history before update or delete on public.transactions for each row execute function public.guard_own_bank_peer_history();
create function public.guard_own_bank_peer_other_claim() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;begin if exists(select 1 from public.recovered_own_bank_peer_members m where m.transaction_id=tid or (m.document_sha256=j->>'document_sha256' and m.source_ordinal::text=j->>'source_ordinal') or m.source_hash=j->>'source_hash') or exists(select 1 from public.recovered_own_bank_peer_legacy where transaction_id=tid) then raise exception 'Reviewed own-bank source already claimed; use existing peer member';end if;return new;end$$;
revoke all on function public.guard_own_bank_peer_other_claim() from public,anon,authenticated,service_role;
do $$declare tbl text;begin foreach tbl in array array['recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','third_party_reimbursement_claims'] loop if to_regclass('public.'||tbl) is not null then execute format('create trigger own_bank_peer_no_duplicate_claim before insert on public.%I for each row execute function public.guard_own_bank_peer_other_claim()',tbl);end if;end loop;end$$;


-- 068 recovered_joint_card_legacy_successor
-- TEST ONLY. Independently reviewed additional unsupported old reciprocal groups; reuses existing complete native peer review.
-- No new source member, principal, current cash posting or change to already verified joint member identities.
create table public.recovered_joint_card_legacy_successor_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),joint_review_id uuid not null references public.recovered_rajhi_card_peer_commits(review_id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_joint_card_legacy_successor_confirmations(review_id uuid primary key references public.recovered_joint_card_legacy_successor_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_joint_card_legacy_successor_commits(review_id uuid primary key references public.recovered_joint_card_legacy_successor_reviews(id),joint_review_id uuid not null references public.recovered_rajhi_card_peer_commits(review_id),user_id uuid not null references auth.users(id),transaction_ids uuid[] not null,group_count int not null,committed_at timestamptz not null default now());
do $$declare n text;begin foreach n in array array['reviews','confirmations','commits'] loop execute format('alter table public.recovered_joint_card_legacy_successor_%I enable row level security',n);execute format('revoke all on public.recovered_joint_card_legacy_successor_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',n);execute format('create trigger immutable_joint_legacy_successor before update or delete on public.recovered_joint_card_legacy_successor_%I for each row execute function public.reject_recovered_bank_scope_mutation()',n);end loop;end$$;
create function public.validate_joint_card_legacy_successor(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare prior public.recovered_rajhi_card_peer_reviews%rowtype;c public.recovered_rajhi_card_peer_commits%rowtype;bank uuid;card uuid:=(p->>'card_account_id')::uuid;g jsonb;raw jsonb;t public.transactions%rowtype;gid uuid;tid uuid;ids uuid[]:='{}';groups uuid[]:='{}';net numeric;bn int;cn int;
begin
 if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or card is null or jsonb_array_length(p->'legacy_groups')<1 or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','transfer'))) then raise exception 'Independent owner exact legacy group scope required';end if;
 select * into c from public.recovered_rajhi_card_peer_commits where review_id=(p->>'joint_review_id')::uuid and user_id=u;select * into prior from public.recovered_rajhi_card_peer_reviews where id=c.review_id and user_id=u;if not found then raise exception 'Existing independently reviewed joint source required';end if;bank:=c.bank_account_id;
 if not exists(select 1 from jsonb_array_elements(prior.plan->'documents') d where d->>'side'='card' and d->>'account_id'=card::text) or exists(select 1 from public.recovered_rajhi_card_peer_members m where m.review_id=c.review_id and not public.rajhi_card_peer_member_current(m)) or (select count(*) from public.recovered_rajhi_card_peer_members where review_id=c.review_id)<>2*(c.repayment_count+c.refund_count) or exists(select 1 from public.recovered_rajhi_card_peer_legacy l join public.transactions t on t.id=l.transaction_id where l.review_id=c.review_id and to_jsonb(t) is distinct from l.rejected_book) then raise exception 'Verified joint peer source coverage stale';end if;
 for g in select value from jsonb_array_elements(p->'legacy_groups') loop gid:=(g->>'transfer_group_id')::uuid;if gid is null or gid=any(groups) or jsonb_array_length(g->'rows')<>2 or (select count(*) from public.transactions where coalesce("transferGroupId",transfer_group_id)=gid)<>2 then raise exception 'Exact whole unsupported joint group required';end if;groups:=array_append(groups,gid);net:=0;bn:=0;cn:=0;
  for raw in select value from jsonb_array_elements(g->'rows') loop tid:=(raw->>'id')::uuid;select * into t from public.transactions where id=tid and user_id=u;
   if not found or to_jsonb(t) is distinct from raw or tid=any(ids) or t.status<>'Approved' or t.category<>'Transfer' or t.budget_category is not null or t."budgetCategory" is not null or t."accountId" not in(bank,card) or coalesce(t."transferGroupId",t.transfer_group_id)<>gid or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or t.reconciliation_adjustment_id is not null or t.recurring_id is not null or t."recurringId" is not null or public.own_bank_peer_conflict(tid,null,null,null) or exists(select 1 from public.recovered_atm_duplicate_legacy where transaction_id=tid) or exists(select 1 from public.recovered_merged_expense_legacy where transaction_id=tid) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(t.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from jsonb_array_elements(prior.plan->'documents')d cross join lateral jsonb_array_elements(d->'rows')x where d->>'account_id'=t."accountId"::text and (x->>'signed_minor')::numeric=t.amount*100 and ((d->>'side'='card') or x->>'kind' in('repayment','card_to_bank'))) then raise exception 'Unsupported group linked, altered, or native source occurrence exists';end if;
   if t."accountId"=bank and t.amount<0 and coalesce(t."transferRole",t.transfer_role)='principal_out' then bn:=bn+1;elsif t."accountId"=card and t.amount>0 and coalesce(t."transferRole",t.transfer_role)='principal_in' then cn:=cn+1;else raise exception 'Whole old card repayment role differs';end if;ids:=array_append(ids,tid);net:=net+t.amount;
  end loop;
  if bn<>1 or cn<>1 or net<>0 then raise exception 'Unsupported whole bank/card reciprocal group unbalanced';end if;
 end loop;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_joint_card_legacy_successor(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_joint_card_legacy_successor(p_id uuid,p_user uuid,p_plan jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;prior public.recovered_rajhi_card_peer_reviews%rowtype;begin select * into prior from public.recovered_rajhi_card_peer_reviews where id=(p_plan->>'joint_review_id')::uuid and user_id=p_user;if not found or actor is null or actor=p_user or not coalesce(public.rajhi_card_peer_source_docs(prior.plan,p_docs),false) then raise exception 'Independent original joint issuer bytes required';end if;s:=public.validate_joint_card_legacy_successor(p_user,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_user,p_plan,s,prior.digest)::text,'UTF8')),'hex');insert into public.recovered_joint_card_legacy_successor_reviews values(p_id,p_user,actor,prior.id,p_plan,s,d);return d;end$$;
revoke all on function public.retain_joint_card_legacy_successor(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_joint_card_legacy_successor(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.confirm_joint_card_legacy_successor(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare r public.recovered_joint_card_legacy_successor_reviews%rowtype;actor uuid:=auth.uid();prior public.recovered_rajhi_card_peer_reviews%rowtype;begin select * into r from public.recovered_joint_card_legacy_successor_reviews where id=p_id;select * into prior from public.recovered_rajhi_card_peer_reviews where id=r.joint_review_id and user_id=r.user_id;if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or not coalesce(public.rajhi_card_peer_source_docs(prior.plan,p_docs),false) or public.validate_joint_card_legacy_successor(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact reviewed unsupported joint group required';end if;insert into public.recovered_joint_card_legacy_successor_confirmations values(p_id,actor,p_digest);end$$;
revoke all on function public.confirm_joint_card_legacy_successor(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_joint_card_legacy_successor(uuid,text,bytea[]) to finova_source_reviewer;
create function public.read_joint_card_legacy_successor(p_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();c public.recovered_joint_card_legacy_successor_commits%rowtype;begin if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner scoped joint successor required';end if;select * into c from public.recovered_joint_card_legacy_successor_commits where review_id=p_id and user_id=u;if not found then return null;end if;if (select count(*) from public.recovered_rajhi_card_peer_legacy l join public.transactions t on t.id=l.transaction_id where l.review_id=c.joint_review_id and l.transaction_id=any(c.transaction_ids) and to_jsonb(t)=l.rejected_book)<>cardinality(c.transaction_ids) then return jsonb_build_object('status','held_stale_joint_legacy_successor');end if;return jsonb_build_object('status','exact_unsupported_joint_groups_superseded','group_count',c.group_count,'legacy_count',cardinality(c.transaction_ids),'joint_review_id',c.joint_review_id,'new_source_count',0,'current_balance_changed',false);end$$;
revoke all on function public.read_joint_card_legacy_successor(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_joint_card_legacy_successor(uuid) to authenticated;
create function public.apply_joint_card_legacy_successor(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.recovered_joint_card_legacy_successor_reviews%rowtype;s jsonb;post jsonb;g jsonb;raw jsonb;book jsonb;tid uuid;gid uuid;ids uuid[]:='{}';result jsonb;begin
 if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_joint_card_legacy_successor_commits,public.recovered_rajhi_card_peer_legacy in share row exclusive mode;select * into r from public.recovered_joint_card_legacy_successor_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.recovered_joint_card_legacy_successor_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Owner independent reviewed legacy successor required';end if;if exists(select 1 from public.recovered_joint_card_legacy_successor_commits where review_id=p_id) then return public.read_joint_card_legacy_successor(p_id);end if;s:=public.validate_joint_card_legacy_successor(u,r.plan);if s is distinct from r.snapshot then raise exception 'Reviewed joint successor financial graph stale';end if;
 for g in select value from jsonb_array_elements(r.plan->'legacy_groups') loop gid:=(g->>'transfer_group_id')::uuid;for raw in select value from jsonb_array_elements(g->'rows') loop tid:=(raw->>'id')::uuid;ids:=array_append(ids,tid);update public.transactions set status='Rejected',rejection_reason='Independently reviewed absent whole reciprocal source group; original retained',updated_at=now() where id=tid and user_id=u;select to_jsonb(t) into book from public.transactions t where id=tid;insert into public.recovered_rajhi_card_peer_legacy values(r.joint_review_id,tid,gid,raw,book);end loop;end loop;insert into public.recovered_joint_card_legacy_successor_commits(review_id,joint_review_id,user_id,transaction_ids,group_count) values(p_id,r.joint_review_id,u,ids,jsonb_array_length(r.plan->'legacy_groups'));
 post:=public.recovered_bank_scope_snapshot(u);if s-'bank' is distinct from post-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'bank')x where (x->>'id')::uuid<>all(ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post->'bank')x where (x->>'id')::uuid<>all(ids)) then raise exception 'Unrelated financial graph changed; rollback';end if;result:=public.read_joint_card_legacy_successor(p_id);if result->>'status'<>'exact_unsupported_joint_groups_superseded' then raise exception 'Exact legacy successor readback differs';end if;return result;end$$;
revoke all on function public.apply_joint_card_legacy_successor(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_joint_card_legacy_successor(uuid,text) to authenticated;


-- 069 recovered_native_bank_statement_ledger
-- TEST-ONLY source-native checking ledger: independently reviewed cash statement, never a financial posting.
-- Native source facts and book association states remain distinct; no guessed opening or canonical offsets.
create table public.recovered_native_bank_statement_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,reviewed_snapshot jsonb not null,digest text not null,created_at timestamptz not null default now(),check(user_id<>intake_actor));
create table public.recovered_native_bank_statement_confirmations(review_id uuid primary key references public.recovered_native_bank_statement_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_native_bank_statement_commits(review_id uuid primary key references public.recovered_native_bank_statement_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),issuer_sha256 text not null,owner_evidence_sha256 text not null,from_date date not null,issuer_through date not null,owner_through date not null,opening_minor numeric(30,0) not null,issuer_closing_minor numeric(30,0) not null,closing_minor numeric(30,0) not null,issuer_count integer not null,row_count integer not null,committed_at timestamptz not null default now(),unique(user_id,account_id,issuer_sha256,owner_evidence_sha256));
create table public.recovered_native_bank_statement_rows(review_id uuid not null references public.recovered_native_bank_statement_commits(review_id),ordinal integer not null,source_key text not null,source_hash text not null,source jsonb not null,signed_minor numeric(30,0) not null,running_minor numeric(30,0) not null,primary key(review_id,ordinal),unique(review_id,source_key),unique(review_id,source_hash));
do $$declare t text;begin foreach t in array array['recovered_native_bank_statement_reviews','recovered_native_bank_statement_confirmations','recovered_native_bank_statement_commits','recovered_native_bank_statement_rows'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_native_bank_statement before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.validate_recovered_native_bank_statement(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a public.accounts%rowtype; rr jsonb;peer jsonb; current_d date;prior_d date; v numeric;run numeric;i integer:=0;ic integer;pp integer:=0;pl integer:=0;row_hash text; ids text[]:='{}';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['account_id','issuer_sha256','owner_evidence_sha256','from_date','issuer_through','owner_through','opening_minor','issuer_closing_minor','closing_minor','issuer_count','rows']<>'{}'::jsonb or coalesce(p->>'issuer_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_evidence_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'from_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(p->>'issuer_through','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(p->>'owner_through','')!~'^\d{4}-\d{2}-\d{2}$' or (p->>'from_date')::date>(p->>'issuer_through')::date or (p->>'issuer_through')::date>(p->>'owner_through')::date or coalesce(p->>'opening_minor','')!~'^-?(0|[1-9][0-9]{0,25})$' or coalesce(p->>'issuer_closing_minor','')!~'^-?(0|[1-9][0-9]{0,25})$' or coalesce(p->>'closing_minor','')!~'^-?(0|[1-9][0-9]{0,25})$' or coalesce(p->>'issuer_count','')!~'^[1-9][0-9]{0,3}$' or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 4000 then raise exception 'Exact native checking statement required';end if;
 select * into a from public.accounts where id=(p->>'account_id')::uuid and user_id=u;
 if not found or a.currency is distinct from 'SAR' or a.type is distinct from 'Checking' or a.balance*100<>(p->>'closing_minor')::numeric or exists(select 1 from public.account_shares where account_id=a.id and (owner_user_id<>u or show_balance is distinct from false)) then raise exception 'Exact owner current checking anchor required';end if;
 ic:=(p->>'issuer_count')::int;run:=(p->>'opening_minor')::numeric;if ic>jsonb_array_length(p->'rows') then raise exception 'Issuer occurrence count exceeds source';end if;
 if exists(select 1 from public.recovered_native_bank_statement_commits where user_id=u and account_id=a.id and issuer_sha256=p->>'issuer_sha256' and owner_evidence_sha256=p->>'owner_evidence_sha256') then raise exception 'Native source already committed';end if;
 for rr in select value from jsonb_array_elements(p->'rows') loop
  i:=i+1;
  if jsonb_typeof(rr) is distinct from 'object' or rr-array['ordinal','source_key','source_hash','basis','date','time','page','physical_line','signed_minor','running_minor','source_kind','source_class','evidence_state','peer','book_candidate_ids']<>'{}'::jsonb or (rr->>'ordinal')::int<>i or coalesce(rr->>'source_key','')!~'^[a-zA-Z0-9_-]{1,80}$' or rr->>'source_key'=any(ids) or coalesce(rr->>'source_hash','')!~'^[a-f0-9]{64}$' or coalesce(rr->>'signed_minor','')!~'^-?(0|[1-9][0-9]{0,25})$' or coalesce(rr->>'running_minor','')!~'^-?(0|[1-9][0-9]{0,25})$' or coalesce(rr->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or length(trim(coalesce(rr->>'source_kind',''))) not between 1 and 150 or length(trim(coalesce(rr->>'source_class',''))) not between 1 and 150 or length(trim(coalesce(rr->>'evidence_state',''))) not between 1 and 160 or jsonb_typeof(rr->'book_candidate_ids') is distinct from 'array' or jsonb_array_length(rr->'book_candidate_ids')>20 then raise exception 'Invalid native source occurrence';end if;
  if exists(select 1 from jsonb_array_elements_text(rr->'book_candidate_ids')x where coalesce(x.value,'')!~'^[0-9a-f-]{36}$') then raise exception 'Invalid candidate identity';end if;
  ids:=array_append(ids,rr->>'source_key');current_d:=(rr->>'date')::date;v:=(rr->>'signed_minor')::numeric;run:=run+v;if v=0 or run<>(rr->>'running_minor')::numeric or (prior_d is not null and current_d<prior_d) then raise exception 'Exact native running balance differs';end if;prior_d:=current_d;
  if i<=ic then
    if rr->>'basis'<>'issuer' or rr->>'source_key'<>i::text or coalesce(rr->>'page','')!~'^[1-9][0-9]*$' or coalesce(rr->>'physical_line','')!~'^[1-9][0-9]*$' or coalesce(rr->>'time','')!~'^(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]$' or current_d<(p->>'from_date')::date or current_d>(p->>'issuer_through')::date or (rr->>'page')::int<pp or ((rr->>'page')::int=pp and (rr->>'physical_line')::int<=pl) then raise exception 'Invalid issuer physical row';end if;
    pp:=(rr->>'page')::int;pl:=(rr->>'physical_line')::int;row_hash:=encode(sha256(convert_to((p->>'issuer_sha256')||':'||i::text||':'||(rr->>'signed_minor')||':'||(rr->>'running_minor'),'UTF8')),'hex');
  else
    if rr->>'basis' not in('owner_sms','owner_attestation_recovered') or rr->>'page' is not null or rr->>'physical_line' is not null or current_d<=(p->>'issuer_through')::date or current_d>(p->>'owner_through')::date or (rr->>'time' is not null and rr->>'time'!~'^(?:[01][0-9]|2[0-3]):[0-5][0-9](?::[0-5][0-9])?$') then raise exception 'Invalid distinct owner suffix occurrence';end if;
    row_hash:=encode(sha256(convert_to((p->>'owner_evidence_sha256')||':'||(rr->>'source_key')||':'||(rr->>'signed_minor')||':'||(rr->>'running_minor'),'UTF8')),'hex');
  end if;
  if rr->>'source_hash' is distinct from row_hash then raise exception 'Native source occurrence fingerprint differs';end if;
  if i=ic and run<>(p->>'issuer_closing_minor')::numeric then raise exception 'Issuer closing differs';end if;
  peer:=rr->'peer';if peer is null then raise exception 'Explicit peer evidence state required';end if;
  if jsonb_typeof(peer)<>'null' then
   if jsonb_typeof(peer)<>'object' or peer-array['kind','peer_doc_sha','peer_ordinal','peer_signed_minor','peer_date','peer_hash','peer_mask']<>'{}'::jsonb or peer->>'kind' not in('retained_dual_source','owner_closed_archive_relationship') then raise exception 'Invalid peer evidence shape';end if;
   if peer->>'kind'='retained_dual_source' and (coalesce(peer->>'peer_doc_sha','')!~'^[a-f0-9]{64}$' or coalesce(peer->>'peer_ordinal','')!~'^[1-9][0-9]*$' or coalesce(peer->>'peer_signed_minor','')!~'^-?(0|[1-9][0-9]{0,25})$' or (peer->>'peer_signed_minor')::numeric<>-v or coalesce(peer->>'peer_date','')!~'^\d{4}-\d{2}-\d{2}$') then raise exception 'Peer amount/source identity differs';end if;
   if peer->>'kind'='owner_closed_archive_relationship' and (coalesce(peer->>'peer_hash','')!~'^[a-f0-9]{64}$' or coalesce(peer->>'peer_mask','')!~'^[0-9]{4}$' or not exists(select 1 from public.recovered_archived_own_account_relationships x where x.user_id=u and x.account_id=a.id and x.peer_hash=peer->>'peer_hash' and x.peer_mask=peer->>'peer_mask')) then raise exception 'Unknown archived ownership relationship';end if;
  end if;
 end loop;
 if run<>(p->>'closing_minor')::numeric then raise exception 'Owner-cutoff replay does not close';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_recovered_native_bank_statement(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_native_bank_statement(p_id uuid,p_user uuid,p_plan jsonb,p_issuer bytea,p_owner_evidence bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();snap jsonb;d text;
begin
 if actor is null or actor=p_user or p_id is null or p_issuer is null or p_owner_evidence is null or encode(sha256(p_issuer),'hex') is distinct from p_plan->>'issuer_sha256' or encode(sha256(p_owner_evidence),'hex') is distinct from p_plan->>'owner_evidence_sha256' then raise exception 'Exact independently supplied issuer and owner evidence bytes required';end if;
 snap:=public.validate_recovered_native_bank_statement(p_user,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_user,p_plan,snap)::text,'UTF8')),'hex');insert into public.recovered_native_bank_statement_reviews(id,user_id,intake_actor,plan,reviewed_snapshot,digest) values(p_id,p_user,actor,p_plan,snap,d);return d;
end$$;
revoke all on function public.retain_recovered_native_bank_statement(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_native_bank_statement(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_native_bank_statement(p_id uuid,p_digest text,p_issuer bytea,p_owner_evidence bytea) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_native_bank_statement_reviews%rowtype;actor uuid:=auth.uid();
begin
 select * into r from public.recovered_native_bank_statement_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.intake_actor) or p_digest is distinct from r.digest or p_issuer is null or p_owner_evidence is null or encode(sha256(p_issuer),'hex') is distinct from r.plan->>'issuer_sha256' or encode(sha256(p_owner_evidence),'hex') is distinct from r.plan->>'owner_evidence_sha256' or public.validate_recovered_native_bank_statement(r.user_id,r.plan) is distinct from r.reviewed_snapshot then raise exception 'Independent native source confirmation required';end if;
 insert into public.recovered_native_bank_statement_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_recovered_native_bank_statement(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_native_bank_statement(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.commit_recovered_native_bank_statement(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_native_bank_statement_reviews%rowtype;p jsonb;rr jsonb;before_s jsonb;expected int;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_native_bank_statement_commits,public.recovered_native_bank_statement_rows in share row exclusive mode;
 select * into r from public.recovered_native_bank_statement_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.recovered_native_bank_statement_confirmations c where review_id=p_id and c.digest=p_digest and c.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independently reviewed owner native statement required';end if;
 p:=r.plan;expected:=jsonb_array_length(p->'rows');if exists(select 1 from public.recovered_native_bank_statement_commits where review_id=p_id) then if (select count(*) from public.recovered_native_bank_statement_rows where review_id=p_id)<>expected then raise exception 'Incomplete prior native source';end if;return jsonb_build_object('status','already_committed','row_count',expected,'canonical_mutation',false);end if;
 before_s:=public.validate_recovered_native_bank_statement(u,p);if before_s is distinct from r.reviewed_snapshot then raise exception 'Reviewed native source graph stale';end if;
 insert into public.recovered_native_bank_statement_commits(review_id,user_id,account_id,issuer_sha256,owner_evidence_sha256,from_date,issuer_through,owner_through,opening_minor,issuer_closing_minor,closing_minor,issuer_count,row_count) values(p_id,u,(p->>'account_id')::uuid,p->>'issuer_sha256',p->>'owner_evidence_sha256',(p->>'from_date')::date,(p->>'issuer_through')::date,(p->>'owner_through')::date,(p->>'opening_minor')::numeric,(p->>'issuer_closing_minor')::numeric,(p->>'closing_minor')::numeric,(p->>'issuer_count')::int,expected);
 for rr in select value from jsonb_array_elements(p->'rows') loop insert into public.recovered_native_bank_statement_rows values(p_id,(rr->>'ordinal')::int,rr->>'source_key',rr->>'source_hash',rr,(rr->>'signed_minor')::numeric,(rr->>'running_minor')::numeric);end loop;
 if public.recovered_bank_scope_snapshot(u) is distinct from before_s then raise exception 'Source-native observation mutated financial graph';end if;
 return jsonb_build_object('status','committed','row_count',expected,'canonical_mutation',false);
end$$;
revoke all on function public.commit_recovered_native_bank_statement(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.commit_recovered_native_bank_statement(uuid,text) to authenticated;
-- Optional complete-economic registry is populated by independently approved peer source work.
-- Native statement observation consumes its exact document+ordinal key, never a new posting.
create function public.native_bank_statement_book_link(u uuid,a uuid,h text,o integer,d date,m numeric) returns boolean language plpgsql stable security definer set search_path='' as $$
declare linked boolean;
begin
 if exists(select 1 from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits k on k.review_id=b.review_id join public.recovered_bank_scope_reviews r on r.id=k.review_id join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=m and t.date::date=d where k.user_id=u and k.account_id=a and r.plan->>'issuer_sha256'=h and b.source_ordinal=o and (b.source_row->>'amount')::numeric*100=m and b.source_row->>'date'=d::text) then return true;end if;
 if to_regclass('public.recovered_complete_bank_economic_members') is not null then
  execute 'select exists(select 1 from public.recovered_complete_bank_economic_members b join public.recovered_complete_bank_economic_commits k on k.review_id=b.review_id join public.transactions t on t.id=b.transaction_id where k.user_id=$1 and b.account_id=$2 and b.document_sha256=$3 and b.source_ordinal=$4 and b.source_row->>''native_date''=$5::text and (b.source_row->>''signed_amount'')::numeric*100=$6 and t.user_id=$1 and t."accountId"=$2 and t.status=''Approved'' and t.amount*100=$6)' into linked using u,a,h,o,d,m;
  if linked then return true;end if;
 end if;return false;
end$$;
revoke all on function public.native_bank_statement_book_link(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Current book evidence is independently resolved on read, not baked in as truth or used to produce cash.
create function public.read_recovered_native_bank_statement(p_account uuid,p_offset integer default 0,p_limit integer default 50) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_native_bank_statement_commits%rowtype;current_balance numeric;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) or p_offset<0 or p_limit not between 1 and 100 then raise exception 'Owner scoped source read required';end if;
 select * into c from public.recovered_native_bank_statement_commits where user_id=u and account_id=p_account order by owner_through desc,committed_at desc limit 1;if not found then return null;end if;
 select balance into current_balance from public.accounts where id=p_account and user_id=u;
 return (with native as (select n.*,public.native_bank_statement_book_link(u,p_account,c.issuer_sha256,n.ordinal,(n.source->>'date')::date,n.signed_minor) as linked_book_source from public.recovered_native_bank_statement_rows n where n.review_id=c.review_id)
 select jsonb_build_object('review_id',c.review_id,'issuer_sha256',c.issuer_sha256,'from_date',c.from_date,'issuer_through',c.issuer_through,'owner_through',c.owner_through,'opening_minor',c.opening_minor::text,'issuer_closing_minor',c.issuer_closing_minor::text,'closing_minor',c.closing_minor::text,'current_stored_minor',(current_balance*100)::numeric(30,0)::text,'current_anchor_matches',current_balance*100=c.closing_minor,'issuer_count',c.issuer_count,'row_count',c.row_count,'native_readback_count',(select count(*) from native),'credits_minor',(select coalesce(sum(signed_minor) filter(where signed_minor>0),0)::text from native),'debits_minor',(select (-coalesce(sum(signed_minor) filter(where signed_minor<0),0))::text from native),'linked_book_source_count',(select count(*) from native where linked_book_source),'source_without_book_membership',(select count(*) from native where not linked_book_source),'canonical_economic_complete',false,'canonical_mutation',false,'rows',(select coalesce(jsonb_agg(jsonb_build_object('ordinal',n.ordinal,'date',n.source->>'date','time',n.source->>'time','basis',n.source->>'basis','signed_minor',n.signed_minor::text,'running_minor',n.running_minor::text,'source_kind',n.source->>'source_kind','source_class',n.source->>'source_class','evidence_state',n.source->>'evidence_state','peer_kind',n.source->'peer'->>'kind','book_candidate_count',jsonb_array_length(n.source->'book_candidate_ids'),'linked_book_source',n.linked_book_source) order by n.ordinal),'[]'::jsonb) from (select * from native order by ordinal offset p_offset limit p_limit)n)));
end$$;
revoke all on function public.read_recovered_native_bank_statement(uuid,integer,integer) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_recovered_native_bank_statement(uuid,integer,integer) to authenticated;


-- 070 recovered_managed_external_flow_review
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


-- 071 recovered_owner_wallet_native_routes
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


-- 072 recovered_managed_portal_observations
-- TEST ONLY. Original managed-provider detail/list/aggregate screenshots and exact source receipt counterparts.
-- Never substitutes a current NAV, acquisition cost, historical return, portfolio allocation, FX, cash or financial posting.
create table public.recovered_managed_portal_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,payload jsonb not null,projection jsonb not null,digest text not null unique,created_at timestamptz not null default clock_timestamp(),check(user_id<>intake_actor));
create table public.recovered_managed_portal_confirms(review_id uuid primary key references public.recovered_managed_portal_reviews(id),reviewer uuid not null references auth.users(id),digest text not null,confirmed_at timestamptz not null default clock_timestamp());
create table public.recovered_managed_portal_route_members(review_id uuid not null references public.recovered_managed_portal_confirms(review_id),user_id uuid not null references auth.users(id),bank_doc_sha text not null,bank_ordinal int not null,bank_source_sha text not null,receipt_doc_sha text not null,receipt_ordinal int not null,source_route jsonb not null,primary key(review_id,receipt_ordinal),unique(user_id,bank_doc_sha,bank_ordinal),unique(user_id,bank_source_sha),unique(user_id,receipt_doc_sha,receipt_ordinal));
do $$declare t text;begin foreach t in array array['recovered_managed_portal_reviews','recovered_managed_portal_confirms','recovered_managed_portal_route_members'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_managed_portal before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);end loop;end$$;
create function public.managed_portal_minor(v text,allow_negative boolean=false) returns numeric language plpgsql immutable set search_path='' as $$begin if coalesce(v,'')!~'^-?(0|[1-9][0-9]{0,15})\.[0-9]{2}$' or not allow_negative and left(v,1)='-' then raise exception 'Exact native decimal amount required';end if;return trunc(v::numeric*100);end$$;
create function public.managed_portal_docs(m jsonb,docs bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare d jsonb;i int:=0;h text;seen text[]:='{}';begin if jsonb_typeof(m->'docs') is distinct from 'array' or cardinality(docs) is distinct from jsonb_array_length(m->'docs') or cardinality(docs) not between 4 and 27 then return false;end if;for d in select value from jsonb_array_elements(m->'docs') loop i:=i+1;h:=d->>'sha';if coalesce(h,'')!~'^[a-f0-9]{64}$' or h=any(seen) or coalesce(d->>'role','') not in('detail','list','transfers','bank_issuer') or docs[i] is null or octet_length(docs[i]) not between 1 and 20000000 or encode(sha256(docs[i]),'hex')<>h then return false;end if;seen:=array_append(seen,h);end loop;return true;end$$;
create function public.project_managed_portal_observation(u uuid,m jsonb,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare d jsonb;l jsonb;b jsonb;r record;x jsonb;bank jsonb;rows jsonb:='[]';routes jsonb:='[]';keys uuid[]:='{}';holds uuid[]:='{}';docids text[]:='{}';bankord int[]:='{}';receiptord int[]:='{}';amount numeric;initial_ numeric;add_ numeric;withdraw_ numeric;net_ numeric;fee_ numeric;fund_ numeric;list_value numeric;totd numeric:=0;totl numeric:=0;totf numeric:=0;totr numeric:=0;totfee numeric:=0;totin numeric:=0;totadd numeric:=0;totw numeric:=0;banktotal numeric:=0;bankrowsha text;bankdoc text;receiptsha text;wallet_conflict boolean;canonical boolean:=false;bank_member record;docref text;scope_count int;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or m->>'scope' is distinct from 'native_managed_provider_screenshots_no_economics' or p->>'provider_scope' is distinct from 'managed_portfolios' or p->>'detail_currency' is distinct from 'USD' or p->>'list_currency' is distinct from 'USD' or p->>'aggregate_currency' is distinct from 'SAR' or p->>'detail_period' is distinct from 'since_inception' or p->>'valuation_cutoff_known' is distinct from 'false' or coalesce(p->>'received_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$' or jsonb_typeof(p->'details') is distinct from 'array' or jsonb_typeof(p->'list') is distinct from 'array' or jsonb_array_length(p->'details')<>jsonb_array_length(p->'list') or jsonb_array_length(p->'details') not between 1 and 24 then raise exception 'Exact native managed source scope and time basis required';end if;
 if (select count(*) from jsonb_array_elements(m->'docs') where value->>'role'='detail')<>jsonb_array_length(p->'details') or (select count(*) from jsonb_array_elements(m->'docs') where value->>'role'='list')<>1 or (select count(*) from jsonb_array_elements(m->'docs') where value->>'role'='transfers')<>1 or (select count(*) from jsonb_array_elements(m->'docs') where value->>'role'='bank_issuer')<>1 then raise exception 'Distinct original detail/list/transfer/bank documents required';end if;
 for d in select value from jsonb_array_elements(p->'details') loop
  docref:=d->>'document_sha';if coalesce(d->>'label','')='' or docref=any(docids) or not exists(select 1 from jsonb_array_elements(m->'docs') where value->>'sha'=docref and value->>'role'='detail') then raise exception 'Distinct original managed portfolio document required';end if;docids:=array_append(docids,docref);
  select h.id,h.symbol,h.quantity,h.avg_cost,h.current_value,h.updated_at,h.price_updated_at,ip.id portfolio_id,ip.name,ip.currency,ip.account_id,a.balance from public.holdings h join public.investment_portfolios ip on h.portfolio_id=ip.id and ip.user_id=h.user_id join public.accounts a on a.id=ip.account_id and a.user_id=ip.user_id where h.user_id=u and h.id=(d->>'holding_id')::uuid and ip.id=(d->>'portfolio_id')::uuid and a.id=(m->>'account_id')::uuid and a.type='Investment' and coalesce(trim(a.owner),'')='' and coalesce(trim(ip.owner),'')='' and not exists(select 1 from public.account_shares s where s.account_id=a.id) and h.holding_type='manual_fund' and ip.currency='USD' into r;
  if not found or r.portfolio_id=any(keys) or r.id=any(holds) or r.symbol is distinct from d->>'book_symbol' or r.quantity is distinct from (d->>'book_quantity')::numeric or r.updated_at is distinct from (d->>'book_version')::timestamptz or r.avg_cost is distinct from (d->>'book_placeholder_basis')::numeric or r.current_value is distinct from (d->>'book_placeholder_value')::numeric or (select count(*) from public.holdings h where h.portfolio_id=r.portfolio_id and h.user_id=u)<>1 then raise exception 'Managed portfolio placeholder source-book identity/preimage changed';end if;
  keys:=array_append(keys,r.portfolio_id);holds:=array_append(holds,r.id);
  if (select count(*) from jsonb_array_elements(p->'list') where value->>'portfolio_id'=r.portfolio_id::text)<>1 then raise exception 'Exact separate list identity required';end if;select value into l from jsonb_array_elements(p->'list') where value->>'portfolio_id'=r.portfolio_id::text;
  amount:=public.managed_portal_minor(d->>'detail_value');initial_:=public.managed_portal_minor(d->>'initial');add_:=public.managed_portal_minor(d->>'additional');withdraw_:=public.managed_portal_minor(d->>'withdrawal');net_:=public.managed_portal_minor(d->>'net_return',true);fee_:=public.managed_portal_minor(d->>'fees');perform public.managed_portal_minor(d->>'reported_twr_percent',true);fund_:=initial_+add_-withdraw_;list_value:=public.managed_portal_minor(l->>'list_value');if fund_<0 or amount<>fund_+net_ then raise exception 'Exact lifetime source detail equation differs';end if;
  totd:=totd+amount;totl:=totl+list_value;totf:=totf+fund_;totr:=totr+net_;totfee:=totfee+fee_;totin:=totin+initial_;totadd:=totadd+add_;totw:=totw+withdraw_;
  rows:=rows||jsonb_build_array(d||jsonb_build_object('native_net_funding_minor',fund_::text,'list_value_minor',list_value::text,'detail_minus_list_minor',(amount-list_value)::text,'book_placeholder_basis_difference_minor',(fund_-r.avg_cost*100)::text,'book_placeholder_value_difference_minor',(amount-r.current_value*100)::text,'acquisition_basis_available',false,'annual_roi_available',false));
 end loop;
 if jsonb_array_length(p->'details')<>(select count(*) from public.investment_portfolios ip where ip.user_id=u and ip.account_id=(m->>'account_id')::uuid and ip.currency='USD' and exists(select 1 from public.holdings h where h.portfolio_id=ip.id and h.holding_type='manual_fund' and h.symbol=(p->'details'->0->>'book_symbol'))) then raise exception 'Complete managed placeholder scope changed';end if;
 perform public.managed_portal_minor(p->>'aggregate_value');
 select value->>'sha' into bankdoc from jsonb_array_elements(m->'docs') where value->>'role'='bank_issuer';select value->>'sha' into receiptsha from jsonb_array_elements(m->'docs') where value->>'role'='transfers';
 if jsonb_typeof(p->'transfer_pairs') is distinct from 'array' or jsonb_array_length(p->'transfer_pairs') not between 1 and 100 then raise exception 'Explicit original source receipt pairs required';end if;
 for x in select value from jsonb_array_elements(p->'transfer_pairs') loop
  if coalesce(x->>'bank_ordinal','')!~'^[1-9][0-9]{0,5}$' or coalesce(x->>'receipt_ordinal','')!~'^[1-9][0-9]{0,5}$' or (x->>'bank_ordinal')::int=any(bankord) or (x->>'receipt_ordinal')::int=any(receiptord) or x->>'recipient' is distinct from 'managed_provider_all_portfolios' or coalesce(x->>'bank_merchant','')='' or x->>'funding_method' is distinct from 'Apple Pay' or x->>'bank_source_kind' is distinct from 'Online purchase Apple pay (Domestic)' or x->>'bank_date' is distinct from x->>'provider_date' or coalesce(x->>'bank_minute_original','')!~'^\d{2}:\d{2}:\d{2}$' or coalesce(x->>'provider_minute_original','')!~'^\d{2}:\d{2}$' or coalesce(x->>'bank_running_minor','')!~'^-?\d+$' or coalesce(x->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or x->>'date' is distinct from x->>'bank_date' or coalesce(x->>'currency','')<>'SAR' or x->>'bank_minor' is distinct from (-public.managed_portal_minor(x->>'receipt_amount'))::text or public.managed_portal_minor(x->>'receipt_amount')<=0 then raise exception 'Distinct exact issuer/provider receipt occurrence, date, amount and recipient required';end if;
  perform (x->>'date')::date;bankrowsha:=encode(sha256(convert_to(bankdoc||':'||(x->>'bank_ordinal')||':'||(x->>'bank_minor')||':'||(x->>'bank_running_minor'),'UTF8')),'hex');if bankrowsha is distinct from x->>'bank_source_sha' then raise exception 'Native bank source physical hash changed';end if;
  bankord:=array_append(bankord,(x->>'bank_ordinal')::int);receiptord:=array_append(receiptord,(x->>'receipt_ordinal')::int);
  -- Recipient correspondence is evidence only. Canonical registry match must be explicitly verified, never inferred.
  canonical:=false;
  if to_regclass('public.recovered_native_bank_statement_commits') is not null and to_regclass('public.recovered_native_bank_statement_rows') is not null then
    execute 'select exists(select 1 from public.recovered_native_bank_statement_commits c join public.recovered_native_bank_statement_rows n on n.review_id=c.review_id join public.recovered_native_bank_statement_reviews rv on rv.id=c.review_id join public.recovered_native_bank_statement_confirmations cf on cf.review_id=c.review_id and cf.digest=rv.digest where c.user_id=$1 and c.issuer_sha256=$2 and n.ordinal=$3 and n.source_hash=$4 and n.signed_minor=$5 and n.running_minor=$6 and n.source->>''date''=$7 and cf.reviewer_actor not in(c.user_id,rv.intake_actor))' into canonical using u,bankdoc,(x->>'bank_ordinal')::int,bankrowsha,(x->>'bank_minor')::numeric,(x->>'bank_running_minor')::numeric,x->>'date';
  end if;
  if to_regclass('public.recovered_owner_wallet_route_members') is not null then execute 'select exists(select 1 from public.recovered_owner_wallet_route_members z where z.user_id=$1 and z.bank_document_sha=$2 and z.bank_ordinal=$3)' into wallet_conflict using u,bankdoc,(x->>'bank_ordinal')::int;if wallet_conflict then raise exception 'Bank occurrence already claimed by wallet peer';end if;end if;
  banktotal:=banktotal+public.managed_portal_minor(x->>'receipt_amount');routes:=routes||jsonb_build_array(x||jsonb_build_object('bank_doc_sha',bankdoc,'receipt_doc_sha',receiptsha,'canonical_bank_source_present',coalesce(canonical,false),'source_relationship_only',true,'individual_portfolio_allocation_available',false,'fx_available',false,'financial_posting',false));
 end loop;
 return jsonb_build_object('status','reviewed_managed_portal_source_only','account_id',m->>'account_id','received_at',p->>'received_at','valuation_cutoff_known',false,'details',rows,'detail_currency','USD','details_total_minor',totd::text,'list_total_minor',totl::text,'net_funding_minor',totf::text,'initial_minor',totin::text,'additional_minor',totadd::text,'withdrawn_minor',totw::text,'net_return_after_cost_minor',totr::text,'fee_minor',totfee::text,'aggregate_currency','SAR','separate_aggregate_minor',public.managed_portal_minor(p->>'aggregate_value')::text,'detail_list_difference_minor',(totd-totl)::text,'detail_period','since_inception','annual_roi_available',false,'global_aggregation_authority',false,'acquisition_basis_available',false,'cash_allocation_available',false,'bank_pairs',routes,'bank_routes_total_minor',banktotal::text,'financial_posting',false);
end$$;
create function public.retain_managed_portal_observation(i uuid,u uuid,m jsonb,p jsonb,docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r jsonb;d text;begin if a is null or a=u or i is null or not public.managed_portal_docs(m,docs) then raise exception 'Exact distinct original screenshots and bank bytes required';end if;r:=public.project_managed_portal_observation(u,m,p);d:=encode(sha256(convert_to(jsonb_build_array(u,m,p,r)::text,'UTF8')),'hex');insert into public.recovered_managed_portal_reviews values(i,u,a,m,p,r,d,clock_timestamp());return d;end$$;
create function public.confirm_managed_portal_observation(i uuid,m jsonb,p jsonb,docs bytea[],dg text) returns jsonb language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.recovered_managed_portal_reviews%rowtype;x jsonb;v jsonb;begin select * into r from public.recovered_managed_portal_reviews where id=i for update;if not found or a is null or a in(r.user_id,r.intake_actor) or r.digest is distinct from dg or r.manifest is distinct from m or r.payload is distinct from p or not public.managed_portal_docs(m,docs) then raise exception 'Independent exact source confirmation required';end if;v:=public.project_managed_portal_observation(r.user_id,m,p);if v is distinct from r.projection then raise exception 'Managed source-book scope changed';end if;insert into public.recovered_managed_portal_confirms values(i,a,dg,clock_timestamp());for x in select value from jsonb_array_elements(v->'bank_pairs') loop insert into public.recovered_managed_portal_route_members values(i,r.user_id,x->>'bank_doc_sha',(x->>'bank_ordinal')::int,x->>'bank_source_sha',x->>'receipt_doc_sha',(x->>'receipt_ordinal')::int,x);end loop;return v;end$$;
create function public.read_my_managed_portal_observations() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;v jsonb;outrows jsonb:='[]';begin if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;for r in select z.* from public.recovered_managed_portal_reviews z join public.recovered_managed_portal_confirms c on c.review_id=z.id and c.digest=z.digest and c.reviewer not in(z.user_id,z.intake_actor) where z.user_id=u order by z.created_at desc loop begin v:=public.project_managed_portal_observation(u,r.manifest,r.payload);if (v-'bank_pairs') is distinct from (r.projection-'bank_pairs') or (select jsonb_agg(value-'canonical_bank_source_present' order by (value->>'bank_ordinal')::int) from jsonb_array_elements(v->'bank_pairs')) is distinct from (select jsonb_agg(value-'canonical_bank_source_present' order by (value->>'bank_ordinal')::int) from jsonb_array_elements(r.projection->'bank_pairs')) then raise exception 'Source scope changed';end if;outrows:=outrows||jsonb_build_array(v||jsonb_build_object('review_id',r.id));exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',r.id,'status','held_stale_managed_source','financial_posting',false));end;end loop;return outrows;end$$;
revoke all on function public.managed_portal_minor(text,boolean),public.managed_portal_docs(jsonb,bytea[]),public.project_managed_portal_observation(uuid,jsonb,jsonb),public.retain_managed_portal_observation(uuid,uuid,jsonb,jsonb,bytea[]),public.confirm_managed_portal_observation(uuid,jsonb,jsonb,bytea[],text),public.read_my_managed_portal_observations() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_managed_portal_observation(uuid,uuid,jsonb,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_managed_portal_observation(uuid,jsonb,jsonb,bytea[],text) to finova_source_reviewer;
grant execute on function public.read_my_managed_portal_observations() to authenticated;


-- 073 recovered_native_bank_book_repairs
-- TEST ONLY. Exact source-native bank book corrections, original raw provenance retained.
-- No new current cash, peer positions, or assumed expense/earnings; purpose uncertainty is explicitly held.
create table public.recovered_native_bank_repair_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_native_bank_repair_confirmations(review_id uuid primary key references public.recovered_native_bank_repair_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_native_bank_repair_commits(review_id uuid primary key references public.recovered_native_bank_repair_reviews(id),source_review_id uuid not null references public.recovered_native_bank_statement_commits(review_id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),member_count int not null,legacy_count int not null);
create table public.recovered_native_bank_repair_members(review_id uuid not null references public.recovered_native_bank_repair_commits(review_id),source_review_id uuid not null references public.recovered_native_bank_statement_commits(review_id),ordinal int not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),kind text not null,source_row jsonb not null,original_book jsonb,applied_book jsonb not null,primary key(source_review_id,ordinal));
create table public.recovered_native_bank_repair_legacy(review_id uuid not null references public.recovered_native_bank_repair_commits(review_id),transaction_id uuid primary key references public.transactions(id),kind text not null,original_book jsonb not null,applied_book jsonb not null);
do $$declare t text;begin foreach t in array array['recovered_native_bank_repair_reviews','recovered_native_bank_repair_confirmations','recovered_native_bank_repair_commits','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_native_bank_repair before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.native_bank_raw_unclaimed(u uuid,a uuid,h text,tid uuid) returns boolean language plpgsql stable security definer set search_path='' as $$begin
 if exists(select 1 from public.recovered_bank_scope_rows where transaction_id=tid) or exists(select 1 from public.recovered_native_bank_payroll_components where transaction_id=tid) or exists(select 1 from public.recovered_native_bank_repair_members where transaction_id=tid) or exists(select 1 from public.recovered_native_bank_repair_legacy where transaction_id=tid) or public.native_other_occurrence_claim(u,a,h,-1,tid) then return false;end if;return true;end$$;
revoke all on function public.native_bank_raw_unclaimed(uuid,uuid,text,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.validate_recovered_native_bank_repairs(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.recovered_native_bank_statement_commits%rowtype;a public.accounts%rowtype;r public.recovered_native_bank_statement_rows%rowtype;s jsonb;l jsonb;b public.transactions%rowtype;t public.investment_transactions%rowtype;tid uuid;newid uuid;ord int;d date;v numeric;kind text;used uuid[]:='{}';newids uuid[]:='{}';ords int[]:='{}';holdids uuid[]:='{}';shared_scope boolean;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['source_review_id','account_id','issuer_sha256','evidence_sha256','repairs','unissued_recurring']<>'{}'::jsonb or coalesce(p->>'evidence_sha256','')!~'^[a-f0-9]{64}$' or jsonb_typeof(p->'repairs') is distinct from 'array' or jsonb_typeof(p->'unissued_recurring') is distinct from 'array' or jsonb_array_length(p->'repairs') not between 1 and 100 then raise exception 'Exact independent native book repair scope required';end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'source_review_id')::uuid and user_id=u and account_id=(p->>'account_id')::uuid and issuer_sha256=p->>'issuer_sha256';if not found then raise exception 'Committed exact source chain required';end if;
 select * into a from public.accounts where id=c.account_id and user_id=u;if not found or a.type<>'Checking' or a.currency<>'SAR' or a.balance*100<>c.closing_minor or exists(select 1 from public.account_shares where account_id=a.id and (owner_user_id<>u or show_balance is distinct from false)) then raise exception 'Exact owner source account and current mark required';end if;
 -- Retain original planned recurrence history; no unissued schedule is a bank cash occurrence.
 for l in select value from jsonb_array_elements(p->'unissued_recurring') loop
  tid:=(l->>'transaction_id')::uuid;select * into b from public.transactions where id=tid and user_id=u and "accountId"=a.id and status='Approved';
  if not found or tid=any(used) or to_jsonb(b) is distinct from l->'before' or b.type<>'expense' or b.amount>=0 or coalesce(b."recurringId",b.recurring_id) is null or coalesce(b."transferGroupId",b.transfer_group_id) is not null or b."statementId" is not null or b.reconciliation_adjustment_id is not null or b.historical_transfer_restoration_id is not null or b.historical_false_transfer_reclassification_id is not null or b.date not between c.from_date and c.issuer_through or not public.native_bank_raw_unclaimed(u,a.id,c.issuer_sha256,tid) or exists(select 1 from public.recovered_native_bank_statement_rows n where n.review_id=c.review_id and n.source->>'date'=b.date::text and n.signed_minor=b.amount*100) or exists(select 1 from public.budget_shares x where x.owner_user_id=u and (x.category is null or lower(trim(x.category))='all' or lower(trim(x.category)) in(lower(trim(b.category)),lower(trim(coalesce(b."budgetCategory",b.budget_category,b.category)))))) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(b.date,'YYYY-MM')) then raise exception 'Unissued recurring source absence or original preimage differs';end if;
  used:=array_append(used,tid);holdids:=array_append(holdids,tid);
 end loop;
 for s in select value from jsonb_array_elements(p->'repairs') loop
  ord:=(s->>'ordinal')::int;kind:=s->>'kind';tid:=nullif(s->>'old_transaction_id','')::uuid;newid:=(s->>'transaction_id')::uuid;select * into r from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=ord;d:=(r.source->>'date')::date;v:=r.signed_minor/100;
  if not found or ord=any(ords) or ord>c.issuer_count or r.source_hash is distinct from s->>'source_hash' or s->>'date' is distinct from d::text or (s->>'amount')::numeric<>v or kind not in('merchant_native_date_alias','provider_native_date_alias','purpose_held_existing_observation','unverified_budget_raw_source_hold','issuer_cash_after_recurring_hold') or newid is null or newid=any(newids) or public.native_bank_statement_book_link(u,a.id,c.issuer_sha256,ord,d,r.signed_minor) or coalesce(trim(s->>'source_identity_text'),'')='' or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(d,'YYYY-MM')) then raise exception 'Exact unclaimed issuer physical source repair required';end if;
  if kind='issuer_cash_after_recurring_hold' then
   if tid is not null or s->'before' is not null and s->'before'<>'null'::jsonb or r.source->'book_candidate_ids' is distinct from '[]'::jsonb or exists(select 1 from public.transactions where id=newid) or exists(select 1 from public.transactions q where q.user_id=u and q."accountId"=a.id and q.status='Approved' and q.amount=v and abs(q.date-d)<=3 and not(q.id=any(holdids)) and not public.native_other_occurrence_claim(u,a.id,c.issuer_sha256,ord,q.id)) then raise exception 'Unclaimed actual issuer cash must not duplicate an active row';end if;
  else
   select * into b from public.transactions where id=tid and user_id=u and "accountId"=a.id and status='Approved';
   if not found or tid=any(used) or to_jsonb(b) is distinct from s->'before' or b.amount<>v or abs(b.date-d)>7 or not public.native_bank_raw_unclaimed(u,a.id,c.issuer_sha256,tid) or r.source->'book_candidate_ids' is distinct from jsonb_build_array(tid::text) or b.reconciliation_adjustment_id is not null or b.historical_transfer_restoration_id is not null or b.historical_false_transfer_reclassification_id is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(b.date,'YYYY-MM')) then raise exception 'Original unique bank candidate/immutable preimage differs';end if;
   shared_scope:=exists(select 1 from public.budget_shares x where x.owner_user_id=u and (x.category is null or lower(trim(x.category))='all' or lower(trim(x.category)) in(lower(trim(b.category)),lower(trim(coalesce(b."budgetCategory",b.budget_category,b.category))))));
   if kind='merchant_native_date_alias' then
    if newid<>tid or b.date=d or shared_scope or r.source->>'source_class'<>'merchant_purchase' or coalesce(b."transferGroupId",b.transfer_group_id) is not null or position(lower(trim(b.description)) in lower(s->>'source_identity_text'))=0 then raise exception 'Exact merchant date alias or unshared classification required';end if;
   elsif kind='provider_native_date_alias' then
    select * into t from public.investment_transactions where id=(s->>'provider_transaction_id')::uuid and user_id=u and type='deposit' and linked_cash_account_id=a.id and total=-v;
    if not found or to_jsonb(t) is distinct from s->'provider_before' or newid<>tid or b.date=d or shared_scope or b.category<>'Transfer' or b.type<>'expense' or coalesce(b."transferGroupId",b.transfer_group_id) is null or r.source->>'source_class'<>'awaed_funding' or t.date<>b.date::text or t.account_id=a.id or coalesce(s->>'provider_source_key','')='' or not exists(select 1 from public.accounts x where x.id=t.account_id and x.user_id=u) then raise exception 'Exact prior provider cash route/date evidence required';end if;
   elsif kind='purpose_held_existing_observation' then
    if newid<>tid or b.date<>d or coalesce(s->>'held_purpose_reason','')='' then raise exception 'Exact same-date bank identity and purpose hold required';end if;
   elsif kind='unverified_budget_raw_source_hold' then
    -- Prior budget purpose remains original immutable history, but is not asserted as a verified expense.
    if newid=tid or exists(select 1 from public.transactions where id=newid) or coalesce(b."transferGroupId",b.transfer_group_id) is not null or coalesce(s->>'held_purpose_reason','')='' or s->'expected_shared_budget_hold' is distinct from to_jsonb(shared_scope) then raise exception 'Explicit old raw purpose hold and shared effect required';end if;
    holdids:=array_append(holdids,tid);
   end if;
   used:=array_append(used,tid);
  end if;
  ords:=array_append(ords,ord);newids:=array_append(newids,newid);
 end loop;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_recovered_native_bank_repairs(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_native_bank_repairs(i uuid,u uuid,p jsonb,b bytea,e bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=u or i is null or b is null or e is null or encode(sha256(b),'hex') is distinct from p->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from p->>'evidence_sha256' then raise exception 'Exact issuer and independent repair evidence bytes required';end if;s:=public.validate_recovered_native_bank_repairs(u,p);d:=encode(sha256(convert_to(jsonb_build_array(p,s)::text,'UTF8')),'hex');insert into public.recovered_native_bank_repair_reviews values(i,u,actor,p,s,d);return d;end$$;
revoke all on function public.retain_recovered_native_bank_repairs(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.retain_recovered_native_bank_repairs(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_native_bank_repairs(i uuid,d text,b bytea,e bytea) returns boolean language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.recovered_native_bank_repair_reviews%rowtype;begin select * into r from public.recovered_native_bank_repair_reviews where id=i and digest=d;if not found or actor is null or actor in(r.user_id,r.intake_actor) or b is null or e is null or encode(sha256(b),'hex') is distinct from r.plan->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from r.plan->>'evidence_sha256' or public.validate_recovered_native_bank_repairs(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent current exact native repair review required';end if;insert into public.recovered_native_bank_repair_confirmations values(i,actor,d);return true;end$$;
revoke all on function public.confirm_recovered_native_bank_repairs(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.confirm_recovered_native_bank_repairs(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.apply_recovered_native_bank_repairs(i uuid,d text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_native_bank_repair_reviews%rowtype;p jsonb;c public.recovered_native_bank_statement_commits%rowtype;n public.recovered_native_bank_statement_rows%rowtype;s jsonb;l jsonb;b public.transactions%rowtype;before_s jsonb;after_s jsonb;tid uuid;newid uuid;changed uuid[]:='{}';mc int:=0;lc int:=0;kind text;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner native bank repair required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_native_bank_repair_commits,public.recovered_native_bank_repair_members,public.recovered_native_bank_repair_legacy in share row exclusive mode;
 select * into r from public.recovered_native_bank_repair_reviews where id=i and user_id=u and digest=d;if not found or not exists(select 1 from public.recovered_native_bank_repair_confirmations where review_id=i and digest=d and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independently reviewed bank repair required';end if;p:=r.plan;
 if exists(select 1 from public.recovered_native_bank_repair_commits where review_id=i) then if (select count(*) from public.recovered_native_bank_repair_members where review_id=i)<>(select member_count from public.recovered_native_bank_repair_commits where review_id=i) then raise exception 'Incomplete source repair retry';end if;return jsonb_build_object('status','already_applied','whole_account_release',false);end if;
 before_s:=public.validate_recovered_native_bank_repairs(u,p);if before_s is distinct from r.snapshot then raise exception 'Reviewed original source repair graph stale';end if;select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'source_review_id')::uuid;
 insert into public.recovered_native_bank_repair_commits values(i,c.review_id,u,c.account_id,jsonb_array_length(p->'repairs'),jsonb_array_length(p->'unissued_recurring')+(select count(*) from jsonb_array_elements(p->'repairs')x where x->>'kind'='unverified_budget_raw_source_hold'));
 for l in select value from jsonb_array_elements(p->'unissued_recurring') loop tid:=(l->>'transaction_id')::uuid;update public.transactions set status='Rejected',rejection_reason='Source attribution held: no issuer posting for recurring schedule; original retained' where id=tid and user_id=u returning * into b;if to_jsonb(b)-array['status','rejection_reason','updated_at'] is distinct from (l->'before')-array['status','rejection_reason','updated_at'] then raise exception 'Original recurrence history changed';end if;insert into public.recovered_native_bank_repair_legacy values(i,tid,'unsupported_unissued_recurring',l->'before',to_jsonb(b));changed:=array_append(changed,tid);lc:=lc+1;end loop;
 for s in select value from jsonb_array_elements(p->'repairs') loop
  kind:=s->>'kind';tid:=nullif(s->>'old_transaction_id','')::uuid;newid:=(s->>'transaction_id')::uuid;select * into n from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=(s->>'ordinal')::int;
  if kind in('merchant_native_date_alias','provider_native_date_alias') then
   update public.transactions set date=(s->>'date')::date where id=tid and user_id=u returning * into b;if to_jsonb(b)-array['date','updated_at'] is distinct from (s->'before')-array['date','updated_at'] then raise exception 'Unrelated original metadata changed in date repair';end if;changed:=array_append(changed,tid);
  elsif kind='purpose_held_existing_observation' then select * into b from public.transactions where id=tid and user_id=u;
  else
   if kind='unverified_budget_raw_source_hold' then update public.transactions set status='Rejected',rejection_reason='Source attribution held: prior purpose/account unverified; exact issuer cash retained separately' where id=tid and user_id=u returning * into b;if to_jsonb(b)-array['status','rejection_reason','updated_at'] is distinct from (s->'before')-array['status','rejection_reason','updated_at'] then raise exception 'Original unverified purpose history changed';end if;insert into public.recovered_native_bank_repair_legacy values(i,tid,'unverified_original_budget_purpose',s->'before',to_jsonb(b));changed:=array_append(changed,tid);lc:=lc+1;end if;
   insert into public.transactions(id,user_id,"accountId",date,amount,type,category,status,description,note) values(newid,u,c.account_id,(s->>'date')::date,(s->>'amount')::numeric,case when (s->>'amount')::numeric>0 then 'income' else 'expense' end,'Source movement (classification held)','Approved',s->>'source_identity_text','Exact issuer occurrence only; prior unverified purpose/reciprocal remains held') returning * into b;changed:=array_append(changed,newid);
  end if;
  if b.status<>'Approved' or b.amount*100<>n.signed_minor or b.date::text<>n.source->>'date' then raise exception 'Actual approved native corrected bank movement differs';end if;
  insert into public.recovered_native_bank_repair_members values(i,c.review_id,n.ordinal,n.source_hash,newid,kind,n.source,s->'before',to_jsonb(b));mc:=mc+1;
 end loop;
 after_s:=public.recovered_bank_scope_snapshot(u);if before_s-'bank' is distinct from after_s-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'bank')x where not (x->>'id')::uuid=any(changed)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'bank')x where not (x->>'id')::uuid=any(changed)) or (select balance*100 from public.accounts where id=c.account_id and user_id=u)<>c.closing_minor then raise exception 'Unrelated ledger or current source cash changed';end if;
 return jsonb_build_object('status','applied','member_count',mc,'legacy_count',lc,'current_cash_delta','0.00','whole_account_release',false);
end$$;
revoke all on function public.apply_recovered_native_bank_repairs(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.apply_recovered_native_bank_repairs(uuid,text) to authenticated;
create function public.guard_native_bank_repair_history() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_native_bank_repair_members where transaction_id=old.id) or exists(select 1 from public.recovered_native_bank_repair_legacy where transaction_id=old.id) then raise exception 'Reviewed native source repair requires independent correction';end if;if tg_op='DELETE' then return old;else return new;end if;end$$;
create trigger guard_native_bank_repair_history before update or delete on public.transactions for each row execute function public.guard_native_bank_repair_history();
alter function public.native_bank_statement_book_link(uuid,uuid,text,integer,date,numeric) rename to native_bank_statement_book_link_pre_book_repairs;
revoke all on function public.native_bank_statement_book_link_pre_book_repairs(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.native_bank_statement_book_link(u uuid,a uuid,h text,o integer,d date,m numeric) returns boolean language plpgsql stable security definer set search_path='' as $$begin if public.native_bank_statement_book_link_pre_book_repairs(u,a,h,o,d,m) then return true;end if;return exists(select 1 from public.recovered_native_bank_repair_members b join public.recovered_native_bank_repair_commits k on k.review_id=b.review_id join public.recovered_native_bank_statement_commits c on c.review_id=b.source_review_id join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and t.date=d and t.amount*100=m and to_jsonb(t)=b.applied_book where k.user_id=u and k.account_id=a and c.issuer_sha256=h and b.ordinal=o and b.source_row->>'date'=d::text and (b.source_row->>'signed_minor')::numeric=m);end$$;
revoke all on function public.native_bank_statement_book_link(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;


-- 074 recovered_native_bank_broker_date_correction
-- TEST ONLY. A bank debit and independent broker credit establish one true deposit, not two.
create table public.recovered_native_broker_date_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_native_broker_date_confirmations(review_id uuid primary key references public.recovered_native_broker_date_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_native_broker_date_members(review_id uuid primary key references public.recovered_native_broker_date_reviews(id),user_id uuid not null references auth.users(id),source_review_id uuid not null references public.recovered_native_bank_statement_commits(review_id),account_id uuid not null references public.accounts(id),ordinal int not null,source_hash text not null unique,source_row jsonb not null,broker_source_key text not null unique,bank_id uuid not null unique references public.transactions(id),duplicate_id uuid not null unique references public.transactions(id),provider_id uuid not null unique references public.investment_transactions(id),original_bank jsonb not null,applied_bank jsonb not null,original_duplicate jsonb not null,applied_duplicate jsonb not null,original_provider jsonb not null,applied_provider jsonb not null,unique(source_review_id,ordinal));
do $$declare t text;begin foreach t in array array['recovered_native_broker_date_reviews','recovered_native_broker_date_confirmations','recovered_native_broker_date_members'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_native_broker_date before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.validate_recovered_native_broker_date(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$declare c public.recovered_native_bank_statement_commits%rowtype;n public.recovered_native_bank_statement_rows%rowtype;b public.transactions%rowtype;x public.transactions%rowtype;t public.investment_transactions%rowtype;d date;v numeric;grp uuid;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or coalesce(p->>'evidence_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'broker_document_sha','')!~'^[a-f0-9]{64}$' or coalesce(p->>'broker_source_key','')!~'^[a-f0-9]{64}$' then raise exception 'Exact independently reviewed native broker source required';end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'source_review_id')::uuid and user_id=u and account_id=(p->>'account_id')::uuid and issuer_sha256=p->>'issuer_sha256';if not found or not exists(select 1 from public.accounts a where a.id=c.account_id and a.user_id=u and a.type='Checking' and a.currency='SAR' and a.balance*100=c.closing_minor) then raise exception 'Exact committed bank source required';end if;
 select * into n from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=(p->>'ordinal')::int;d:=(n.source->>'date')::date;v:=n.signed_minor/100;
 if not found or n.ordinal>c.issuer_count or n.source_hash is distinct from p->>'source_hash' or n.source->>'source_class'<>'awaed_funding' or v>=0 or p->>'broker_date' is distinct from d::text or (p->>'broker_amount')::numeric<>-v or abs((p->>'clock_difference_seconds')::int)>60 or public.native_bank_statement_book_link(u,c.account_id,c.issuer_sha256,n.ordinal,d,n.signed_minor) then raise exception 'Exact unclaimed native bank and independent broker source occurrence differs';end if;
 select * into b from public.transactions where id=(p->'original_bank'->>'id')::uuid and user_id=u and "accountId"=c.account_id and status='Approved' and category='Savings & Investments' and type='expense' and date=d and amount=v;
 if not found or to_jsonb(b) is distinct from p->'original_bank' or coalesce(b."transferGroupId",b.transfer_group_id) is not null or not(n.source->'book_candidate_ids' @>jsonb_build_array(b.id::text)) or not public.native_bank_raw_unclaimed(u,c.account_id,c.issuer_sha256,b.id) or lower(trim(b.description)) not like 'awaed%' then raise exception 'Exact bank merchant preimage differs';end if;
 select * into x from public.transactions where id=(p->'original_duplicate'->>'id')::uuid and user_id=u and "accountId"=c.account_id and status='Approved' and category='Transfer' and type='expense' and amount=v and date>d and date<=d+7;grp:=coalesce(x."transferGroupId",x.transfer_group_id);
 if not found or to_jsonb(x) is distinct from p->'original_duplicate' or grp is null or not public.native_bank_raw_unclaimed(u,c.account_id,c.issuer_sha256,x.id) or (select count(*) from public.transactions q where coalesce(q."transferGroupId",q.transfer_group_id)=grp)<>1 or exists(select 1 from public.recovered_native_bank_statement_rows q where q.review_id=c.review_id and q.source->>'date'=x.date::text and q.signed_minor=x.amount*100) then raise exception 'Exact unsupported duplicate bank date/group differs';end if;
 select * into t from public.investment_transactions where id=(p->'original_provider'->>'id')::uuid and user_id=u and account_id<>c.account_id and type='deposit' and symbol='CASH' and currency='SAR' and date=x.date::text and total=-v and linked_cash_account_id=c.account_id;
 if not found or to_jsonb(t) is distinct from p->'original_provider' or not exists(select 1 from public.accounts a where a.id=t.account_id and a.user_id=u) or exists(select 1 from public.investment_transactions q where q.id<>t.id and q.user_id=u and q.account_id=t.account_id and q.type='deposit' and q.total=t.total and left(q.date,10)=d::text) then raise exception 'Exact original broker deposit or distinct source duplicate differs';end if;
 if exists(select 1 from public.transactions q where q.id in(b.id,x.id) and (q.reconciliation_adjustment_id is not null or q.historical_transfer_restoration_id is not null or q.historical_false_transfer_reclassification_id is not null or coalesce(q."recurringId",q.recurring_id) is not null)) or t.reconciliation_adjustment_id is not null or t.historical_transfer_restoration_id is not null or t.historical_external_contribution_id is not null or t.historical_false_transfer_reclassification_id is not null or exists(select 1 from public.budget_shared_transactions q where q.source_transaction_id in(b.id,x.id)) or exists(select 1 from public.rewards_tx_links q where q.financial_tx_id in(b.id::text,x.id::text)) or exists(select 1 from public.period_locks q where q.user_id=u and q.year_month in(to_char(b.date,'YYYY-MM'),to_char(x.date,'YYYY-MM'))) or exists(select 1 from public.budget_shares q where q.owner_user_id=u and (q.category is null or lower(trim(q.category)) in('all',lower(trim(b.category)),lower(trim(x.category))))) then raise exception 'Original protected or shared economic record requires separate review';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_recovered_native_broker_date(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_native_broker_date(i uuid,u uuid,p jsonb,b bytea,e bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=u or i is null or b is null or e is null or encode(sha256(b),'hex') is distinct from p->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from p->>'evidence_sha256' then raise exception 'Exact issuer and broker evidence bytes required';end if;s:=public.validate_recovered_native_broker_date(u,p);d:=encode(sha256(convert_to(jsonb_build_array(p,s)::text,'UTF8')),'hex');insert into public.recovered_native_broker_date_reviews values(i,u,actor,p,s,d);return d;end$$;
revoke all on function public.retain_recovered_native_broker_date(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.retain_recovered_native_broker_date(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_native_broker_date(i uuid,d text,b bytea,e bytea) returns boolean language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.recovered_native_broker_date_reviews%rowtype;begin select * into r from public.recovered_native_broker_date_reviews where id=i and digest=d;if not found or actor is null or actor in(r.user_id,r.intake_actor) or b is null or e is null or encode(sha256(b),'hex') is distinct from r.plan->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from r.plan->>'evidence_sha256' or public.validate_recovered_native_broker_date(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact current broker date review required';end if;insert into public.recovered_native_broker_date_confirmations values(i,actor,d);return true;end$$;
revoke all on function public.confirm_recovered_native_broker_date(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.confirm_recovered_native_broker_date(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.apply_recovered_native_broker_date(i uuid,d text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.recovered_native_broker_date_reviews%rowtype;p jsonb;bs jsonb;af jsonb;n public.recovered_native_bank_statement_rows%rowtype;b public.transactions%rowtype;x public.transactions%rowtype;t public.investment_transactions%rowtype;grp uuid;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner broker date correction required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_native_broker_date_members in share row exclusive mode;
 select * into r from public.recovered_native_broker_date_reviews where id=i and user_id=u and digest=d;if not found or not exists(select 1 from public.recovered_native_broker_date_confirmations where review_id=i and digest=d and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independently reviewed broker date required';end if;if exists(select 1 from public.recovered_native_broker_date_members where review_id=i) then return jsonb_build_object('status','already_applied');end if;p:=r.plan;bs:=public.validate_recovered_native_broker_date(u,p);if bs is distinct from r.snapshot then raise exception 'Reviewed broker date graph stale';end if;
 select * into n from public.recovered_native_bank_statement_rows where review_id=(p->>'source_review_id')::uuid and ordinal=(p->>'ordinal')::int;grp:=coalesce((p->'original_duplicate'->>'transferGroupId')::uuid,(p->'original_duplicate'->>'transfer_group_id')::uuid);
 update public.transactions set status='Rejected',rejection_reason='Later duplicate transfer absent from issuer; original provider deposit corrected once' where id=(p->'original_duplicate'->>'id')::uuid and user_id=u returning * into x;
 update public.transactions set category='Transfer',"transferGroupId"=grp,"transferRole"='principal_out' where id=(p->'original_bank'->>'id')::uuid and user_id=u returning * into b;
 update public.investment_transactions set date=p->>'broker_date' where id=(p->'original_provider'->>'id')::uuid and user_id=u returning * into t;
 if to_jsonb(x)-array['status','rejection_reason','updated_at'] is distinct from (p->'original_duplicate')-array['status','rejection_reason','updated_at'] or to_jsonb(b)-array['category','transferGroupId','transferRole','updated_at'] is distinct from (p->'original_bank')-array['category','transferGroupId','transferRole','updated_at'] or to_jsonb(t)-array['date','updated_at'] is distinct from (p->'original_provider')-array['date','updated_at'] then raise exception 'Unrelated broker date graph changed';end if;
 insert into public.recovered_native_broker_date_members values(i,u,n.review_id,(p->>'account_id')::uuid,n.ordinal,n.source_hash,n.source,p->>'broker_source_key',b.id,x.id,t.id,p->'original_bank',to_jsonb(b),p->'original_duplicate',to_jsonb(x),p->'original_provider',to_jsonb(t));
 af:=public.recovered_bank_scope_snapshot(u);if bs-array['bank','investment'] is distinct from af-array['bank','investment'] or (select jsonb_agg(q order by q->>'id') from jsonb_array_elements(bs->'bank')q where q->>'id' not in(b.id::text,x.id::text)) is distinct from (select jsonb_agg(q order by q->>'id') from jsonb_array_elements(af->'bank')q where q->>'id' not in(b.id::text,x.id::text)) or (select jsonb_agg(q order by q->>'id') from jsonb_array_elements(bs->'investment')q where q->>'id'<>t.id::text) is distinct from (select jsonb_agg(q order by q->>'id') from jsonb_array_elements(af->'investment')q where q->>'id'<>t.id::text) then raise exception 'Unrelated bank or provider economics changed';end if;return jsonb_build_object('status','applied','source_member_count',1,'rejected_duplicate_count',1,'current_cash_delta','0.00','provider_capital_delta','0.00','whole_account_release',false);
end$$;
revoke all on function public.apply_recovered_native_broker_date(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.apply_recovered_native_broker_date(uuid,text) to authenticated;
create function public.guard_recovered_native_broker_date_bank() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_native_broker_date_members where bank_id=old.id or duplicate_id=old.id) then raise exception 'Reviewed native broker date requires independent correction';end if;if tg_op='DELETE' then return old;else return new;end if;end$$;
create trigger guard_recovered_native_broker_date_bank before update or delete on public.transactions for each row execute function public.guard_recovered_native_broker_date_bank();
create function public.guard_recovered_native_broker_date_provider() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_native_broker_date_members where provider_id=old.id) then raise exception 'Reviewed native broker date requires independent correction';end if;if tg_op='DELETE' then return old;else return new;end if;end$$;
create trigger guard_recovered_native_broker_date_provider before update or delete on public.investment_transactions for each row execute function public.guard_recovered_native_broker_date_provider();
alter function public.native_bank_statement_book_link(uuid,uuid,text,integer,date,numeric) rename to native_bank_statement_book_link_pre_broker_date;
revoke all on function public.native_bank_statement_book_link_pre_broker_date(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.native_bank_statement_book_link(u uuid,a uuid,h text,o integer,d date,m numeric) returns boolean language plpgsql stable security definer set search_path='' as $$begin if public.native_bank_statement_book_link_pre_broker_date(u,a,h,o,d,m) then return true;end if;return exists(select 1 from public.recovered_native_broker_date_members k join public.recovered_native_bank_statement_commits c on c.review_id=k.source_review_id join public.transactions b on b.id=k.bank_id join public.transactions x on x.id=k.duplicate_id join public.investment_transactions t on t.id=k.provider_id where k.user_id=u and k.account_id=a and c.issuer_sha256=h and k.ordinal=o and b.date=d and b.amount*100=m and b.status='Approved' and x.status='Rejected' and to_jsonb(b)=k.applied_bank and to_jsonb(x)=k.applied_duplicate and to_jsonb(t)=k.applied_provider);end$$;
revoke all on function public.native_bank_statement_book_link(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;


-- 075 recovered_native_bank_origin_holds
-- TEST ONLY: a complete issuer chain contradicts the historical bank attribution.
-- Retain both actual preimages. Never change provider economics or infer replacement funding.
create table public.recovered_native_origin_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_native_origin_confirmations(review_id uuid primary key references public.recovered_native_origin_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_native_origin_commits(review_id uuid primary key references public.recovered_native_origin_reviews(id),source_review_id uuid not null references public.recovered_native_bank_statement_commits(review_id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),group_count int not null);
create table public.recovered_native_origin_groups(review_id uuid not null references public.recovered_native_origin_commits(review_id),group_id uuid primary key,provider_id uuid not null unique references public.investment_transactions(id),original_provider jsonb not null,applied_provider jsonb not null,original_bank jsonb not null,reason text not null);
create table public.recovered_native_origin_legacy(review_id uuid not null references public.recovered_native_origin_commits(review_id),transaction_id uuid primary key references public.transactions(id),original_book jsonb not null,applied_book jsonb not null);
do $$declare t text;begin foreach t in array array['recovered_native_origin_reviews','recovered_native_origin_confirmations','recovered_native_origin_commits','recovered_native_origin_groups','recovered_native_origin_legacy'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_native_origin before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.validate_recovered_native_origin_holds(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.recovered_native_bank_statement_commits%rowtype;a public.accounts%rowtype;b public.transactions%rowtype;t public.investment_transactions%rowtype;g jsonb;l jsonb;grp uuid;pid uuid;tid uuid;ids uuid[]:='{}';gids uuid[]:='{}';pids uuid[]:='{}';actual jsonb;principal jsonb;d date;v numeric;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['source_review_id','account_id','issuer_sha256','evidence_sha256','groups']<>'{}'::jsonb or coalesce(p->>'evidence_sha256','')!~'^[a-f0-9]{64}$' or jsonb_typeof(p->'groups') is distinct from 'array' or jsonb_array_length(p->'groups') not between 1 and 100 then raise exception 'Exact reviewed bank attribution hold required';end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'source_review_id')::uuid and user_id=u and account_id=(p->>'account_id')::uuid and issuer_sha256=p->>'issuer_sha256';if not found then raise exception 'Committed complete exact source required';end if;
 select * into a from public.accounts where id=c.account_id and user_id=u and type='Checking' and currency='SAR';if not found or a.balance*100<>c.closing_minor then raise exception 'Current bank source anchor differs';end if;
 for g in select value from jsonb_array_elements(p->'groups') loop
  grp:=(g->>'group_id')::uuid;pid:=(g->>'provider_id')::uuid; if grp is null or pid is null or grp=any(gids) or pid=any(pids) or coalesce(trim(g->>'reason'),'')='' or jsonb_typeof(g->'bank') is distinct from 'array' or jsonb_array_length(g->'bank') not between 1 and 2 then raise exception 'Unique whole historical origin group required';end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') into actual from public.transactions x where coalesce(x."transferGroupId",x.transfer_group_id)=grp; if actual is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(g->'bank') x) then raise exception 'Whole original bank group preimage differs';end if;
  if (select count(*) from jsonb_array_elements(actual)x where x->>'category'='Transfer')<>1 then raise exception 'Unique historical transfer principal required';end if;
  principal:=(select x from jsonb_array_elements(actual)x where x->>'category'='Transfer');d:=(principal->>'date')::date;v:=(principal->>'amount')::numeric;
  select * into t from public.investment_transactions where id=pid and user_id=u and account_id<>a.id and currency='SAR' and symbol='CASH' and date=d::text and total=abs(v) and type=case when v<0 then 'deposit' else 'withdrawal' end;
  if not found or to_jsonb(t) is distinct from g->'provider_before' or (t.linked_cash_account_id is not null and t.linked_cash_account_id<>a.id) or not exists(select 1 from public.accounts x where x.id=t.account_id and x.user_id=u) then raise exception 'Exact provider original history required';end if;
  if (select count(*) from public.investment_transactions x where x.user_id=u and x.account_id=t.account_id and x.date=t.date and x.type=t.type and x.total=t.total and x.currency=t.currency and x.symbol='CASH')<>1 then raise exception 'Provider original counterpart ambiguous';end if;
  for l in select value from jsonb_array_elements(actual) loop
   tid:=(l->>'id')::uuid;select * into b from public.transactions where id=tid and user_id=u and "accountId"=a.id and status='Approved';if not found or tid=any(ids) or to_jsonb(b) is distinct from l or b.date<>d or b.date not between c.from_date and c.issuer_through or b.category not in('Fee','Transfer') or b.reconciliation_adjustment_id is not null or b.historical_transfer_restoration_id is not null or b.historical_false_transfer_reclassification_id is not null or coalesce(b."recurringId",b.recurring_id) is not null or not public.native_bank_raw_unclaimed(u,a.id,c.issuer_sha256,tid) or exists(select 1 from public.recovered_native_bank_statement_rows n where n.review_id=c.review_id and n.source->>'date'=b.date::text and n.signed_minor=b.amount*100) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(b.date,'YYYY-MM')) then raise exception 'Bank original source absence or independent audit differs';end if;
   if b.category='Fee' and (b.amount>=0 or exists(select 1 from public.budget_shares x where x.owner_user_id=u and (x.category is null or lower(trim(x.category))='all' or lower(trim(x.category)) in(lower(trim(b.category)),lower(trim(coalesce(b."budgetCategory",b.budget_category,b.category))))))) then raise exception 'Unverified fee shared budget must be separately reviewed';end if;ids:=array_append(ids,tid);
  end loop;gids:=array_append(gids,grp);pids:=array_append(pids,pid);
 end loop;return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_recovered_native_origin_holds(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_native_origin_holds(i uuid,u uuid,p jsonb,b bytea,e bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=u or i is null or b is null or e is null or encode(sha256(b),'hex') is distinct from p->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from p->>'evidence_sha256' then raise exception 'Exact issuer and provider history evidence bytes required';end if;s:=public.validate_recovered_native_origin_holds(u,p);d:=encode(sha256(convert_to(jsonb_build_array(p,s)::text,'UTF8')),'hex');insert into public.recovered_native_origin_reviews values(i,u,actor,p,s,d);return d;end$$;
revoke all on function public.retain_recovered_native_origin_holds(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.retain_recovered_native_origin_holds(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_native_origin_holds(i uuid,d text,b bytea,e bytea) returns boolean language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.recovered_native_origin_reviews%rowtype;begin select * into r from public.recovered_native_origin_reviews where id=i and digest=d;if not found or actor is null or actor in(r.user_id,r.intake_actor) or b is null or e is null or encode(sha256(b),'hex') is distinct from r.plan->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from r.plan->>'evidence_sha256' or public.validate_recovered_native_origin_holds(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact current origin review required';end if;insert into public.recovered_native_origin_confirmations values(i,actor,d);return true;end$$;
revoke all on function public.confirm_recovered_native_origin_holds(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.confirm_recovered_native_origin_holds(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.apply_recovered_native_origin_holds(i uuid,d text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.recovered_native_origin_reviews%rowtype;p jsonb;g jsonb;l jsonb;b public.transactions%rowtype;t public.investment_transactions%rowtype;bs jsonb;af jsonb;changed uuid[]:='{}';peers uuid[]:='{}';ct int:=0;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner origin scope required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_native_origin_commits,public.recovered_native_origin_groups,public.recovered_native_origin_legacy in share row exclusive mode;
 select * into r from public.recovered_native_origin_reviews where id=i and user_id=u and digest=d;if not found or not exists(select 1 from public.recovered_native_origin_confirmations where review_id=i and digest=d and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independently reviewed origin scope required';end if;p:=r.plan;
 if exists(select 1 from public.recovered_native_origin_commits where review_id=i) then if (select count(*) from public.recovered_native_origin_groups where review_id=i)<>(select group_count from public.recovered_native_origin_commits where review_id=i) then raise exception 'Incomplete origin retry';end if;return jsonb_build_object('status','already_applied');end if;
 bs:=public.validate_recovered_native_origin_holds(u,p);if bs is distinct from r.snapshot then raise exception 'Reviewed origin graph stale';end if;insert into public.recovered_native_origin_commits values(i,(p->>'source_review_id')::uuid,u,(p->>'account_id')::uuid,jsonb_array_length(p->'groups'));
 for g in select value from jsonb_array_elements(p->'groups') loop
  for l in select value from jsonb_array_elements(g->'bank') loop update public.transactions set status='Rejected',rejection_reason='Issuer source does not support original bank attribution; provider origin held; original retained' where id=(l->>'id')::uuid and user_id=u returning * into b;if to_jsonb(b)-array['status','rejection_reason','updated_at'] is distinct from l-array['status','rejection_reason','updated_at'] then raise exception 'Unexpected original bank metadata change';end if;insert into public.recovered_native_origin_legacy values(i,b.id,l,to_jsonb(b));changed:=array_append(changed,b.id);ct:=ct+1;end loop;
  select * into t from public.investment_transactions where id=(g->>'provider_id')::uuid and user_id=u;
  if t.linked_cash_account_id is not null then update public.investment_transactions set linked_cash_account_id=null where id=t.id and user_id=u returning * into t;end if;
  if to_jsonb(t)-array['linked_cash_account_id','updated_at'] is distinct from (g->'provider_before')-array['linked_cash_account_id','updated_at'] or t.linked_cash_account_id is not null then raise exception 'Provider economic history changed';end if;
  insert into public.recovered_native_origin_groups values(i,(g->>'group_id')::uuid,t.id,g->'provider_before',to_jsonb(t),g->'bank',g->>'reason');peers:=array_append(peers,t.id);
 end loop;af:=public.recovered_bank_scope_snapshot(u);if bs-array['bank','investment'] is distinct from af-array['bank','investment'] or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(bs->'bank')x where not (x->>'id')::uuid=any(changed)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(af->'bank')x where not (x->>'id')::uuid=any(changed)) or (select jsonb_agg(x-array['linked_cash_account_id','updated_at'] order by x->>'id') from jsonb_array_elements(bs->'investment')x) is distinct from (select jsonb_agg(x-array['linked_cash_account_id','updated_at'] order by x->>'id') from jsonb_array_elements(af->'investment')x) then raise exception 'Unrelated graph or provider economic record changed';end if;return jsonb_build_object('status','applied','held_groups',jsonb_array_length(p->'groups'),'legacy_count',ct,'current_cash_delta','0.00','provider_economic_delta','0.00','whole_account_release',false);
end$$;
revoke all on function public.apply_recovered_native_origin_holds(uuid,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.apply_recovered_native_origin_holds(uuid,text) to authenticated;
create function public.guard_recovered_native_origin_bank() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_native_origin_legacy where transaction_id=old.id) then raise exception 'Reviewed bank origin requires independent correction';end if;if tg_op='DELETE' then return old;else return new;end if;end$$;
create trigger guard_recovered_native_origin_bank before update or delete on public.transactions for each row execute function public.guard_recovered_native_origin_bank();
create function public.guard_recovered_native_origin_provider() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_native_origin_groups where provider_id=old.id) then raise exception 'Reviewed provider origin requires independent correction';end if;if tg_op='DELETE' then return old;else return new;end if;end$$;
create trigger guard_recovered_native_origin_provider before update or delete on public.investment_transactions for each row execute function public.guard_recovered_native_origin_provider();
create function public.read_my_recovered_native_origin_holds(a uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();begin if u is null or not exists(select 1 from public.accounts where id=a and user_id=u) or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner scoped source hold required';end if;return (select coalesce(jsonb_agg(jsonb_build_object('group_id',g.group_id,'provider_account_id',g.original_provider->>'account_id','provider_date',g.original_provider->>'date','provider_amount',((g.original_provider->>'total')::numeric)::numeric(30,2)::text,'reason',g.reason,'status','provider_origin_held') order by g.original_provider->>'date',g.group_id),'[]') from public.recovered_native_origin_groups g join public.recovered_native_origin_commits c on c.review_id=g.review_id where c.user_id=u and c.account_id=a);end$$;
revoke all on function public.read_my_recovered_native_origin_holds(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.read_my_recovered_native_origin_holds(uuid) to authenticated;


-- 076 recovered_native_bank_payroll
-- TEST ONLY: source-complete bank payroll occurrence correction. Original recurrence/audit retained.
-- This file requires the independently reviewed native source and bank scope snapshots.
create table public.recovered_native_bank_payroll_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_native_bank_payroll_confirmations(review_id uuid primary key references public.recovered_native_bank_payroll_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_native_bank_payroll_commits(review_id uuid primary key references public.recovered_native_bank_payroll_reviews(id),source_review_id uuid not null unique references public.recovered_native_bank_statement_commits(review_id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),source_count int not null,component_count int not null,source_total numeric not null,old_total numeric not null);
create table public.recovered_native_bank_payroll_components(review_id uuid not null references public.recovered_native_bank_payroll_commits(review_id),ordinal int not null,transaction_id uuid not null unique references public.transactions(id),source_hash text not null,component jsonb not null,applied_book jsonb not null,primary key(review_id,ordinal,transaction_id));
create table public.recovered_native_bank_payroll_legacy(review_id uuid not null references public.recovered_native_bank_payroll_commits(review_id),transaction_id uuid primary key references public.transactions(id),ordinal int not null,old_book jsonb not null,rejected_book jsonb not null);
do $$declare t text;begin foreach t in array array['recovered_native_bank_payroll_reviews','recovered_native_bank_payroll_confirmations','recovered_native_bank_payroll_commits','recovered_native_bank_payroll_components','recovered_native_bank_payroll_legacy'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_native_payroll before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.validate_recovered_native_bank_payroll(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a public.accounts%rowtype;c public.recovered_native_bank_statement_commits%rowtype;r public.recovered_native_bank_statement_rows%rowtype;b public.transactions%rowtype;s jsonb;co jsonb;l jsonb;tid uuid;ord int;d date;v numeric;total numeric;ords int[]:='{}';old_ids uuid[]:='{}';new_ids uuid[]:='{}';split_count int;comp_conflict boolean;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['source_review_id','account_id','issuer_sha256','review_evidence_sha256','rows','legacy']<>'{}'::jsonb or coalesce(p->>'review_evidence_sha256','')!~'^[a-f0-9]{64}$' or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_typeof(p->'legacy') is distinct from 'array' then raise exception 'Exact owner payroll source scope required';end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'source_review_id')::uuid and user_id=u and account_id=(p->>'account_id')::uuid and issuer_sha256=p->>'issuer_sha256';if not found or exists(select 1 from public.recovered_native_bank_payroll_commits where source_review_id=c.review_id) then raise exception 'Complete committed native issuer payroll required';end if;
 select * into a from public.accounts where id=c.account_id and user_id=u;if not found or a.type<>'Checking' or a.currency<>'SAR' or a.balance*100<>c.closing_minor or exists(select 1 from public.account_shares x where x.account_id=a.id and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','salary','other income','savings & investments'))) then raise exception 'Exact owner unshared payroll source and current mark required';end if;
 for s in select value from jsonb_array_elements(p->'rows') loop
  ord:=(s->>'ordinal')::int;select * into r from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=ord;d:=(s->>'date')::date;
  if not found or ord=any(ords) or r.source->>'source_class'<>'payroll' or r.signed_minor<=0 or r.source_hash is distinct from s->>'source_hash' or r.source->>'date' is distinct from d::text or public.native_bank_statement_book_link(u,a.id,c.issuer_sha256,ord,d,r.signed_minor) or jsonb_typeof(s->'components') is distinct from 'array' or jsonb_array_length(s->'components') not between 1 and 10 or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(d,'YYYY-MM')) then raise exception 'Exact unique source payroll occurrence required';end if;
  ords:=array_append(ords,ord);total:=0;split_count:=0;
  for co in select value from jsonb_array_elements(s->'components') loop
   tid:=(co->>'transaction_id')::uuid;v:=(co->>'amount')::numeric;
   if tid is null or tid=any(new_ids) or exists(select 1 from public.transactions where id=tid) or coalesce(co->>'amount','')!~'^(0|[1-9][0-9]*)[.][0-9]{2}$' or v<=0 or co->>'category' not in('Salary','Other Income') or coalesce(trim(co->>'description'),'')='' then raise exception 'Exact positive payroll component required';end if;
   if co->>'category'='Salary' then split_count:=split_count+1;end if;
   if jsonb_array_length(s->'components')>1 then
    select * into b from public.transactions where id=(co->>'prior_transaction_id')::uuid and user_id=u and "accountId"=a.id and status='Approved' and type='income';
    if not found or b.amount<>v or b.category is distinct from co->>'category' or b.description is distinct from co->>'description' or abs(b.date-d)>7 or not exists(select 1 from jsonb_array_elements(p->'legacy')z where z->>'transaction_id'=b.id::text and (z->>'ordinal')::int=ord) then raise exception 'Exact previously approved payroll component required';end if;
   elsif co->>'category'<>'Salary' or co->>'prior_transaction_id' is not null then raise exception 'Unsplit source receipt must be payroll';end if;
   total:=total+v;new_ids:=array_append(new_ids,tid);
  end loop;
  if split_count<>1 or total*100<>r.signed_minor then raise exception 'Exact payroll source component sum differs';end if;
 end loop;
 if cardinality(ords)<>(select count(*) from public.recovered_native_bank_statement_rows where review_id=c.review_id and source->>'source_class'='payroll') or cardinality(ords)=0 then raise exception 'All complete source payroll occurrences required';end if;
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;ord:=(l->>'ordinal')::int;select * into r from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=ord;d:=(r.source->>'date')::date;
  select * into b from public.transactions where id=tid and user_id=u and "accountId"=a.id and status='Approved' and type='income';
  if not found or tid=any(old_ids) or tid=any(new_ids) or ord<>all(ords) or to_jsonb(b) is distinct from l->'before' or b.amount<=0 or abs(b.date-d)>7 or b.category not in('Salary','Other Income','Savings & Investments') or coalesce(b."transferGroupId",b.transfer_group_id) is not null or b.reconciliation_adjustment_id is not null or b.historical_transfer_restoration_id is not null or b.historical_false_transfer_reclassification_id is not null or exists(select 1 from public.recovered_bank_scope_rows where transaction_id=tid) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(b.date,'YYYY-MM')) then raise exception 'Exact original payroll preimage, isolated owner scope required';end if;
  if to_regclass('public.recovered_complete_bank_economic_members') is not null then execute 'select exists(select 1 from public.recovered_complete_bank_economic_members where transaction_id=$1)' into comp_conflict using tid;if comp_conflict then raise exception 'Native peer source membership prevents payroll disposition';end if;end if;
  if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'select exists(select 1 from public.third_party_reimbursement_claims where transaction_id=$1)' into comp_conflict using tid;if comp_conflict then raise exception 'Third party claim prevents payroll disposition';end if;end if;
  if b.category<>'Salary' and b.amount*100<>r.signed_minor and not exists(select 1 from jsonb_array_elements(p->'rows')x cross join lateral jsonb_array_elements(x->'components')z where (x->>'ordinal')::int=ord and z->>'prior_transaction_id'=tid::text) then raise exception 'No unrelated income or savings disposition';end if;
  if b.category='Salary' and b.amount*100<>r.signed_minor and not exists(select 1 from jsonb_array_elements(p->'rows')x cross join lateral jsonb_array_elements(x->'components')z where (x->>'ordinal')::int=ord and z->>'prior_transaction_id'=tid::text) and (coalesce(b."recurringId",b.recurring_id) is null or exists(select 1 from public.recovered_native_bank_statement_rows x where review_id=c.review_id and x.source->>'source_class'='payroll' and x.signed_minor=b.amount*100)) then raise exception 'Unsupported recurring salary absence must be proved by complete source';end if;
  old_ids:=array_append(old_ids,tid);
 end loop;
 if exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=a.id and t.type='income' and t.status='Approved' and t.category='Salary' and t.date between c.from_date and c.owner_through and t.id<>all(old_ids)) then raise exception 'Unreviewed original payroll income remains';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_recovered_native_bank_payroll(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_native_bank_payroll(i uuid,u uuid,p jsonb,b bytea,e bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=u or i is null or b is null or e is null or encode(sha256(b),'hex') is distinct from p->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from p->>'review_evidence_sha256' then raise exception 'Exact issuer and review evidence bytes required';end if;s:=public.validate_recovered_native_bank_payroll(u,p);d:=encode(sha256(convert_to(jsonb_build_array(p,s)::text,'UTF8')),'hex');insert into public.recovered_native_bank_payroll_reviews values(i,u,actor,p,s,d);return d;end$$;
revoke all on function public.retain_recovered_native_bank_payroll(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.retain_recovered_native_bank_payroll(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_native_bank_payroll(i uuid,d text,b bytea,e bytea) returns boolean language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.recovered_native_bank_payroll_reviews%rowtype;begin select * into r from public.recovered_native_bank_payroll_reviews where id=i and digest=d;if not found or actor is null or actor in(r.user_id,r.intake_actor) or b is null or e is null or encode(sha256(b),'hex') is distinct from r.plan->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from r.plan->>'review_evidence_sha256' or public.validate_recovered_native_bank_payroll(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact payroll review required';end if;insert into public.recovered_native_bank_payroll_confirmations values(i,actor,d);return true;end$$;
revoke all on function public.confirm_recovered_native_bank_payroll(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.confirm_recovered_native_bank_payroll(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.apply_recovered_native_bank_payroll(i uuid,d text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.recovered_native_bank_payroll_reviews%rowtype;p jsonb;c public.recovered_native_bank_statement_commits%rowtype;s jsonb;l jsonb;co jsonb;t public.transactions%rowtype;before_s jsonb;after_s jsonb;old_total numeric:=0;new_total numeric:=0;n int:=0;changed uuid[]:='{}';begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner payroll review required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_native_bank_payroll_commits,public.recovered_native_bank_payroll_components,public.recovered_native_bank_payroll_legacy in share row exclusive mode;
 select * into r from public.recovered_native_bank_payroll_reviews where id=i and user_id=u and digest=d;if not found or not exists(select 1 from public.recovered_native_bank_payroll_confirmations where review_id=i and digest=d and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independently reviewed payroll required';end if;p:=r.plan;if exists(select 1 from public.recovered_native_bank_payroll_commits where review_id=i) then if (select count(*) from public.recovered_native_bank_payroll_components where review_id=i)<>(select component_count from public.recovered_native_bank_payroll_commits where review_id=i) then raise exception 'Incomplete source retry';end if;return jsonb_build_object('status','already_applied','whole_account_release',false);end if;
 before_s:=public.validate_recovered_native_bank_payroll(u,p);if before_s is distinct from r.snapshot then raise exception 'Reviewed original payroll graph stale';end if;select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'source_review_id')::uuid;select coalesce(sum((x->'before'->>'amount')::numeric),0) into old_total from jsonb_array_elements(p->'legacy')x;select count(*),sum((z->>'amount')::numeric) into n,new_total from jsonb_array_elements(p->'rows')x cross join lateral jsonb_array_elements(x->'components')z;
 insert into public.recovered_native_bank_payroll_commits values(i,c.review_id,u,c.account_id,jsonb_array_length(p->'rows'),n,new_total,old_total);
 for l in select value from jsonb_array_elements(p->'legacy') loop update public.transactions set status='Rejected',rejection_reason='Source attribution held: payroll superseded by exact original issuer receipt; original recurrence retained' where id=(l->>'transaction_id')::uuid and user_id=u returning * into t;if to_jsonb(t)-array['status','rejection_reason','updated_at'] is distinct from (l->'before')-array['status','rejection_reason','updated_at'] then raise exception 'Original payroll/recurrence mutation';end if;insert into public.recovered_native_bank_payroll_legacy values(i,t.id,(l->>'ordinal')::int,l->'before',to_jsonb(t));changed:=array_append(changed,t.id);end loop;
 for s in select value from jsonb_array_elements(p->'rows') loop for co in select value from jsonb_array_elements(s->'components') loop insert into public.transactions(id,user_id,"accountId",date,amount,type,category,status,description,note) values((co->>'transaction_id')::uuid,u,c.account_id,(s->>'date')::date,(co->>'amount')::numeric,'income',co->>'category','Approved',co->>'description','Exact independently reviewed issuer payroll; already reflected in current bank balance; original recurrence audit retained') returning * into t;insert into public.recovered_native_bank_payroll_components values(i,(s->>'ordinal')::int,t.id,s->>'source_hash',co,to_jsonb(t));changed:=array_append(changed,t.id);end loop;end loop;
 after_s:=public.recovered_bank_scope_snapshot(u);if before_s-'bank' is distinct from after_s-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'bank')x where not (x->>'id')::uuid=any(changed)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'bank')x where not (x->>'id')::uuid=any(changed)) or (select balance*100 from public.accounts where id=c.account_id and user_id=u)<>c.closing_minor then raise exception 'Unrelated financial graph or current source anchor changed';end if;
 return jsonb_build_object('status','applied','source_count',jsonb_array_length(p->'rows'),'component_count',n,'source_total',new_total::text,'legacy_total',old_total::text,'recognized_history_delta',(new_total-old_total)::text,'current_cash_delta','0.00','whole_account_release',false);
end$$;
revoke all on function public.apply_recovered_native_bank_payroll(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.apply_recovered_native_bank_payroll(uuid,text) to authenticated;
create function public.guard_native_bank_payroll_history() returns trigger language plpgsql security definer set search_path='' as $$begin
 if tg_op in('UPDATE','DELETE') and (exists(select 1 from public.recovered_native_bank_payroll_components where transaction_id=old.id) or exists(select 1 from public.recovered_native_bank_payroll_legacy where transaction_id=old.id)) then raise exception 'Reviewed native payroll history requires independent correction';end if;
 if tg_op='INSERT' and new.type='income' and new.category='Salary' and coalesce(new."recurringId",new.recurring_id) is not null and exists(select 1 from public.recovered_native_bank_payroll_commits k join public.recovered_native_bank_statement_commits c on c.review_id=k.source_review_id where k.user_id=new.user_id and k.account_id=new."accountId" and new.date between c.from_date and c.owner_through) then raise exception 'Historical payroll source already reviewed; recurring replay denied';end if;
 if tg_op='DELETE' then return old;else return new;end if;
end$$;
create trigger guard_native_bank_payroll_history before insert or update or delete on public.transactions for each row execute function public.guard_native_bank_payroll_history();
alter function public.native_bank_statement_book_link(uuid,uuid,text,integer,date,numeric) rename to native_bank_statement_book_link_pre_payroll;
revoke all on function public.native_bank_statement_book_link_pre_payroll(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.native_bank_statement_book_link(u uuid,a uuid,h text,o integer,d date,m numeric) returns boolean language plpgsql stable security definer set search_path='' as $$declare expected int;actual int;v numeric;joint_link boolean;begin if public.native_bank_statement_book_link_pre_payroll(u,a,h,o,d,m) then return true;end if;
 if to_regclass('public.recovered_rajhi_card_peer_members') is not null and to_regprocedure('public.rajhi_card_peer_member_current(public.recovered_rajhi_card_peer_members)') is not null then
 execute 'select exists(select 1 from public.recovered_rajhi_card_peer_members m join public.recovered_rajhi_card_peer_commits c on c.review_id=m.review_id where c.user_id=$1 and m.account_id=$2 and m.document_sha256=$3 and m.source_ordinal=$4 and m.side=''bank'' and m.source_row->>''economic_date''=$5::text and (m.source_row->>''signed_minor'')::numeric=$6 and public.rajhi_card_peer_member_current(m))' into joint_link using u,a,h,o,d,m;if joint_link then return true;end if;end if;
 if to_regclass('public.recovered_own_bank_peer_members') is not null and to_regprocedure('public.own_bank_peer_member_current(public.recovered_own_bank_peer_members)') is not null then
 execute 'select exists(select 1 from public.recovered_own_bank_peer_members m join public.recovered_own_bank_peer_commits c on c.review_id=m.review_id where c.user_id=$1 and m.account_id=$2 and m.document_sha256=$3 and m.source_ordinal=$4 and m.source_row->>''economic_date''=$5::text and (m.source_row->>''signed_minor'')::numeric=$6 and public.own_bank_peer_member_current(m))' into joint_link using u,a,h,o,d,m;if joint_link then return true;end if;end if;
 select count(*),count(t.id),coalesce(sum(t.amount*100),0) into expected,actual,v from public.recovered_native_bank_payroll_components b join public.recovered_native_bank_payroll_commits k on k.review_id=b.review_id join public.recovered_native_bank_statement_commits c on c.review_id=k.source_review_id left join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and t.date=d and t.type='income' and t.amount=(b.component->>'amount')::numeric and t.category=b.component->>'category' where k.user_id=u and k.account_id=a and c.issuer_sha256=h and b.ordinal=o;
 return expected>0 and expected=actual and v=m;end$$;
revoke all on function public.native_bank_statement_book_link(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;


-- 077 recovered_native_bank_standalone_origin_hold
-- TEST ONLY: hold a historical standalone row only when the complete issuer chain
-- proves its bank attribution unsupported. No inferred expense or replacement account.
create table public.recovered_native_standalone_hold_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_native_standalone_hold_confirmations(review_id uuid primary key references public.recovered_native_standalone_hold_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_native_standalone_hold_members(review_id uuid primary key references public.recovered_native_standalone_hold_reviews(id),source_review_id uuid not null references public.recovered_native_bank_statement_commits(review_id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),transaction_id uuid not null unique references public.transactions(id),original_book jsonb not null,applied_book jsonb not null,reason text not null);
do $$declare t text;begin foreach t in array array['recovered_native_standalone_hold_reviews','recovered_native_standalone_hold_confirmations','recovered_native_standalone_hold_members'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_native_standalone_hold before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.validate_recovered_standalone_origin_hold(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$declare c public.recovered_native_bank_statement_commits%rowtype;b public.transactions%rowtype;tid uuid;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['source_review_id','account_id','issuer_sha256','evidence_sha256','before','reason','shared_category_held']<>'{}'::jsonb or coalesce(p->>'evidence_sha256','')!~'^[a-f0-9]{64}$' or coalesce(trim(p->>'reason'),'')='' then raise exception 'Exact standalone origin review required';end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'source_review_id')::uuid and user_id=u and account_id=(p->>'account_id')::uuid and issuer_sha256=p->>'issuer_sha256';if not found or not exists(select 1 from public.accounts a where a.id=c.account_id and a.user_id=u and a.type='Checking' and a.currency='SAR' and a.balance*100=c.closing_minor) then raise exception 'Exact whole bank issuer and current anchor required';end if;
 tid:=(p->'before'->>'id')::uuid;select * into b from public.transactions where id=tid and user_id=u and "accountId"=c.account_id and status='Approved' and type='expense' and amount<0;
 if not found or to_jsonb(b) is distinct from p->'before' or coalesce(b."transferGroupId",b.transfer_group_id) is not null or coalesce(b."recurringId",b.recurring_id) is not null or b.reconciliation_adjustment_id is not null or b.historical_transfer_restoration_id is not null or b.historical_false_transfer_reclassification_id is not null or b.category in('Transfer','Reconciliation Adjustment') or b.date not between c.from_date and c.issuer_through or not public.native_bank_raw_unclaimed(u,c.account_id,c.issuer_sha256,tid) or exists(select 1 from public.recovered_native_bank_statement_rows n where n.review_id=c.review_id and abs((n.source->>'date')::date-b.date)<=7 and n.signed_minor=b.amount*100 and ((n.source->>'date')::date=b.date or n.source->'book_candidate_ids' @>jsonb_build_array(tid::text) or not public.native_bank_statement_book_link(u,c.account_id,c.issuer_sha256,n.ordinal,(n.source->>'date')::date,n.signed_minor))) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(b.date,'YYYY-MM')) or (p->'shared_category_held') is distinct from to_jsonb(exists(select 1 from public.budget_shares x where x.owner_user_id=u and (x.category is null or lower(trim(x.category))='all' or lower(trim(x.category)) in(lower(trim(b.category)),lower(trim(coalesce(b."budgetCategory",b.budget_category,b.category))))))) then raise exception 'Original standalone bank attribution absence or shared classification hold differs';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_recovered_standalone_origin_hold(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_standalone_origin_hold(i uuid,u uuid,p jsonb,b bytea,e bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=u or i is null or b is null or e is null or encode(sha256(b),'hex') is distinct from p->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from p->>'evidence_sha256' then raise exception 'Exact issuer and historical evidence bytes required';end if;s:=public.validate_recovered_standalone_origin_hold(u,p);d:=encode(sha256(convert_to(jsonb_build_array(p,s)::text,'UTF8')),'hex');insert into public.recovered_native_standalone_hold_reviews values(i,u,actor,p,s,d);return d;end$$;
revoke all on function public.retain_recovered_standalone_origin_hold(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.retain_recovered_standalone_origin_hold(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_standalone_origin_hold(i uuid,d text,b bytea,e bytea) returns boolean language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.recovered_native_standalone_hold_reviews%rowtype;begin select * into r from public.recovered_native_standalone_hold_reviews where id=i and digest=d;if not found or actor is null or actor in(r.user_id,r.intake_actor) or b is null or e is null or encode(sha256(b),'hex') is distinct from r.plan->>'issuer_sha256' or encode(sha256(e),'hex') is distinct from r.plan->>'evidence_sha256' or public.validate_recovered_standalone_origin_hold(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact current standalone review required';end if;insert into public.recovered_native_standalone_hold_confirmations values(i,actor,d);return true;end$$;
revoke all on function public.confirm_recovered_standalone_origin_hold(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.confirm_recovered_standalone_origin_hold(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.apply_recovered_standalone_origin_hold(i uuid,d text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.recovered_native_standalone_hold_reviews%rowtype;p jsonb;bs jsonb;af jsonb;b public.transactions%rowtype;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner standalone hold required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_native_standalone_hold_members in share row exclusive mode;
 select * into r from public.recovered_native_standalone_hold_reviews where id=i and user_id=u and digest=d;if not found or not exists(select 1 from public.recovered_native_standalone_hold_confirmations where review_id=i and digest=d and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independently reviewed standalone hold required';end if;if exists(select 1 from public.recovered_native_standalone_hold_members where review_id=i) then return jsonb_build_object('status','already_applied');end if;p:=r.plan;bs:=public.validate_recovered_standalone_origin_hold(u,p);if bs is distinct from r.snapshot then raise exception 'Reviewed standalone original graph stale';end if;
 update public.transactions set status='Rejected',rejection_reason='Complete issuer source does not support this bank attribution; original category retained for independent review' where id=(p->'before'->>'id')::uuid and user_id=u returning * into b;if to_jsonb(b)-array['status','rejection_reason','updated_at'] is distinct from (p->'before')-array['status','rejection_reason','updated_at'] then raise exception 'Original standalone history changed';end if;
 insert into public.recovered_native_standalone_hold_members values(i,(p->>'source_review_id')::uuid,u,(p->>'account_id')::uuid,b.id,p->'before',to_jsonb(b),p->>'reason');af:=public.recovered_bank_scope_snapshot(u);if bs-'bank' is distinct from af-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(bs->'bank')x where x->>'id'<>b.id::text) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(af->'bank')x where x->>'id'<>b.id::text) then raise exception 'Unrelated graph changed';end if;return jsonb_build_object('status','applied','original_attribution_held',true,'current_cash_delta','0.00','prior_category',b.category,'prior_budget_category',coalesce(b."budgetCategory",b.budget_category),'whole_account_release',false);
end$$;
revoke all on function public.apply_recovered_standalone_origin_hold(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.apply_recovered_standalone_origin_hold(uuid,text) to authenticated;
create function public.guard_native_standalone_origin_hold() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_native_standalone_hold_members where transaction_id=old.id) then raise exception 'Reviewed original bank attribution requires independent correction';end if;if tg_op='DELETE' then return old;else return new;end if;end$$;
create trigger guard_native_standalone_origin_hold before update or delete on public.transactions for each row execute function public.guard_native_standalone_origin_hold();


-- 078 recovered_native_bank_unlinked_cash_scope
-- TEST ONLY. Apply issuer-native cash occurrences once, after independent source-chain review.
-- No inferred counterpart, personal spending/income, or changes to current already-reconciled cash.
-- Compatible with earlier source scope modes; this deliberately does NOT certify whole accounting.
alter function public.recovered_bank_scope_validate(uuid,jsonb) rename to recovered_bank_scope_validate_pre_native_cash;
revoke all on function public.recovered_bank_scope_validate_pre_native_cash(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_bank_scope_validate(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a public.accounts%rowtype;c public.recovered_native_bank_statement_commits%rowtype;r public.recovered_native_bank_statement_rows%rowtype;s jsonb;v numeric;d date;idv uuid;ord int;ids uuid[]:='{}';ords int[]:='{}';mode text:=p->>'mode';
begin
 if mode is distinct from 'issuer_exact_unlinked_cash_occurrence' then return public.recovered_bank_scope_validate_pre_native_cash(u,p);end if;
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['mode','account_id','account_name','source_identity_hash','issuer_sha256','owner_attestation_sha256','opening','closing','issuer_cutoff','owner_cutoff','rows','legacy_ids','reciprocal_bank_id']<>'{}'::jsonb or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'issuer_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_attestation_sha256','')!~'^[a-f0-9]{64}$' or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 4000 or p->'legacy_ids' is distinct from '[]'::jsonb or p->>'reciprocal_bank_id' is not null or exists(select 1 from public.recovered_bank_scope_commits where source_identity_hash=p->>'source_identity_hash') then raise exception 'Exact unlinked native cash source scope required';end if;
 select * into a from public.accounts where id=(p->>'account_id')::uuid and user_id=u;
 if not found or a.type<>'Checking' or a.currency<>'SAR' or coalesce(trim(a.owner),'')<>'' or a.name is distinct from p->>'account_name' or exists(select 1 from public.account_shares where account_id=a.id and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','source movement (classification held)'))) then raise exception 'Unlinked source owner/account and unshared classification required';end if;
 select * into c from public.recovered_native_bank_statement_commits where user_id=u and account_id=a.id and issuer_sha256=p->>'issuer_sha256';
 if not found or c.opening_minor<>(p->>'opening')::numeric*100 or c.closing_minor<>(p->>'closing')::numeric*100 or a.balance*100<>c.closing_minor or c.issuer_through::text is distinct from p->>'issuer_cutoff' or c.owner_through::text is distinct from p->>'owner_cutoff' then raise exception 'Committed source chain and current cash anchor differ';end if;
 for s in select value from jsonb_array_elements(p->'rows') loop
  ord:=(s->>'ordinal')::int;v:=(s->>'amount')::numeric;d:=(s->>'date')::date;idv:=(s->>'transaction_id')::uuid;
  select * into r from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=ord;
  if not found or ord>c.issuer_count or ord=any(ords) or idv is null or idv=any(ids) or s->>'source_hash' is distinct from r.source_hash or v*100<>r.signed_minor or (s->>'running_balance')::numeric*100<>r.running_minor or d::text is distinct from r.source->>'date' or s->>'time' is distinct from r.source->>'time' or s->>'physical_page' is distinct from r.source->>'page' or s->>'physical_row' is distinct from r.source->>'physical_line' or s->>'basis'<>'issuer' or s->'existing' is distinct from 'false'::jsonb or s->>'kind' not in('issuer_unclassified_cash_occurrence','owner_attested_investment_deposit_bank_side') or coalesce(trim(s->>'description'),'')='' or r.source->'book_candidate_ids' is distinct from '[]'::jsonb or (s->>'kind'='owner_attested_investment_deposit_bank_side' and v>=0) then raise exception 'Exact unique committed issuer row without prior candidate required';end if;
  if exists(select 1 from public.transactions t where t.id=idv or (t.user_id=u and t."accountId"=a.id and t.status='Approved' and t.amount=v and abs(t.date-d)<=3)) or exists(select 1 from public.recovered_bank_scope_rows b join public.recovered_bank_scope_reviews rv on rv.id=b.review_id where b.transaction_id=idv or b.source_hash=r.source_hash or rv.plan->>'issuer_sha256'=c.issuer_sha256 and b.source_ordinal=ord) or public.native_bank_statement_book_link(u,a.id,c.issuer_sha256,ord,d,v*100) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(d,'YYYY-MM')) then raise exception 'Duplicate, near-date ambiguity or locked native cash occurrence';end if;
  ids:=array_append(ids,idv);ords:=array_append(ords,ord);
 end loop;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.recovered_bank_scope_validate(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

-- Resolve economic status from exact current source member, never overwrite the immutable original source observation.
create function public.native_bank_statement_resolution(u uuid,a uuid,h text,o integer,d date,m numeric) returns text language plpgsql stable security definer set search_path='' as $$
declare k text;
begin
 select b.source_row->>'kind' into k from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits c on c.review_id=b.review_id join public.recovered_bank_scope_reviews v on v.id=c.review_id join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=m and t.date=d where c.user_id=u and c.account_id=a and c.mode='issuer_exact_unlinked_cash_occurrence' and v.plan->>'issuer_sha256'=h and b.source_ordinal=o;
 if k='owner_attested_investment_deposit_bank_side' then return 'owner_attested_investment_bank_side';end if;
 if k='issuer_unclassified_cash_occurrence' then return 'bank_side_classification_held';end if;
 if public.native_bank_statement_book_link(u,a,h,o,d,m) then return 'book_source_membership';end if;return 'unlinked';
end$$;
revoke all on function public.native_bank_statement_resolution(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Additive owner-scoped source cash ledger consumer. It does not treat a source membership as full economic closure.
alter function public.read_recovered_native_bank_statement(uuid,integer,integer) rename to read_recovered_native_bank_statement_pre_cash_resolution;
revoke all on function public.read_recovered_native_bank_statement_pre_cash_resolution(uuid,integer,integer) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.read_recovered_native_bank_statement(p_account uuid,p_offset integer default 0,p_limit integer default 50) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r jsonb;summary jsonb;page_rows jsonb;c public.recovered_native_bank_statement_commits%rowtype;
begin
 r:=public.read_recovered_native_bank_statement_pre_cash_resolution(p_account,p_offset,p_limit);if r is null then return null;end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(r->>'review_id')::uuid and user_id=u and account_id=p_account;if not found then raise exception 'Exact owner native source required';end if;
 -- Source net over independently reviewed physical occurrences, not a made-up opening or earlier adjustment.
 with n as(select row.ordinal,row.signed_minor,public.native_bank_statement_resolution(u,p_account,c.issuer_sha256,row.ordinal,(row.source->>'date')::date,row.signed_minor) resolution from public.recovered_native_bank_statement_rows row where review_id=c.review_id)
 select jsonb_build_object('bank_side_owner_investment_count',count(*) filter(where resolution='owner_attested_investment_bank_side'),'bank_side_owner_investment_minor',coalesce(sum(signed_minor) filter(where resolution='owner_attested_investment_bank_side'),0)::text,'bank_side_classification_held_count',count(*) filter(where resolution='bank_side_classification_held'),'bank_side_classification_held_minor',coalesce(sum(signed_minor) filter(where resolution='bank_side_classification_held'),0)::text,'linked_source_net_minor',coalesce(sum(signed_minor) filter(where resolution<>'unlinked'),0)::text,'unlinked_source_net_minor',coalesce(sum(signed_minor) filter(where resolution='unlinked'),0)::text,'source_cash_net_minor',coalesce(sum(signed_minor),0)::text) into summary from n;
 if c.opening_minor+(summary->>'source_cash_net_minor')::numeric<>c.closing_minor or (summary->>'linked_source_net_minor')::numeric+(summary->>'unlinked_source_net_minor')::numeric<>(summary->>'source_cash_net_minor')::numeric then raise exception 'Source cash economic status coverage mismatch';end if;
 select coalesce(jsonb_agg(v||jsonb_build_object('economic_resolution',public.native_bank_statement_resolution(u,p_account,c.issuer_sha256,(v->>'ordinal')::int,(v->>'date')::date,(v->>'signed_minor')::numeric)) order by (v->>'ordinal')::int),'[]'::jsonb) into page_rows from jsonb_array_elements(r->'rows')v;
 return r||summary||jsonb_build_object('rows',page_rows);
end$$;
revoke all on function public.read_recovered_native_bank_statement(uuid,integer,integer) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_recovered_native_bank_statement(uuid,integer,integer) to authenticated;


-- 079 recovered_native_wrong_card_credit_hold
-- TEST ONLY. Positive bank-origin hold is permitted only for a separately
-- committed exact native credit-card merchant credit. No inferred bank income,
-- new card posting, balance adjustment, repayment or expense allocation.
alter function public.validate_recovered_standalone_origin_hold(uuid,jsonb) rename to validate_recovered_standalone_origin_hold_prior;
revoke all on function public.validate_recovered_standalone_origin_hold_prior(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.validate_recovered_standalone_origin_hold(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.recovered_native_bank_statement_commits%rowtype;b public.transactions%rowtype;m public.recovered_card_export_members%rowtype;cc public.recovered_card_export_commits%rowtype;rv public.recovered_card_export_reviews%rowtype;card public.accounts%rowtype;t public.transactions%rowtype;tid uuid;
begin
 if p->'before'->>'type' is distinct from 'income' then return public.validate_recovered_standalone_origin_hold_prior(u,p);end if;
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['source_review_id','account_id','issuer_sha256','evidence_sha256','before','reason','shared_category_held','card_account_id','card_document_sha256','card_ordinal','card_source_hash','card_transaction_id']<>'{}'::jsonb or p->>'evidence_sha256' is distinct from p->>'card_document_sha256' or coalesce(p->>'evidence_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'card_source_hash','')!~'^[a-f0-9]{64}$' or coalesce(trim(p->>'reason'),'')='' then raise exception 'Exact independently reviewed banking and card credit source required';end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'source_review_id')::uuid and user_id=u and account_id=(p->>'account_id')::uuid and issuer_sha256=p->>'issuer_sha256';
 if not found or not exists(select 1 from public.accounts a where a.id=c.account_id and a.user_id=u and a.type='Checking' and a.currency='SAR' and a.balance*100=c.closing_minor) then raise exception 'Exact complete bank source chain/current anchor required';end if;
 tid:=(p->'before'->>'id')::uuid;select * into b from public.transactions where id=tid and user_id=u and "accountId"=c.account_id and status='Approved' and type='income' and amount>0;
 if not found or to_jsonb(b) is distinct from p->'before' or coalesce(b."transferGroupId",b.transfer_group_id) is not null or coalesce(b."recurringId",b.recurring_id) is not null or b.reconciliation_adjustment_id is not null or b.historical_transfer_restoration_id is not null or b.historical_false_transfer_reclassification_id is not null or b.category in('Transfer','Reconciliation Adjustment') or b.date not between c.from_date and c.issuer_through or not public.native_bank_raw_unclaimed(u,c.account_id,c.issuer_sha256,tid) or exists(select 1 from public.recovered_native_bank_statement_rows n where n.review_id=c.review_id and abs(n.signed_minor)=b.amount*100) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(b.date,'YYYY-MM')) or (p->'shared_category_held') is distinct from to_jsonb(exists(select 1 from public.budget_shares x where x.owner_user_id=u and (x.category is null or lower(trim(x.category))='all' or lower(trim(x.category)) in(lower(trim(b.category)),lower(trim(coalesce(b."budgetCategory",b.budget_category,b.category))))))) then raise exception 'Unsupported original bank credit must be absent from complete issuer and unclaimed';end if;
 select * into card from public.accounts where id=(p->>'card_account_id')::uuid and user_id=u and type='Credit' and currency='SAR' and id<>c.account_id;
 if not found or coalesce(card.platform_details->>'cardLast4','')!~'^[0-9]{4}$' or coalesce(b.note,'')!~('(^|[[:space:]])sms:card='||(card.platform_details->>'cardLast4')||'([[:space:]]|$)') then raise exception 'Exact original credit-card SMS suffix differs';end if;
 select * into cc from public.recovered_card_export_commits where account_id=card.id and user_id=u;
 if not found or card.balance<>0 then raise exception 'Independent current canonical card source required';end if;
 select * into rv from public.recovered_card_export_reviews where id=cc.review_id and user_id=u and account_id=card.id;
 if not found or rv.plan->>'issuer_sha256' is distinct from p->>'card_document_sha256' or not exists(select 1 from public.recovered_card_export_confirmations f where f.review_id=rv.id and f.digest=rv.digest and f.reviewer_actor not in(u,rv.intake_actor)) then raise exception 'Independently reviewed original card document differs';end if;
 select * into m from public.recovered_card_export_members where review_id=cc.review_id and user_id=u and document_sha256=p->>'card_document_sha256' and source_ordinal=(p->>'card_ordinal')::int and source_hash=p->>'card_source_hash' and transaction_id=(p->>'card_transaction_id')::uuid;
 if not found or m.source_row->>'kind' is distinct from 'merchant_credit' or (m.source_row->>'amount_minor')::numeric<>b.amount*100 or lower(trim(m.source_row->>'merchant')) is distinct from lower(trim(b.description)) or abs((m.source_row->>'posted')::date-b.date)>2 or (select count(*) from public.recovered_card_export_members x where x.review_id=cc.review_id and x.source_row->>'kind'='merchant_credit' and (x.source_row->>'amount_minor')::numeric=b.amount*100 and lower(trim(x.source_row->>'merchant'))=lower(trim(b.description)))<>1 then raise exception 'Exact unique independently reviewed card merchant-credit occurrence differs';end if;
 select * into t from public.transactions where id=m.transaction_id and user_id=u and "accountId"=card.id and status='Approved' and type='income' and amount=b.amount;
 if not found or to_jsonb(t) is distinct from m.applied_book or coalesce(t."transferGroupId",t.transfer_group_id) is not null or t.category is distinct from 'Source movement (classification held)' then raise exception 'Active exact card credit already posted once is required';end if;
 -- Original raw bank category is retained only in the existing immutable
 -- standalone disposition; no guessed refund bill/category is introduced.
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_recovered_standalone_origin_hold(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;


-- 080 recovered_provider_cash_activity_review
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


-- 081 recovered_provider_cash_activity_reports
-- TEST ONLY. Source-exclusive report from already independently reviewed monthly cash evidence.
-- No raw financial sums, posting, capital claim or aggregate ROI.
create function public.read_my_provider_cash_activity_reports() returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare reviewed jsonb;v jsonb;m int;r jsonb;amt numeric;running numeric;opening numeric;local_div numeric;local_buy numeric;local_transfer numeric;fund_reinvest numeric;local_count int;fund_count int;local_net numeric;annual_div numeric;annual_buy numeric;annual_transfer numeric;annual_reinvest numeric;annual_net numeric;monthly jsonb;outrows jsonb:='[]';observed date;year_i int;row_count int;
begin
 reviewed:=public.read_my_provider_cash_activity_reviews();
 for v in select value from jsonb_array_elements(reviewed) loop
  if v->>'status' is distinct from 'reviewed_monthly_cash_scope_owner_attested' then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',v->>'review_id','status','source_report_stale','financial_posting',false));continue;end if;
  if v->>'financial_posting' is distinct from 'false' or v->>'global_aggregation_authority' is distinct from 'false' or v->>'annual_roi_available' is distinct from 'false' or v->>'opening_cash_independently_verified' is distinct from 'false' or v->>'owner_attested_cash_scope_complete' is distinct from 'true' or v->>'separate_fund_credit_line_proven' is distinct from 'false' or jsonb_typeof(v->'rows') is distinct from 'array' then raise exception 'Verified source-only report boundary required';end if;
  observed:=(v->>'observed_date')::date;year_i:=(v->>'year')::int;running:=(v->>'local_opening_cash_derived_minor')::numeric;annual_div:=0;annual_buy:=0;annual_transfer:=0;annual_reinvest:=0;annual_net:=0;row_count:=0;monthly:='[]';
  if observed is null or year_i is null or extract(year from observed)<>year_i then raise exception 'Report cutoff required';end if;
  for m in 1..extract(month from observed)::int loop
   opening:=running;local_div:=0;local_buy:=0;local_transfer:=0;fund_reinvest:=0;local_count:=0;fund_count:=0;
   for r in select value from jsonb_array_elements(v->'rows') where extract(month from (value->>'cash_date')::date)=m loop
    if r->>'financial_posting' is distinct from 'false' or coalesce(r->>'signed_minor','')!~'^-?[0-9]+$' or (r->>'cash_date')::date>observed or extract(year from (r->>'cash_date')::date)<>year_i then raise exception 'Source-only exact native cash row required';end if;
    amt:=(r->>'signed_minor')::numeric;row_count:=row_count+1;
    if r->>'scope'='local_brokerage' then
      local_count:=local_count+1;
      if r->>'kind'='dividend' and amt>0 then local_div:=local_div+amt;
      elsif r->>'kind'='purchase' and amt<0 then local_buy:=local_buy-amt;
      elsif r->>'kind'='internal_source_deposit' and amt>0 then local_transfer:=local_transfer+amt;
      else raise exception 'Local source class and sign mismatch';end if;
    elsif r->>'scope'='asset_management' and r->>'kind'='reinvested_purchase' and amt<0 then fund_count:=fund_count+1;fund_reinvest:=fund_reinvest-amt;
    else raise exception 'Unsupported source report cash scope';end if;
   end loop;
   local_net:=local_div-local_buy+local_transfer;running:=running+local_net;annual_div:=annual_div+local_div;annual_buy:=annual_buy+local_buy;annual_transfer:=annual_transfer+local_transfer;annual_reinvest:=annual_reinvest+fund_reinvest;annual_net:=annual_net+local_net;
   monthly:=monthly||jsonb_build_array(jsonb_build_object('month',m,'local_source_row_count',local_count,'fund_reinvestment_source_row_count',fund_count,'local_dividend_minor',local_div::text,'local_purchase_debit_minor',local_buy::text,'local_internal_source_credit_minor',local_transfer::text,'local_net_minor',local_net::text,'local_opening_derived_minor',opening::text,'local_closing_derived_minor',running::text,'fund_reinvestment_purchase_minor',fund_reinvest::text,'fund_distribution_credit_posting_date_known',false,'fund_external_capital_from_reinvestment_minor','0','opening_closing_independently_printed',false));
  end loop;
  if row_count<>jsonb_array_length(v->'rows') or annual_div<>(v->>'local_dividend_minor')::numeric or annual_buy<>(v->>'local_purchase_minor')::numeric or annual_transfer<>(v->>'local_internal_source_deposit_minor')::numeric or annual_reinvest<>(v->>'fund_reinvested_minor')::numeric or annual_net<>(v->>'local_source_net_minor')::numeric or running<>(v->>'local_cash_minor')::numeric then raise exception 'Source-exclusive monthly and annual totals disagree';end if;
  outrows:=outrows||jsonb_build_array(jsonb_build_object('status','source_exclusive_cash_activity_report','review_id',v->>'review_id','year',year_i,'observed_date',observed::text,'currency','SAR','source_occurrence_count',row_count,'local_dividend_minor',annual_div::text,'local_purchase_debit_minor',annual_buy::text,'local_internal_source_credit_minor',annual_transfer::text,'local_net_minor',annual_net::text,'local_opening_derived_minor',v->>'local_opening_cash_derived_minor','local_current_source_cash_minor',running::text,'fund_reinvestment_purchase_minor',annual_reinvest::text,'fund_distribution_economics_owner_attested_minor',annual_reinvest::text,'combined_source_distribution_economics_minor',(annual_div+annual_reinvest)::text,'combined_distribution_credit_dating_proven',false,'fund_external_capital_from_reinvestment_minor','0','source_exclusive',true,'legacy_book_rows_counted_in_projection',false,'conditional_opening',true,'independent_opening_statement',false,'fund_separate_credit_posting_proven',false,'annual_roi_available',false,'global_aggregation_authority',false,'financial_posting',false,'months',monthly));
 end loop;return outrows;
end$$;
revoke all on function public.read_my_provider_cash_activity_reports() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_provider_cash_activity_reports() to authenticated;


-- 082 recovered_provider_fund_inactivity_review
-- TEST ONLY: original provider detail screenshots + exact scoped owner messages
-- + confirmed native provider current observation. No raw financial posting.
create table public.recovered_provider_fund_inactivity_reviews(id uuid primary key,user_id uuid not null references auth.users(id),custodian uuid not null,manifest jsonb not null,digest text not null,result jsonb not null,created_at timestamptz not null default clock_timestamp(),unique(user_id,digest));
create table public.recovered_provider_fund_inactivity_confirmations(id uuid primary key references public.recovered_provider_fund_inactivity_reviews(id),reviewer uuid not null,digest text not null,created_at timestamptz not null default clock_timestamp());
do $$declare t text;begin foreach t in array array['recovered_provider_fund_inactivity_reviews','recovered_provider_fund_inactivity_confirmations'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_fund_inactivity before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);end loop;end$$;
create function public.rpfi_verify_bytes(m jsonb,b bytea[]) returns void language plpgsql immutable set search_path='' as $$declare d jsonb;i int:=0;seen text[]:='{}';s text;k text;j jsonb;att jsonb;begin
 if jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents') not between 4 and 200 or cardinality(b) is distinct from jsonb_array_length(m->'documents') then raise exception 'Exact original fund detail and owner attestation bytes required';end if;
 for d in select value from jsonb_array_elements(m->'documents') loop
  i:=i+1;s:=d->>'sha256';k:=d->>'kind';
  if coalesce(s,'')!~'^[0-9a-f]{64}$' or s=any(seen) or octet_length(b[i]) is distinct from (d->>'size_bytes')::int or encode(sha256(b[i]),'hex') is distinct from s then raise exception 'Original source bytes mismatch';end if;seen:=array_append(seen,s);
  if k in('fund_current','fund_history') then if coalesce(d->>'library_ref','')='' or (substring(b[i] from 1 for 8) is distinct from decode('89504e470d0a1a0a','hex') and substring(b[i] from 1 for 3) is distinct from decode('ffd8ff','hex')) then raise exception 'Distinct original fund source screenshot required';end if;
  elsif k in('owner_no_trades','owner_no_distributions') then
   j:=convert_from(b[i],'UTF8')::jsonb;att:=m->'attestations'->k;
   if att is null or j is distinct from att->'original' or att->>'document_sha' is distinct from s or coalesce(j->>'message_id','')='' or coalesce(j->>'question_id','')='' or coalesce(j->>'owner_actor','')='' or coalesce(j->>'text','')='' or coalesce(j->>'question_text','')='' or coalesce(j->>'sent_at','')='' then raise exception 'Exact owner-attested message and scoped source question required';end if;
  else raise exception 'Unsupported fund inactivity source type';end if;
 end loop;
 if (select count(*) from jsonb_array_elements(m->'documents') where value->>'kind'='owner_no_trades')<>1 or (select count(*) from jsonb_array_elements(m->'documents') where value->>'kind'='owner_no_distributions')<>1 then raise exception 'Separate scoped owner trade and distribution attestations required';end if;
end$$;
create function public.rpfi_project(u uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare o public.recovered_provider_native_observations%rowtype;src jsonb;p jsonb;r jsonb;pos jsonb;mapv jsonb;yr int;cut date;year_start date;symbol text;seen text[]:='{}';docs text[]:='{}';s text;qty numeric;cost numeric;mark numeric;display_qty numeric;display_cost numeric;display_mark numeric;history date;history_amt numeric;history_price numeric;raw jsonb;rows jsonb:='[]';trades_att jsonb;dist_att jsonb;
begin
 if u is null or m->>'scope' is distinct from 'owner_attested_no_fund_purchases_sales_distributions' or jsonb_typeof(m->'funds') is distinct from 'array' or jsonb_array_length(m->'funds') not between 1 and 80 or coalesce(m->>'year','')!~'^20[0-9]{2}$' then raise exception 'Explicit reviewed annual fund inactivity scope required';end if;
 yr:=(m->>'year')::int;year_start:=make_date(yr,1,1);
 select * into o from public.recovered_provider_native_observations s where s.id=(m->>'current_observation_id')::uuid and s.user_id=u and s.source_type='asset_management' and exists(select 1 from public.recovered_provider_native_confirmations c where c.observation_id=s.id and c.digest=s.digest and c.reviewer_actor not in(u,s.intake_actor));
 if not found then raise exception 'Confirmed native current fund observation required';end if;src:=public.rpn_project(u,o.manifest,o.payload);if src is distinct from o.result or src->>'financial_posting'<>'false' then raise exception 'Native book source changed';end if;cut:=timezone('Asia/Riyadh',(src->>'as_of')::timestamptz)::date;if extract(year from cut)<>yr then raise exception 'Dated annual current source cutoff differs';end if;
 trades_att:=m->'attestations'->'owner_no_trades';dist_att:=m->'attestations'->'owner_no_distributions';
 if trades_att->'no_purchases' is distinct from 'true'::jsonb or trades_att->'no_sales' is distinct from 'true'::jsonb or dist_att->'no_distributions' is distinct from 'true'::jsonb or trades_att->'year' is distinct from m->'year' or dist_att->'year' is distinct from m->'year' or trades_att->'original'->>'owner_actor' is distinct from dist_att->'original'->>'owner_actor' or trades_att->'original'->>'message_id'=dist_att->'original'->>'message_id' or timezone('Asia/Riyadh',(trades_att->'original'->>'sent_at')::timestamptz)::date<>cut or timezone('Asia/Riyadh',(dist_att->'original'->>'sent_at')::timestamptz)::date<>cut or trades_att->'funds' is distinct from dist_att->'funds' then raise exception 'Owner scope/date and separate no-trade/distribution attestations differ';end if;
 for r in select value from jsonb_array_elements(m->'funds') loop
  symbol:=r->>'symbol';if coalesce(symbol,'')='' or symbol=any(seen) or not trades_att->'funds' @>jsonb_build_array(symbol) then raise exception 'Distinct owner-attested source fund required';end if;seen:=array_append(seen,symbol);
  for s in select unnest(array[r->>'current_doc_sha',r->>'history_doc_sha']) loop if s is null or s=any(docs) then raise exception 'Distinct original provider fund detail evidence required';end if;docs:=array_append(docs,s);end loop;
  if not exists(select 1 from jsonb_array_elements(m->'documents') z where z->>'sha256'=r->>'current_doc_sha' and z->>'kind'='fund_current') or not exists(select 1 from jsonb_array_elements(m->'documents') z where z->>'sha256'=r->>'history_doc_sha' and z->>'kind'='fund_history') then raise exception 'Fund original screenshot identity missing';end if;
  select value into pos from jsonb_array_elements(src->'positions') where value->>'source_key'=symbol;select value into mapv from jsonb_array_elements(o.manifest->'book_map') where value->>'source_key'=symbol;
  if pos is null or mapv is null or pos->>'native_currency'<>'SAR' then raise exception 'Exact source current fund/currency required';end if;
  qty:=public.rpn_amount(pos,'source_quantity');cost:=public.rpn_amount(pos,'source_reported_cost_value');mark:=public.rpn_amount(pos,'source_market_value');
  display_qty:=public.rpn_amount(r,'displayed_quantity');display_cost:=public.rpn_amount(r,'displayed_cost');display_mark:=public.rpn_amount(r,'displayed_mark');
  if round(qty,4)<>display_qty or cost<>display_cost or round(mark,2)<>display_mark or public.rpn_amount(r,'displayed_average')<>public.rpn_amount(pos,'source_reported_displayed_average_cost') then raise exception 'Provider screenshot and exact current connector source differ';end if;
  history:=(r->>'latest_visible_purchase_date')::date;history_amt:=public.rpn_amount(r,'latest_visible_purchase_amount');history_price:=public.rpn_amount(r,'latest_visible_purchase_display_price');
  if history is null or history>=year_start or history_amt<=0 or history_price<=0 then raise exception 'Latest visible pre-period purchase source required; no fabricated opening';end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'legacy_type',t.type,'legacy_date',t.date,'legacy_quantity',t.quantity::text,'legacy_price',t.price::text,'legacy_amount',t.total::text,'legacy_currency',t.currency,'portfolio_linked',t.portfolio_id is not null,'status','legacy_book_movement_contradicts_owner_attested_no_activity_excluded_from_source_totals') order by t.date,t.id),'[]') into raw from public.investment_transactions t where t.user_id=u and t.account_id=(o.manifest->>'book_account_id')::uuid and (t.portfolio_id=(o.manifest->>'book_portfolio_id')::uuid or t.portfolio_id is null) and t.symbol=mapv->>'book_symbol' and t.type in('buy','sell','dividend') and t.date::date between year_start and cut;
  rows:=rows||jsonb_build_array(jsonb_build_object('symbol',symbol,'label',pos->>'label','currency','SAR','source_current_units',trim_scale(qty)::text,'source_current_reported_cost',trim_scale(cost)::text,'source_current_mark',trim_scale(mark)::text,'source_reported_unrealized',pos->>'source_reported_unrealized','computed_market_less_reported_cost',pos->>'computed_market_less_source_cost','screenshot_displayed_units',trim_scale(display_qty)::text,'screenshot_displayed_mark',trim_scale(display_mark)::text,'latest_visible_purchase_date',history::text,'latest_visible_purchase_amount',trim_scale(history_amt)::text,'latest_visible_purchase_display_price',trim_scale(history_price)::text,'owner_attested_purchase_count',0,'owner_attested_sale_count',0,'owner_attested_distribution_count',0,'source_purchase_amount','0','source_sale_amount','0','source_distribution_amount','0','conditional_derived_opening_units',trim_scale(qty)::text,'conditional_derived_opening_reported_cost',trim_scale(cost)::text,'assumes_no_other_noncash_unit_or_basis_changes',true,'opening_independently_printed',false,'opening_market_value',null,'other_transfer_nontrade_basis_events_verified',false,'annual_roi_available',false,'legacy_audit_rows',raw,'legacy_rows_counted_in_source_totals',false));
 end loop;
 if jsonb_array_length(trades_att->'funds')<>cardinality(seen) or (select count(*) from jsonb_array_elements(m->'documents') z where z->>'kind' in('fund_current','fund_history'))<>cardinality(docs) then raise exception 'Complete exact owner-attested fund/source scope required';end if;
 return jsonb_build_object('status','reviewed_owner_attested_fund_inactivity','year',yr,'observed_date',cut,'provider_fetch_as_of',src->>'as_of','provider_observation_id',o.id,'rows',rows,'owner_attested_purchases_sales_distributions_zero',true,'source_exclusive',true,'other_nontrade_event_scope_complete',false,'independent_opening_market_value_available',false,'annual_roi_available',false,'global_aggregation_authority',false,'financial_posting',false);
end$$;
create function public.retain_provider_fund_inactivity(p_id uuid,p_owner uuid,p_manifest jsonb,p_bytes bytea[]) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();dg text;v jsonb;begin
 if current_setting('role',true)<>'finova_source_custodian' or actor is null or actor=p_owner then raise exception 'Independent source custodian required';end if;perform public.rpfi_verify_bytes(p_manifest,p_bytes);v:=public.rpfi_project(p_owner,p_manifest);dg:=encode(sha256(convert_to(p_manifest::text,'UTF8')),'hex');insert into public.recovered_provider_fund_inactivity_reviews(id,user_id,custodian,manifest,digest,result)values(p_id,p_owner,actor,p_manifest,dg,v);return dg;
end$$;
create function public.confirm_provider_fund_inactivity(p_id uuid,p_digest text,p_bytes bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.recovered_provider_fund_inactivity_reviews%rowtype;v jsonb;begin
 select * into r from public.recovered_provider_fund_inactivity_reviews where id=p_id;if not found or current_setting('role',true)<>'finova_source_reviewer' or actor is null or actor in(r.user_id,r.custodian) or p_digest is distinct from r.digest then raise exception 'Distinct independent original source reviewer required';end if;
 perform public.rpfi_verify_bytes(r.manifest,p_bytes);v:=public.rpfi_project(r.user_id,r.manifest);if v is distinct from r.result then raise exception 'Source inactivity review stale';end if;insert into public.recovered_provider_fund_inactivity_confirmations values(p_id,actor,p_digest,clock_timestamp());return v;
end$$;
create function public.read_my_provider_fund_inactivity_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;v jsonb;out jsonb:='[]';begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved owner admin required';end if;
 for r in select distinct on((x.result->>'year')) x.* from public.recovered_provider_fund_inactivity_reviews x join public.recovered_provider_fund_inactivity_confirmations c on c.id=x.id and c.digest=x.digest and c.reviewer not in(x.user_id,x.custodian) where x.user_id=u order by x.result->>'year',x.result->>'provider_fetch_as_of' desc,x.created_at desc loop
  begin v:=public.rpfi_project(u,r.manifest);if v is distinct from r.result then raise exception 'Source inactivity review stale';end if;out:=out||jsonb_build_array(v||jsonb_build_object('review_id',r.id));exception when others then out:=out||jsonb_build_array(jsonb_build_object('review_id',r.id,'status','source_inactivity_review_stale','financial_posting',false));end;
 end loop;return out;
end$$;
revoke all on function public.rpfi_verify_bytes(jsonb,bytea[]),public.rpfi_project(uuid,jsonb),public.retain_provider_fund_inactivity(uuid,uuid,jsonb,bytea[]),public.confirm_provider_fund_inactivity(uuid,text,bytea[]),public.read_my_provider_fund_inactivity_reviews() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_provider_fund_inactivity(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_provider_fund_inactivity(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.read_my_provider_fund_inactivity_reviews() to authenticated;


-- 083 recovered_provider_trade_detail_review
-- TEST ONLY: independently reviewed original order and fund detail screenshots, supplemental to
-- immutable native cash occurrences. No financial posting, invented fill/fee, lot or opening.
create table public.recovered_provider_trade_detail_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,result jsonb not null,digest text not null,created_at timestamptz not null default now(),unique(user_id,digest),check(user_id<>intake_actor));
create table public.recovered_provider_trade_detail_confirmations(
 review_id uuid primary key references public.recovered_provider_trade_detail_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default now());
alter table public.recovered_provider_trade_detail_reviews enable row level security;
alter table public.recovered_provider_trade_detail_confirmations enable row level security;
revoke all on public.recovered_provider_trade_detail_reviews,public.recovered_provider_trade_detail_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_provider_trade_detail_review before update or delete on public.recovered_provider_trade_detail_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_provider_trade_detail_confirmation before update or delete on public.recovered_provider_trade_detail_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.rptdr_verify_bytes(m jsonb,b bytea[]) returns void language plpgsql immutable set search_path='' as $$
declare d jsonb;i int:=0;seen text[]:='{}';s text;
begin
 if jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents') not between 1 and 100 or cardinality(b) is distinct from jsonb_array_length(m->'documents') then raise exception 'Exact supplemental source screenshot bytes required';end if;
 for d in select value from jsonb_array_elements(m->'documents') loop
  i:=i+1;s:=d->>'sha256';if coalesce(s,'')!~'^[0-9a-f]{64}$' or s=any(seen) or coalesce(d->>'library_ref','')='' or coalesce(d->>'kind','') not in('local_order','fund_distribution','fund_purchase') or octet_length(b[i]) is distinct from (d->>'size_bytes')::int or encode(sha256(b[i]),'hex') is distinct from s or (substring(b[i] from 1 for 8) is distinct from decode('89504e470d0a1a0a','hex') and substring(b[i] from 1 for 3) is distinct from decode('ffd8ff','hex')) then raise exception 'Distinct original screenshot bytes required';end if;seen:=array_append(seen,s);
 end loop;
end$$;
revoke all on function public.rptdr_verify_bytes(jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.rptdr_project(u uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare o public.recovered_provider_cash_activity_reviews%rowtype;src jsonb;local_o public.recovered_provider_native_observations%rowtype;fund_o public.recovered_provider_native_observations%rowtype;lc jsonb;fc jsonb;r jsonb;c jsonb;pos jsonb;k text;ds text;ps text;cash_key text;keys text[]:='{}';cash_keys text[]:='{}';symbol text;dt date;cd date;divd date;qty numeric;price numeric;amount numeric;divamount numeric;rate numeric;entitled numeric;notional numeric;residual numeric;year_i int;cut date;local_rows jsonb:='[]';fund_rows jsonb:='[]';active_rows jsonb:='[]';openings jsonb:='[]';orphan_rows jsonb:='[]';local_total numeric:=0;local_notional numeric:=0;local_residual numeric:=0;fund_total numeric:=0;fund_count int:=0;local_count int:=0;active_count int:=0;orphan_exact int:=0;orphan_adjacent int:=0;orphan_none int:=0;orphan_ambiguous int:=0;acct uuid;book_symbol text;found_ids uuid[];candidate_ids uuid[];qty_sum numeric;source_qty numeric;source_cost numeric;
begin
 if u is null or m->>'scope' is distinct from 'supplemental_order_and_distribution_source_review' or jsonb_typeof(m->'rows') is distinct from 'array' or jsonb_array_length(m->'rows') not between 1 and 2000 then raise exception 'Explicit source-only supplemental review scope required';end if;
 select * into o from public.recovered_provider_cash_activity_reviews s where s.id=(m->>'cash_review_id')::uuid and s.user_id=u and exists(select 1 from public.recovered_provider_cash_activity_confirmations q where q.review_id=s.id and q.digest=s.digest and q.reviewer_actor<>s.intake_actor and q.reviewer_actor<>u);
 if not found then raise exception 'Verified monthly cash review required';end if;src:=public.rpcar_project(u,o.manifest);if src is distinct from o.result or src->>'financial_posting'<>'false' then raise exception 'Monthly source review stale';end if;
 year_i:=(src->>'year')::int;cut:=(src->>'observed_date')::date;
 select * into local_o from public.recovered_provider_native_observations where id=(o.manifest->>'local_current_observation_id')::uuid and user_id=u;
 select * into fund_o from public.recovered_provider_native_observations where id=(o.manifest->>'fund_current_observation_id')::uuid and user_id=u;
 lc:=public.rpn_project(u,local_o.manifest,local_o.payload);fc:=public.rpn_project(u,fund_o.manifest,fund_o.payload);if lc is distinct from local_o.result or fc is distinct from fund_o.result then raise exception 'Current provider scope stale';end if;
 acct:=(local_o.manifest->>'book_account_id')::uuid;
 for r in select value from jsonb_array_elements(m->'rows') loop
  symbol:=r->>'symbol';k:=r->>'kind';cash_key:=r->>'cash_occurrence';dt:=(r->>'order_or_purchase_date')::date;
  if coalesce(symbol,'')='' or dt is null or extract(year from dt)<>year_i or dt>cut then raise exception 'Original order/detail date and symbol required';end if;
  ps:=r->>'purchase_or_order_doc_sha';if not exists(select 1 from jsonb_array_elements(m->'documents') z where z->>'sha256'=ps and z->>'kind'=case when k in('local_executed','local_active') then 'local_order' else 'fund_purchase' end) or coalesce(r->>'purchase_or_order_ordinal','')!~'^[1-9][0-9]*$' or (ps||':'||(r->>'purchase_or_order_ordinal'))=any(keys) then raise exception 'Distinct reviewed physical order/detail source required';end if;keys:=array_append(keys,ps||':'||(r->>'purchase_or_order_ordinal'));
  if k='local_active' then
   qty:=public.rpn_amount(r,'displayed_quantity');price:=public.rpn_amount(r,'displayed_limit_price_minor');if cash_key is not null or qty<=0 or qty<>trunc(qty) or price<=0 or price<>trunc(price) then raise exception 'Active order must not claim cash or trade execution';end if;
   active_count:=active_count+1;active_rows:=active_rows||jsonb_build_array(jsonb_build_object('symbol',symbol,'displayed_order_date',dt::text,'displayed_quantity',qty::text,'displayed_limit_price_minor',price::text,'cash_claimed',false,'executed',false,'reservation_link_proven',false));continue;
  end if;
  if cash_key is null or cash_key=any(cash_keys) then raise exception 'Each supplemental source cash occurrence may be linked once';end if;cash_keys:=array_append(cash_keys,cash_key);
  select value into c from jsonb_array_elements(src->'rows') where value->>'source_occurrence'=cash_key;if c is null or c->>'symbol'<>symbol or (c->>'signed_minor')::numeric>=0 then raise exception 'Source cash debit identity mismatch';end if;
  cd:=(c->>'cash_date')::date;amount:=-(c->>'signed_minor')::numeric;if cd<dt or cd-dt>7 then raise exception 'Order/detail vs cash-date source linkage out of bounded interval';end if;
  if k='local_executed' then
   if c->>'scope'<>'local_brokerage' or c->>'kind'<>'purchase' then raise exception 'Local order may only link actual purchase cash source';end if;
   qty:=public.rpn_amount(r,'displayed_quantity');price:=public.rpn_amount(r,'displayed_limit_price_minor');if qty<=0 or qty<>trunc(qty) or price<=0 or price<>trunc(price) then raise exception 'Exact displayed executed order quantity and limit price required';end if;
   notional:=qty*price;residual:=amount-notional;local_count:=local_count+1;local_total:=local_total+amount;local_notional:=local_notional+notional;local_residual:=local_residual+residual;
   local_rows:=local_rows||jsonb_build_array(jsonb_build_object('symbol',symbol,'source_cash_occurrence',cash_key,'displayed_order_date',dt::text,'source_cash_date',cd::text,'source_cash_display_time',c->>'display_time','executed',true,'displayed_quantity',qty::text,'displayed_limit_price_minor',price::text,'displayed_order_notional_minor',notional::text,'cash_debit_minor',amount::text,'unitemized_difference_minor',residual::text,'fill_price_verified',false,'fee_verified',false,'execution_timestamp_verified',false,'settlement_date_verified',false));
  elsif k='fund_reinvest_detail' then
   if c->>'scope'<>'asset_management' or c->>'kind'<>'reinvested_purchase' then raise exception 'Fund details may only link reviewed reinvestment cash source';end if;
   ds:=r->>'distribution_doc_sha';if not exists(select 1 from jsonb_array_elements(m->'documents') z where z->>'sha256'=ds and z->>'kind'='fund_distribution') or coalesce(r->>'distribution_ordinal','')!~'^[1-9][0-9]*$' or (ds||':'||(r->>'distribution_ordinal'))=any(keys) then raise exception 'Distinct reviewed physical distribution source required';end if;keys:=array_append(keys,ds||':'||(r->>'distribution_ordinal'));
   divd:=(r->>'distribution_date')::date;entitled:=public.rpn_amount(r,'displayed_entitled_units');rate:=public.rpn_amount(r,'displayed_rate_sar');price:=public.rpn_amount(r,'purchase_display_price_sar');divamount:=public.rpn_amount(r,'distribution_amount_minor');
   if divd is null or extract(year from divd)<>year_i or divd>dt or extract(month from divd)<>extract(month from dt) or entitled<=0 or rate<=0 or price<=0 or divamount<>amount or public.rpn_amount(r,'purchase_amount_minor')<>amount then raise exception 'Independent distribution amount and purchase cash debit must agree; entitlement is not purchased quantity';end if;
   fund_count:=fund_count+1;fund_total:=fund_total+amount;
   fund_rows:=fund_rows||jsonb_build_array(jsonb_build_object('symbol',symbol,'source_cash_occurrence',cash_key,'distribution_source_date',divd::text,'displayed_entitled_units',entitled::text,'displayed_rate_sar',rate::text,'distribution_amount_minor',divamount::text,'purchase_detail_date',dt::text,'purchase_display_price_sar',price::text,'cash_date',cd::text,'cash_display_time',c->>'display_time','purchase_amount_minor',amount::text,'actual_acquired_units',null,'fee_verified',false,'separate_cash_credit_date',null,'external_capital_minor','0'));
  else raise exception 'Unknown supplemental detail type';end if;
 end loop;
 if local_count<>(src->>'local_purchase_count')::int or fund_count<>(src->>'fund_source_purchase_count')::int or local_total<>(src->>'local_purchase_minor')::numeric or fund_total<>(src->>'fund_reinvested_minor')::numeric then raise exception 'Complete reviewed source purchase scope required';end if;
 for symbol,qty_sum in select x->>'symbol',sum((x->>'displayed_quantity')::numeric) from jsonb_array_elements(local_rows) x group by x->>'symbol' loop
   select value into pos from jsonb_array_elements(lc->'positions') where value->>'source_key'=symbol;
   if pos is null then raise exception 'Current holding source required for conditional quantity bridge';end if;source_qty:=public.rpn_amount(pos,'source_quantity');if source_qty<qty_sum then raise exception 'Conditional quantity bridge cannot imply negative opening';end if;
   openings:=openings||jsonb_build_array(jsonb_build_object('symbol',symbol,'current_source_quantity',source_qty::text,'executed_displayed_purchase_quantity',qty_sum::text,'conditional_derived_opening_quantity',(source_qty-qty_sum)::text,'legacy_book_quantity',pos->>'book_quantity','opening_qty_independently_verified',false,'assumes_no_other_noncash_quantity_changes',true));
 end loop;
 -- Orphaned account-level raw candidates are audit context only; never additional source income or automatic reparent.
 for c in select value from jsonb_array_elements(src->'rows') where value->>'scope'='local_brokerage' and value->>'kind'='dividend' and value->>'book_state'='source_cash_only_not_posted' loop
  cd:=(c->>'cash_date')::date;symbol:=c->>'symbol';amount:=(c->>'signed_minor')::numeric;select x->>'book_symbol' into book_symbol from jsonb_array_elements(local_o.manifest->'book_map') x where x->>'source_key'=symbol;
  select coalesce(array_agg(t.id order by t.id),'{}') into found_ids from public.investment_transactions t where t.user_id=u and t.account_id=acct and t.portfolio_id is null and t.type='dividend' and t.symbol=book_symbol and t.currency='SAR' and t.date=cd::text and t.total=amount/100;
  select coalesce(array_agg(t.id order by t.id),'{}') into candidate_ids from public.investment_transactions t where t.user_id=u and t.account_id=acct and t.portfolio_id is null and t.type='dividend' and t.symbol=book_symbol and t.currency='SAR' and t.date in ((cd-1)::text,(cd+1)::text) and t.total=amount/100;
  if cardinality(found_ids)=1 then k:='exact_unlinked_account_row';orphan_exact:=orphan_exact+1;
  elsif cardinality(found_ids)>1 or cardinality(candidate_ids)>1 then k:='ambiguous_unlinked_candidates';orphan_ambiguous:=orphan_ambiguous+1;
  elsif cardinality(candidate_ids)=1 then k:='adjacent_date_candidate_only';orphan_adjacent:=orphan_adjacent+1;
  else k:='no_exact_or_adjacent_unlinked_candidate';orphan_none:=orphan_none+1;end if;
  orphan_rows:=orphan_rows||jsonb_build_array(jsonb_build_object('symbol',symbol,'source_cash_date',cd::text,'source_dividend_minor',amount::text,'audit_status',k,'exact_unlinked_ids',found_ids,'adjacent_date_candidate_ids',candidate_ids,'financial_posting',false));
 end loop;
 -- Fund source aggregate basis is not lot history; subtraction is only a conditional arithmetic view.
 select value into pos from jsonb_array_elements(fc->'positions') where value->>'source_key'=(fund_rows->0->>'symbol');
 source_cost:=case when pos is not null and not exists(select 1 from jsonb_array_elements(fund_rows) x where x->>'symbol' is distinct from fund_rows->0->>'symbol') then public.rpn_amount(pos,'source_reported_cost_value')*100 else null end;
 return jsonb_build_object('status','reviewed_provider_trade_and_distribution_details','year',year_i,'observed_date',cut::text,'local_executed_count',local_count,'active_unexecuted_count',active_count,'local_displayed_notional_minor',local_notional::text,'local_cash_debit_minor',local_total::text,'local_unitemized_difference_minor',local_residual::text,'fund_distribution_count',fund_count,'fund_distribution_minor',fund_total::text,'fund_purchase_minor',fund_total::text,'fund_external_capital_minor','0','fund_conditional_derived_opening_cost_minor',case when source_cost>=fund_total and source_cost=trunc(source_cost) then trunc(source_cost-fund_total)::text else null end,'fund_opening_basis_independently_verified',false,'fund_opening_basis_assumes_no_other_basis_adjustment',true,'orphan_exact_count',orphan_exact,'orphan_adjacent_candidate_count',orphan_adjacent,'orphan_none_count',orphan_none,'orphan_ambiguous_count',orphan_ambiguous,'local_orders',local_rows,'active_orders',active_rows,'fund_details',fund_rows,'local_conditional_quantity_bridges',openings,'orphan_dividend_audit',orphan_rows,'cost_lot_basis_complete',false,'annual_roi_available',false,'global_aggregation_authority',false,'financial_posting',false);
end$$;
revoke all on function public.rptdr_project(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_provider_trade_detail_review(p_id uuid,p_owner uuid,m jsonb,b bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();r jsonb;dg text;old public.recovered_provider_trade_detail_reviews%rowtype;
begin
 if a is null or a=p_owner then raise exception 'Independent source custodian required';end if;perform public.rptdr_verify_bytes(m,b);r:=public.rptdr_project(p_owner,m);dg:=encode(sha256(convert_to(m::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||'trade_detail',821025));select * into old from public.recovered_provider_trade_detail_reviews where id=p_id or (user_id=p_owner and digest=dg);
 if found then if old.id=p_id and old.user_id=p_owner and old.intake_actor=a and old.result=r and old.digest=dg then return jsonb_build_object('status','already_retained','digest',dg);end if;raise exception 'Conflicting supplemental source identity';end if;
 insert into public.recovered_provider_trade_detail_reviews(id,user_id,intake_actor,manifest,result,digest) values(p_id,p_owner,a,m,r,dg);return jsonb_build_object('status','retained','digest',dg);
end$$;
revoke all on function public.retain_provider_trade_detail_review(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.retain_provider_trade_detail_review(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.confirm_provider_trade_detail_review(p_id uuid,p_digest text,b bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();o public.recovered_provider_trade_detail_reviews%rowtype;r jsonb;c public.recovered_provider_trade_detail_confirmations%rowtype;
begin
 select * into o from public.recovered_provider_trade_detail_reviews where id=p_id for update;if not found or a is null or a in(o.user_id,o.intake_actor) or p_digest is distinct from o.digest or encode(sha256(convert_to(o.manifest::text,'UTF8')),'hex')<>o.digest then raise exception 'Independent exact reviewer required';end if;
 perform public.rptdr_verify_bytes(o.manifest,b);r:=public.rptdr_project(o.user_id,o.manifest);if r is distinct from o.result then raise exception 'Source or book audit preimage changed';end if;
 select * into c from public.recovered_provider_trade_detail_confirmations where review_id=p_id;if found and (c.reviewer_actor<>a or c.digest<>p_digest) then raise exception 'Conflicting review';end if;if not found then insert into public.recovered_provider_trade_detail_confirmations(review_id,reviewer_actor,digest) values(p_id,a,p_digest);end if;return r;
end$$;
revoke all on function public.confirm_provider_trade_detail_review(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.confirm_provider_trade_detail_review(uuid,text,bytea[]) to finova_source_reviewer;
create function public.read_my_provider_trade_detail_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o public.recovered_provider_trade_detail_reviews%rowtype;r jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved owner admin required';end if;
 for o in select distinct on(s.manifest->>'cash_review_id') s.* from public.recovered_provider_trade_detail_reviews s join public.recovered_provider_trade_detail_confirmations c on c.review_id=s.id and c.digest=s.digest and c.reviewer_actor<>s.intake_actor and c.reviewer_actor<>s.user_id where s.user_id=u order by s.manifest->>'cash_review_id',s.created_at desc loop
   begin r:=public.rptdr_project(u,o.manifest);if r is distinct from o.result then raise exception 'Source review stale';end if;outrows:=outrows||jsonb_build_array(r||jsonb_build_object('review_id',o.id));exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',o.id,'status','source_detail_review_stale','financial_posting',false));end;
 end loop;return outrows;
end$$;
revoke all on function public.read_my_provider_trade_detail_reviews() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.read_my_provider_trade_detail_reviews() to authenticated;


-- 084 recovered_quarterly_broker_ledger
-- TEST ONLY. Native quarterly cash + independently captured app continuation, not lifetime ROI.
create table public.recovered_quarterly_broker_reviews(id uuid primary key,owner_id uuid not null,account_id uuid not null,portfolio_id uuid not null,manifest jsonb not null,raw_before jsonb not null,digest text not null,actor uuid not null,unique(owner_id,account_id),check(owner_id<>actor));
create table public.recovered_quarterly_broker_confirmations(id uuid primary key references public.recovered_quarterly_broker_reviews(id),actor uuid not null,digest text not null);
create table public.recovered_quarterly_broker_commits(id uuid primary key references public.recovered_quarterly_broker_reviews(id),raw_after jsonb not null,result jsonb not null);
do $$declare t text;begin foreach t in array array['recovered_quarterly_broker_reviews','recovered_quarterly_broker_confirmations','recovered_quarterly_broker_commits'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_quarterly_broker before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);end loop;end$$;
create function public.rqb_snapshot(u uuid,a uuid,p uuid) returns jsonb language sql stable security definer set search_path='' as $$select jsonb_build_object('account',(select to_jsonb(x) from public.accounts x where id=a and user_id=u),'portfolio',(select to_jsonb(x) from public.investment_portfolios x where id=p and user_id=u and account_id=a),'holding',coalesce((select jsonb_agg(to_jsonb(x) order by id) from public.holdings x where portfolio_id=p and user_id=u),'[]'), 'investment_rows',coalesce((select jsonb_agg(to_jsonb(x) order by id) from public.investment_transactions x where account_id=a and user_id=u),'[]'),'bank_rows',coalesce((select jsonb_agg(to_jsonb(x) order by id) from public.transactions x where "accountId"=a and user_id=u),'[]'))$$;
revoke all on function public.rqb_snapshot(uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.rqb_validate_bytes(p jsonb,bs bytea[]) returns void language plpgsql immutable set search_path='' as $$declare x jsonb;i int:=0;h text;seen text[]:='{}';begin if jsonb_typeof(p->'docs')<>'array' or cardinality(bs)<>jsonb_array_length(p->'docs') or cardinality(bs)<3 then raise exception 'Complete original source bytes required';end if;for x in select value from jsonb_array_elements(p->'docs') loop i:=i+1;h:=encode(sha256(bs[i]),'hex');if h is distinct from x->>'sha' or h=any(seen) or octet_length(bs[i])<1 then raise exception 'Distinct exact source bytes required';end if;seen:=array_append(seen,h);end loop;end$$;
revoke all on function public.rqb_validate_bytes(jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.rqb_project(m jsonb,b jsonb) returns jsonb language plpgsql stable set search_path='' as $$
declare q jsonb;r jsonb;s jsonb;x jsonb;h jsonb;t jsonb;net bigint:=0;posted bigint:=0;running bigint:=0;n int:=0;last_ordinal int:=0;prior_date date;cutoff date;endd date;ids text[]:='{}';refs text[]:='{}';source_shas text[]:='{}';qty jsonb;sy text;old_qty numeric;cur_qty numeric;cost bigint:=0;mark bigint:=0;pos_count int:=0;book_sum bigint:=0;delta bigint:=0;corrections jsonb:='[]';changes jsonb:='[]';dividend_change jsonb;source_ids text[]:='{}';funds bigint:=0;divs bigint:=0;pending bigint:=0;issued int:=0;rows jsonb:='[]';q4_rows jsonb:='[]';
begin
 if m->>'q4_custody' is distinct from 'owner_supplied_app_cash_history' or jsonb_typeof(b->'account')<>'object' or jsonb_typeof(b->'portfolio')<>'object' or b->'account'->>'type'<>'Investment' or coalesce(b->'account'->>'owner','')<>'' or coalesce(b->'portfolio'->>'owner','')<>'' or b->'portfolio'->>'currency'<>'SAR' or b->'bank_rows'<>'[]'::jsonb then raise exception 'Exact unshared native broker scope required';end if;
 if jsonb_array_length(m->'quarters')<1 or jsonb_array_length(m->'rows')<1 or jsonb_array_length(m->'q4')<1 or jsonb_array_length(m->'positions')<>jsonb_array_length(b->'holding') then raise exception 'Complete quarterly and continuation scope required';end if;
 qty:=m->'opening_positions';if jsonb_typeof(qty)<>'object' then raise exception 'Opening holdings required';end if;
 for q in select value from jsonb_array_elements(m->'quarters') loop
  endd:=(q->>'end')::date;if prior_date is not null and endd<>(prior_date+interval '3 months'+interval '1 day')::date-1 and endd<>(date_trunc('quarter',prior_date+1)+interval '3 months -1 day')::date then raise exception 'Quarter gap';end if;
  if (q->>'start_ordinal')::int<>last_ordinal+1 or (q->>'opening_minor')::bigint<>posted or not exists(select 1 from jsonb_array_elements(m->'docs') d where d->>'sha'=q->>'doc_sha' and d->>'type'='quarter') then raise exception 'Quarter opening/source continuity mismatch';end if;
  for r in select value from jsonb_array_elements(m->'rows') where (value->>'ordinal')::int between (q->>'start_ordinal')::int and (q->>'end_ordinal')::int order by (value->>'ordinal')::int loop
   last_ordinal:=last_ordinal+1;issued:=issued+1; if (r->>'ordinal')::int<>last_ordinal or r->>'doc_sha'<>q->>'doc_sha' or r->>'reference'=any(refs) or r->>'source_hash'=any(source_shas) or (r->>'date')::date>endd or (prior_date is not null and (r->>'date')::date<=prior_date) then raise exception 'Distinct chronological issuer occurrence required';end if;refs:=array_append(refs,r->>'reference');source_shas:=array_append(source_shas,r->>'source_hash');net:=(r->>'amount_minor')::bigint;sy:=r->>'symbol'||'.SR';
   if r->>'kind'='buy' then if net>=0 or (r->>'quantity')::numeric<=0 or (r->>'price')::numeric<=0 or -net<(r->>'quantity')::numeric*(r->>'price')::numeric*100 then raise exception 'Exact source buy gross/net mismatch';end if;qty:=jsonb_set(qty,array[sy],to_jsonb(coalesce((qty->>sy)::numeric,0)+(r->>'quantity')::numeric));
   elsif r->>'kind'='bonus' then if net<>0 or (r->>'quantity')::numeric<=0 then raise exception 'Bonus cannot create cash';end if;qty:=jsonb_set(qty,array[sy],to_jsonb(coalesce((qty->>sy)::numeric,0)+(r->>'quantity')::numeric));
   elsif r->>'kind'='div' then if net<=0 then raise exception 'Dividend sign mismatch';end if;divs:=divs+net;
   elsif r->>'kind'='deposit' then if net<=0 then raise exception 'Funding sign mismatch';end if;funds:=funds+net;
   else raise exception 'Unknown quarterly source event';end if;
   if (r->>'settle')::date<=endd then posted:=posted+net;else pending:=pending+net;end if;rows:=rows||jsonb_build_array(r||jsonb_build_object('running_including_pending_minor',posted+pending));
  end loop;
  if last_ordinal<>(q->>'end_ordinal')::int or posted<>(q->>'posted_minor')::bigint then raise exception 'Exact quarter closing differs';end if;prior_date:=endd;
 end loop;
 cutoff:=(m->>'source_cutoff')::date;if last_ordinal<>jsonb_array_length(m->'rows') or prior_date<>cutoff then raise exception 'Whole issued period missing';end if;
 running:=posted+pending;
 for r in select value from jsonb_array_elements(m->'q4') loop
   sy:=r->>'symbol'||'.SR';net:=(r->>'amount_minor')::bigint;if (r->>'date')::date<=cutoff or r->>'book_id'=any(ids) or not exists(select 1 from jsonb_array_elements(m->'docs') d where d->>'sha'=r->>'doc_sha' and d->>'type'='owner_cash_history') or r->>'source_execution_quantity' is not null or r->>'source_execution_price' is not null then raise exception 'Distinct observed app cash event required';end if;
   select value into t from jsonb_array_elements(b->'investment_rows') where value->>'id'=r->>'book_id';if t is null or t->>'symbol'<>sy or round((t->>'total')::numeric*100)<>abs(net) then raise exception 'Exact app/book cash membership differs';end if;ids:=array_append(ids,r->>'book_id');
   if r->>'source_kind'='buy' then if net>=0 or t->>'type'<>'buy' or t->>'date'<>r->>'date' then raise exception 'App book buy identity differs';end if;qty:=jsonb_set(qty,array[sy],to_jsonb(coalesce((qty->>sy)::numeric,0)+(t->>'quantity')::numeric));
   elsif r->>'source_kind'='div' then if net<=0 or t->>'type'<>'dividend' then raise exception 'App dividend identity differs';end if;divs:=divs+net;if t->>'date'<>r->>'date' then corrections:=corrections||jsonb_build_array(jsonb_build_object('id',t->>'id','old',t,'source',r,'date',r->>'date'));end if;
   else raise exception 'Unknown later app cash event';end if;running:=running+net;if running<>(r->>'running_minor')::bigint then raise exception 'App exact running cash differs';end if;q4_rows:=q4_rows||jsonb_build_array(r||jsonb_build_object('retained_book_quantity',t->>'quantity','retained_book_price',t->>'price','execution_details_source_verified',false));
 end loop;
 if (m->>'cash_history_through')::date<cutoff or exists(select 1 from jsonb_array_elements(m->'q4') z where (z->>'date')::date>(m->>'cash_history_through')::date) then raise exception 'Current source cutoff differs';end if;
 if cardinality(ids)<>(select count(*) from jsonb_array_elements(b->'investment_rows') txv where (txv->>'date')::date>cutoff) or running<>(m->>'cash_minor')::bigint then raise exception 'Full current cash scope or owner anchor differs';end if;
 for r in select value from jsonb_array_elements(m->'positions') loop
  sy:=r->>'symbol';select value into h from jsonb_array_elements(b->'holding') where value->>'id'=r->>'holding_id';if h is null or h->>'symbol'<>sy or sy=any(source_ids) or (qty->>sy)::numeric<>(r->>'quantity')::numeric or (r->>'mark_minor')::bigint-(r->>'cost_minor')::bigint<>(r->>'pnl_minor')::bigint or (r->>'quantity')::numeric*(r->>'price')::numeric*100<>(r->>'mark_minor')::bigint or not exists(select 1 from jsonb_array_elements(m->'docs') d where d->>'sha'=r->>'doc_sha' and d->>'type'='owner_snapshot') then raise exception 'Exact current position and independent holding quantity differs';end if;source_ids:=array_append(source_ids,sy);pos_count:=pos_count+1;cost:=cost+(r->>'cost_minor')::bigint;mark:=mark+(r->>'mark_minor')::bigint;
  if (h->>'quantity')::numeric<>(r->>'quantity')::numeric then old_qty:=(h->>'quantity')::numeric;cur_qty:=(r->>'quantity')::numeric;if cur_qty-old_qty<>coalesce((select sum((z->>'quantity')::numeric) from jsonb_array_elements(m->'rows') z where z->>'kind'='bonus' and z->>'symbol'||'.SR'=sy),0) then raise exception 'Only exact issuer bonus quantity correction permitted';end if;changes:=changes||jsonb_build_array(jsonb_build_object('id',h->>'id','old',h,'new_quantity',cur_qty));end if;
 end loop;
 if cost<>(m->>'cost_minor')::bigint or (m->>'mark_minor')::bigint+running<>(m->>'nav_minor')::bigint or (select count(*) from jsonb_object_keys(qty))<>pos_count or not exists(select 1 from jsonb_array_elements(m->'docs') d where d->>'sha'=m->>'cash_doc' and d->>'type'='owner_snapshot') then raise exception 'Exact independent current cost/market/cash scope differs';end if;
 for x in select value from jsonb_array_elements(m->'corrected_ids') loop
  select value into t from jsonb_array_elements(b->'investment_rows') where value->>'id'=trim(both '"' from x::text);if t is null or t->>'type'<>'buy' then raise exception 'Exact old buy missing';end if;
  select value into r from jsonb_array_elements(m->'rows') where value->>'kind'='buy' and value->>'symbol'||'.SR'=t->>'symbol' and value->>'date'=t->>'date' and (value->>'quantity')::numeric=(t->>'quantity')::numeric;
  if r is null or (select count(*) from jsonb_array_elements(m->'rows') z where z->>'kind'='buy' and z->>'symbol'||'.SR'=t->>'symbol' and z->>'date'=t->>'date' and (z->>'quantity')::numeric=(t->>'quantity')::numeric)<>1 or t->>'id'=any(ids) then raise exception 'Unique issuer execution correction required';end if;ids:=array_append(ids,t->>'id');delta:=delta+round((t->>'total')::numeric*100)+(r->>'amount_minor')::bigint;corrections:=corrections||jsonb_build_array(jsonb_build_object('id',t->>'id','old',t,'source',r,'price',r->>'price','total',(-(r->>'amount_minor')::bigint)::numeric/100));
 end loop;
 book_sum:=round((b->'account'->>'balance')::numeric*100);if running-book_sum<>delta+coalesce((select sum((r0->>'amount_minor')::bigint) from jsonb_array_elements(m->'rows') r0 where r0->>'kind'='deposit' and not exists(select 1 from jsonb_array_elements(b->'investment_rows') t0 where t0->>'type'='deposit' and t0->>'date'=r0->>'date' and round((t0->>'total')::numeric*100)=(r0->>'amount_minor')::bigint)),0) then raise exception 'Current source cache change not entirely explained by exact source history';end if;
 return jsonb_build_object('status','verified_quarterly_broker_effective_cash_ledger','issued_rows',issued,'app_rows',jsonb_array_length(q4_rows),'rows',rows,'app_cash_rows',q4_rows,'posted_minor',posted,'pending_at_cutoff_minor',pending,'cash_minor',running,'prior_book_cash_minor',book_sum,'settlement_correction_minor',delta,'unlinked_source_funding_minor',running-book_sum-delta,'source_funding_minor',funds,'source_dividends_minor',divs,'mark_minor',m->>'mark_minor','component_mark_minor',mark,'component_mark_difference_minor',(m->>'mark_minor')::bigint-mark,'cost_minor',cost,'nav_minor',m->>'nav_minor','buying_power_minor',m->>'buying_power_minor','current_snapshot',m->>'asof','positions',m->'positions','corrections',corrections,'holding_changes',changes,'source_cutoff',cutoff,'cash_history_through',m->>'cash_history_through','lifetime_roi_available',false,'q4_execution_unit_fee_detail_available',false,'source_history_closed',true);
end$$;
revoke all on function public.rqb_project(jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_quarterly_broker(p_id uuid,p_owner uuid,p_account uuid,p_portfolio uuid,p_manifest jsonb,p_bytes bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();b jsonb;r jsonb;d text;o public.recovered_quarterly_broker_reviews%rowtype;begin if a is null or a=p_owner or exists(select 1 from public.account_shares where account_id=p_account) then raise exception 'Independent owner-exclusive source custody required';end if;perform public.rqb_validate_bytes(p_manifest,p_bytes);b:=public.rqb_snapshot(p_owner,p_account,p_portfolio);r:=public.rqb_project(p_manifest,b);d:=encode(sha256(convert_to(jsonb_build_array(p_manifest,b,r)::text,'UTF8')),'hex');select * into o from public.recovered_quarterly_broker_reviews where id=p_id;if found then if o.actor=a and o.digest=d then return d;end if;raise exception 'Conflicting review';end if;insert into public.recovered_quarterly_broker_reviews values(p_id,p_owner,p_account,p_portfolio,p_manifest,b,d,a);return d;end$$;
create function public.confirm_recovered_quarterly_broker(p_id uuid,p_manifest jsonb,p_bytes bytea[],p_digest text) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();o public.recovered_quarterly_broker_reviews%rowtype;b jsonb;r jsonb;begin select * into o from public.recovered_quarterly_broker_reviews where id=p_id; if not found or a is null or a in(o.actor,o.owner_id) or p_manifest is distinct from o.manifest or p_digest is distinct from o.digest then raise exception 'Distinct exact independent review required';end if;perform public.rqb_validate_bytes(p_manifest,p_bytes);b:=public.rqb_snapshot(o.owner_id,o.account_id,o.portfolio_id);if b is distinct from o.raw_before then raise exception 'Source book preimage changed';end if;r:=public.rqb_project(p_manifest,b);if encode(sha256(convert_to(jsonb_build_array(p_manifest,b,r)::text,'UTF8')),'hex')<>p_digest then raise exception 'Review receipt differs';end if;insert into public.recovered_quarterly_broker_confirmations values(p_id,a,p_digest) on conflict(id) do nothing;if not exists(select 1 from public.recovered_quarterly_broker_confirmations where id=p_id and actor=a and digest=p_digest) then raise exception 'Conflicting source confirmation';end if;return p_digest;end$$;
create function public.apply_recovered_quarterly_broker(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();o public.recovered_quarterly_broker_reviews%rowtype;old public.recovered_quarterly_broker_commits%rowtype;r jsonb;b jsonb;after_b jsonb;x jsonb;t jsonb;n int;begin if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Owner admin required';end if;select * into o from public.recovered_quarterly_broker_reviews where id=p_id and owner_id=u for update;if not found or p_digest is distinct from o.digest or not exists(select 1 from public.recovered_quarterly_broker_confirmations where id=p_id and digest=p_digest and actor not in(o.owner_id,o.actor)) or exists(select 1 from public.account_shares where account_id=o.account_id) then raise exception 'Independent exact owner source proof required';end if;
 lock table public.accounts,public.holdings,public.investment_transactions,public.transactions in share row exclusive mode;b:=public.rqb_snapshot(u,o.account_id,o.portfolio_id);select * into old from public.recovered_quarterly_broker_commits where id=p_id;if found then if b is distinct from old.raw_after then raise exception 'Applied broker scope stale';end if;return old.result;end if;
 if b is distinct from o.raw_before then raise exception 'Reviewed preimage changed';end if;r:=public.rqb_project(o.manifest,b);if encode(sha256(convert_to(jsonb_build_array(o.manifest,b,r)::text,'UTF8')),'hex')<>p_digest then raise exception 'Exact digest mismatch';end if;
 for x in select value from jsonb_array_elements(r->'corrections') loop if x?'date' then update public.investment_transactions set date=(x->>'date')::date where id=(x->>'id')::uuid and user_id=u and account_id=o.account_id;else update public.investment_transactions set price=(x->>'price')::numeric,total=(x->>'total')::numeric where id=(x->>'id')::uuid and user_id=u and account_id=o.account_id;end if;get diagnostics n=row_count;if n<>1 then raise exception 'Correction CAS failed';end if;end loop;
 for x in select value from jsonb_array_elements(r->'holding_changes') loop update public.holdings set quantity=(x->>'new_quantity')::numeric where id=(x->>'id')::uuid and portfolio_id=o.portfolio_id and user_id=u;get diagnostics n=row_count;if n<>1 then raise exception 'Bonus cache CAS failed';end if;end loop;
 update public.accounts set balance=(r->>'cash_minor')::numeric/100 where id=o.account_id and user_id=u;get diagnostics n=row_count;if n<>1 then raise exception 'Cash cache CAS failed';end if;
 after_b:=public.rqb_snapshot(u,o.account_id,o.portfolio_id);if after_b->'bank_rows' is distinct from b->'bank_rows' or after_b->'portfolio' is distinct from b->'portfolio' or (after_b->'account')-'balance'-'updated_at' is distinct from (b->'account')-'balance'-'updated_at' or jsonb_array_length(after_b->'holding')<>jsonb_array_length(b->'holding') or jsonb_array_length(after_b->'investment_rows')<>jsonb_array_length(b->'investment_rows') then raise exception 'Unexpected scope drift';end if;
 for t in select value from jsonb_array_elements(b->'investment_rows') loop select value into x from jsonb_array_elements(after_b->'investment_rows') where value->>'id'=t->>'id';if x is null or (not exists(select 1 from jsonb_array_elements(r->'corrections') c where c->>'id'=t->>'id') and x is distinct from t) or (exists(select 1 from jsonb_array_elements(r->'corrections') c where c->>'id'=t->>'id') and x-'date'-'price'-'total'-'updated_at' is distinct from t-'date'-'price'-'total'-'updated_at') then raise exception 'Unexpected raw execution mutation';end if;end loop;
 for t in select value from jsonb_array_elements(b->'holding') loop select value into x from jsonb_array_elements(after_b->'holding') where value->>'id'=t->>'id';if x is null or x-'quantity'-'updated_at' is distinct from t-'quantity'-'updated_at' or (not exists(select 1 from jsonb_array_elements(r->'holding_changes') c where c->>'id'=t->>'id') and x is distinct from t) then raise exception 'Unexpected raw position mutation';end if;end loop;
 r:=r||jsonb_build_object('account_id',o.account_id,'portfolio_id',o.portfolio_id,'raw_audit_preserved',true,'economic_source_ledger_closed',true,'source_funding_origin_held',true,'no_cash_plug',true);insert into public.recovered_quarterly_broker_commits values(p_id,after_b,r);return r;end$$;
create function public.read_my_recovered_quarterly_broker_ledgers() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();o record;r jsonb:='[]';begin if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved and not signup_rejected) then return r;end if;for o in select a.id,a.result,a.raw_after,v.owner_id,v.account_id,v.portfolio_id from public.recovered_quarterly_broker_commits a join public.recovered_quarterly_broker_reviews v on v.id=a.id where v.owner_id=u loop if public.rqb_snapshot(u,o.account_id,o.portfolio_id) is distinct from o.raw_after or exists(select 1 from public.account_shares where account_id=o.account_id) then r:=r||jsonb_build_array(jsonb_build_object('status','stale','account_id',o.account_id));else r:=r||jsonb_build_array(o.result);end if;end loop;return r;end$$;
revoke all on function public.retain_recovered_quarterly_broker(uuid,uuid,uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.retain_recovered_quarterly_broker(uuid,uuid,uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
revoke all on function public.confirm_recovered_quarterly_broker(uuid,jsonb,bytea[],text) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.confirm_recovered_quarterly_broker(uuid,jsonb,bytea[],text) to finova_source_reviewer;
revoke all on function public.apply_recovered_quarterly_broker(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.apply_recovered_quarterly_broker(uuid,text) to authenticated;
revoke all on function public.read_my_recovered_quarterly_broker_ledgers() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.read_my_recovered_quarterly_broker_ledgers() to authenticated;


-- 085 recovered_recurring_bill_alerts
-- TEST ONLY owner-only in-app Alerts. Stable source IDs, server acknowledgment;
-- no push delivery, schedule creation, or financial posting.
create table public.recovered_recurring_bill_alert_ack(user_id uuid not null references auth.users(id),alert_id text not null,acked_at timestamptz not null default now(),primary key(user_id,alert_id));
alter table public.recovered_recurring_bill_alert_ack enable row level security;revoke all on public.recovered_recurring_bill_alert_ack from public,anon,authenticated,service_role;
create trigger immutable_bill_alert_ack before update or delete on public.recovered_recurring_bill_alert_ack for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.read_my_recurring_bill_alerts() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.recurring_bill_owner();today date:=timezone('Asia/Riyadh',now())::date;month_ date:=date_trunc('month',today)::date;first_ date;d date;r jsonb;due date;kind text;id_ text;out_ jsonb:='[]';begin
 select greatest(min(effective_month),(month_-interval '12 months')::date) into first_ from public.recovered_recurring_bill_versions where user_id=u;
 if first_ is null then return out_;end if;
 for d in select generate_series(first_,month_,interval '1 month')::date loop
 for r in select value from jsonb_array_elements(public.read_my_recurring_bill_month(d)) loop
  if r->>'status' not in('due','overdue','partial') or r->>'due_date' is null or r->>'state'<>'active' then continue;end if;due:=(r->>'due_date')::date;if due>today then continue;end if;
  kind:=case when due=today then 'due' else 'overdue' end;id_:='recurring-bill:'||(r->>'bill_id')||':'||to_char(d,'YYYY-MM')||':'||kind;
  out_:=out_||jsonb_build_array(jsonb_build_object('id',id_,'bill_id',r->>'bill_id','bill_month',d,'due_date',due,'kind',kind,'partial',r->>'status'='partial','acknowledged',exists(select 1 from public.recovered_recurring_bill_alert_ack a where a.user_id=u and a.alert_id=id_),'financial_posting',false));
 end loop;end loop;return out_;end$$;
revoke all on function public.read_my_recurring_bill_alerts() from public,anon,service_role;
grant execute on function public.read_my_recurring_bill_alerts() to authenticated;
create function public.ack_my_recurring_bill_alerts(p_ids text[]) returns integer language plpgsql security definer set search_path='' as $$declare u uuid:=public.recurring_bill_owner();active jsonb:=public.read_my_recurring_bill_alerts();id_ text;n int:=0;begin if p_ids is null or cardinality(p_ids)>100 then raise exception 'Exact alert identity array required';end if;foreach id_ in array p_ids loop if not exists(select 1 from jsonb_array_elements(active) r where r->>'id'=id_) then continue;end if;insert into public.recovered_recurring_bill_alert_ack(user_id,alert_id) values(u,id_) on conflict do nothing;n:=n+1;end loop;return n;end$$;
revoke all on function public.ack_my_recurring_bill_alerts(text[]) from public,anon,service_role;
grant execute on function public.ack_my_recurring_bill_alerts(text[]) to authenticated;


-- 086 recovered_reimbursement_source_conflict_guard
-- Apply only after recovered_bank_account_scope.sql and third_party_reimbursement_cases.sql.
-- No canonical source member may simultaneously become a separate reimbursement claim.
-- Holds/observational bank identities are intentionally conservative until jointly reviewed.
create function public.guard_recovered_reimbursement_source_conflict() returns trigger
language plpgsql security definer set search_path='' as $$
declare tid uuid; h text; oh text; r jsonb:=to_jsonb(new);
begin
 tid:=(r->>'transaction_id')::uuid; h:=r->>'source_hash'; oh:=r->>'obligation_hash';
 if tid is not null then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('finova:source-transaction:'||tid::text,0));end if;
 if h is not null then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('finova:source-occurrence:'||h,0));end if;
 if oh is not null and oh is distinct from h then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('finova:source-occurrence:'||oh,0));end if;
 if tg_table_name='third_party_reimbursement_claims' then
  if exists(select 1 from public.recovered_bank_scope_rows b where b.transaction_id=tid or b.source_hash=h or b.source_hash=oh)
    or exists(select 1 from public.recovered_bank_scope_legacy b where b.transaction_id=tid) then
     raise exception 'Reviewed bank source requires jointly audited reimbursement classification';
  end if;
 else
  if exists(select 1 from public.third_party_reimbursement_claims c where (c.transaction_id=tid and c.reversed_at is null) or c.source_hash=h or c.obligation_hash=h) then
   raise exception 'Existing reimbursement evidence requires jointly audited source classification';
  end if;
 end if;
 return new;
end $$;
revoke all on function public.guard_recovered_reimbursement_source_conflict() from public,anon,authenticated;
create trigger recovered_no_dual_claim before insert on public.third_party_reimbursement_claims for each row execute function public.guard_recovered_reimbursement_source_conflict();
create trigger recovered_no_dual_source before insert on public.recovered_bank_scope_rows for each row execute function public.guard_recovered_reimbursement_source_conflict();
create trigger recovered_no_dual_legacy before insert on public.recovered_bank_scope_legacy for each row execute function public.guard_recovered_reimbursement_source_conflict();


-- 087 recovered_reimbursement_tracker
-- TEST ONLY owner-private review and follow-up; no receivable, loan or cash posting.
create table public.recovery_case_followups(id uuid primary key,user_id uuid not null references auth.users(id),scope text not null check(scope in('verified_source_review','booked_claims','marked_payment')),case_id uuid not null,review_on date,note text not null check(length(trim(note)) between 1 and 500),recorded_at timestamptz not null default clock_timestamp());
alter table public.recovery_case_followups enable row level security;revoke all on public.recovery_case_followups from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_recovery_case_followups before update or delete on public.recovery_case_followups for each row execute function public.deny_exception_movement_mutation();
create table public.reimbursement_payment_intents(id uuid primary key,user_id uuid not null references auth.users(id),transaction_id uuid not null unique references public.transactions(id),counterparty text not null check(length(trim(counterparty)) between 1 and 140),declared_minor bigint not null check(declared_minor>0),due_date date,original_book jsonb not null);
alter table public.reimbursement_payment_intents enable row level security;revoke all on public.reimbursement_payment_intents from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_reimbursement_payment_intents before update or delete on public.reimbursement_payment_intents for each row execute function public.deny_exception_movement_mutation();
create function public.record_reimbursement_intent(p_transaction uuid,p_counterparty text,p_amount text,p_due_date date) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();t public.transactions%rowtype;i public.reimbursement_payment_intents%rowtype;n bigint;begin
 if not public.exception_owner(u) or p_amount!~'^\d{1,15}[.]\d{2}$' or trim(coalesce(p_counterparty,''))='' then raise exception 'Owner exact recoverable-payment marker required';end if;n:=(p_amount::numeric*100)::bigint;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into t from public.transactions where id=p_transaction and user_id=u and status='Approved' and type='expense' and amount<0 and -amount*100>=n and n>0;
 if not found or t."transferGroupId" is not null or t.transfer_group_id is not null or not exists(select 1 from public.accounts where id=t."accountId" and user_id=u and currency='SAR') then raise exception 'Exact existing own SAR payment required';end if;
 if exists(select 1 from public.exceptional_movement_evidence e where e.transaction_id=t.id and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id)) or exists(select 1 from public.third_party_reimbursement_claims j where j.transaction_id=t.id and j.reversed_at is null) then raise exception 'Payment already reviewed; use existing case';end if;
 select * into i from public.reimbursement_payment_intents where transaction_id=t.id;if found then if i.user_id=u and i.counterparty=trim(p_counterparty) and i.declared_minor=n and i.due_date is not distinct from p_due_date then return jsonb_build_object('status','already_marked','financial_posting',false);else raise exception 'Existing marker differs; review correction required';end if;end if;
 insert into public.reimbursement_payment_intents values(gen_random_uuid(),u,t.id,trim(p_counterparty),n,p_due_date,to_jsonb(t)-'updated_at');return jsonb_build_object('status','marked_unverified','financial_posting',false);
end$$;
revoke all on function public.record_reimbursement_intent(uuid,text,text,date) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.record_reimbursement_intent(uuid,text,text,date) to authenticated;
create function public.read_my_reimbursement_tracker() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r jsonb;c record;out jsonb:='[]';o bigint;b bigint;n bigint;remain bigint;state text;earliest date;duplicate boolean;follow jsonb;begin
 if not public.exception_owner(u) then return out;end if;
 for r in select value from jsonb_array_elements(public.exception_list_cases()) where value->>'kind'='third_party' loop
  duplicate:=exists(select 1 from public.exceptional_movement_evidence e join public.third_party_reimbursement_claims j on j.user_id=u and j.reversed_at is null and (e.source_hash=j.source_hash or (e.transaction_id is not null and e.transaction_id=j.transaction_id)) where e.case_id=(r->>'id')::uuid and e.user_id=u and not exists(select 1 from public.exceptional_movement_evidence_voids z where z.id=e.id));
  select min(source_date) into earliest from public.exceptional_movement_evidence e where e.case_id=(r->>'id')::uuid and e.kind='outlay' and not exists(select 1 from public.exceptional_movement_evidence_voids z where z.id=e.id);
  select to_jsonb(f)-'user_id' into follow from public.recovery_case_followups f where f.user_id=u and f.scope='verified_source_review' and f.case_id=(r->>'id')::uuid order by recorded_at desc,id desc limit 1;
  state:=case when duplicate then 'duplicate_review' else r->>'state' end;
  out:=out||jsonb_build_array(jsonb_build_object('case_id',r->>'id','scope','verified_source_review','label',r->>'label','memo',r->>'memo','state',state,'outlay_minor',r->>'outlay_minor','received_minor',r->>'returned_minor','offset_minor',r->>'offset_minor','remaining_minor',case when duplicate or state not in('open','partial','settled') then null else r->>'remaining_minor' end,'unlinked_minor',r->>'unlinked_minor','oldest_outlay_date',earliest,'due_date',null,'followup',follow,'events',r->'events','new_cash_posting',false,'recognized_asset',false));
 end loop;
 for c in select * from public.third_party_reimbursement_cases where user_id=u loop
  select coalesce(sum(amount*100)filter(where kind='outlay'),0),coalesce(sum(amount*100)filter(where kind='receipt'),0),coalesce(sum(amount*100)filter(where kind='offset'),0),min(posted_date)filter(where kind='outlay') into o,b,n,earliest from public.third_party_reimbursement_claims j where j.user_id=u and j.case_id=c.id and reversed_at is null;
  duplicate:=exists(select 1 from public.third_party_reimbursement_claims j join public.exceptional_movement_evidence e on e.user_id=u and (e.source_hash=j.source_hash or (e.transaction_id is not null and e.transaction_id=j.transaction_id)) where j.user_id=u and j.case_id=c.id and j.reversed_at is null and not exists(select 1 from public.exceptional_movement_evidence_voids z where z.id=e.id));
  state:=case when duplicate then 'duplicate_review' when o=0 then 'evidence_or_settlement_held' when b+n>o then 'excess_review' when b+n=o then 'settled' when b+n=0 then 'open' else 'partial' end;remain:=case when state in('open','partial','settled') then o-b-n else null end;
  select to_jsonb(f)-'user_id' into follow from public.recovery_case_followups f where f.user_id=u and f.scope='booked_claims' and f.case_id=c.id order by recorded_at desc,id desc limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id',j.id,'kind',j.kind,'amount_minor',(j.amount*100)::bigint::text,'source_date',j.posted_date,'transaction_id',j.transaction_id,'label','Verified booked recovery claim','voided',j.reversed_at is not null) order by j.posted_date,j.id),'[]') into r from public.third_party_reimbursement_claims j where j.user_id=u and j.case_id=c.id;
  out:=out||jsonb_build_array(jsonb_build_object('case_id',c.id,'scope','booked_claims','label',c.label,'memo',c.memo_note,'state',state,'outlay_minor',o::text,'received_minor',b::text,'offset_minor',n::text,'remaining_minor',remain::text,'unlinked_minor','0','oldest_outlay_date',earliest,'due_date',null,'followup',follow,'events',r,'new_cash_posting',false,'recognized_asset',false));
 end loop;
 for c in select i.*,t.date from public.reimbursement_payment_intents i join public.transactions t on t.id=i.transaction_id and t.user_id=i.user_id where i.user_id=u and not exists(select 1 from public.exceptional_movement_evidence e where e.transaction_id=i.transaction_id and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id)) and not exists(select 1 from public.third_party_reimbursement_claims j where j.transaction_id=i.transaction_id and j.reversed_at is null) loop
  select to_jsonb(f)-'user_id' into follow from public.recovery_case_followups f where f.user_id=u and f.scope='marked_payment' and f.case_id=c.id order by recorded_at desc,id desc limit 1;
  out:=out||jsonb_build_array(jsonb_build_object('case_id',c.id,'scope','marked_payment','label',c.counterparty,'memo','Owner marked recoverable, awaiting independent payment and settlement review. No economic reclassification.','state','evidence_or_settlement_held','outlay_minor',((- (c.original_book->>'amount')::numeric)*100)::bigint::text,'declared_recoverable_minor',c.declared_minor::text,'received_minor',null,'offset_minor',null,'remaining_minor',null,'unlinked_minor',null,'oldest_outlay_date',c.date,'due_date',c.due_date,'followup',follow,'events',jsonb_build_array(jsonb_build_object('id',c.id,'kind','owner_marked_payment','amount_minor',c.declared_minor::text,'source_date',c.date,'label','Owner-marked reimbursable portion, source validation pending','voided',false,'transaction_id',c.transaction_id)),'new_cash_posting',false,'recognized_asset',false));
 end loop;return out;
end$$;
create function public.record_reimbursement_followup(p_id uuid,p_scope text,p_case uuid,p_review_on date,p_note text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin if not public.exception_owner(u) or not exists(select 1 from jsonb_array_elements(public.read_my_reimbursement_tracker()) e where e->>'case_id'=p_case::text and e->>'scope'=p_scope) then raise exception 'Approved owner recovery case required';end if;
 if p_review_on is not null and p_review_on<timezone('Asia/Riyadh',now())::date then raise exception 'Follow-up date must be current or future; not an invented due date';end if;
 insert into public.recovery_case_followups(id,user_id,scope,case_id,review_on,note) values(p_id,u,p_scope,p_case,p_review_on,trim(p_note));
 return jsonb_build_object('status','recorded','new_cash_posting',false,'recognized_asset',false,'external_notification',false);
end$$;
revoke all on function public.read_my_reimbursement_tracker(),public.record_reimbursement_followup(uuid,text,uuid,date,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_reimbursement_tracker(),public.record_reimbursement_followup(uuid,text,uuid,date,text) to authenticated;


-- 088 recovered_reinvestment_rational_pending
-- TEST ONLY. Exact rational source acquisition evidence. No lot, holding, cash or ROI mutation.
-- Existing finite posted acquisitions remain separate; unknown execution/settlement and prior
-- source chronology must never be replaced by provider observation or message dates.
create function public.reinvestment_rational_preview(p_units text,p_purchase text,p_fee text,p_display_price text) returns jsonb language plpgsql immutable strict set search_path='' as $$declare q jsonb;b jsonb;u jsonb;shown jsonb;fee jsonb;value jsonb;cost jsonb;resid jsonb;qty_finite boolean;unit_finite boolean;begin
 q:=public.rbr_decimal(p_units);value:=public.rbr_decimal(p_purchase);fee:=public.rbr_decimal(p_fee);shown:=public.rbr_decimal(p_display_price);
 if public.rbr_cmp(q,public.rbr_rat(0))<=0 or public.rbr_cmp(value,public.rbr_rat(0))<=0 or public.rbr_cmp(fee,public.rbr_rat(0))<0 or public.rbr_cmp(shown,public.rbr_rat(0))<=0 then raise exception 'Exact positive source units/purchase/price and nonnegative fee required';end if;
 b:=public.rbr_op(value,fee,'+');u:=public.rbr_op(b,q,'/');cost:=public.rbr_op(q,shown,'*');resid:=public.rbr_op(value,cost,'-');
 qty_finite:=mod((q->>'n')::numeric*1000000,(q->>'d')::numeric)=0;unit_finite:=mod((u->>'n')::numeric*10000,(u->>'d')::numeric)=0;
 return jsonb_build_object('quantity',q,'settled_purchase_basis',value,'explicit_purchase_fee',fee,'total_acquisition_basis',b,'unit_basis',u,'source_display_unit_price',shown,'source_display_price_product',cost,'source_display_price_residual',resid,'legacy_quantity_6dp_exact',qty_finite,'legacy_unit_basis_4dp_exact',unit_finite,'legacy_lot_representable',qty_finite and unit_finite,'external_capital','0','financial_posting',false,'current_fifo_authority',false,'global_aggregation_authority',false);
end$$;
create function public.read_my_reinvestment_rational_pending() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();e record;c record;v jsonb;out jsonb:='[]';posted boolean;src jsonb;begin
 if not public.exception_owner(u) then return out;end if;
 for e in select x.*,p.label,p.currency from public.retirement_provider_events x join public.retirement_provider_plans p on p.id=x.plan_id and p.user_id=x.user_id join public.retirement_provider_commits k on k.id=x.review_id and k.user_id=x.user_id and k.plan_id=x.plan_id join public.retirement_provider_reviews r on r.id=k.id and r.digest=k.digest join public.retirement_provider_confirmations f on f.id=k.id and f.digest=k.digest and f.reviewer_actor not in(r.user_id,r.intake_actor) where x.user_id=u and x.kind='reinvested_distribution' and not exists(select 1 from public.retirement_provider_event_voids z where z.id=x.id) loop
  v:=public.reinvestment_rational_preview(e.payload->>'units',trim_scale((e.payload->>'purchase_minor')::numeric/100)::text,trim_scale((e.payload->>'fee_minor')::numeric/100)::text,e.payload->>'reported_unit_price');
  out:=out||jsonb_build_array(v||jsonb_build_object('id',e.id,'plan_id',e.plan_id,'label',e.label,'currency',e.currency,'order_reference',e.payload->>'order_ref','source_kind','reviewed_provider_subscription_notices','distribution_period',e.payload->>'distribution_period','distribution_observed_date',e.payload->>'distribution_observed_date','purchase_observed_date',e.payload->>'purchase_observed_date','source_date',e.source_date,'source_execution_date',null,'source_settlement_date',null,'prior_fifo_history_verified',false,'state','pending_prior_history_and_execution_settlement_identity','existing_finite_posted',false,'source_units',e.payload->>'units','source_purchase',trim_scale((e.payload->>'purchase_minor')::numeric/100)::text,'source_fee',trim_scale((e.payload->>'fee_minor')::numeric/100)::text));
 end loop;
 for c in select x.*,r.manifest from public.distribution_source_commits x join public.distribution_source_reviews r on r.id=x.id join public.distribution_source_confirmations k on k.id=r.id and k.digest=r.digest and k.reviewer not in(r.user_id,r.intake_actor) where x.user_id=u and x.facts->>'kind'='reinvested' and public.distribution_owner_portfolio(u,x.portfolio_id) and not exists(select 1 from public.distribution_source_reversals z where z.id=x.id) loop
  v:=public.reinvestment_rational_preview(c.manifest->>'reinvestment_units',c.manifest->>'reinvestment_purchase',c.manifest->>'reinvestment_fee',c.manifest->>'reinvestment_price');posted:=exists(select 1 from public.distribution_finite_reinvestment_postings p where p.id=c.id);
  out:=out||jsonb_build_array(v||jsonb_build_object('id',c.id,'portfolio_id',c.portfolio_id,'label',c.manifest->>'instrument','currency',c.manifest->>'credited_currency','order_reference',c.manifest->>'reinvestment_order','source_kind','reviewed_distribution_source','distribution_period',null,'distribution_observed_date',c.manifest->>'observed_date','purchase_observed_date',c.manifest->>'observed_date','source_date',c.manifest->>'reinvestment_posted_date','distribution_posted_date',c.manifest->>'posted_date','source_execution_date',null,'source_settlement_date',null,'prior_fifo_history_verified',false,'state',case when posted then 'finite_source_posting_already_recorded_not_current_fifo_mark' else 'pending_independent_execution_settlement_and_prior_history' end,'existing_finite_posted',posted,'source_units',c.manifest->>'reinvestment_units','source_purchase',c.manifest->>'reinvestment_purchase','source_fee',c.manifest->>'reinvestment_fee'));
 end loop;return out;
end$$;
revoke all on function public.reinvestment_rational_preview(text,text,text,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.read_my_reinvestment_rational_pending() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_reinvestment_rational_pending() to authenticated;


-- 089 recovered_retirement_portal_observation
-- TEST ONLY. Authenticated provider portal visible aggregate observation; not a provider statement.
-- No inferred transaction, dated NAV, invested principal, policy entitlement or lifetime ROI.
create table public.retirement_portal_observation_reviews(id uuid primary key,user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),observer uuid not null references auth.users(id),payload jsonb not null,observation_digest text not null unique,trace_digest text not null,created_at timestamptz not null default clock_timestamp(),check(observer<>user_id));
create table public.retirement_portal_observation_confirmations(id uuid primary key references public.retirement_portal_observation_reviews(id),reviewer uuid not null references auth.users(id),observation_digest text not null);
create table public.retirement_portal_observation_commits(id uuid primary key references public.retirement_portal_observation_reviews(id),user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),policy_suffix text not null,observed_start timestamptz not null,observed_end timestamptz not null,observation jsonb not null,created_at timestamptz not null default clock_timestamp(),unique(plan_id,policy_suffix,observed_start,observed_end));
create table public.retirement_portal_observation_voids(id uuid primary key references public.retirement_portal_observation_commits(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300));
do $$declare t text;begin foreach t in array array['retirement_portal_observation_reviews','retirement_portal_observation_confirmations','retirement_portal_observation_commits','retirement_portal_observation_voids'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_portal_observation before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.retirement_portal_decimal(p jsonb,k text,places integer) returns numeric language plpgsql immutable set search_path='' as $$declare s text:=p->>k;n numeric;begin if jsonb_typeof(p->k) is distinct from 'string' or s !~ '^[0-9]{1,18}(\.[0-9]{1,18})?$' then raise exception 'Exact native displayed decimal: %',k;end if;n:=s::numeric;if n<>trunc(n,places) then raise exception 'Unsupported source precision';end if;return n;end$$;
create function public.retirement_portal_project(p jsonb) returns jsonb language plpgsql immutable set search_path='' as $$declare paid numeric;nav numeric;coverage numeric;monthly numeric;late numeric;cnt numeric;latecnt numeric;units numeric;price numeric;fundnav numeric;diff numeric;ratio_num numeric;ratio_den numeric;g numeric;obsstart timestamptz;obsend timestamptz;begin
 if jsonb_typeof(p) is distinct from 'object' or (select count(*) from jsonb_object_keys(p))<>29 or p-array['capture_kind','provider','policy_suffix','plan_label','currency','observed_start','observed_end','start_date','expiry_date','duration_years','status','coverage','frequency','subscription','paid_count','total_paid','late_count','late_amount','paid_through_date','due_date','next_deduction_date','bank_authorization','fund_code','fund_label','fund_units','fund_price','fund_nav','policy_nav','history_status']<>'{}'::jsonb then raise exception 'Minimal exact authenticated visible source only';end if;
 if p->>'capture_kind' is distinct from 'authenticated_portal_visible_observation' or nullif(trim(p->>'provider'),'') is null or coalesce(p->>'policy_suffix','') !~ '^[0-9]{4}$' or nullif(trim(p->>'plan_label'),'') is null or p->>'currency' is distinct from 'SAR' or p->>'frequency' is distinct from 'monthly' or p->>'history_status' is distinct from 'headers_only_no_source_transactions' then raise exception 'Scope must be visible selected policy without fabricated history';end if;
 if coalesce(p->>'observed_start','') !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:00[+-]\d{2}:\d{2}$' or coalesce(p->>'observed_end','') !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:00[+-]\d{2}:\d{2}$' then raise exception 'Explicit observed minute window, not valuation timestamp';end if;
 obsstart:=(p->>'observed_start')::timestamptz;obsend:=(p->>'observed_end')::timestamptz;if obsend<obsstart or obsend-obsstart>interval '30 minutes' or (p->>'start_date')::date>(p->>'expiry_date')::date then raise exception 'Invalid policy/observed interval';end if;
 foreach g in array array[public.retirement_portal_decimal(p,'duration_years',0),public.retirement_portal_decimal(p,'paid_count',0),public.retirement_portal_decimal(p,'late_count',0)] loop if g<0 then raise exception 'Invalid count';end if;end loop;
 paid:=public.retirement_portal_decimal(p,'total_paid',2);nav:=public.retirement_portal_decimal(p,'policy_nav',2);coverage:=public.retirement_portal_decimal(p,'coverage',2);monthly:=public.retirement_portal_decimal(p,'subscription',2);late:=public.retirement_portal_decimal(p,'late_amount',2);cnt:=public.retirement_portal_decimal(p,'paid_count',0);latecnt:=public.retirement_portal_decimal(p,'late_count',0);units:=public.retirement_portal_decimal(p,'fund_units',18);price:=public.retirement_portal_decimal(p,'fund_price',18);fundnav:=public.retirement_portal_decimal(p,'fund_nav',2);
 if paid<=0 or monthly<=0 or coverage<0 or units<0 or price<0 or nav<>fundnav or nullif(trim(p->>'fund_code'),'') is null or nullif(trim(p->>'fund_label'),'') is null or (p->>'paid_through_date')::date is null or (p->>'due_date')::date is null or (p->>'next_deduction_date')::date is null or coalesce(p->>'status','') not in('active','inactive','cancelled','matured','suspended') or coalesce(p->>'bank_authorization','') not in('active','cancelled','unknown') then raise exception 'Exact source policy fields required';end if;
 diff:=nav-paid;ratio_num:=diff*100;ratio_den:=paid*100;g:=gcd(abs(ratio_num::bigint),ratio_den::bigint);ratio_num:=div(ratio_num,g);ratio_den:=div(ratio_den,g);
 return p||jsonb_build_object('source_kind','direct_authenticated_visible_portal_observation','valuation_as_of',null,'source_statement_available',false,'plan_rider_details_available',false,'unit_history_exact_table_available',false,'reported_nav',p->>'policy_nav','unit_price_display_product',trim_scale(units*price)::text,'reported_nav_display_residual',trim_scale(nav-units*price)::text,'nav_minus_gross_paid',trim_scale(diff)::text,'simple_comparison_ratio_numerator',ratio_num::text,'simple_comparison_ratio_denominator',ratio_den::text,'count_times_current_subscription',trim_scale(cnt*monthly)::text,'gross_paid_minus_count_times_current_subscription',trim_scale(paid-cnt*monthly)::text,'invested_principal',null,'lifetime_roi',null,'provider_allocations_known',false,'complete_flow_coverage',false,'global_aggregation_authority',false,'financial_posting',false,'recognized_asset',false);
end$$;
create function public.retirement_portal_observation_retain(p_id uuid,p_owner uuid,p_plan uuid,p_payload jsonb,p_trace_digest text) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();d text;begin
 if current_setting('role',true)<>'finova_source_custodian' or a is null or a=p_owner or coalesce(p_trace_digest,'') !~ '^[a-f0-9]{64}$' or not public.exception_owner(p_owner) or not exists(select 1 from public.retirement_provider_plans z where z.id=p_plan and z.user_id=p_owner and z.kind='retirement' and z.currency='SAR') then raise exception 'Independent authorized portal capture and owned native plan required';end if;perform public.retirement_portal_project(p_payload);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,p_payload,p_trace_digest)::text,'UTF8')),'hex');insert into public.retirement_portal_observation_reviews(id,user_id,plan_id,observer,payload,observation_digest,trace_digest) values(p_id,p_owner,p_plan,a,p_payload,d,p_trace_digest);return d;end$$;
create function public.retirement_portal_observation_confirm(p_id uuid,p_digest text,p_trace_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.retirement_portal_observation_reviews%rowtype;begin
 select * into r from public.retirement_portal_observation_reviews where id=p_id;if current_setting('role',true)<>'finova_source_reviewer' or a is null or a in(r.user_id,r.observer) or r.observation_digest is distinct from p_digest or r.trace_digest is distinct from p_trace_digest then raise exception 'Independent visible observation reviewer and exact trace digest required';end if;perform public.retirement_portal_project(r.payload);insert into public.retirement_portal_observation_confirmations values(p_id,a,p_digest);return jsonb_build_object('status','confirmed_visible_observation','financial_posting',false);end$$;
create function public.retirement_portal_observation_commit(p_id uuid,p_digest text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.retirement_portal_observation_reviews%rowtype;v jsonb;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.retirement_portal_observation_reviews where id=p_id and user_id=u and observation_digest=p_digest;
 if not found or not exists(select 1 from public.retirement_portal_observation_confirmations x where x.id=r.id and x.observation_digest=p_digest and x.reviewer not in(r.user_id,r.observer)) then raise exception 'Independently confirmed portal observation required';end if;
 if exists(select 1 from public.retirement_portal_observation_commits where id=p_id) then return jsonb_build_object('status','already_committed','financial_posting',false);end if;
 v:=public.retirement_portal_project(r.payload);if (v->>'observed_end')::timestamptz>clock_timestamp()+interval '2 minutes' then raise exception 'Future observation unavailable';end if;
 if exists(select 1 from public.retirement_portal_observation_commits c where c.plan_id=r.plan_id and c.policy_suffix=v->>'policy_suffix' and c.observed_end>=(v->>'observed_start')::timestamptz and not exists(select 1 from public.retirement_portal_observation_voids z where z.id=c.id)) then raise exception 'Duplicate or stale overlapping observation';end if;
 insert into public.retirement_portal_observation_commits(id,user_id,plan_id,policy_suffix,observed_start,observed_end,observation) values(p_id,u,r.plan_id,v->>'policy_suffix',(v->>'observed_start')::timestamptz,(v->>'observed_end')::timestamptz,v);return jsonb_build_object('status','committed_visible_observation','financial_posting',false,'recognized_asset',false);end$$;
create function public.read_my_retirement_portal_observations() returns jsonb language sql stable security definer set search_path='' as $$select case when public.exception_owner(auth.uid()) then coalesce(jsonb_agg(c.observation||jsonb_build_object('id',c.id,'plan_id',c.plan_id,'state',case when v.id is null then 'observed' else 'corrected' end) order by c.observed_end desc,c.id),'[]'::jsonb) else '[]'::jsonb end from public.retirement_portal_observation_commits c left join public.retirement_portal_observation_voids v on v.id=c.id where c.user_id=auth.uid()$$;
create function public.retirement_portal_observation_void(p_id uuid,p_reason text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin if not public.exception_owner(u) or p_confirmed is distinct from true or not exists(select 1 from public.retirement_portal_observation_commits c where c.id=p_id and c.user_id=u) then raise exception 'Owner source correction required';end if;insert into public.retirement_portal_observation_voids values(p_id,u,trim(p_reason)) on conflict(id) do nothing;return jsonb_build_object('status','corrected_observation_only','financial_posting',false);end$$;
revoke all on function public.retirement_portal_decimal(jsonb,text,integer),public.retirement_portal_project(jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.retirement_portal_observation_retain(uuid,uuid,uuid,jsonb,text),public.retirement_portal_observation_confirm(uuid,text,text),public.retirement_portal_observation_commit(uuid,text,boolean),public.read_my_retirement_portal_observations(),public.retirement_portal_observation_void(uuid,text,boolean) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retirement_portal_observation_retain(uuid,uuid,uuid,jsonb,text) to finova_source_custodian;
grant execute on function public.retirement_portal_observation_confirm(uuid,text,text) to finova_source_reviewer;
grant execute on function public.retirement_portal_observation_commit(uuid,text,boolean),public.read_my_retirement_portal_observations(),public.retirement_portal_observation_void(uuid,text,boolean) to authenticated;


-- 090 recovered_retirement_contribution_history
-- TEST ONLY. Immutable provider premium receipt history; never provider allocation, investment ROI or a cash post.
create table public.retirement_contribution_history_reviews(id uuid primary key,user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),custodian uuid not null references auth.users(id),manifest jsonb not null,digest text not null unique,projection jsonb not null,created_at timestamptz not null default clock_timestamp(),check(user_id<>custodian));
create table public.retirement_contribution_history_confirmations(id uuid primary key references public.retirement_contribution_history_reviews(id),reviewer uuid not null references auth.users(id),digest text not null);
create table public.retirement_contribution_history_commits(id uuid primary key references public.retirement_contribution_history_reviews(id),user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),committed_at timestamptz not null default clock_timestamp());
create table public.retirement_contribution_history_voids(id uuid primary key references public.retirement_contribution_history_commits(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300));
do $$declare t text;begin foreach t in array array['retirement_contribution_history_reviews','retirement_contribution_history_confirmations','retirement_contribution_history_commits','retirement_contribution_history_voids'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_retirement_contribution_history before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.retirement_history_project(u uuid,p uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare o public.retirement_portal_observation_commits%rowtype;e public.retirement_provider_events%rowtype;b public.retirement_provider_events%rowtype;r jsonb;l jsonb;g record;docs text[];seen_due date[]:='{}';used uuid[]:='{}';receipt_ids text[]:='{}';row_count int:=0;expected int;sum_all bigint:=0;received_total bigint:=0;due_total bigint:=0;prior_due_total bigint:=0;future_due_total bigint:=0;gross bigint:=0;credits bigint:=0;fees bigint:=0;year_ int;first_ date;end_ date;source_cutoff date;recv date;due date;n bigint;groups jsonb:='[]';reversals jsonb:='[]';bank_fees jsonb:='[]';annual jsonb;v jsonb;
begin
 if not public.exception_owner(u) or not exists(select 1 from public.retirement_provider_plans where id=p and user_id=u and kind='retirement' and currency='SAR') or jsonb_typeof(m) is distinct from 'object' or m-array['documents','observation_id','policy_hash','policy_suffix','currency','source_cutoff','reconcile_year','rows','receipt_links','unreceipted_reversal_pairs','complete_owner_source']<>'{}'::jsonb or m->>'currency' is distinct from 'SAR' or m->'complete_owner_source' is distinct from 'true'::jsonb or coalesce(m->>'policy_hash','')!~'^[a-f0-9]{64}$' then raise exception 'Exact complete owner premium contribution source required';end if;
 select * into o from public.retirement_portal_observation_commits where id=(m->>'observation_id')::uuid and user_id=u and plan_id=p and policy_suffix=m->>'policy_suffix';
 if not found or exists(select 1 from public.retirement_portal_observation_voids where id=o.id) then raise exception 'Current independently reviewed policy observation required';end if;
 source_cutoff:=(m->>'source_cutoff')::date;year_:=(m->>'reconcile_year')::int;
 if source_cutoff>timezone('Asia/Riyadh',now())::date or source_cutoff<(o.observed_end at time zone 'Asia/Riyadh')::date or year_<>extract(year from source_cutoff) then raise exception 'Exact dated current-year source cutoff required';end if;
 first_:=(o.observation->>'start_date')::date;expected:=(o.observation->>'paid_count')::int;
 if jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents') not between 2 and 100 or jsonb_typeof(m->'rows') is distinct from 'array' or jsonb_array_length(m->'rows')<>expected or expected not between 1 and 600 or jsonb_typeof(m->'receipt_links') is distinct from 'array' or jsonb_typeof(m->'unreceipted_reversal_pairs') is distinct from 'array' then raise exception 'Exact portal paid count and original source rows required';end if;
 select array_agg(x->>'sha') into docs from jsonb_array_elements(m->'documents')x;
 if cardinality(docs)<>(select count(distinct x) from unnest(docs)x) or exists(select 1 from unnest(docs)x where x is null or x!~'^[a-f0-9]{64}$') then raise exception 'Exact unique original image manifest required';end if;
 for r in select value from jsonb_array_elements(m->'rows') order by value->>'due' loop
  if r-array['due','received','receipt','minor','document_sha']<>'{}'::jsonb or coalesce(r->>'receipt','')!~'^[A-Za-z0-9-]{1,80}$' or not coalesce(r->>'document_sha','')=any(docs) or coalesce(r->>'minor','')!~'^[1-9][0-9]{0,13}$' then raise exception 'Exact receipt identity, amount and source document required';end if;
  due:=(r->>'due')::date;recv:=(r->>'received')::date;n:=(r->>'minor')::bigint;
  if due is null or recv is null or due=any(seen_due) or due<>(first_+make_interval(months=>row_count))::date or recv<first_ or recv>source_cutoff then raise exception 'Incomplete, duplicate or inconsistent paid due sequence';end if;
  seen_due:=array_append(seen_due,due);row_count:=row_count+1;sum_all:=sum_all+n;
  if extract(year from due)=year_ then due_total:=due_total+n;end if;
  if extract(year from recv)=year_ then received_total:=received_total+n;if extract(year from due)<year_ then prior_due_total:=prior_due_total+n;elsif extract(year from due)>year_ then future_due_total:=future_due_total+n;end if;end if;
 end loop;
 if sum_all<>(o.observation->>'total_paid')::numeric*100 or row_count<>expected then raise exception 'Provider paid total/count does not reconcile';end if;
 if exists(select 1 from jsonb_array_elements(m->'rows')x group by x->>'receipt' having count(distinct x->>'received')<>1) then raise exception 'Receipt identity has conflicting dates';end if;
 for g in select x->>'receipt' receipt,min((x->>'received')::date) received,sum((x->>'minor')::bigint)::bigint amount,count(*)::int dues from jsonb_array_elements(m->'rows')x where extract(year from (x->>'received')::date)=year_ group by x->>'receipt' order by min(x->>'received'),x->>'receipt' loop
  select value into l from jsonb_array_elements(m->'receipt_links') where value->>'receipt'=g.receipt;
  if not found or g.receipt=any(receipt_ids) or l-array['receipt','event_id','basis']<>'{}'::jsonb or l->>'basis' is distinct from 'independently_reviewed_complete_provider_cash_coverage' then raise exception 'Explicit independently reviewed receipt to source payment membership required';end if;
  select * into e from public.retirement_provider_events t where t.id=(l->>'event_id')::uuid and t.user_id=u and t.plan_id=p and t.kind='payment' and not exists(select 1 from public.retirement_provider_event_voids v where v.id=t.id);
  if not found or e.id=any(used) or e.amount_minor<>g.amount or e.source_date>g.received or extract(year from e.source_date)<>year_ or e.source_date is null then raise exception 'Receipt payment source identity/date/amount conflict';end if;
  used:=array_append(used,e.id);receipt_ids:=array_append(receipt_ids,g.receipt);groups:=groups||jsonb_build_array(jsonb_build_object('receipt',g.receipt,'received',g.received::text,'minor',g.amount::text,'due_rows',g.dues,'source_event_id',e.id,'source_date',e.source_date::text,'source_posted_date',e.payload->>'issuer_posting_date','source_document_sha',e.document_sha,'source_ordinal',e.ordinal,'account_source',e.payload->>'account_source','basis',l->>'basis','provider_bank_reference_shared',false));
 end loop;
 if cardinality(receipt_ids)<>jsonb_array_length(m->'receipt_links') then raise exception 'Duplicate or extraneous receipt link';end if;
 for l in select value from jsonb_array_elements(m->'unreceipted_reversal_pairs') loop
  if l-array['payment_event_id','credit_event_id','basis']<>'{}'::jsonb or l->>'basis' is distinct from 'independently_reviewed_net_zero_issuer_pair_no_provider_receipt' then raise exception 'Exact unreceipted reversal source basis required';end if;
  select * into e from public.retirement_provider_events t where t.id=(l->>'payment_event_id')::uuid and t.user_id=u and t.plan_id=p and t.kind='payment' and not exists(select 1 from public.retirement_provider_event_voids v where v.id=t.id);
  if not found or e.id=any(used) then raise exception 'Unreceipted payment source missing or reused';end if;
  select * into b from public.retirement_provider_events t where t.id=(l->>'credit_event_id')::uuid and t.user_id=u and t.plan_id=p and t.kind='provider_credit' and not exists(select 1 from public.retirement_provider_event_voids v where v.id=t.id);
  if not found or b.id=any(used) or b.document_sha<>e.document_sha or b.source_date<e.source_date or extract(year from b.source_date)<>year_ or extract(year from e.source_date)<>year_ or b.amount_minor<>e.amount_minor or b.payload->>'account_source' is distinct from e.payload->>'account_source' then raise exception 'Exact same issuer net-zero credit pair required';end if;
  used:=array_append(array_append(used,e.id),b.id);reversals:=reversals||jsonb_build_array(jsonb_build_object('payment_event_id',e.id,'credit_event_id',b.id,'payment_date',e.source_date::text,'credit_date',b.source_date::text,'minor',e.amount_minor::text,'document_sha',e.document_sha,'payment_ordinal',e.ordinal,'credit_ordinal',b.ordinal,'provider_receipt',false,'net_minor','0'));
 end loop;
 for e in select t.* from public.retirement_provider_events t where t.user_id=u and t.plan_id=p and t.kind in('payment','provider_credit','bank_fee') and extract(year from t.source_date)=year_ and not exists(select 1 from public.retirement_provider_event_voids v where v.id=t.id) order by t.source_date,t.id loop
  if e.source_date>source_cutoff then raise exception 'Source scope changed after cutoff';end if;
  if e.kind='payment' then gross:=gross+e.amount_minor;elsif e.kind='provider_credit' then credits:=credits+e.amount_minor;else
   if e.cash_ref is null or not e.cash_ref=any(used) or e.id=any(used) then raise exception 'Separate fee source not linked to reviewed payment';end if;
   fees:=fees+e.amount_minor;used:=array_append(used,e.id);bank_fees:=bank_fees||jsonb_build_array(jsonb_build_object('event_id',e.id,'source_date',e.source_date::text,'minor',e.amount_minor::text,'document_sha',e.document_sha,'source_ordinal',e.ordinal,'payment_event_id',e.cash_ref));
  end if;
  if not e.id=any(used) then raise exception 'Unreconciled current-year issuer payment or credit';end if;
 end loop;
 if gross-credits<>received_total or received_total<=0 then raise exception 'Provider receipt and issuer cash totals differ';end if;
 select coalesce(jsonb_agg(jsonb_build_object('year',y,'received_minor',received_minor::text,'paid_due_minor',due_minor::text) order by y),'[]') into annual from (select y,sum(z.recv)::bigint received_minor,sum(z.duepaid)::bigint due_minor from (select substring(x->>'received',1,4)::int y,(x->>'minor')::bigint recv,0::bigint duepaid from jsonb_array_elements(m->'rows')x union all select substring(x->>'due',1,4)::int y,0::bigint recv,(x->>'minor')::bigint duepaid from jsonb_array_elements(m->'rows')x)z group by y)z;
 end_:=seen_due[cardinality(seen_due)];
 return jsonb_build_object('status','complete_provider_premium_payment_reconciliation','plan_id',p,'observation_id',o.id,'policy_suffix',o.policy_suffix,'provider',o.observation->>'provider','plan_label',o.observation->>'plan_label','source_cutoff',source_cutoff::text,'reconcile_year',year_,'first_paid_due',first_::text,'last_paid_due',end_::text,'paid_due_count',row_count,'receipt_count',(select count(distinct x->>'receipt') from jsonb_array_elements(m->'rows')x),'cumulative_paid_minor',sum_all::text,'current_year_receipts',groups,'received_minor',received_total::text,'paid_due_minor',due_total::text,'prior_due_received_minor',prior_due_total::text,'future_due_received_minor',future_due_total::text,'issuer_gross_minor',gross::text,'issuer_credits_minor',credits::text,'issuer_net_minor',(gross-credits)::text,'separate_bank_fee_minor',fees::text,'issuer_total_cash_burden_minor',(gross-credits+fees)::text,'net_zero_pairs',reversals,'bank_fees',bank_fees,'annual',annual,'rows',m->'rows','source_document_count',cardinality(docs),'current_provider_nav',o.observation->>'policy_nav','current_units',o.observation->>'fund_units','current_unit_price',o.observation->>'fund_price','current_subscription',o.observation->>'subscription','portal_observed_start',o.observation->>'observed_start','late_count',o.observation->>'late_count','late_amount',o.observation->>'late_amount','provider_valuation_as_of',null,'annual_opening_nav',null,'annual_opening_units',null,'allocated_invested_principal',null,'provider_fee',null,'protection_charge',null,'annual_roi',null,'lifetime_roi',null,'financial_posting',false,'global_aggregation_authority',false,'recognized_asset',false);
end$$;
create function public.retirement_history_retain(i uuid,u uuid,p uuid,m jsonb,bs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();d text;v jsonb;begin if current_setting('role',true)<>'finova_source_custodian' or a is null or a=u then raise exception 'Independent source intake required';end if;perform public.exception_economic_check_docs(m,bs);v:=public.retirement_history_project(u,p,m);d:=encode(sha256(convert_to(jsonb_build_array(u,p,m,v)::text,'UTF8')),'hex');insert into public.retirement_contribution_history_reviews(id,user_id,plan_id,custodian,manifest,digest,projection) values(i,u,p,a,m,d,v);return d;end$$;
create function public.retirement_history_confirm(i uuid,d text,bs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.retirement_contribution_history_reviews%rowtype;begin select * into r from public.retirement_contribution_history_reviews where id=i and digest=d;if not found or current_setting('role',true)<>'finova_source_reviewer' or a is null or a in(r.custodian,r.user_id) then raise exception 'Independent contribution history reviewer required';end if;perform public.exception_economic_check_docs(r.manifest,bs);if public.retirement_history_project(r.user_id,r.plan_id,r.manifest) is distinct from r.projection then raise exception 'Contribution source changed';end if;insert into public.retirement_contribution_history_confirmations values(i,a,d);end$$;
create function public.retirement_history_commit(i uuid,d text,confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.retirement_contribution_history_reviews%rowtype;begin if not public.exception_owner(u) or confirmed is distinct from true then raise exception 'Explicit approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.retirement_contribution_history_reviews where id=i and digest=d and user_id=u;if not found or not exists(select 1 from public.retirement_contribution_history_confirmations c where c.id=i and c.digest=d and c.reviewer not in(r.custodian,u)) then raise exception 'Independent contribution history review required';end if;if public.retirement_history_project(u,r.plan_id,r.manifest) is distinct from r.projection then raise exception 'Contribution source stale';end if;if exists(select 1 from public.retirement_contribution_history_commits where id=i) then return jsonb_build_object('status','already_committed','financial_posting',false);end if;if exists(select 1 from public.retirement_contribution_history_commits c where c.plan_id=r.plan_id and not exists(select 1 from public.retirement_contribution_history_voids z where z.id=c.id)) then raise exception 'Existing active contribution history requires explicit source correction';end if;insert into public.retirement_contribution_history_commits values(i,u,r.plan_id,clock_timestamp());return r.projection;end$$;
create function public.retirement_history_void(i uuid,reason text,confirmed boolean) returns void language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin if not public.exception_owner(u) or confirmed is distinct from true or not exists(select 1 from public.retirement_contribution_history_commits where id=i and user_id=u) then raise exception 'Explicit owner source correction required';end if;insert into public.retirement_contribution_history_voids values(i,u,trim(reason)) on conflict(id) do nothing;end$$;
create function public.read_my_retirement_contribution_history() returns jsonb language plpgsql stable security definer set search_path='' as $$declare out_ jsonb:='[]';r record;v jsonb;begin if not public.exception_owner(auth.uid()) then return out_;end if;for r in select c.id,c.plan_id,w.manifest,w.projection from public.retirement_contribution_history_commits c join public.retirement_contribution_history_reviews w on w.id=c.id where c.user_id=auth.uid() and not exists(select 1 from public.retirement_contribution_history_voids z where z.id=c.id) loop begin v:=public.retirement_history_project(auth.uid(),r.plan_id,r.manifest);if v is distinct from r.projection then raise exception 'Source changed';end if;out_:=out_||jsonb_build_array(v||jsonb_build_object('id',r.id));exception when others then out_:=out_||jsonb_build_array(jsonb_build_object('id',r.id,'plan_id',r.plan_id,'status','held_source_changed','financial_posting',false));end;end loop;return out_;end$$;
revoke all on function public.retirement_history_project(uuid,uuid,jsonb),public.retirement_history_retain(uuid,uuid,uuid,jsonb,bytea[]),public.retirement_history_confirm(uuid,text,bytea[]),public.retirement_history_commit(uuid,text,boolean),public.retirement_history_void(uuid,text,boolean),public.read_my_retirement_contribution_history() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retirement_history_retain(uuid,uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.retirement_history_confirm(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.retirement_history_commit(uuid,text,boolean),public.retirement_history_void(uuid,text,boolean),public.read_my_retirement_contribution_history() to authenticated;


-- 091 recovered_retirement_mixed_budget
-- TEST ONLY owner-reviewed mixed protection/fee expense attribution. Original
-- bank/card transaction is not updated, inserted, deleted or reclassified.
create table public.retirement_mixed_budget_commits(event_id uuid primary key references public.retirement_provider_events(id),user_id uuid not null references auth.users(id),plan_id uuid not null references public.retirement_provider_plans(id),transaction_id uuid not null unique references public.transactions(id),source_book jsonb not null,allocations jsonb not null,source_allocation_ids jsonb not null,posted_date date not null,payment_minor bigint not null,principal_minor bigint not null,protection_minor bigint not null,fee_minor bigint not null,created_at timestamptz not null default clock_timestamp(),check(principal_minor>0 and protection_minor+fee_minor>0 and principal_minor+protection_minor+fee_minor=payment_minor));
create table public.retirement_mixed_budget_reversals(event_id uuid primary key references public.retirement_mixed_budget_commits(event_id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300),created_at timestamptz not null default clock_timestamp());
do $$declare t text;begin foreach t in array array['retirement_mixed_budget_commits','retirement_mixed_budget_reversals'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_mixed_retirement_budget before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.retirement_mixed_category_owned(u uuid,c text) returns boolean language plpgsql stable security definer set search_path='' as $$declare hit boolean;begin
 if trim(coalesce(c,''))='' or to_regclass('public.budgets') is null then return false;end if;
 execute 'select exists(select 1 from public.budgets b where to_jsonb(b)->>''user_id''=$1::text and to_jsonb(b)->>''category''=$2)' into hit using u,c;
 return hit and not exists(select 1 from public.budget_shares where (owner_user_id=u or shared_with_user_id=u) and (category is null or lower(trim(category)) in('all',lower(trim(c)))));
end$$;
create function public.retirement_mixed_budget_source(u uuid,eid uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$declare e public.retirement_provider_events%rowtype;t public.transactions%rowtype;p public.retirement_provider_plans%rowtype;principal bigint;protection bigint;fee bigint;members jsonb;begin
 if not public.exception_owner(u) then raise exception 'Approved owner required';end if;
 select * into e from public.retirement_provider_events x where x.id=eid and x.user_id=u and x.kind='payment' and not exists(select 1 from public.retirement_provider_event_voids z where z.id=x.id);
 if not found or e.payload->>'book_transaction_id' is null or jsonb_typeof(e.payload->'book_snapshot') is distinct from 'object' then raise exception 'Independent provider payment and exact existing source required';end if;
 select * into p from public.retirement_provider_plans where id=e.plan_id and user_id=u and currency='SAR';
 select * into t from public.transactions where id=(e.payload->>'book_transaction_id')::uuid and user_id=u and status='Approved' and type='expense' and amount*100=-e.amount_minor and date=e.source_date;
 if p.id is null or t.id is null or to_jsonb(t)-'updated_at' is distinct from (e.payload->'book_snapshot')-'updated_at' or not exists(select 1 from public.accounts where id=t."accountId" and user_id=u and currency='SAR' and type in('Checking','Savings','Credit','Cash')) then raise exception 'Exact native source preimage unavailable or unsupported FX';end if;
 if exists(select 1 from public.retirement_provider_recognitions where transaction_id=t.id) or exists(select 1 from public.original_refund_commits where t.id in(purchase_id,receipt_id)) or exists(select 1 from public.exceptional_movement_evidence z where z.transaction_id=t.id and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=z.id)) or public.exception_economic_other_claim(t.id,coalesce(e.payload->>'source_hash',e.document_sha),e.document_sha,e.ordinal) or t."transferGroupId" is not null or t.transfer_group_id is not null or t.reconciliation_adjustment_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or coalesce(t.note,'') similar to '%(__FINOVA_SPLITS__|installment)%' or public.exception_economic_reserved(t.category) or public.original_refund_category(t.category) or public.retirement_provider_neutral(t.category) or lower(trim(coalesce(t.category,''))) in('transfer','transfers','third-party outlay','third-party reimbursement','reconciliation adjustment','source movement (classification held)','rewards statement credit','rewards cash deposit') then raise exception 'Already classified or source-claimed movement remains held';end if;
 select coalesce(sum(amount_minor)filter(where kind='allocation_principal'),0),coalesce(sum(amount_minor)filter(where kind='allocation_protection'),0),coalesce(sum(amount_minor)filter(where kind='allocation_provider_fee'),0),coalesce(jsonb_agg(id::text order by id::text),'[]') into principal,protection,fee,members from public.retirement_provider_events z where z.cash_ref=e.id and z.user_id=u and z.kind in('allocation_principal','allocation_protection','allocation_provider_fee') and not exists(select 1 from public.retirement_provider_event_voids w where w.id=z.id);
 if principal<=0 or protection+fee<=0 or principal+protection+fee<>e.amount_minor then raise exception 'Complete independently verified mixed allocation required';end if;
 return jsonb_build_object('event_id',e.id,'plan_id',p.id,'transaction_id',t.id,'source_book',to_jsonb(t)-'updated_at','posted_date',t.date,'payment_minor',e.amount_minor::text,'principal_minor',principal::text,'protection_minor',protection::text,'fee_minor',fee::text,'source_allocation_ids',members,'currency','SAR','financial_posting',false,'raw_book_unchanged',true);
end$$;
create function public.retirement_mixed_budget_apply(p_event uuid,p_protection_category text,p_fee_category text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();v jsonb;t public.transactions%rowtype;old public.retirement_mixed_budget_commits%rowtype;p bigint;f bigint;alloc jsonb:='[]';begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit owner budget mapping required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.rewards_tx_links,public.retirement_provider_events,public.retirement_provider_event_voids,public.retirement_mixed_budget_commits in share row exclusive mode;
 if to_regclass('public.budgets') is not null then execute 'lock table public.budgets in share row exclusive mode';end if;
 select * into old from public.retirement_mixed_budget_commits where event_id=p_event and user_id=u;if found then if exists(select 1 from public.retirement_mixed_budget_reversals where event_id=p_event) then raise exception 'Reversed attribution requires independently reviewed successor';end if;if (select value->>'category' from jsonb_array_elements(old.allocations) where value->>'kind'='protection') is distinct from nullif(trim(p_protection_category),'') or (select value->>'category' from jsonb_array_elements(old.allocations) where value->>'kind'='provider_fee') is distinct from nullif(trim(p_fee_category),'') then raise exception 'Existing category mapping conflicts';end if;return jsonb_build_object('status','already_applied','financial_posting',false,'raw_book_unchanged',true);end if;
 v:=public.retirement_mixed_budget_source(u,p_event);select * into t from public.transactions where id=(v->>'transaction_id')::uuid and user_id=u;
 if public.exception_economic_shared_or_locked(u,t) or exists(select 1 from public.period_locks where user_id=u and year_month in(public.original_refund_cycle(t.date),public.original_refund_cycle(timezone('Asia/Riyadh',now())::date))) then raise exception 'Shared or locked source/budget period requires separate authorization';end if;
 p:=(v->>'protection_minor')::bigint;f:=(v->>'fee_minor')::bigint;
 if p>0 then if not public.retirement_mixed_category_owned(u,trim(p_protection_category)) then raise exception 'Explicit existing private protection budget category required';end if;alloc:=alloc||jsonb_build_array(jsonb_build_object('kind','protection','category',trim(p_protection_category),'minor',p::text));elsif nullif(trim(p_protection_category),'') is not null then raise exception 'No protection allocation exists';end if;
 if f>0 then if not public.retirement_mixed_category_owned(u,trim(p_fee_category)) then raise exception 'Explicit existing private provider-fee budget category required';end if;alloc:=alloc||jsonb_build_array(jsonb_build_object('kind','provider_fee','category',trim(p_fee_category),'minor',f::text));elsif nullif(trim(p_fee_category),'') is not null then raise exception 'No provider-fee allocation exists';end if;
 insert into public.retirement_mixed_budget_commits(event_id,user_id,plan_id,transaction_id,source_book,allocations,source_allocation_ids,posted_date,payment_minor,principal_minor,protection_minor,fee_minor) values(p_event,u,(v->>'plan_id')::uuid,t.id,v->'source_book',alloc,v->'source_allocation_ids',t.date,(v->>'payment_minor')::bigint,(v->>'principal_minor')::bigint,p,f);
 return v-'source_book'||jsonb_build_object('status','applied','allocations',alloc,'expense_minor',(p+f)::text,'financial_posting',false,'raw_book_unchanged',true);
end$$;
create function public.retirement_mixed_budget_reverse(p_event uuid,p_reason text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();m public.retirement_mixed_budget_commits%rowtype;t public.transactions%rowtype;x jsonb;begin if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit owner reversal required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.rewards_tx_links,public.retirement_mixed_budget_commits in share row exclusive mode;
 select * into m from public.retirement_mixed_budget_commits where event_id=p_event and user_id=u;if not found then raise exception 'Owner mixed attribution required';end if;if exists(select 1 from public.retirement_mixed_budget_reversals where event_id=p_event) then return jsonb_build_object('status','already_reversed','financial_posting',false,'raw_book_unchanged',true);end if;
 select * into t from public.transactions where id=m.transaction_id and user_id=u;if not found or to_jsonb(t)-'updated_at' is distinct from m.source_book or public.exception_economic_shared_or_locked(u,t) or exists(select 1 from public.period_locks where user_id=u and year_month in(public.original_refund_cycle(t.date),public.original_refund_cycle(timezone('Asia/Riyadh',now())::date))) then raise exception 'Source/period changed or locked/shared';end if;
 for x in select value from jsonb_array_elements(m.allocations) loop if not public.retirement_mixed_category_owned(u,x->>'category') then raise exception 'Mapped budget category now unavailable or shared';end if;end loop;
 insert into public.retirement_mixed_budget_reversals values(p_event,u,trim(p_reason));return jsonb_build_object('status','reversed','financial_posting',false,'raw_book_unchanged',true);
end$$;
create function public.guard_retirement_mixed_raw_book() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.retirement_mixed_budget_commits m where m.transaction_id=old.id and not exists(select 1 from public.retirement_mixed_budget_reversals z where z.event_id=m.event_id)) then if tg_op='DELETE' or to_jsonb(new)-'updated_at' is distinct from to_jsonb(old)-'updated_at' then raise exception 'Reverse active mixed budget attribution before modifying original source';end if;end if;if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger guard_retirement_mixed_raw_book before update or delete on public.transactions for each row execute function public.guard_retirement_mixed_raw_book();
create function public.guard_retirement_mixed_void() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.retirement_mixed_budget_commits m where (m.event_id=new.id or m.source_allocation_ids ? new.id::text) and not exists(select 1 from public.retirement_mixed_budget_reversals z where z.event_id=m.event_id)) then raise exception 'Reverse active mixed budget attribution before source correction';end if;return new;end$$;
create trigger guard_retirement_mixed_void before insert on public.retirement_provider_event_voids for each row execute function public.guard_retirement_mixed_void();
create function public.guard_retirement_mixed_duplicate_source() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);begin if exists(select 1 from public.retirement_mixed_budget_commits m join public.retirement_provider_events e on e.id=m.event_id where not exists(select 1 from public.retirement_mixed_budget_reversals z where z.event_id=m.event_id) and (m.transaction_id::text in(j->>'transaction_id',j->>'purchase_id',j->>'receipt_id') or (e.document_sha=j->>'document_sha256' and e.ordinal=j->>'source_ordinal') or (e.payload->>'source_hash' is not null and e.payload->>'source_hash' in(j->>'source_hash',j->>'obligation_hash')))) then raise exception 'Mixed retirement budget source already attributed';end if;return new;end$$;
do $$declare t text;begin foreach t in array array['third_party_reimbursement_claims','exceptional_movement_evidence','exception_economic_members','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_atm_duplicate_members','recovered_atm_duplicate_legacy','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy','recovered_native_bank_payroll_components','recovered_native_bank_payroll_legacy','recovered_merged_expense_legacy','recovered_merged_expense_new_members','recovered_merged_expense_transitions','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','recovered_card_export_members','recovered_card_export_legacy','recovered_card_merchant_reattribution_members','recovered_bnpl_lifecycle_members','original_refund_commits','retirement_provider_recognitions'] loop if to_regclass('public.'||t) is not null then execute format('create trigger guard_retirement_mixed_duplicate_source before insert on public.%I for each row execute function public.guard_retirement_mixed_duplicate_source()',t);end if;end loop;end$$;
create function public.read_my_retirement_mixed_budget() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();e record;m public.retirement_mixed_budget_commits%rowtype;v jsonb;x jsonb;state text;out jsonb:='[]';t public.transactions%rowtype;begin
 if not public.exception_owner(u) then return out;end if;
 for e in select id from public.retirement_provider_events where user_id=u and kind='payment' and payload->>'book_transaction_id' is not null loop
  select * into m from public.retirement_mixed_budget_commits where event_id=e.id and user_id=u;
  if found then
   state:=case when exists(select 1 from public.retirement_mixed_budget_reversals where event_id=e.id) then 'reversed' else 'applied' end;
   if state='applied' then
    begin v:=public.retirement_mixed_budget_source(u,e.id);if v->'source_book' is distinct from m.source_book or v->'source_allocation_ids' is distinct from m.source_allocation_ids then state:='stale';end if;exception when others then state:='stale';end;
    for x in select value from jsonb_array_elements(m.allocations) loop if not public.retirement_mixed_category_owned(u,x->>'category') then state:='stale';end if;end loop;
    select * into t from public.transactions where id=m.transaction_id and user_id=u;if not found or exists(select 1 from public.account_shares where account_id=t."accountId") or exists(select 1 from public.budget_shared_transactions where source_transaction_id=t.id) then state:='stale';end if;
   end if;
   out:=out||jsonb_build_array(jsonb_build_object('event_id',m.event_id,'plan_id',m.plan_id,'transaction_id',m.transaction_id,'posted_date',m.posted_date,'payment_minor',m.payment_minor::text,'principal_minor',m.principal_minor::text,'protection_minor',m.protection_minor::text,'fee_minor',m.fee_minor::text,'expense_minor',(m.protection_minor+m.fee_minor)::text,'allocations',m.allocations,'currency','SAR','status',state,'financial_posting',false,'raw_book_unchanged',true));
  else
   begin v:=public.retirement_mixed_budget_source(u,e.id);out:=out||jsonb_build_array(v-'source_book'||jsonb_build_object('status','ready_mapping','expense_minor',((v->>'protection_minor')::bigint+(v->>'fee_minor')::bigint)::text,'allocations','[]'::jsonb));exception when others then null;end;
  end if;
 end loop;return out;
end$$;
revoke all on function public.retirement_mixed_category_owned(uuid,text),public.retirement_mixed_budget_source(uuid,uuid),public.guard_retirement_mixed_raw_book(),public.guard_retirement_mixed_void(),public.guard_retirement_mixed_duplicate_source() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.retirement_mixed_budget_apply(uuid,text,text,boolean),public.retirement_mixed_budget_reverse(uuid,text,boolean),public.read_my_retirement_mixed_budget() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retirement_mixed_budget_apply(uuid,text,text,boolean),public.retirement_mixed_budget_reverse(uuid,text,boolean),public.read_my_retirement_mixed_budget() to authenticated;


-- 092 recovered_shared_budget_write_scope
-- TEST ONLY: restrictive boundary in addition to existing contributor policy.
-- No existing budget history or ledger rows edited. No new visibility granted.
create policy finova_shared_budget_insert_scope on public.budget_shared_transactions
as restrictive for insert to authenticated with check (
  contributor_user_id=(select auth.uid()) and owner_user_id<>contributor_user_id
  and exists(select 1 from public.budget_shares s where s.owner_user_id=budget_shared_transactions.owner_user_id
    and s.shared_with_user_id=budget_shared_transactions.contributor_user_id
    and (nullif(trim(s.category),'') is null or lower(trim(s.category)) in ('all', lower(trim(budget_shared_transactions.budget_category)))))
  and exists(select 1 from public.transactions t where t.id=budget_shared_transactions.source_transaction_id and t.user_id=budget_shared_transactions.contributor_user_id
    and t.type='expense' and coalesce(t.status,'Approved') in ('Approved','Pending')
    and coalesce(budget_shared_transactions.status,'Approved')=coalesce(t.status,'Approved')
    and t.date=budget_shared_transactions.transaction_date and t.description is not distinct from budget_shared_transactions.description
    and budget_shared_transactions.amount>0 and budget_shared_transactions.amount<=abs(t.amount))
);
create policy finova_shared_budget_update_scope on public.budget_shared_transactions
as restrictive for update to authenticated using (contributor_user_id=(select auth.uid())) with check (
  contributor_user_id=(select auth.uid()) and owner_user_id<>contributor_user_id
  and exists(select 1 from public.budget_shares s where s.owner_user_id=budget_shared_transactions.owner_user_id
    and s.shared_with_user_id=budget_shared_transactions.contributor_user_id
    and (nullif(trim(s.category),'') is null or lower(trim(s.category)) in ('all', lower(trim(budget_shared_transactions.budget_category)))))
  and exists(select 1 from public.transactions t where t.id=budget_shared_transactions.source_transaction_id and t.user_id=budget_shared_transactions.contributor_user_id
    and t.type='expense' and coalesce(t.status,'Approved') in ('Approved','Pending')
    and coalesce(budget_shared_transactions.status,'Approved')=coalesce(t.status,'Approved')
    and t.date=budget_shared_transactions.transaction_date and t.description is not distinct from budget_shared_transactions.description
    and budget_shared_transactions.amount>0 and budget_shared_transactions.amount<=abs(t.amount))
);
-- Serialize aggregate split checks by the actual source transaction. AFTER handles
-- PostgREST upsert without falsely counting both the replaced row and its replacement.
create function public.assert_shared_budget_mirror_source_total() returns trigger
language plpgsql security definer set search_path='' as $$
declare source_amount numeric; mirror_total numeric;
begin
  -- PostgREST default READ COMMITTED gives a fresh snapshot after the row lock.
  -- Reject other isolation levels rather than checking a potentially stale aggregate.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Shared budget mirror requires READ COMMITTED';
  end if;
  select abs(t.amount) into source_amount from public.transactions t
  where t.id=new.source_transaction_id and t.user_id=new.contributor_user_id
  for update;
  if not found then raise exception 'Source transaction required'; end if;
  select coalesce(sum(b.amount),0) into mirror_total from public.budget_shared_transactions b
  where b.owner_user_id=new.owner_user_id and b.contributor_user_id=new.contributor_user_id
    and b.source_transaction_id=new.source_transaction_id and coalesce(b.status,'Approved')<>'Rejected';
  if mirror_total>source_amount then raise exception 'Shared budget allocations exceed source transaction'; end if;
  return new;
end$$;
revoke all on function public.assert_shared_budget_mirror_source_total() from public,anon,authenticated;
create trigger finova_shared_budget_source_total after insert or update on public.budget_shared_transactions
for each row execute function public.assert_shared_budget_mirror_source_total();


-- 093 recovered_typed_recovery_tracker
-- TEST ONLY typed recovery classification; source reviews and real liabilities are not combined.
alter table public.reimbursement_payment_intents add column classification text not null default 'reimbursable_outlay' check(classification in('reimbursable_outlay','personal_loan_receivable'));
alter table public.recovery_case_followups drop constraint recovery_case_followups_scope_check;
alter table public.recovery_case_followups add constraint recovery_case_followups_scope_check check(scope in('verified_source_review','booked_claims','marked_payment','existing_liability'));
create function public.record_typed_recovery_intent(p_transaction uuid,p_counterparty text,p_amount text,p_due_date date,p_classification text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();t public.transactions%rowtype;i public.reimbursement_payment_intents%rowtype;n bigint;begin
 if p_classification not in('reimbursable_outlay','personal_loan_receivable') or not public.exception_owner(u) or p_amount!~'^\d{1,15}[.]\d{2}$' or trim(coalesce(p_counterparty,''))='' then raise exception 'Owner exact recoverable-payment marker required';end if;n:=(p_amount::numeric*100)::bigint;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into t from public.transactions where id=p_transaction and user_id=u and status='Approved' and type='expense' and amount<0 and -amount*100>=n and n>0;
 if not found or t."transferGroupId" is not null or t.transfer_group_id is not null or not exists(select 1 from public.accounts where id=t."accountId" and user_id=u and currency='SAR') then raise exception 'Exact existing own SAR payment required';end if;
 if exists(select 1 from public.exceptional_movement_evidence e where e.transaction_id=t.id and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id)) or exists(select 1 from public.third_party_reimbursement_claims j where j.transaction_id=t.id and j.reversed_at is null) then raise exception 'Payment already reviewed; use existing case';end if;
 select * into i from public.reimbursement_payment_intents where transaction_id=t.id;if found then if i.user_id=u and i.counterparty=trim(p_counterparty) and i.declared_minor=n and i.due_date is not distinct from p_due_date and i.classification=p_classification then return jsonb_build_object('status','already_marked','financial_posting',false);else raise exception 'Existing marker differs; review correction required';end if;end if;
 insert into public.reimbursement_payment_intents(id,user_id,transaction_id,counterparty,declared_minor,due_date,original_book,classification) values(gen_random_uuid(),u,t.id,trim(p_counterparty),n,p_due_date,to_jsonb(t)-'updated_at',p_classification);return jsonb_build_object('status','marked_unverified','financial_posting',false);
end$$;
create or replace function public.read_my_reimbursement_tracker() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r jsonb;c record;out jsonb:='[]';o bigint;b bigint;n bigint;remain bigint;state text;earliest date;duplicate boolean;follow jsonb;classification text;loan_verified boolean;due date;liab jsonb;native_minor bigint;begin
 if not public.exception_owner(u) then return out;end if;
 for r in select value from jsonb_array_elements(public.exception_list_cases()) where value->>'kind' in('third_party','lending') loop
  classification:=case when r->>'kind'='lending' then 'personal_loan_receivable' else 'reimbursable_outlay' end;
  duplicate:=exists(select 1 from public.exceptional_movement_evidence e join public.third_party_reimbursement_claims j on j.user_id=u and j.reversed_at is null and (e.source_hash=j.source_hash or (e.transaction_id is not null and e.transaction_id=j.transaction_id)) where e.case_id=(r->>'id')::uuid and e.user_id=u and not exists(select 1 from public.exceptional_movement_evidence_voids z where z.id=e.id));
  select min(source_date) into earliest from public.exceptional_movement_evidence e where e.case_id=(r->>'id')::uuid and e.kind='outlay' and not exists(select 1 from public.exceptional_movement_evidence_voids z where z.id=e.id);
  select to_jsonb(f)-'user_id' into follow from public.recovery_case_followups f where f.user_id=u and f.scope='verified_source_review' and f.case_id=(r->>'id')::uuid order by recorded_at desc,id desc limit 1;
  loan_verified:=classification='reimbursable_outlay' or (exists(select 1 from jsonb_array_elements(public.exception_economic_status()) x where x->>'case_id'=r->>'id' and x->>'status'='applied') and not exists(select 1 from jsonb_array_elements(public.exception_economic_status()) x where x->>'case_id'=r->>'id' and x->>'status'='applied' and (x->>'unresolved_recognition_held')::boolean));
  select case when count(*)=count(i.due_date) and count(distinct i.due_date)=1 then min(i.due_date) else null end into due from public.exceptional_movement_evidence e left join public.reimbursement_payment_intents i on i.transaction_id=e.transaction_id and i.user_id=e.user_id and i.classification=case when r->>'kind'='lending' then 'personal_loan_receivable' else 'reimbursable_outlay' end where e.case_id=(r->>'id')::uuid and e.user_id=u and e.kind='outlay' and not exists(select 1 from public.exceptional_movement_evidence_voids z where z.id=e.id);
  state:=case when duplicate then 'duplicate_review' when not loan_verified then 'loan_terms_or_settlement_held' else r->>'state' end;
  out:=out||jsonb_build_array(jsonb_build_object('case_id',r->>'id','scope','verified_source_review','classification',classification,'label',r->>'label','memo',r->>'memo','state',state,'outlay_minor',r->>'outlay_minor','received_minor',r->>'returned_minor','offset_minor',r->>'offset_minor','remaining_minor',case when duplicate or state not in('open','partial','settled') then null else r->>'remaining_minor' end,'unlinked_minor',r->>'unlinked_minor','oldest_outlay_date',earliest,'due_date',due,'followup',follow,'events',r->'events','new_cash_posting',false,'recognized_asset',false));
 end loop;
 for c in select * from public.third_party_reimbursement_cases where user_id=u loop
  select coalesce(sum(amount*100)filter(where kind='outlay'),0),coalesce(sum(amount*100)filter(where kind='receipt'),0),coalesce(sum(amount*100)filter(where kind='offset'),0),min(posted_date)filter(where kind='outlay') into o,b,n,earliest from public.third_party_reimbursement_claims j where j.user_id=u and j.case_id=c.id and reversed_at is null;
  duplicate:=exists(select 1 from public.third_party_reimbursement_claims j join public.exceptional_movement_evidence e on e.user_id=u and (e.source_hash=j.source_hash or (e.transaction_id is not null and e.transaction_id=j.transaction_id)) where j.user_id=u and j.case_id=c.id and j.reversed_at is null and not exists(select 1 from public.exceptional_movement_evidence_voids z where z.id=e.id));
  state:=case when duplicate then 'duplicate_review' when o=0 then 'evidence_or_settlement_held' when b+n>o then 'excess_review' when b+n=o then 'settled' when b+n=0 then 'open' else 'partial' end;remain:=case when state in('open','partial','settled') then o-b-n else null end;
  select to_jsonb(f)-'user_id' into follow from public.recovery_case_followups f where f.user_id=u and f.scope='booked_claims' and f.case_id=c.id order by recorded_at desc,id desc limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id',j.id,'kind',j.kind,'amount_minor',(j.amount*100)::bigint::text,'source_date',j.posted_date,'transaction_id',j.transaction_id,'label','Verified booked recovery claim','voided',j.reversed_at is not null) order by j.posted_date,j.id),'[]') into r from public.third_party_reimbursement_claims j where j.user_id=u and j.case_id=c.id;
  out:=out||jsonb_build_array(jsonb_build_object('case_id',c.id,'scope','booked_claims','classification','reimbursable_outlay','label',c.label,'memo',c.memo_note,'state',state,'outlay_minor',o::text,'received_minor',b::text,'offset_minor',n::text,'remaining_minor',remain::text,'unlinked_minor','0','oldest_outlay_date',earliest,'due_date',null,'followup',follow,'events',r,'new_cash_posting',false,'recognized_asset',false));
 end loop;
 for c in select i.*,t.date from public.reimbursement_payment_intents i join public.transactions t on t.id=i.transaction_id and t.user_id=i.user_id where i.user_id=u and not exists(select 1 from public.exceptional_movement_evidence e where e.transaction_id=i.transaction_id and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id)) and not exists(select 1 from public.third_party_reimbursement_claims j where j.transaction_id=i.transaction_id and j.reversed_at is null) loop
  select to_jsonb(f)-'user_id' into follow from public.recovery_case_followups f where f.user_id=u and f.scope='marked_payment' and f.case_id=c.id order by recorded_at desc,id desc limit 1;
  out:=out||jsonb_build_array(jsonb_build_object('case_id',c.id,'scope','marked_payment','classification',c.classification,'label',c.counterparty,'memo',case when c.classification='personal_loan_receivable' then 'Owner marked personal loan principal, awaiting independent lending terms and settlement review. No asset recognized.' else 'Owner marked reimbursable third-party payment, awaiting independent payment and settlement review. No economic reclassification.' end,'state','evidence_or_settlement_held','outlay_minor',((- (c.original_book->>'amount')::numeric)*100)::bigint::text,'declared_recoverable_minor',c.declared_minor::text,'received_minor',null,'offset_minor',null,'remaining_minor',null,'unlinked_minor',null,'oldest_outlay_date',c.date,'due_date',c.due_date,'followup',follow,'events',jsonb_build_array(jsonb_build_object('id',c.id,'kind','owner_marked_payment','amount_minor',c.declared_minor::text,'source_date',c.date,'label','Owner-marked reimbursable portion, source validation pending','voided',false,'transaction_id',c.transaction_id)),'new_cash_posting',false,'recognized_asset',false));
 end loop;
 -- Existing liabilities remain the only liability records; never create
 -- another receivable or liability from recovery tracking.
 if to_regclass('public.liabilities') is not null then
  for liab in execute 'select to_jsonb(l) from public.liabilities l where to_jsonb(l)->>''user_id''=$1::text and coalesce(trim(to_jsonb(l)->>''owner''),'''')='''' and to_jsonb(l)->>''type'' in(''Mortgage'',''Loan'',''Credit Card'',''Personal Loan'')' using u loop
   if coalesce(liab->>'status','Active') not in('Active','Paid') or coalesce(liab->>'amount','')!~'^-?[0-9]+([.][0-9]+)?$' then continue;end if;
   native_minor:=null;if (liab->>'amount')::numeric<=0 and -(liab->>'amount')::numeric*100=trunc(-(liab->>'amount')::numeric*100) and -(liab->>'amount')::numeric*100<=999999999999999 then native_minor:=(-(liab->>'amount')::numeric*100)::bigint;end if;
   if native_minor is null or native_minor=0 or liab->>'status'='Paid' then continue;end if;
   select to_jsonb(f)-'user_id' into follow from public.recovery_case_followups f where f.user_id=u and f.scope='existing_liability' and f.case_id=(liab->>'id')::uuid order by recorded_at desc,id desc limit 1;
   out:=out||jsonb_build_array(jsonb_build_object('case_id',liab->>'id','scope','existing_liability','classification','owed_liability','label',liab->>'name','memo','Existing recorded debt; source authority and provider due date are not assumed. Manage balance in Liabilities, not recovery tracking.','state','recorded_active_debt','recorded_balance_minor',native_minor::text,'outlay_minor',null,'received_minor',null,'offset_minor',null,'remaining_minor',null,'unlinked_minor',null,'oldest_outlay_date',null,'due_date',null,'followup',follow,'events','[]'::jsonb,'new_cash_posting',false,'recognized_asset',false));
  end loop;
 end if;return out;
end$$;

revoke all on function public.record_typed_recovery_intent(uuid,text,text,date,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.record_typed_recovery_intent(uuid,text,text,date,text) to authenticated;
create or replace function public.record_reimbursement_intent(p_transaction uuid,p_counterparty text,p_amount text,p_due_date date) returns jsonb language sql security definer set search_path='' as $$select public.record_typed_recovery_intent(p_transaction,p_counterparty,p_amount,p_due_date,'reimbursable_outlay')$$;
-- A loan marker cannot silently become a purchase reimbursement. Reversal in
-- the existing source workflow remains required before a new typed identity.
create function public.guard_typed_recovery_source() returns trigger language plpgsql security definer set search_path='' as $$declare k text;wanted text;begin
 if new.transaction_id is null then return new;end if;select classification into k from public.reimbursement_payment_intents where transaction_id=new.transaction_id and user_id=new.user_id;if not found then return new;end if;
 if tg_table_name='third_party_reimbursement_claims' then wanted:='reimbursable_outlay';else select case kind when 'lending' then 'personal_loan_receivable' when 'third_party' then 'reimbursable_outlay' else null end into wanted from public.exceptional_movement_cases where id=new.case_id and user_id=new.user_id;if not found then raise exception 'Unknown recovery case';end if;end if;
 if wanted is distinct from k then raise exception 'Typed recovery marker does not match source case; independent correction required';end if;return new;
end$$;
revoke all on function public.guard_typed_recovery_source() from public,anon,authenticated,service_role;
create trigger guard_typed_recovery_source before insert on public.exceptional_movement_evidence for each row execute function public.guard_typed_recovery_source();
create trigger guard_typed_recovery_claim before insert on public.third_party_reimbursement_claims for each row execute function public.guard_typed_recovery_source();
-- Stable server-generated in-app alerts, explicitly configured review/due
-- dates only. No inferred deadline, external delivery, schedule or cash.
create table public.typed_recovery_alert_configs(id uuid primary key,user_id uuid not null references auth.users(id),scope text not null,case_id uuid not null,review_on date,due_on date,enabled boolean not null,created_at timestamptz not null default clock_timestamp(),check(scope in('verified_source_review','booked_claims','marked_payment','existing_liability')),check(not enabled or review_on is not null or due_on is not null));
create table public.typed_recovery_alert_actions(id uuid primary key,user_id uuid not null references auth.users(id),alert_id text not null,action text not null check(action in('ack','snooze')),snoozed_until date,created_at timestamptz not null default clock_timestamp(),check((action='snooze')=(snoozed_until is not null)));
do $$declare t text;begin foreach t in array array['typed_recovery_alert_configs','typed_recovery_alert_actions'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_typed_recovery_alerts before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.configure_recovery_alert(p_id uuid,p_scope text,p_case uuid,p_review_on date,p_due_on date,p_enabled boolean,p_due_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();c jsonb;prior public.typed_recovery_alert_configs%rowtype;today date:=timezone('Asia/Riyadh',now())::date;begin
 if not public.exception_owner(u) or p_enabled is null or p_id is null then raise exception 'Approved owner configuration required';end if;select value into c from jsonb_array_elements(public.read_my_reimbursement_tracker()) where value->>'case_id'=p_case::text and value->>'scope'=p_scope;
 if not found or c->>'state'='settled' then raise exception 'Open recovery or existing active obligation required';end if;if p_enabled and p_review_on is null and p_due_on is null then raise exception 'Explicit review or confirmed due date required';end if;
 if p_review_on is not null and p_review_on<today then raise exception 'Review reminder date must be current or future';end if;if p_due_on is not null and p_due_confirmed is distinct from true then raise exception 'Agreed due date must be explicitly confirmed';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into prior from public.typed_recovery_alert_configs where id=p_id;
 if found then if prior.user_id=u and prior.scope=p_scope and prior.case_id=p_case and prior.review_on is not distinct from p_review_on and prior.due_on is not distinct from p_due_on and prior.enabled=p_enabled then return jsonb_build_object('status','already_configured','external_notification',false,'new_cash_posting',false);else raise exception 'Configuration identity conflict';end if;end if;
 insert into public.typed_recovery_alert_configs(id,user_id,scope,case_id,review_on,due_on,enabled) values(p_id,u,p_scope,p_case,p_review_on,p_due_on,p_enabled);
 return jsonb_build_object('status','configured','external_notification',false,'new_cash_posting',false);
end$$;
create function public.read_my_typed_recovery_alerts() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();today date:=timezone('Asia/Riyadh',now())::date;c jsonb;cfg public.typed_recovery_alert_configs%rowtype;f public.recovery_case_followups%rowtype;a public.typed_recovery_alert_actions%rowtype;d date;review_on date;due_on date;key text;kind text;ordinal int;out jsonb:='[]';dates date[];source_ids text[];configured boolean;begin
 if not public.exception_owner(u) then return out;end if;
 for c in select value from jsonb_array_elements(public.read_my_reimbursement_tracker()) where value->>'state'<>'settled' loop
  select * into cfg from public.typed_recovery_alert_configs x where x.user_id=u and x.scope=c->>'scope' and x.case_id=(c->>'case_id')::uuid order by created_at desc,id desc limit 1;configured:=found;
  if configured and not cfg.enabled then continue;end if;
  select * into f from public.recovery_case_followups x where x.user_id=u and x.scope=c->>'scope' and x.case_id=(c->>'case_id')::uuid order by recorded_at desc,id desc limit 1;
  -- The latest explicit follow-up date supersedes earlier review dates.
  review_on:=case when configured and (f.id is null or cfg.created_at>=f.recorded_at) then cfg.review_on else f.review_on end;due_on:=case when configured then cfg.due_on else null end;
  dates:=array[review_on,due_on];source_ids:=array[case when configured and (f.id is null or cfg.created_at>=f.recorded_at) then cfg.id::text else f.id::text end,cfg.id::text];
  for ordinal in 1..2 loop d:=dates[ordinal];if d is null or d>today or (ordinal=1 and review_on=due_on) then continue;end if;
   kind:=case when ordinal=1 then case when c->>'state' in('open','partial','recorded_active_debt') then 'followup' else 'evidence_review' end when c->>'state' not in('open','partial','recorded_active_debt') then 'evidence_review' when d=today then 'due' else 'overdue' end;
   -- Stable identity even when due becomes overdue; acknowledgments are not
   -- reset merely by another session or the passage of midnight.
   key:='recovery:'||(c->>'scope')||':'||(c->>'case_id')||':'||case when ordinal=1 then 'review' else 'due' end||':'||source_ids[ordinal]||':'||d::text;
   select * into a from public.typed_recovery_alert_actions x where x.user_id=u and x.alert_id=key order by created_at desc,id desc limit 1;
   out:=out||jsonb_build_array(jsonb_build_object('id',key,'scope',c->>'scope','case_id',c->>'case_id','classification',c->>'classification','label',c->>'label','state',c->>'state','date',d,'kind',kind,'acknowledged',coalesce(a.action='ack',false),'snoozed_until',case when a.action='snooze' then a.snoozed_until else null end,'active',not coalesce(a.action='ack',false) and not coalesce(a.action='snooze' and a.snoozed_until>today,false),'external_notification',false,'new_cash_posting',false,'remaining_minor',case when c->>'state' in('open','partial') then c->>'remaining_minor' else null end));
  end loop;
 end loop;return out;
end$$;
create function public.act_recovery_alert(p_id uuid,p_alert text,p_action text,p_snoozed_until date) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();a public.typed_recovery_alert_actions%rowtype;x jsonb;today date:=timezone('Asia/Riyadh',now())::date;begin
 if not public.exception_owner(u) or p_action not in('ack','snooze') or p_id is null then raise exception 'Approved owner alert action required';end if;if p_action='snooze' and (p_snoozed_until is null or p_snoozed_until<=today) or p_action='ack' and p_snoozed_until is not null then raise exception 'Future snooze date or acknowledgement required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into a from public.typed_recovery_alert_actions where id=p_id;if found then if a.user_id=u and a.alert_id=p_alert and a.action=p_action and a.snoozed_until is not distinct from p_snoozed_until then return jsonb_build_object('status','already_recorded','external_notification',false,'new_cash_posting',false);else raise exception 'Alert action identity conflict';end if;end if;
 select value into x from jsonb_array_elements(public.read_my_typed_recovery_alerts()) where value->>'id'=p_alert;if not found or (x->>'acknowledged')::boolean then raise exception 'Current unacknowledged alert required';end if;
 insert into public.typed_recovery_alert_actions(id,user_id,alert_id,action,snoozed_until) values(p_id,u,p_alert,p_action,p_snoozed_until);return jsonb_build_object('status','recorded','external_notification',false,'new_cash_posting',false);
end$$;
create function public.read_my_recovery_alert_configs() returns jsonb language sql stable security definer set search_path='' as $$select case when public.exception_owner(auth.uid()) then coalesce((select jsonb_agg(to_jsonb(c)-'user_id') from (select distinct on(scope,case_id) * from public.typed_recovery_alert_configs where user_id=auth.uid() order by scope,case_id,created_at desc,id desc)c),'[]') else '[]' end$$;
revoke all on function public.configure_recovery_alert(uuid,text,uuid,date,date,boolean,boolean),public.read_my_typed_recovery_alerts(),public.act_recovery_alert(uuid,text,text,date),public.read_my_recovery_alert_configs() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.configure_recovery_alert(uuid,text,uuid,date,date,boolean,boolean),public.read_my_typed_recovery_alerts(),public.act_recovery_alert(uuid,text,text,date),public.read_my_recovery_alert_configs() to authenticated;


-- 094 recovered_verified_bank_activity
-- TEST ONLY. Read-only source-faithful activity explorer. Existing independent
-- canonical bank proofs are revalidated on every call; no new tables or ledger writes.
create function public.read_my_verified_bank_activity() returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;a public.accounts%rowtype;c public.recovered_complete_bank_economic_commits%rowtype;ids uuid[];ledger jsonb;n int;net numeric;outrows jsonb:='[]';from_ date;through_ date;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only verified bank activity required';end if;
 for p in select value from jsonb_array_elements(public.read_my_complete_bank_economic_reconciliations()) loop
  if p->>'status'<>'complete_source_account_economic_ledger' then continue;end if;
  select * into a from public.accounts where id=(p->>'account_id')::uuid and user_id=u and type in('Checking','Savings') and currency='SAR';
  if not found then continue;end if;
  from_:=(p->>'issuer_start')::date;through_:=(p->>'owner_cutoff')::date;
  if jsonb_typeof(p->'economic_rows')='array' then
   select array_agg((x->>'id')::uuid) into ids from jsonb_array_elements(p->'economic_rows')x;
   if cardinality(ids)<>(p->>'canonical_row_count')::int then continue;end if;
   if exists(select 1 from jsonb_array_elements(p->'economic_rows') x where not exists(select 1 from public.transactions t where t.id=(x->>'id')::uuid and t.user_id=u and t."accountId"=a.id and t.status='Approved' and t.amount*100=(x->>'amount_minor')::numeric and t.date::date=(x->>'date')::date and t.category=x->>'category')) then continue;end if;
  else
   select * into c from public.recovered_complete_bank_economic_commits where user_id=u and account_id=a.id order by committed_at desc limit 1;
   if not found then continue;end if;
   select array_agg(m.transaction_id) into ids from public.recovered_complete_bank_economic_members m join public.transactions t on t.id=m.transaction_id and t.user_id=u and to_jsonb(t)=m.applied_book where m.review_id=c.review_id and m.account_id=a.id;
   if cardinality(ids)<>(p->>'source_count')::int then continue;end if;
  end if;
  if ids is null or cardinality(ids)<>(select count(distinct x) from unnest(ids)x) or exists(select 1 from public.transactions t where t.id=any(ids) and (t.amount*100<>trunc(t.amount*100) or t.date::date<from_ or t.date::date>through_)) then continue;end if;
  select count(*),sum(t.amount*100),jsonb_agg(jsonb_build_object('id',t.id,'date',t.date::date::text,'amount_minor',(t.amount*100)::numeric(30,0)::text,'type',t.type,'category',t.category,'budget_category',case when t."budgetCategory" is not null and t.budget_category is not null and t."budgetCategory"<>t.budget_category then null else coalesce(t."budgetCategory",t.budget_category) end,'has_split',strpos(coalesce(t.note,''),'__FINOVA_SPLITS__')>0,'description',t.description) order by t.date,t.id) into n,net,ledger from public.transactions t where t.id=any(ids) and t.user_id=u and t."accountId"=a.id and t.status='Approved';
  if n<>cardinality(ids) or net+(p->>'opening')::numeric*100<>(p->>'closing')::numeric*100 or a.balance<>(p->>'closing')::numeric then continue;end if;
  outrows:=outrows||jsonb_build_array(jsonb_build_object('status','verified_source_bank_activity','account_id',a.id,'account_name',a.name,'currency','SAR','issuer_start',from_::text,'issuer_end',p->>'issuer_end','owner_cutoff',through_::text,'source_count',(p->>'source_count')::int,'canonical_count',n,'opening_minor',((p->>'opening')::numeric*100)::numeric(30,0)::text,'closing_minor',((p->>'closing')::numeric*100)::numeric(30,0)::text,'net_minor',net::numeric(30,0)::text,'rows',ledger,'global_scope',false,'financial_posting',false));
 end loop;
 return outrows;
end$$;
revoke all on function public.read_my_verified_bank_activity() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_verified_bank_activity() to authenticated;


-- 095 reviewed_investment_lot_management
-- TEST ONLY. Owner-scoped discovery, not an economic posting or automatic repair.
-- Install after exact ordinary lot cache repair. Existing preview/CAS writer mandatory.
create function public.read_my_reviewed_investment_lot_candidates() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();outv jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and role='Admin' and approved=true and coalesce(signup_rejected,false)=false) then raise exception 'Approved owner Admin required.';end if;
 with base as (
  select s.id source_id,s.symbol,s.account_id,s.portfolio_id,p.name portfolio_name,a.balance,s.source_events,s.original_rows
  from public.exact_execution_evidence_commits s
  join public.accounts a on a.id=s.account_id and a.user_id=u and a.type='Investment' and a.currency='SAR' and nullif(trim(coalesce(a.owner,'')),'') is null
  join public.investment_portfolios p on p.id=s.portfolio_id and p.account_id=a.id and p.user_id=u and p.currency='USD' and nullif(trim(coalesce(p.owner,'')),'') is null
  where s.user_id=u and s.prior_audit_id is null and s.ledger_field_difference_count=0
  and not exists(select 1 from public.exact_execution_evidence_revocations v where v.commit_id=s.id)
  and not exists(select 1 from public.period_locks l where l.user_id=u and (l.year_month=to_char(timezone('Asia/Riyadh',now()),'YYYY-MM') or l.year_month in(select left(value->>'trade_date',7) from jsonb_array_elements(s.source_events))))
 ), anchored as (
  select b.*,r.id anchor_id,r.effective_date anchor_date,public.split_ledger_state(u,b.account_id,b.portfolio_id,b.symbol) st
  from base b join public.reconciliation_adjustments r on r.user_id=u and r.entity_type='account' and r.entity_id=b.account_id and r.effective_date=timezone('Asia/Riyadh',now())::date and r.mechanism='reconcile_balance' and r.status in('applied','noop') and r.reversed_by_adjustment_id is null and r.actual_value=b.balance
 ), eligible as (
  select a.source_id source_ref,a.anchor_id,a.symbol,a.portfolio_name,a.anchor_date,'apply'::text mode
  from anchored a where a.st->'rows' is not distinct from a.original_rows and a.st->'actions' is not distinct from 'null'::jsonb and jsonb_typeof(a.st->'holding')='object'
    and not exists(select 1 from public.exact_ordinary_lot_cache_repairs j where j.source_commit_id=a.source_id)
  union all
  select j.id source_ref,a.anchor_id,a.symbol,a.portfolio_name,a.anchor_date,'reverse' mode
  from anchored a join public.exact_ordinary_lot_cache_repairs j on j.user_id=u and j.source_commit_id=a.source_id and j.after_state=a.st
  where not exists(select 1 from public.exact_ordinary_lot_cache_reversals v where v.repair_id=j.id)
 )
 select coalesce(jsonb_agg(jsonb_build_object('source_id',source_ref,'anchor_id',anchor_id,'mode',mode,'symbol',symbol,'portfolio_name',portfolio_name,'anchor_date',anchor_date,'state','reviewed_source_current_cash_anchor_preview_required') order by portfolio_name,symbol,mode,anchor_id),'[]'::jsonb) into outv from eligible;
 return jsonb_build_object('state','reviewed_investment_lot_candidates','financial_posting',false,'aggregate_roi_authority',false,'candidates',outv);
end$$;
revoke all on function public.read_my_reviewed_investment_lot_candidates() from public,anon,authenticated,service_role;
grant execute on function public.read_my_reviewed_investment_lot_candidates() to authenticated;


-- 096 recovered_broker_dividend_notice
-- TEST ONLY: owner-sent broker dividend receipt notifications. Observation only, never ledger posting.
-- Notification timing is not issuer settlement time. Prior native amount display overlap is a candidate, not identity.
create table public.recovered_broker_dividend_notice_reviews(
 id uuid primary key, user_id uuid not null references auth.users(id), account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id), intake_actor uuid not null references auth.users(id),
 document_sha256 text not null check(document_sha256~'^[a-f0-9]{64}$'), plan jsonb not null, result jsonb not null,
 digest text not null unique check(digest~'^[a-f0-9]{64}$'), created_at timestamptz not null default now(),
 unique(user_id,account_id,document_sha256),check(user_id<>intake_actor));
create table public.recovered_broker_dividend_notice_confirmations(
 review_id uuid primary key references public.recovered_broker_dividend_notice_reviews(id),reviewer_actor uuid not null references auth.users(id),
 digest text not null, reviewed_at timestamptz not null default now());
alter table public.recovered_broker_dividend_notice_reviews enable row level security;
alter table public.recovered_broker_dividend_notice_confirmations enable row level security;
revoke all on public.recovered_broker_dividend_notice_reviews,public.recovered_broker_dividend_notice_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_broker_dividend_notice before update or delete on public.recovered_broker_dividend_notice_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_broker_dividend_notice_confirmation before update or delete on public.recovered_broker_dividend_notice_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();

create function public.project_recovered_broker_dividend_notice(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare a record;h record;r jsonb;oid uuid;pid uuid;amt numeric;total numeric:=0;seq int:=0;sym text;seen text[]:='{}';outrows jsonb:='[]';candidates jsonb;obs_date date;prior_cutoff date;native_count int;book_count int;
begin
 if u is null or jsonb_typeof(p)<>'object' or p-array['scope','account_id','portfolio_id','document_sha256','owner_message_id','observation_date','prior_source_cutoff','notices']<>'{}'::jsonb
 or p->>'scope' is distinct from 'owner_sent_dividend_notifications_not_settlement' or coalesce(p->>'document_sha256','')!~'^[0-9a-f]{64}$'
 or coalesce(p->>'owner_message_id','')='' or coalesce(p->>'observation_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(p->>'prior_source_cutoff','')!~'^\d{4}-\d{2}-\d{2}$'
 or jsonb_typeof(p->'notices') is distinct from 'array' or jsonb_array_length(p->'notices') not between 1 and 100 then raise exception 'Exact source notice plan required';end if;
 oid:=(p->>'account_id')::uuid;pid:=(p->>'portfolio_id')::uuid;obs_date:=(p->>'observation_date')::date;prior_cutoff:=(p->>'prior_source_cutoff')::date;
 if obs_date<=prior_cutoff then raise exception 'Notification observation after prior source cutoff required';end if;
 select ac.id,ac.name into a from public.accounts ac join public.investment_portfolios ip on ip.account_id=ac.id and ip.id=pid and ip.user_id=u where ac.id=oid and ac.user_id=u and ac.type='Investment' and ac.currency='SAR' and nullif(trim(coalesce(ac.owner,'')),'') is null and nullif(trim(coalesce(ip.owner,'')),'') is null;
 if not found then raise exception 'Owned native broker account required';end if;
 select count(*) into book_count from public.investment_transactions t where t.user_id=u and t.account_id=oid and t.portfolio_id=pid and t.type='dividend' and t.date<=prior_cutoff::text;
 select count(distinct f.legacy_transaction_id) into native_count from public.verified_native_nontrade_facts f join public.verified_native_nontrade_batches b on b.id=f.batch_id join public.investment_transactions t on t.id=f.legacy_transaction_id and t.account_id=f.account_id and t.portfolio_id=f.portfolio_id and t.user_id=f.user_id and t.type='dividend'
 where f.user_id=u and f.account_id=oid and f.portfolio_id=pid and f.kind='dividend_receipt' and (f.fact->>'source_date')::date<=prior_cutoff and not exists(select 1 from public.verified_native_nontrade_revocations z where z.batch_id=b.id);
 for r in select value from jsonb_array_elements(p->'notices') loop
  seq:=seq+1;sym:=r->>'symbol';
  if jsonb_typeof(r) is distinct from 'object' or r-array['ordinal','symbol','display_amount_sar','relative_notice_text']<>'{}'::jsonb or coalesce(r->>'ordinal','')<>seq::text or coalesce(sym,'')!~'^[A-Z0-9.\-]{1,20}$' or sym=any(seen)
  or jsonb_typeof(r->'display_amount_sar') is distinct from 'string' or coalesce(r->>'display_amount_sar','')!~'^[0-9]{1,12}[.][0-9]{2}$' or (r->>'display_amount_sar')::numeric<=0 or coalesce(r->>'relative_notice_text','')!~'^[0-9]{1,4}[mh] ago$' then raise exception 'Distinct source notice and displayed native amount required';end if;
  seen:=array_append(seen,sym);amt:=(r->>'display_amount_sar')::numeric;total:=total+amt;
  select h0.quantity::text quantity into h from public.holdings h0 where h0.user_id=u and h0.portfolio_id=pid and h0.symbol=sym and h0.quantity>0;
  if not found then raise exception 'Existing held symbol required';end if;
  -- Compare exact source receipts by display overlap only. No claim that prior source used truncation or rounding.
  select coalesce(jsonb_agg(jsonb_build_object('source_date',z.source_date,'exact_native_sar',z.exact_amount,'legacy_id',z.legacy_id,'source_hash',z.source_hash) order by z.source_date,z.legacy_id),'[]'::jsonb) into candidates from (
  select distinct f.fact->>'source_date' source_date,f.fact->>'source_receipt_sar' exact_amount,f.legacy_transaction_id legacy_id,f.source_hash
  from public.verified_native_nontrade_facts f join public.verified_native_nontrade_batches b on b.id=f.batch_id join public.investment_transactions t on t.id=f.legacy_transaction_id and t.user_id=f.user_id and t.account_id=f.account_id and t.portfolio_id=f.portfolio_id and t.type='dividend' and t.symbol=sym
  where f.user_id=u and f.account_id=oid and f.portfolio_id=pid and f.kind='dividend_receipt' and f.fact->>'symbol'=sym and (f.fact->>'source_date')::date<=prior_cutoff
  and abs((f.fact->>'source_receipt_sar')::numeric-amt)<0.01 and not exists(select 1 from public.verified_native_nontrade_revocations v where v.batch_id=b.id))z;
  outrows:=outrows||jsonb_build_array(r||jsonb_build_object('book_quantity_at_review',h.quantity,'prior_display_overlap_candidates',candidates,
    'settlement_identity','unconfirmed','new_receipt_confirmed',false,'financial_posting',false));
 end loop;
 return jsonb_build_object('status','reviewed_owner_dividend_notice_only','account_id',oid,'account_name',a.name,'observation_date',obs_date,'prior_source_cutoff',prior_cutoff,
 'notice_count',seq,'display_total_sar',total::text,'notices',outrows,'historical_book_dividends_through_cutoff',book_count,'historical_native_members_through_cutoff',native_count,
 'historical_coverage_complete',book_count=native_count,'cash_posted',false,'capital_changed',false,'historical_roi_changed',false,'settlement_dates_inferred',false);
end;$$;
revoke all on function public.project_recovered_broker_dividend_notice(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_broker_dividend_notice(p_id uuid,p_owner uuid,p_plan jsonb,p_original bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;d text;prior public.recovered_broker_dividend_notice_reviews%rowtype;
begin
 if actor is null or actor=p_owner or p_original is null or encode(sha256(p_original),'hex') is distinct from p_plan->>'document_sha256' then raise exception 'Original notice image bytes and independent custody required';end if;
 r:=public.project_recovered_broker_dividend_notice(p_owner,p_plan);
 d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,r)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_plan->>'account_id'),257001));
 select * into prior from public.recovered_broker_dividend_notice_reviews where id=p_id or (user_id=p_owner and account_id=(p_plan->>'account_id')::uuid and document_sha256=p_plan->>'document_sha256');
 if found then if prior.id=p_id and prior.intake_actor=actor and prior.digest=d then return d;end if;raise exception 'Conflicting existing source notice';end if;
 if exists(select 1 from public.recovered_broker_dividend_notice_reviews v where v.user_id=p_owner and v.account_id=(p_plan->>'account_id')::uuid and v.plan->>'owner_message_id'=p_plan->>'owner_message_id') then raise exception 'Duplicate owner notice message';end if;
 insert into public.recovered_broker_dividend_notice_reviews(id,user_id,account_id,portfolio_id,intake_actor,document_sha256,plan,result,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,(p_plan->>'portfolio_id')::uuid,actor,p_plan->>'document_sha256',p_plan,r,d);return d;
end;$$;
revoke all on function public.retain_recovered_broker_dividend_notice(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_broker_dividend_notice(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_broker_dividend_notice(p_id uuid,p_digest text,p_original bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();v public.recovered_broker_dividend_notice_reviews%rowtype;prior public.recovered_broker_dividend_notice_confirmations%rowtype;
begin
 select * into v from public.recovered_broker_dividend_notice_reviews where id=p_id for update;
 if not found or actor is null or actor in(v.intake_actor,v.user_id) or p_digest is distinct from v.digest or p_original is null or encode(sha256(p_original),'hex') is distinct from v.document_sha256 or public.project_recovered_broker_dividend_notice(v.user_id,v.plan) is distinct from v.result then raise exception 'Independent same-image confirmation and exact review scope required';end if;
 select * into prior from public.recovered_broker_dividend_notice_confirmations where review_id=p_id;
 if found then if prior.reviewer_actor=actor and prior.digest=v.digest then return v.result;end if;raise exception 'Conflicting exact source confirmation';end if;
 insert into public.recovered_broker_dividend_notice_confirmations(review_id,reviewer_actor,digest) values(p_id,actor,v.digest);return v.result;
end;$$;
revoke all on function public.confirm_recovered_broker_dividend_notice(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_broker_dividend_notice(uuid,text,bytea) to finova_source_reviewer;
create function public.read_my_recovered_broker_dividend_notices() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();v public.recovered_broker_dividend_notice_reviews%rowtype;r jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner-only notice review required';end if;
 for v in select s.* from public.recovered_broker_dividend_notice_reviews s join public.recovered_broker_dividend_notice_confirmations c on c.review_id=s.id and c.digest=s.digest and c.reviewer_actor not in(s.intake_actor,s.user_id) where s.user_id=u order by s.created_at desc loop
  if not exists(select 1 from public.accounts a where a.id=v.account_id and a.user_id=u) then continue;end if;
  r:=r||jsonb_build_array(v.result||jsonb_build_object('observation_id',v.id,'historical_review_only',true));
 end loop;return r;
end;$$;
revoke all on function public.read_my_recovered_broker_dividend_notices() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_broker_dividend_notices() to authenticated;



-- 097 recovered_broker_dividend_notice_resolution
-- TEST ONLY: resolve an independently reviewed broker notification from the owner's exact reply.
-- Native receipt fact is recorded exactly once, with explicit observation date, no settlement date,
-- no ledger cash, no new capital and no revaluation of previous historical cutoff.
create table public.recovered_broker_dividend_notice_resolutions(
 id uuid primary key,review_id uuid not null unique references public.recovered_broker_dividend_notice_reviews(id),
 user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),owner_message_id text not null,
 owner_message_sha256 text not null check(owner_message_sha256~'^[0-9a-f]{64}$'),plan jsonb not null,result jsonb not null,
 digest text not null unique check(digest~'^[0-9a-f]{64}$'),created_at timestamptz not null default now(),unique(user_id,owner_message_id),check(user_id<>intake_actor));
create table public.recovered_broker_dividend_notice_resolution_confirmations(
 resolution_id uuid primary key references public.recovered_broker_dividend_notice_resolutions(id),
 reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_broker_observed_native_dividend_receipts(
 resolution_id uuid not null references public.recovered_broker_dividend_notice_resolutions(id),review_id uuid not null references public.recovered_broker_dividend_notice_reviews(id),
 user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 ordinal integer not null check(ordinal>0),source_identity text not null unique check(source_identity~'^[a-f0-9]{64}$'),symbol text not null,
 observed_date date not null,amount_sar numeric not null check(amount_sar>0 and amount_sar=trunc(amount_sar,2)),
 state text not null check(state='owner_confirmed_receipt_ledger_posting_held'),
 primary key(review_id,ordinal),unique(user_id,account_id,portfolio_id,symbol,observed_date,amount_sar));
do $$declare t text;begin foreach t in array array['recovered_broker_dividend_notice_resolutions','recovered_broker_dividend_notice_resolution_confirmations','recovered_broker_observed_native_dividend_receipts'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_notice_resolution before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);
end loop;end$$;
create function public.project_recovered_broker_notice_resolution(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v public.recovered_broker_dividend_notice_reviews%rowtype;oldmark record;r jsonb;n jsonb;c jsonb;s text;seq int:=0;n_new int:=0;n_same int:=0;new_total numeric:=0;amt numeric;outrows jsonb:='[]';cand jsonb;seen int[]:='{}';source_id text;
begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['scope','notice_review_id','owner_message_id','owner_message_sha256','owner_reply_to_message_id','owner_confirmed_at','prior_mark_id','decisions']<>'{}'::jsonb
 or p->>'scope' is distinct from 'owner_confirmed_notice_identity_not_settlement_or_current_cash' or coalesce(p->>'owner_message_id','')='' or coalesce(p->>'owner_reply_to_message_id','')=''
 or coalesce(p->>'owner_message_sha256','')!~'^[0-9a-f]{64}$' or coalesce(p->>'owner_confirmed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?[+\-]\d{2}:\d{2}$' or jsonb_typeof(p->'decisions') is distinct from 'array' then raise exception 'Exact owner reply and full notice resolution required';end if;
 select a.* into v from public.recovered_broker_dividend_notice_reviews a join public.recovered_broker_dividend_notice_confirmations b on b.review_id=a.id and b.digest=a.digest and b.reviewer_actor not in(a.intake_actor,a.user_id) where a.id=(p->>'notice_review_id')::uuid and a.user_id=u;
 if not found or jsonb_array_length(p->'decisions')<>jsonb_array_length(v.result->'notices') or timezone('Asia/Riyadh',(p->>'owner_confirmed_at')::timestamptz)::date<(v.result->>'observation_date')::date then raise exception 'Prior independent notice review and all distinct decisions required';end if;
 select m.id,m.as_of_date,m.broker_cash,m.equities_value,m.net_capital,m.gain_loss,m.mark_hash into oldmark from public.broker_statement_snapshots m where m.id=(p->>'prior_mark_id')::uuid and m.user_id=u and m.account_id=v.account_id and m.portfolio_id=v.portfolio_id and m.currency='SAR' and m.as_of_date<(v.result->>'observation_date')::date and not exists(select 1 from public.broker_statement_snapshots z where z.supersedes_id=m.id);
 if not found then raise exception 'Independent historical dated broker mark required';end if;
 for r in select value from jsonb_array_elements(p->'decisions') loop
  seq:=seq+1;s:=r->>'decision';
  if jsonb_typeof(r) is distinct from 'object' or r-array['ordinal','decision','prior_source_hash']<>'{}'::jsonb or coalesce(r->>'ordinal','')<>seq::text or s not in('same_existing_native_receipt','new_native_receipt_owner_confirmed') then raise exception 'Distinct reviewed notice decision required';end if;
  n:=v.result->'notices'->(seq-1);if n->>'ordinal'<>seq::text then raise exception 'Original notice ordinal differs';end if;
  amt:=(n->>'display_amount_sar')::numeric;
  if s='same_existing_native_receipt' then
   if coalesce(r->>'prior_source_hash','')!~'^[0-9a-f]{64}$' then raise exception 'Exact previously reviewed source identity required';end if;
   select value into cand from jsonb_array_elements(n->'prior_display_overlap_candidates') where value->>'source_hash'=r->>'prior_source_hash';
   if not found or not exists(select 1 from public.verified_native_nontrade_facts f join public.investment_transactions t on t.id=f.legacy_transaction_id and t.type='dividend' and t.symbol=n->>'symbol' where f.user_id=u and f.account_id=v.account_id and f.portfolio_id=v.portfolio_id and f.kind='dividend_receipt' and f.source_hash=cand->>'source_hash' and f.legacy_transaction_id=(cand->>'legacy_id')::uuid and f.fact->>'source_receipt_sar'=cand->>'exact_native_sar' and not exists(select 1 from public.verified_native_nontrade_revocations z where z.batch_id=f.batch_id)) then raise exception 'Reviewed historical dividend source identity differs';end if;
   n_same:=n_same+1;outrows:=outrows||jsonb_build_array(jsonb_build_object('ordinal',seq,'symbol',n->>'symbol','decision',s,'display_amount_sar',n->>'display_amount_sar','prior_exact_native_sar',cand->>'exact_native_sar','prior_source_date',cand->>'source_date','prior_source_hash',cand->>'source_hash','incremental_native_receipt_sar','0.00','financial_posting',false));
  else
   if r ? 'prior_source_hash' then raise exception 'New receipt must not duplicate historical source';end if;
   -- Owner confirms new native receipt. Actual issuer settlement date, tax, gross and current cash remain unknown.
   source_id:=encode(sha256(convert_to(v.document_sha256||':'||seq::text,'UTF8')),'hex');
   n_new:=n_new+1;new_total:=new_total+amt;
   outrows:=outrows||jsonb_build_array(jsonb_build_object('ordinal',seq,'symbol',n->>'symbol','decision',s,'display_amount_sar',n->>'display_amount_sar','source_identity',source_id,'incremental_native_receipt_sar',amt::text,'observed_date',v.result->>'observation_date','settlement_date_known',false,'financial_posting',false));
  end if;
 end loop;
 return jsonb_build_object('status','owner_confirmed_native_receipt_source_resolved','notice_review_id',v.id,'account_id',v.account_id,'portfolio_id',v.portfolio_id,'observation_date',v.result->>'observation_date','decisions',outrows,
 'new_receipt_count',n_new,'same_receipt_count',n_same,'incremental_native_receipts_sar',new_total::text,
 'historical_mark_id',oldmark.id,'historical_as_of_date',oldmark.as_of_date,'historical_broker_cash_sar',oldmark.broker_cash::text,'historical_equities_sar',oldmark.equities_value::text,'historical_net_capital_sar',oldmark.net_capital::text,'historical_gain_sar',oldmark.gain_loss::text,
 'conditional_cash_if_no_other_movements_sar',(oldmark.broker_cash+new_total)::text,'current_cash_confirmed',false,'cash_posted',false,'capital_changed',false,'historical_roi_changed',false,'settlement_dates_inferred',false);
end;$$;
revoke all on function public.project_recovered_broker_notice_resolution(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_broker_notice_resolution(p_id uuid,p_owner uuid,p_plan jsonb,p_owner_text bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;d text;v public.recovered_broker_dividend_notice_resolutions%rowtype;
begin
 if actor is null or actor=p_owner or p_owner_text is null or encode(sha256(p_owner_text),'hex') is distinct from p_plan->>'owner_message_sha256' then raise exception 'Exact owner reply bytes and independent custody required';end if;
 r:=public.project_recovered_broker_notice_resolution(p_owner,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,r)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_plan->>'notice_review_id'),257002));
 select * into v from public.recovered_broker_dividend_notice_resolutions where id=p_id or review_id=(p_plan->>'notice_review_id')::uuid or (user_id=p_owner and owner_message_id=p_plan->>'owner_message_id');
 if found then if v.id=p_id and v.user_id=p_owner and v.intake_actor=actor and v.digest=d then return d;end if;raise exception 'Conflicting or duplicate owner notice resolution';end if;
 insert into public.recovered_broker_dividend_notice_resolutions(id,review_id,user_id,intake_actor,owner_message_id,owner_message_sha256,plan,result,digest) values(p_id,(p_plan->>'notice_review_id')::uuid,p_owner,actor,p_plan->>'owner_message_id',p_plan->>'owner_message_sha256',p_plan,r,d);return d;
end;$$;
revoke all on function public.retain_recovered_broker_notice_resolution(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_broker_notice_resolution(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_broker_notice_resolution(p_id uuid,p_digest text,p_owner_text bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();v public.recovered_broker_dividend_notice_resolutions%rowtype;prior public.recovered_broker_dividend_notice_resolution_confirmations%rowtype;n jsonb;
begin
 select * into v from public.recovered_broker_dividend_notice_resolutions where id=p_id for update;
 if not found or actor is null or actor in(v.user_id,v.intake_actor) or p_digest is distinct from v.digest or p_owner_text is null or encode(sha256(p_owner_text),'hex') is distinct from v.owner_message_sha256 or public.project_recovered_broker_notice_resolution(v.user_id,v.plan) is distinct from v.result then raise exception 'Independent exact owner reply and reviewed notice scope required';end if;
 select * into prior from public.recovered_broker_dividend_notice_resolution_confirmations where resolution_id=p_id;
 if found then if prior.reviewer_actor=actor and prior.digest=v.digest then return v.result;end if;raise exception 'Conflicting notice confirmation';end if;
 insert into public.recovered_broker_dividend_notice_resolution_confirmations(resolution_id,reviewer_actor,digest) values(p_id,actor,v.digest);
 for n in select value from jsonb_array_elements(v.result->'decisions') where value->>'decision'='new_native_receipt_owner_confirmed' loop
  insert into public.recovered_broker_observed_native_dividend_receipts(resolution_id,review_id,user_id,account_id,portfolio_id,ordinal,source_identity,symbol,observed_date,amount_sar,state) values(p_id,v.review_id,v.user_id,(v.result->>'account_id')::uuid,(v.result->>'portfolio_id')::uuid,(n->>'ordinal')::int,n->>'source_identity',n->>'symbol',(n->>'observed_date')::date,(n->>'incremental_native_receipt_sar')::numeric,'owner_confirmed_receipt_ledger_posting_held');
 end loop;return v.result;
end;$$;
revoke all on function public.confirm_recovered_broker_notice_resolution(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_broker_notice_resolution(uuid,text,bytea) to finova_source_reviewer;
create function public.read_my_recovered_broker_notice_resolutions() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();v public.recovered_broker_dividend_notice_resolutions%rowtype;r jsonb:='[]';n int;total numeric;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner-only receipt review required';end if;
 for v in select a.* from public.recovered_broker_dividend_notice_resolutions a join public.recovered_broker_dividend_notice_resolution_confirmations b on b.resolution_id=a.id and b.digest=a.digest and b.reviewer_actor not in(a.user_id,a.intake_actor) where a.user_id=u loop
  if not exists(select 1 from public.accounts a where a.id=(v.result->>'account_id')::uuid and a.user_id=u) then continue;end if;
  select count(*),coalesce(sum(amount_sar),0) into n,total from public.recovered_broker_observed_native_dividend_receipts where resolution_id=v.id and user_id=u;
  if n<>(v.result->>'new_receipt_count')::int or total<>(v.result->>'incremental_native_receipts_sar')::numeric then continue;end if;
  -- The stored prior source is dated; never substitute a derived amount for current balance.
  r:=r||jsonb_build_array(v.result||jsonb_build_object('resolution_id',v.id,'source_receipt_rows',n,'ledger_posting_held',true));
 end loop;return r;
end;$$;
revoke all on function public.read_my_recovered_broker_notice_resolutions() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_broker_notice_resolutions() to authenticated;



-- 098 recovered_broker_owner_dated_dividends
-- TEST ONLY: independently reviewed owner-reported dated broker cash dividends and confirmed current cash.
-- UL-type historical receipt is already included in the dated old cash, not a new cash movement.
-- Later confirmed receipt increases current cash once. Original native statement and marks remain immutable.
create table public.recovered_broker_owner_dated_dividend_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 notice_resolution_id uuid not null unique references public.recovered_broker_dividend_notice_resolutions(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,result jsonb not null,digest text not null unique,created_at timestamptz not null default now(),check(user_id<>intake_actor));
create table public.recovered_broker_owner_dated_dividend_confirmations(
 review_id uuid primary key references public.recovered_broker_owner_dated_dividend_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_broker_owner_dated_dividend_commits(
 review_id uuid primary key references public.recovered_broker_owner_dated_dividend_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 before_account jsonb not null,after_account jsonb not null,committed_at timestamptz not null default now());
create table public.recovered_broker_owner_dated_dividend_members(
 review_id uuid not null references public.recovered_broker_owner_dated_dividend_commits(review_id),account_id uuid not null references public.accounts(id),user_id uuid not null references auth.users(id),portfolio_id uuid not null references public.investment_portfolios(id),
 source_identity text primary key,transaction_id uuid not null unique references public.investment_transactions(id),source_row jsonb not null,applied_book jsonb not null,
 unique(user_id,account_id,portfolio_id,source_identity));
do $$declare t text;begin foreach t in array array['recovered_broker_owner_dated_dividend_reviews','recovered_broker_owner_dated_dividend_confirmations','recovered_broker_owner_dated_dividend_commits','recovered_broker_owner_dated_dividend_members'] loop
 execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_owner_dated_dividend before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);
end loop;end$$;
create function public.guard_recovered_broker_owner_dividend_book() returns trigger language plpgsql security definer set search_path='' as $$
begin if exists(select 1 from public.recovered_broker_owner_dated_dividend_members m where m.transaction_id=old.id) then raise exception 'Reviewed owner dated dividend immutable; independent supersession required';end if;return case when TG_OP='DELETE' then old else new end;end;$$;
revoke all on function public.guard_recovered_broker_owner_dividend_book() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_recovered_broker_owner_dividend_book before update or delete on public.investment_transactions for each row execute function public.guard_recovered_broker_owner_dividend_book();

create function public.project_recovered_owner_dated_dividends(u uuid,p jsonb,p_check_preimage boolean) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare res record;mark record;b record;ac record;r jsonb;oldr jsonb;members jsonb:='[]';sourceid text;seen text[]:='{}';n int:=0;historic numeric:=0;later numeric:=0;amt numeric;d date;obs date;cash numeric;old_div numeric;old_neutral numeric;old_count int;components numeric:=0;v jsonb;tid uuid;old_notice_historic int:=0;
begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['scope','account_id','portfolio_id','notice_resolution_id','mark_id','native_batch_id','expected_cash_sar','expected_account_version','voice_review_sha256','cash_message_sha256','cash_message_id','cash_observed_at','cash_components_sar','current_cash_sar','receipts']<>'{}'::jsonb
 or p->>'scope' is distinct from 'owner_reported_dated_dividends_and_confirmed_current_cash'
 or coalesce(p->>'voice_review_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'cash_message_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'cash_message_id','')='' or coalesce(p->>'cash_observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?[+\-]\d{2}:\d{2}$'
 or coalesce(p->>'current_cash_sar','')!~'^[0-9]{1,12}[.][0-9]{2}$' or coalesce(p->>'expected_cash_sar','')!~'^[0-9]{1,12}[.][0-9]{2}$'
 or jsonb_typeof(p->'receipts') is distinct from 'array' or jsonb_array_length(p->'receipts') not between 1 and 100 or jsonb_typeof(p->'cash_components_sar') is distinct from 'array' then raise exception 'Exact reviewed owner dated receipts and cash required';end if;
 obs:=timezone('Asia/Riyadh',(p->>'cash_observed_at')::timestamptz)::date;cash:=(p->>'current_cash_sar')::numeric;
 for v in select value from jsonb_array_elements(p->'cash_components_sar') loop if jsonb_typeof(v) is distinct from 'string' or v#>>'{}'!~'^[0-9]{1,12}(\.[0-9]{1,2})?$' then raise exception 'Exact owner supplied cash component required';end if;components:=components+(v#>>'{}')::numeric;end loop;
 if components<>cash then raise exception 'Exact cash component sum differs';end if;
 select x.result,x.review_id,x.user_id into res from public.recovered_broker_dividend_notice_resolutions x join public.recovered_broker_dividend_notice_resolution_confirmations c on c.resolution_id=x.id and c.digest=x.digest and c.reviewer_actor not in(x.user_id,x.intake_actor) where x.id=(p->>'notice_resolution_id')::uuid and x.user_id=u and x.result->>'account_id'=p->>'account_id' and x.result->>'portfolio_id'=p->>'portfolio_id';
 if not found then raise exception 'Prior reviewed dividend notice resolution required';end if;
 select s.* into mark from public.broker_statement_snapshots s where s.id=(p->>'mark_id')::uuid and s.user_id=u and s.account_id=(p->>'account_id')::uuid and s.portfolio_id=(p->>'portfolio_id')::uuid and s.currency='SAR' and not exists(select 1 from public.broker_statement_snapshots z where z.supersedes_id=s.id);
 if not found or mark.id::text<>res.result->>'historical_mark_id' or mark.broker_cash<>(p->>'expected_cash_sar')::numeric or mark.as_of_date>=obs or mark.gain_loss<>mark.equities_value+mark.broker_cash-mark.net_capital then raise exception 'Exact original same-cutoff historical mark required';end if;
 select x.* into b from public.verified_native_nontrade_batches x where x.id=(p->>'native_batch_id')::uuid and x.user_id=u and x.account_id=mark.account_id and x.portfolio_id=mark.portfolio_id and not exists(select 1 from public.verified_native_nontrade_revocations z where z.batch_id=x.id);
 if not found or b.source_end>=mark.as_of_date or b.expected_cash<>mark.broker_cash then raise exception 'Original independent statement cash cutoff required';end if;
 select count(*),sum((f.fact->>'source_receipt_sar')::numeric) into old_count,old_div from public.verified_native_nontrade_facts f join public.investment_transactions i on i.id=f.legacy_transaction_id and i.user_id=u and i.account_id=mark.account_id and i.portfolio_id=mark.portfolio_id and i.type='dividend' where f.batch_id=b.id and f.user_id=u and f.kind='dividend_receipt';
 if old_count<>(b.summary->>'dividend_count')::int or old_div<>(b.summary->>'native_dividend_receipts_sar')::numeric or old_count<>(select count(*) from public.investment_transactions i where i.user_id=u and i.account_id=mark.account_id and i.portfolio_id=mark.portfolio_id and i.type='dividend' and left(i.date,10)::date<=b.source_end) then raise exception 'Original native dividend membership differs';end if;
 old_neutral:=mark.broker_cash-b.source_statement_close;
 if old_neutral<>(b.summary->>'difference_current_available_minus_statement_close_sar')::numeric then raise exception 'Original historical neutral source difference differs';end if;
 if p_check_preimage then
  select * into ac from public.accounts where id=mark.account_id and user_id=u and type='Investment' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null;
  if not found or ac.balance<>mark.broker_cash or ac.updated_at is distinct from (p->>'expected_account_version')::timestamptz or exists(select 1 from public.account_shares s where s.account_id=mark.account_id) then raise exception 'Exact owned current book cash preimage required';end if;
 end if;
 for r in select value from jsonb_array_elements(p->'receipts') loop
  n:=n+1;d:=(r->>'owner_reported_date')::date;amt:=(r->>'amount_sar')::numeric;
  if jsonb_typeof(r) is distinct from 'object' or r-array['ordinal','symbol','amount_sar','owner_reported_date','owner_reported_time','prior_notice_source_identity','transaction_id']<>'{}'::jsonb or r->>'ordinal'<>n::text or coalesce(r->>'symbol','')!~'^[A-Z0-9.\-]{1,20}$'
  or coalesce(r->>'amount_sar','')!~'^[0-9]{1,12}[.][0-9]{2}$' or amt<=0 or coalesce(r->>'owner_reported_time','')!~'^([01][0-9]|2[0-3]):[0-5][0-9]$' or d<=b.source_end or d>obs
  or not exists(select 1 from public.holdings h where h.user_id=u and h.portfolio_id=mark.portfolio_id and h.symbol=r->>'symbol' and h.quantity>0) or (r->>'transaction_id')::uuid is null then raise exception 'Exact owner-reported native receipt date/time and symbol required';end if;
  if r ? 'prior_notice_source_identity' then
   select value into oldr from jsonb_array_elements(res.result->'decisions') where value->>'source_identity'=r->>'prior_notice_source_identity' and value->>'decision'='new_native_receipt_owner_confirmed';
   if not found or oldr->>'symbol'<>r->>'symbol' or (oldr->>'incremental_native_receipt_sar')::numeric<>amt or d>mark.as_of_date then raise exception 'Prior notification receipt correction identity differs';end if;
   sourceid:=r->>'prior_notice_source_identity';old_notice_historic:=old_notice_historic+1;
  else sourceid:=encode(sha256(convert_to((p->>'voice_review_sha256')||':'||n::text,'UTF8')),'hex');end if;
  if sourceid=any(seen) then raise exception 'Duplicate receipt source identity';end if;seen:=array_append(seen,sourceid);
  if p_check_preimage and (exists(select 1 from public.investment_transactions i where i.user_id=u and i.account_id=mark.account_id and i.type='dividend' and i.symbol=r->>'symbol' and left(i.date,10)::date between b.source_end+1 and obs) or exists(select 1 from public.investment_transactions where id=(r->>'transaction_id')::uuid)) then raise exception 'Possible existing dividend must be reviewed first';end if;
  if d<=mark.as_of_date then historic:=historic+amt;else later:=later+amt;end if;
  members:=members||jsonb_build_array(r||jsonb_build_object('source_identity',sourceid,'cash_effect_sar',case when d<=mark.as_of_date then '0.00' else amt::text end,'historical_mark_already_includes_cash',d<=mark.as_of_date,'date_basis','owner_reported_not_issuer_timestamp','native_currency','SAR'));
 end loop;
 if old_notice_historic<>(res.result->>'new_receipt_count')::int or cash<>mark.broker_cash+later then raise exception 'Prior notice corrected once and exact new cash bridge required; unexplained current cash held';end if;
 return jsonb_build_object('status','reviewed_owner_dated_native_dividend_bridge','account_id',mark.account_id,'portfolio_id',mark.portfolio_id,'notice_review_id',res.review_id,'notice_resolution_id',p->>'notice_resolution_id','historical_mark_id',mark.id,'historical_date',mark.as_of_date,'source_statement_end',b.source_end,'source_statement_cash_sar',b.source_statement_close::text,'original_native_dividends_sar',old_div::text,'historic_owner_receipts_sar',historic::text,'revised_historical_dividends_sar',(old_div+historic)::text,'original_neutral_sar',old_neutral::text,'revised_historical_neutral_sar',(old_neutral-historic)::text,'historical_cash_sar',mark.broker_cash::text,'historical_equities_sar',mark.equities_value::text,'historical_capital_sar',mark.net_capital::text,'historical_gain_sar',mark.gain_loss::text,'historical_roi_unchanged',true,'later_receipts_sar',later::text,'current_observed_cash_sar',cash::text,'current_cash_observed_at',p->>'cash_observed_at','current_equity_mark_available',false,'current_roi_available',false,'receipt_rows',members,'original_source_receipts_count',old_count,'qcom_or_other_prior_duplicates_excluded',res.result->'same_receipt_count','no_fake_fee_or_fx',true);
end;$$;
revoke all on function public.project_recovered_owner_dated_dividends(uuid,jsonb,boolean) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.retain_recovered_owner_dated_dividends(p_id uuid,p_owner uuid,p_plan jsonb,p_voice_review bytea,p_cash_message bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;d text;prior public.recovered_broker_owner_dated_dividend_reviews%rowtype;
begin
 if actor is null or actor=p_owner or p_voice_review is null or p_cash_message is null or encode(sha256(p_voice_review),'hex') is distinct from p_plan->>'voice_review_sha256' or encode(sha256(p_cash_message),'hex') is distinct from p_plan->>'cash_message_sha256' then raise exception 'Independent reviewed voice extract and original cash message required';end if;
 r:=public.project_recovered_owner_dated_dividends(p_owner,p_plan,true);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,r)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_plan->>'account_id'),257004));
 select * into prior from public.recovered_broker_owner_dated_dividend_reviews where id=p_id or notice_resolution_id=(p_plan->>'notice_resolution_id')::uuid;
 if found then if prior.id=p_id and prior.intake_actor=actor and prior.digest=d then return d;end if;raise exception 'Conflicting dated receipt review';end if;
 insert into public.recovered_broker_owner_dated_dividend_reviews(id,user_id,account_id,portfolio_id,notice_resolution_id,intake_actor,plan,result,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,(p_plan->>'portfolio_id')::uuid,(p_plan->>'notice_resolution_id')::uuid,actor,p_plan,r,d);return d;
end;$$;
revoke all on function public.retain_recovered_owner_dated_dividends(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_owner_dated_dividends(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_owner_dated_dividends(p_id uuid,p_digest text,p_voice_review bytea,p_cash_message bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();o public.recovered_broker_owner_dated_dividend_reviews%rowtype;pr public.recovered_broker_owner_dated_dividend_confirmations%rowtype;
begin
 select * into o from public.recovered_broker_owner_dated_dividend_reviews where id=p_id for update;
 if not found or actor is null or actor in(o.user_id,o.intake_actor) or p_digest is distinct from o.digest or p_voice_review is null or p_cash_message is null or encode(sha256(p_voice_review),'hex') is distinct from o.plan->>'voice_review_sha256' or encode(sha256(p_cash_message),'hex') is distinct from o.plan->>'cash_message_sha256' or public.project_recovered_owner_dated_dividends(o.user_id,o.plan,true) is distinct from o.result then raise exception 'Independent reviewed dated receipt confirmation required';end if;
 select * into pr from public.recovered_broker_owner_dated_dividend_confirmations where review_id=p_id;
 if found then if pr.reviewer_actor=actor and pr.digest=o.digest then return o.result;end if;raise exception 'Conflicting dated receipt confirmation';end if;
 insert into public.recovered_broker_owner_dated_dividend_confirmations values(p_id,actor,o.digest,now());return o.result;
end;$$;
revoke all on function public.confirm_recovered_owner_dated_dividends(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_owner_dated_dividends(uuid,text,bytea,bytea) to finova_source_reviewer;

create function public.recovered_owner_dated_dividend_anchor_matches(u uuid,a uuid,p uuid,h uuid) returns boolean language plpgsql stable security definer set search_path='' as $$
declare o record;n int;expected int;
begin
 select r.id,r.plan,r.result,c.after_account into o from public.recovered_broker_owner_dated_dividend_reviews r join public.recovered_broker_owner_dated_dividend_commits c on c.review_id=r.id and c.user_id=u join public.recovered_broker_owner_dated_dividend_confirmations k on k.review_id=r.id and k.digest=r.digest and k.reviewer_actor not in(r.user_id,r.intake_actor) where r.user_id=u and r.account_id=a and r.portfolio_id=p and r.result->>'historical_mark_id'=h::text;
 if not found then return null;end if;
 begin if public.project_recovered_owner_dated_dividends(u,o.plan,false) is distinct from o.result then return false;end if;exception when others then return false;end;
 expected:=jsonb_array_length(o.result->'receipt_rows');select count(*) into n from public.recovered_broker_owner_dated_dividend_members m join public.investment_transactions t on t.id=m.transaction_id and to_jsonb(t)=m.applied_book where m.review_id=o.id and m.user_id=u and m.account_id=a and m.portfolio_id=p;
 return n=expected and exists(select 1 from public.accounts x where x.id=a and x.user_id=u and x.balance=(o.result->>'current_observed_cash_sar')::numeric and to_jsonb(x)=o.after_account);
end;$$;
revoke all on function public.recovered_owner_dated_dividend_anchor_matches(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_owner_historical_dividend_member(u uuid,a uuid,p uuid,h uuid,t uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.recovered_broker_owner_dated_dividend_members m join public.investment_transactions i on i.id=m.transaction_id and to_jsonb(i)=m.applied_book join public.recovered_broker_owner_dated_dividend_commits c on c.review_id=m.review_id join public.recovered_broker_owner_dated_dividend_reviews r on r.id=m.review_id join public.recovered_broker_owner_dated_dividend_confirmations k on k.review_id=r.id and k.digest=r.digest and k.reviewer_actor not in(r.user_id,r.intake_actor) where m.user_id=u and m.account_id=a and m.portfolio_id=p and m.transaction_id=t and r.result->>'historical_mark_id'=h::text and m.source_row->'historical_mark_already_includes_cash'='true'::jsonb);
$$;
revoke all on function public.recovered_owner_historical_dividend_member(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.apply_recovered_owner_dated_dividends(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();o public.recovered_broker_owner_dated_dividend_reviews%rowtype;prior public.recovered_broker_owner_dated_dividend_commits%rowtype;r jsonb;before jsonb;after jsonb;book jsonb;tid uuid;actual numeric;mark_id uuid;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner only';end if;
 select * into o from public.recovered_broker_owner_dated_dividend_reviews where id=p_id and user_id=u for update;
 if not found or p_digest is distinct from o.digest or not exists(select 1 from public.recovered_broker_owner_dated_dividend_confirmations c where c.review_id=p_id and c.digest=o.digest and c.reviewer_actor not in(o.user_id,o.intake_actor)) then raise exception 'Independently confirmed receipt bundle required';end if;
 mark_id:=(o.result->>'historical_mark_id')::uuid;
 select * into prior from public.recovered_broker_owner_dated_dividend_commits where review_id=p_id;
 if found then if public.recovered_owner_dated_dividend_anchor_matches(u,o.account_id,o.portfolio_id,mark_id) then return o.result||jsonb_build_object('already_applied',true,'applied',true);end if;raise exception 'Existing receipt bridge now stale';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text||o.account_id::text,257004));
 select to_jsonb(a) into before from public.accounts a where id=o.account_id and user_id=u for update;
 if not found or public.project_recovered_owner_dated_dividends(u,o.plan,true) is distinct from o.result or exists(select 1 from public.period_locks l where l.user_id=u and (l.year_month=substring(o.result->>'current_cash_observed_at',1,7) or l.year_month in(select substring(v->>'owner_reported_date',1,7) from jsonb_array_elements(o.result->'receipt_rows')v))) then raise exception 'Current receipt preimage changed or period locked';end if;
 actual:=(o.result->>'current_observed_cash_sar')::numeric;
 update public.accounts set balance=actual,updated_at=now() where id=o.account_id and user_id=u;
 select to_jsonb(a) into after from public.accounts a where id=o.account_id and user_id=u;
 insert into public.recovered_broker_owner_dated_dividend_commits(review_id,user_id,account_id,before_account,after_account) values(p_id,u,o.account_id,before,after);
 for r in select value from jsonb_array_elements(o.result->'receipt_rows') loop
  tid:=(r->>'transaction_id')::uuid;
  insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,note,idempotency_key) values(tid,u,o.account_id,o.portfolio_id,r->>'owner_reported_date','dividend',r->>'symbol',0,0,(r->>'amount_sar')::numeric,'SAR','Owner-reported native dividend; no issuer timestamp/FX/gross inferred; cash effect '||(r->>'cash_effect_sar'),'owner-dated-dividend:'||(r->>'source_identity'));
  select to_jsonb(i) into book from public.investment_transactions i where i.id=tid and i.user_id=u;
  insert into public.recovered_broker_owner_dated_dividend_members(review_id,account_id,user_id,portfolio_id,source_identity,transaction_id,source_row,applied_book) values(p_id,o.account_id,u,o.portfolio_id,r->>'source_identity',tid,r,book);
 end loop;
 if not public.recovered_owner_dated_dividend_anchor_matches(u,o.account_id,o.portfolio_id,mark_id) then raise exception 'Exact final cash or receipt identity verification failed';end if;
 return o.result||jsonb_build_object('applied',true,'already_applied',false,'current_cash_applied',true,'cash_delta_sar',((after->>'balance')::numeric-(before->>'balance')::numeric)::text);
end;$$;
revoke all on function public.apply_recovered_owner_dated_dividends(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_owner_dated_dividends(uuid,text) to authenticated;

create function public.read_my_recovered_owner_dated_dividends() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o record;r jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner only';end if;
 for o in select x.id,x.result,x.account_id,x.portfolio_id from public.recovered_broker_owner_dated_dividend_reviews x join public.recovered_broker_owner_dated_dividend_commits c on c.review_id=x.id and c.user_id=u where x.user_id=u loop
  if public.recovered_owner_dated_dividend_anchor_matches(u,o.account_id,o.portfolio_id,(o.result->>'historical_mark_id')::uuid) then r:=r||jsonb_build_array(o.result||jsonb_build_object('review_id',o.id,'applied',true,'current_cash_confirmed',true));else r:=r||jsonb_build_array(jsonb_build_object('review_id',o.id,'notice_review_id',o.result->>'notice_review_id','status','owner_dated_dividend_bridge_stale','current_cash_confirmed',false));end if;
 end loop;return r;
end;$$;
revoke all on function public.read_my_recovered_owner_dated_dividends() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_owner_dated_dividends() to authenticated;



-- 099 finova_atomic_rewards_expiry
-- Candidate only. Depends on finova_scheduled_job_controls and rewards_domain.
-- Exact source lot expiry, single owner transaction/receipt; no cron install,
-- automatic enable, legacy earn fallback, cash posting, or external invocation.
create table public.finova_rewards_expiry_receipts(run_id uuid primary key references public.finova_job_runs(id),user_id uuid not null references auth.users(id),result jsonb not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_rewards_expiry_members(lot_id uuid primary key references public.rewards_lots(id),run_id uuid not null references public.finova_rewards_expiry_receipts(run_id),user_id uuid not null references auth.users(id),account_id uuid not null references public.rewards_accounts(id),earn_tx_id uuid not null references public.rewards_transactions(id),expiry_tx_id uuid not null unique references public.rewards_transactions(id),quantity numeric not null check(quantity>0),lot_before jsonb not null,earn_before jsonb not null,account_before jsonb not null,created_at timestamptz not null default clock_timestamp());
alter table public.finova_rewards_expiry_receipts enable row level security;alter table public.finova_rewards_expiry_members enable row level security;
revoke all on public.finova_rewards_expiry_receipts,public.finova_rewards_expiry_members from public,anon,authenticated,service_role;
create function public.finova_deny_expiry_audit_edit() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Automatic expiry audit is immutable';end$$;
create trigger immutable_expiry_receipt before update or delete on public.finova_rewards_expiry_receipts for each row execute function public.finova_deny_expiry_audit_edit();
create trigger immutable_expiry_member before update or delete on public.finova_rewards_expiry_members for each row execute function public.finova_deny_expiry_audit_edit();
create function public.finova_guard_expired_reward_source() returns trigger language plpgsql security definer set search_path='' as $$begin
 if tg_table_name='rewards_lots' and exists(select 1 from public.finova_rewards_expiry_members m where m.lot_id=old.id) then raise exception 'Expired lot requires independent audited successor';end if;
 if tg_table_name='rewards_transactions' and exists(select 1 from public.finova_rewards_expiry_members m where m.earn_tx_id=old.id or m.expiry_tx_id=old.id) then raise exception 'Reviewed expiry source requires independent audited successor';end if;
 if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger guard_expired_reward_lot before update or delete on public.rewards_lots for each row execute function public.finova_guard_expired_reward_source();
create trigger guard_expired_reward_tx before update or delete on public.rewards_transactions for each row execute function public.finova_guard_expired_reward_source();
-- Protect an account after a source-backed expiry from stale absolute client
-- balance writes. Manual changes need an exactly corresponding posted ledger
-- movement; a stale client's prior amount is not accepted as a new source.
create function public.finova_guard_expiry_account_balance() returns trigger language plpgsql security definer set search_path='' as $$declare net numeric;begin
 if new.current_balance is distinct from old.current_balance and exists(select 1 from public.finova_rewards_expiry_members m where m.account_id=old.id and m.user_id=old.user_id) then
  if new.user_id is distinct from old.user_id or exists(select 1 from public.rewards_transactions t where t.account_id=old.id and (t.user_id<>old.user_id or t.status<>'posted' or t.reverses_tx_id is not null or t.amount::text!~'^-?[0-9]+([.]\d+)?$')) then raise exception 'Reviewed expiry account requires an exact source-backed balance successor';end if;
  select coalesce(sum(case when t.transaction_type in('earn','transfer_in','adjust') then t.amount else -t.amount end),0) into net from public.rewards_transactions t where t.account_id=old.id and t.user_id=old.user_id and t.status='posted';
  if new.current_balance is distinct from net or net<0 then raise exception 'Reviewed expiry account requires an exact source-backed balance successor';end if;
 end if;return new;end$$;
create trigger guard_expiry_account_balance before update on public.rewards_accounts for each row execute function public.finova_guard_expiry_account_balance();
-- Only an externally authenticated service trigger may list enabled owner jobs.
create function public.list_service_finova_rewards_expiry_users() returns table(user_id uuid) language sql stable security definer set search_path='' as $$select p.user_id from public.finova_job_preferences p where p.job='rewards_expiry' and p.enabled and public.finova_job_owner(p.user_id) order by p.user_id$$;
create function public.execute_service_finova_rewards_expiry(p_user uuid,p_run uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare runv public.finova_job_runs%rowtype;prior jsonb;asof date;accountv public.rewards_accounts%rowtype;lotv public.rewards_lots%rowtype;earnv public.rewards_transactions%rowtype;due numeric;openqty numeric;ledger numeric;account_ids uuid[]:='{}';account_results jsonb:='[]';hold_count int:=0;soon int:=0;expired int:=0;eid uuid;result jsonb;ok boolean;valid boolean;begin
 if not public.finova_job_owner(p_user) or p_run is null then raise exception 'Approved owner rewards expiry required';end if;
 perform pg_advisory_xact_lock(hashtextextended('finova:job:'||p_user::text||':rewards_expiry',0));
 select * into runv from public.finova_job_runs r where r.id=p_run and r.user_id=p_user and r.job='rewards_expiry' for update;if not found then raise exception 'Scoped original rewards expiry claim required';end if;
 select r.result into prior from public.finova_rewards_expiry_receipts r where r.run_id=p_run and r.user_id=p_user;if found then return prior||jsonb_build_object('idempotent',true);end if;
 if runv.status<>'running' or runv.period<>public.finova_job_period('rewards_expiry',clock_timestamp()) then raise exception 'Current unfinished rewards expiry claim required';end if;asof:=runv.period;
 if not public.finova_service_job_still_enabled(p_user,p_run,'rewards_expiry') then
  result:=jsonb_build_object('status','held','reason',case when runv.claimed_at<clock_timestamp()-interval '15 minutes' then 'data_held' else 'paused_after_claim' end,'hold_detail',case when runv.claimed_at<clock_timestamp()-interval '15 minutes' then 'stale_claim' else 'paused_after_claim' end,'expired_lots',0,'expiring_within_30_days',0,'held_accounts',0,'accounts','[]'::jsonb);
  insert into public.finova_rewards_expiry_receipts values(p_run,p_user,result,clock_timestamp());if not public.finova_finish_job(p_user,p_run,'rewards_expiry','held',result->>'reason') then raise exception 'Rewards expiry claim completion failed';end if;return result;
 end if;
 -- Serialize against other reward-table writers. The complete before-state
 -- must reconcile from posted ledger AND open lots; old partially posted or
 -- manually asserted balances, missing lots, reversed/incomplete movements
 -- and conflicting prior expiry evidence are explicitly held, never guessed.
 lock table public.rewards_accounts,public.rewards_lots,public.rewards_transactions in share row exclusive mode;
 select count(*)::int into soon from public.rewards_lots l join public.rewards_accounts a on a.id=l.account_id and a.user_id=p_user and not a.archived where l.user_id=p_user and l.quantity_remaining>0 and l.expires_on between asof and asof+30;
 if exists(select 1 from public.rewards_lots l where l.user_id=p_user and l.quantity_remaining>0 and l.expires_on<asof and not exists(select 1 from public.rewards_accounts a where a.id=l.account_id and a.user_id=p_user)) then raise exception 'Cross-owner overdue reward lot';end if;
 for accountv in select a.* from public.rewards_accounts a where a.user_id=p_user and not a.archived and (exists(select 1 from public.rewards_lots l where l.user_id=p_user and l.account_id=a.id and l.quantity_remaining>0 and l.expires_on<asof) or exists(select 1 from public.rewards_transactions t where t.user_id=p_user and t.account_id=a.id and t.transaction_type in('earn','transfer_in') and t.status='posted' and t.expires_on<asof and not exists(select 1 from public.rewards_lots l where l.earn_tx_id=t.id and l.user_id=p_user and l.account_id=a.id))) order by a.id loop
  valid:=nullif(trim(coalesce(accountv.owner,'')),'') is null and accountv.current_balance::text~'^[0-9]+([.]\d+)?$' and accountv.current_balance>=0;
  select coalesce(sum(l.quantity_remaining),0),coalesce(sum(l.quantity_remaining) filter(where l.expires_on<asof),0) into openqty,due from public.rewards_lots l where l.user_id=p_user and l.account_id=accountv.id;
  select coalesce(sum(case when t.transaction_type in('earn','transfer_in','adjust') then t.amount else -t.amount end),0) into ledger from public.rewards_transactions t where t.user_id=p_user and t.account_id=accountv.id and t.status='posted';
  valid:=valid and openqty=accountv.current_balance and ledger=accountv.current_balance and due>0 and due<=accountv.current_balance;
  if exists(select 1 from public.rewards_transactions t where t.account_id=accountv.id and (t.user_id<>p_user or t.status<>'posted' or t.reverses_tx_id is not null or t.amount::text!~'^-?[0-9]+([.]\d+)?$' or (t.transaction_type<>'adjust' and t.amount<=0))) then valid:=false;end if;
  if exists(select 1 from public.rewards_lots l where l.account_id=accountv.id and (l.user_id<>p_user or l.quantity_remaining::text!~'^[0-9]+([.]\d+)?$' or l.quantity_remaining<0 or (select count(*) from public.rewards_lots z where z.earn_tx_id=l.earn_tx_id)<>1 or not exists(select 1 from public.rewards_transactions t where t.id=l.earn_tx_id and t.user_id=p_user and t.account_id=accountv.id and t.transaction_type in('earn','transfer_in') and t.status='posted' and t.amount>=l.quantity_remaining and t.amount>0 and t.expires_on is not distinct from l.expires_on))) then valid:=false;end if;
  if exists(select 1 from public.rewards_transactions t where t.user_id=p_user and t.account_id=accountv.id and t.transaction_type in('earn','transfer_in') and t.status='posted' and t.expires_on<asof and not exists(select 1 from public.rewards_lots l where l.earn_tx_id=t.id and l.user_id=p_user and l.account_id=accountv.id)) then valid:=false;end if;
  if exists(select 1 from public.rewards_lots l where l.user_id=p_user and l.account_id=accountv.id and l.quantity_remaining>0 and l.expires_on<asof and (exists(select 1 from public.finova_rewards_expiry_members m where m.lot_id=l.id) or exists(select 1 from public.rewards_transactions t where t.user_id=p_user and (t.idempotency_key='auto-expire-lot:'||l.id::text or t.idempotency_key like 'expire|lot|'||l.id::text||'|%')))) then valid:=false;end if;
  if not valid then hold_count:=hold_count+1;else account_ids:=array_append(account_ids,accountv.id);end if;
 end loop;
 -- All-or-none per owner run. A source ambiguity never silently partially
 -- mutates an owner's rewards or causes a legacy earn to expire again.
 if hold_count>0 then result:=jsonb_build_object('status','held','reason','data_held','expired_lots',0,'expiring_within_30_days',soon,'held_accounts',hold_count,'accounts','[]'::jsonb);insert into public.finova_rewards_expiry_receipts values(p_run,p_user,result,clock_timestamp());if not public.finova_finish_job(p_user,p_run,'rewards_expiry','held','data_held') then raise exception 'Rewards expiry claim completion failed';end if;return result;end if;
 -- Receipt exists within this same transaction so immutable source members can
 -- reference it. Its final result is inserted once after computing the plan.
 select count(*)::int into expired from public.rewards_lots l where l.user_id=p_user and l.account_id=any(account_ids) and l.quantity_remaining>0 and l.expires_on<asof;
 for accountv in select a.* from public.rewards_accounts a where a.user_id=p_user and a.id=any(account_ids) order by a.id loop
  select sum(l.quantity_remaining) into due from public.rewards_lots l where l.user_id=p_user and l.account_id=accountv.id and l.quantity_remaining>0 and l.expires_on<asof;
  account_results:=account_results||jsonb_build_array(jsonb_build_object('account_id',accountv.id,'unit',accountv.unit_label,'reward_type',accountv.reward_type,'before_quantity',accountv.current_balance::text,'expired_quantity',due::text,'after_quantity',(accountv.current_balance-due)::text));
 end loop;
 result:=jsonb_build_object('status','succeeded','reason',case when expired=0 then 'no_due_work' else 'completed' end,'expired_lots',expired,'expiring_within_30_days',soon,'held_accounts',0,'accounts',account_results);insert into public.finova_rewards_expiry_receipts values(p_run,p_user,result,clock_timestamp());
 for accountv in select a.* from public.rewards_accounts a where a.user_id=p_user and a.id=any(account_ids) order by a.id loop
  due:=0;
  for lotv in select l.* from public.rewards_lots l where l.user_id=p_user and l.account_id=accountv.id and l.quantity_remaining>0 and l.expires_on<asof order by l.expires_on,l.id loop
   select * into strict earnv from public.rewards_transactions t where t.id=lotv.earn_tx_id and t.user_id=p_user and t.account_id=accountv.id;
   insert into public.rewards_transactions(user_id,account_id,transaction_type,amount,fiat_equivalent,effective_date,note,reason,idempotency_key,status) values(p_user,accountv.id,'expire',lotv.quantity_remaining,0,asof,'Automatic source-lot expiry; no cash transaction','Verified remaining source lot expired','auto-expire-lot:'||lotv.id::text,'posted') returning id into eid;
   update public.rewards_lots l set quantity_remaining=0 where l.id=lotv.id and l.user_id=p_user and l.account_id=accountv.id and l.quantity_remaining=lotv.quantity_remaining;if not found then raise exception 'Rewards lot changed during expiry';end if;
   insert into public.finova_rewards_expiry_members(lot_id,run_id,user_id,account_id,earn_tx_id,expiry_tx_id,quantity,lot_before,earn_before,account_before) values(lotv.id,p_run,p_user,accountv.id,earnv.id,eid,lotv.quantity_remaining,to_jsonb(lotv),to_jsonb(earnv),to_jsonb(accountv));due:=due+lotv.quantity_remaining;
  end loop;
  update public.rewards_accounts a set current_balance=a.current_balance-due,updated_at=clock_timestamp() where a.id=accountv.id and a.user_id=p_user and a.current_balance=accountv.current_balance and a.current_balance>=due;if not found then raise exception 'Rewards balance changed during expiry';end if;
  if (select coalesce(sum(l.quantity_remaining),0) from public.rewards_lots l where l.user_id=p_user and l.account_id=accountv.id) is distinct from accountv.current_balance-due then raise exception 'Exact reward lot close differs';end if;
 end loop;
 if not public.finova_finish_job(p_user,p_run,'rewards_expiry','succeeded',result->>'reason') then raise exception 'Rewards expiry claim completion failed';end if;return result;
end$$;
revoke all on function public.finova_deny_expiry_audit_edit(),public.finova_guard_expired_reward_source(),public.finova_guard_expiry_account_balance(),public.list_service_finova_rewards_expiry_users(),public.execute_service_finova_rewards_expiry(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.list_service_finova_rewards_expiry_users(),public.execute_service_finova_rewards_expiry(uuid,uuid) to service_role;
-- Enable permission only after atomic worker is present; never change existing preferences.
create or replace function public.finova_job_catalog() returns table(job text,cadence text,trigger_kind text,execution_ready boolean,hold_reason text) language sql immutable set search_path='' as $$values ('weekly_digest','Weekly · Monday period (Asia/Riyadh)','External trigger not verified',true,null::text),('rewards_expiry','Daily (Asia/Riyadh)','External trigger not verified',true,'Only exact reconciled source lots expire. Incomplete/legacy evidence is held without mutation.'),('net_worth_snapshot','Monthly (Asia/Riyadh)','On app login / readiness',true,null::text),('recurring_due','Daily (Asia/Riyadh)','On app login / readiness',true,null::text)$$;


-- 100 recovered_bnpl_lifecycle
-- TEST ONLY. Exact source-linked provider lifecycle. The financial transaction is already
-- posted in the user's account; this module never creates or rewrites bank cash or expense.
create table public.bnpl_lifecycle_plans(plan_id uuid primary key references public.installment_plans(id),user_id uuid not null,liability_id uuid not null unique references public.liabilities(id),imported_id uuid unique references public.imported_installment_obligations(id),provider text not null,currency text not null,source_identity text not null,original_schedule jsonb not null,unique(user_id,provider,source_identity));
create table public.bnpl_lifecycle_states(plan_id uuid primary key references public.bnpl_lifecycle_plans(plan_id),version bigint not null default 0,schedule jsonb not null,wallet_minor bigint not null default 0 check(wallet_minor>=0),pending_refund_minor bigint not null default 0 check(pending_refund_minor>=0),refund_cases jsonb not null default '{}'::jsonb);
create table public.bnpl_lifecycle_events(id uuid primary key,plan_id uuid not null references public.bnpl_lifecycle_plans(plan_id),user_id uuid not null,provider_reference text not null,source_sha text not null check(source_sha~'^[0-9a-f]{64}$'),source_occurrence integer not null check(source_occurrence>0),kind text not null,amount_minor bigint not null check(amount_minor>=0),financial_transaction_id uuid unique,financial_transaction_before jsonb,prior_event_id uuid unique references public.bnpl_lifecycle_events(id),request jsonb not null,before_state jsonb not null,after_state jsonb not null,created_at timestamptz not null default now(),unique(user_id,source_sha,source_occurrence),unique(plan_id,provider_reference,kind));
create table public.bnpl_lifecycle_permits(plan_id uuid primary key,xid bigint not null);
do $$declare t text;begin foreach t in array array['bnpl_lifecycle_plans','bnpl_lifecycle_states','bnpl_lifecycle_events','bnpl_lifecycle_permits'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);end loop;end$$;
create trigger immutable_bnpl_lifecycle_plans before update or delete on public.bnpl_lifecycle_plans for each row execute function public.deny_exact_execution_evidence_mutation();create trigger immutable_bnpl_lifecycle_events before update or delete on public.bnpl_lifecycle_events for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.bnpl_admin() returns uuid language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();begin if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner admin required';end if;return u;end$$;
revoke all on function public.bnpl_admin() from public,anon,authenticated,service_role;
create function public.bnpl_remaining(s jsonb) returns bigint language sql immutable set search_path='' as $$select coalesce(sum((value->>'remaining_minor')::bigint),0)::bigint from jsonb_array_elements(s)$$;
create function public.bnpl_state(p uuid) returns jsonb language sql stable security definer set search_path='' as $$select to_jsonb(x) from public.bnpl_lifecycle_states x where plan_id=p$$;
revoke all on function public.bnpl_state(uuid) from public,anon,authenticated,service_role;
create function public.bnpl_assert_cache(p uuid) returns void language plpgsql stable security definer set search_path='' as $$declare a record;x jsonb;s jsonb;i record;begin select l.*,st.schedule,st.wallet_minor into a from public.bnpl_lifecycle_plans l join public.bnpl_lifecycle_states st on st.plan_id=l.plan_id where l.plan_id=p;if not found then raise exception 'Lifecycle plan missing';end if;if not exists(select 1 from public.liabilities where id=a.liability_id and user_id=a.user_id and amount*100=-public.bnpl_remaining(a.schedule)) or (select count(*) from public.installments where plan_id=p)<>jsonb_array_length(a.schedule) then raise exception 'Lifecycle liability/schedule stale';end if;for x in select value from jsonb_array_elements(a.schedule) loop select * into i from public.installments where id=(x->>'id')::uuid and plan_id=p;if not found or i.due_date<>(x->>'due')::date or i.amount_minor<>(x->>'original_minor')::bigint or i.status::text<>x->>'status' or i.metadata->>'bnpl_remaining_minor' is distinct from x->>'remaining_minor' then raise exception 'Lifecycle installment cache stale';end if;end loop;end$$;
revoke all on function public.bnpl_assert_cache(uuid) from public,anon,authenticated,service_role;
create function public.bnpl_sync_cache(p uuid,s jsonb) returns void language plpgsql security definer set search_path='' as $$declare a public.bnpl_lifecycle_plans%rowtype;x jsonb;remaining bigint;begin select * into a from public.bnpl_lifecycle_plans where plan_id=p;remaining:=public.bnpl_remaining(s);insert into public.bnpl_lifecycle_permits values(p,txid_current());if a.imported_id is not null then insert into public.imported_installment_write_permits values(a.imported_id,txid_current());end if;
 for x in select value from jsonb_array_elements(s) loop update public.installments set due_date=(x->>'due')::date,status=(x->>'status')::public.installment_status,paid_at=case when x->>'status'='PAID' then coalesce((x->>'paid_at')::timestamptz,now()) else null end,metadata=metadata||jsonb_build_object('bnpl_remaining_minor',x->>'remaining_minor') where id=(x->>'id')::uuid and plan_id=p;end loop;
 update public.liabilities set amount=-remaining::numeric/100,status=case when remaining=0 then 'Paid' else 'Active' end where id=a.liability_id and user_id=a.user_id;
 update public.installment_plans set status=(case when remaining=0 then 'COMPLETED' else 'ACTIVE' end)::public.installment_plan_status,closed_at=case when remaining=0 then now() else null end where id=p and user_id=a.user_id;
 if a.imported_id is not null then delete from public.imported_installment_write_permits where obligation_id=a.imported_id;end if;delete from public.bnpl_lifecycle_permits where plan_id=p;end$$;
revoke all on function public.bnpl_sync_cache(uuid,jsonb) from public,anon,authenticated,service_role;
create function public.guard_bnpl_lifecycle_cache() returns trigger language plpgsql security definer set search_path='' as $$declare oj jsonb;nj jsonb;p uuid;begin if TG_OP<>'INSERT' then oj:=to_jsonb(OLD);end if;if TG_OP<>'DELETE' then nj:=to_jsonb(NEW);end if;select plan_id into p from public.bnpl_lifecycle_plans where (TG_TABLE_NAME='installment_plans' and plan_id::text in(oj->>'id',nj->>'id')) or (TG_TABLE_NAME='installments' and plan_id::text in(oj->>'plan_id',nj->>'plan_id')) or (TG_TABLE_NAME='liabilities' and liability_id::text in(oj->>'id',nj->>'id'));if p is not null and not exists(select 1 from public.bnpl_lifecycle_permits where plan_id=p and xid=txid_current()) then raise exception 'Use evidence-linked BNPL lifecycle';end if;if TG_OP='DELETE' then return OLD;end if;return NEW;end$$;
revoke all on function public.guard_bnpl_lifecycle_cache() from public,anon,authenticated,service_role;
do $$declare t text;begin foreach t in array array['installment_plans','installments','liabilities'] loop execute format('create trigger guard_bnpl_lifecycle_cache before insert or update or delete on public.%I for each row execute function public.guard_bnpl_lifecycle_cache()',t);end loop;end$$;
create function public.enroll_imported_bnpl_lifecycle(p_obligation uuid) returns uuid language plpgsql security definer set search_path='' as $$declare u uuid:=public.bnpl_admin();o public.imported_installment_obligations%rowtype;s jsonb;i record;l record;begin select * into o from public.imported_installment_obligations where id=p_obligation and user_id=u for update;if not found then raise exception 'Owned imported obligation required';end if;if exists(select 1 from public.bnpl_lifecycle_plans where imported_id=o.id) then perform public.bnpl_assert_cache(o.plan_id);return o.plan_id;end if;select * into i from public.installments where id=o.installment_id and plan_id=o.plan_id;select * into l from public.liabilities where id=o.liability_id and user_id=u;if i.amount_minor<>o.observed_minor or i.status<>'SCHEDULED' or l.amount*100<>-o.observed_minor then raise exception 'Existing obligation no longer matches original source';end if;s:=jsonb_build_array(jsonb_build_object('id',i.id,'sequence',o.provider_sequence,'due',i.due_date,'original_minor',i.amount_minor,'remaining_minor',i.amount_minor::text,'status','SCHEDULED','paid_at',null));insert into public.bnpl_lifecycle_plans values(o.plan_id,u,o.liability_id,o.id,o.provider::text,'SAR',o.source_sha256||':'||o.source_ordinal,s);insert into public.bnpl_lifecycle_states(plan_id,schedule) values(o.plan_id,s);perform public.bnpl_sync_cache(o.plan_id,s);perform public.bnpl_assert_cache(o.plan_id);return o.plan_id;end$$;
create function public.create_bnpl_lifecycle_plan(p_id uuid,p_provider text,p_currency text,p_order text,p_description text,p_category text,p_rows jsonb) returns uuid language plpgsql security definer set search_path='' as $$declare u uuid:=public.bnpl_admin();x jsonb;s jsonb:='[]';n int:=0;minor bigint;total bigint:=0;i uuid;l uuid:=gen_random_uuid();prior public.bnpl_lifecycle_plans%rowtype;begin if p_id is null or p_provider not in('TAMARA','TABBY','OTHER') or p_currency not in('SAR','USD') or coalesce(trim(p_order),'')='' or coalesce(trim(p_description),'')='' or coalesce(trim(p_category),'')='' or jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows) not between 1 and 48 then raise exception 'Exact new plan source and schedule required';end if;select * into prior from public.bnpl_lifecycle_plans where user_id=u and provider=p_provider and source_identity=p_order;if found then if prior.plan_id=p_id and prior.currency=p_currency and (select metadata->>'description' from public.installment_plans where id=p_id)=p_description and (select metadata->>'budgetCategory' from public.installment_plans where id=p_id)=p_category and (select jsonb_agg(jsonb_build_object('due',value->>'due','minor',value->>'original_minor') order by (value->>'sequence')::int) from jsonb_array_elements(prior.original_schedule))=p_rows then return p_id;end if;raise exception 'Provider order already represented or conflicting retry';end if;for x in select value from jsonb_array_elements(p_rows) loop n:=n+1;if coalesce(x->>'minor','')!~'^[1-9][0-9]{0,11}$' or coalesce(x->>'due','')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact schedule amount/date required';end if;minor:=(x->>'minor')::bigint;total:=total+minor;i:=gen_random_uuid();s:=s||jsonb_build_array(jsonb_build_object('id',i,'sequence',n,'due',(x->>'due')::date,'original_minor',minor,'remaining_minor',minor::text,'status','SCHEDULED','paid_at',null));end loop;insert into public.installment_plans(id,user_id,provider,currency,total_amount_minor,installment_count,merchant_order_id,status,metadata) values(p_id,u,p_provider::public.installment_provider,p_currency,total,n,p_order,'ACTIVE',jsonb_build_object('mode','source_linked_lifecycle','description',p_description,'budgetCategory',p_category));insert into public.liabilities(id,user_id,name,type,amount,status) values(l,u,p_provider||' · '||p_description,'Personal Loan',-total::numeric/100,'Active');for x in select value from jsonb_array_elements(s) loop insert into public.installments(id,plan_id,sequence,due_date,amount_minor,status,metadata) values((x->>'id')::uuid,p_id,(x->>'sequence')::int,(x->>'due')::date,(x->>'original_minor')::bigint,'SCHEDULED',jsonb_build_object('bnpl_remaining_minor',x->>'remaining_minor'));end loop;insert into public.bnpl_lifecycle_plans values(p_id,u,l,null,p_provider,p_currency,p_order,s);insert into public.bnpl_lifecycle_states(plan_id,schedule) values(p_id,s);perform public.bnpl_assert_cache(p_id);return p_id;end$$;
create function public.apply_bnpl_lifecycle_event(p_id uuid,p_plan uuid,p_version bigint,p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=public.bnpl_admin();a public.bnpl_lifecycle_plans%rowtype;st public.bnpl_lifecycle_states%rowtype;prior public.bnpl_lifecycle_events%rowtype;origin public.bnpl_lifecycle_events%rowtype;kind text:=p_req->>'kind';ref text:=trim(p_req->>'provider_reference');sha text:=p_req->>'source_sha';ord int;amount bigint;tx uuid;txrow jsonb;before_state jsonb;after_state jsonb;s jsonb;wallet bigint;pending bigint;v jsonb;x jsonb;alloc bigint;remaining bigint;idx int;seen text[]:='{}';sum_alloc bigint:=0;terminal text;expected_sign int:=0;currency text;event_date date;source_date date;prior_id uuid;orig_kind text;cases jsonb;case_id text:=trim(p_req->>'refund_case_reference');case_pending bigint;
begin if p_id is null or jsonb_typeof(p_req)<>'object' or coalesce(ref,'')='' or length(ref)>200 or coalesce(sha,'')!~'^[0-9a-f]{64}$' or coalesce(p_req->>'source_occurrence','')!~'^[1-9][0-9]{0,8}$' or coalesce(p_req->>'amount_minor','')!~'^[0-9]{1,12}$' or coalesce(p_req->>'event_date','')!~'^\d{4}-\d{2}-\d{2}$' or p_req->>'confirmed' is distinct from 'true' then raise exception 'Exact confirmed provider event evidence required';end if;
 ord:=(p_req->>'source_occurrence')::int;amount:=(p_req->>'amount_minor')::bigint;event_date:=(p_req->>'event_date')::date;if event_date>current_date then raise exception 'Future event cannot be recorded as completed';end if;
 select * into a from public.bnpl_lifecycle_plans where plan_id=p_plan and user_id=u;if not found then raise exception 'Owned lifecycle plan required';end if;select * into st from public.bnpl_lifecycle_states where plan_id=p_plan for update;select e.* into prior from public.bnpl_lifecycle_events e where e.id=p_id or (e.user_id=u and e.source_sha=sha and e.source_occurrence=ord) or (e.plan_id=p_plan and e.provider_reference=ref and e.kind=p_req->>'kind');if found then if prior.id=p_id and prior.plan_id=p_plan and prior.user_id=u and prior.request=p_req then return prior.after_state;end if;raise exception 'Provider occurrence already recorded or conflicting';end if;
 if st.version<>p_version then raise exception 'Lifecycle state changed; reload';end if;perform public.bnpl_assert_cache(p_plan);before_state:=to_jsonb(st);s:=st.schedule;wallet:=st.wallet_minor;pending:=st.pending_refund_minor;cases:=st.refund_cases;
 if kind in('refund_request','refund_offset','refund_cash','wallet_credit','refund_cancel') then if coalesce(case_id,'')='' or length(case_id)>200 then raise exception 'Distinct provider refund case identity required';end if;case_pending:=coalesce((cases->>case_id)::bigint,0);end if;
 if kind in ('payment','refund_cash','wallet_withdraw','payment_reversal','cash_refund_reversal','wallet_withdrawal_reversal') then
  if p_req->>'financial_transaction_id' is null then raise exception 'Existing posted financial transaction required';end if;tx:=(p_req->>'financial_transaction_id')::uuid;
  select to_jsonb(t),coalesce(ac.currency,'SAR') into txrow,currency from public.transactions t join public.accounts ac on ac.id=t."accountId" and ac.user_id=t.user_id where t.id=tx and t.user_id=u and t.status='Approved' and ac.type in('Checking','Savings','Cash','Credit') for share of t,ac;
  expected_sign:=case when kind in('payment','cash_refund_reversal','wallet_withdrawal_reversal') then -1 else 1 end;
  if txrow is null or currency<>a.currency or (txrow->>'amount')::numeric*100<>amount*expected_sign or (txrow->>'date')::date<>event_date or coalesce(txrow->>'transferGroupId',txrow->>'transfer_group_id') is not null or coalesce(txrow->>'recurringId',txrow->>'recurring_id') is not null or txrow->>'reconciliation_adjustment_id' is not null or coalesce(txrow->>'note','') ilike '%[InstallmentPayment:%' or lower(coalesce(txrow->>'category','')) in('source movement (classification held)','third-party outlay','third-party reimbursement','reconciliation adjustment') or (expected_sign=-1 and txrow->>'type'<>'expense') or (expected_sign=1 and txrow->>'type'<>'income') then raise exception 'Exact already-posted account transaction, date, sign and currency required';end if;
  if exists(select 1 from public.bnpl_lifecycle_events where financial_transaction_id=tx) then raise exception 'Financial transaction already linked';end if;
  if expected_sign=1 and lower(coalesce(txrow->>'category','')||' '||coalesce(txrow->>'description','')) !~ '(refund|reimburse|استرداد|إرجاع|رد مبلغ|wallet|محفظة|reversal|عكس)' then raise exception 'Positive settlement must already have explicit refund/reversal/wallet meaning; classify first';end if;
  if kind='payment' and lower(coalesce(txrow->>'category','')||' '||coalesce(txrow->>'description','')) !~ '(tamara|tabby|تمارا|تابي|installment|قسط|أقساط)' then raise exception 'Exact installment payment transaction required';end if;
 elsif p_req->>'financial_transaction_id' is not null then raise exception 'Noncash lifecycle event cannot link bank posting';end if;
 if kind in('payment','wallet_payment','refund_offset','waive','cancel','fee','reschedule') then
  if jsonb_typeof(p_req->'allocations')<>'array' or jsonb_array_length(p_req->'allocations')<1 then raise exception 'Explicit installment allocations required';end if;
  for x in select value from jsonb_array_elements(p_req->'allocations') loop
   if x->>'id'=any(seen) then raise exception 'Duplicate installment allocation';end if;seen:=array_append(seen,x->>'id');select value,(ordinality-1)::int into v,idx from jsonb_array_elements(s) with ordinality where value->>'id'=x->>'id';if v is null then raise exception 'Unknown installment allocation';end if;remaining:=(v->>'remaining_minor')::bigint;
   if kind='reschedule' then if amount<>0 or remaining<=0 or coalesce(x->>'due','')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact outstanding reschedule required';end if;v:=v||jsonb_build_object('due',(x->>'due')::date);
   else if coalesce(x->>'minor','')!~'^[1-9][0-9]{0,11}$' then raise exception 'Exact positive allocation required';end if;alloc:=(x->>'minor')::bigint;sum_alloc:=sum_alloc+alloc;
    if kind='fee' then if remaining<=0 then raise exception 'Fee requires open installment';end if;remaining:=remaining+alloc;
    else if alloc>remaining then raise exception 'Allocation exceeds outstanding';end if;remaining:=remaining-alloc;end if;
    terminal:=case when remaining>0 then 'SCHEDULED' when kind in('payment','wallet_payment') then 'PAID' when kind='refund_offset' then 'REFUNDED' when kind='waive' then 'WAIVED' when kind='cancel' then 'CANCELLED' else 'SCHEDULED' end;
    v:=v||jsonb_build_object('remaining_minor',remaining::text,'status',terminal,'paid_at',case when terminal='PAID' then event_date::text||'T00:00:00Z' else null end);
   end if;s:=jsonb_set(s,array[idx::text],v);
  end loop;
  if kind<>'reschedule' and (amount<=0 or amount<>sum_alloc) then raise exception 'Allocation total mismatch';end if;
  if kind='wallet_payment' then if amount>wallet then raise exception 'Wallet payment exceeds provider credit';end if;wallet:=wallet-amount;end if;
  if kind='refund_offset' then if amount>case_pending then raise exception 'Refund offset exceeds its own confirmed pending refund';end if;pending:=pending-amount;cases:=jsonb_set(cases,array[case_id],to_jsonb(case_pending-amount));end if;
  if kind='cancel' and public.bnpl_remaining(s)<>0 then raise exception 'Complete cancellation requires entire remaining amount';end if;
 elsif kind in('refund_request','refund_cash','wallet_credit','refund_cancel','wallet_withdraw') then
  if amount<=0 or coalesce(jsonb_array_length(p_req->'allocations'),0)<>0 then raise exception 'Exact unallocated refund/wallet event required';end if;
  if kind='refund_request' then if cases?case_id then raise exception 'Refund case already opened; source successor required';end if;pending:=pending+amount;cases:=jsonb_set(cases,array[case_id],to_jsonb(amount));
  elsif kind='wallet_withdraw' then if amount>wallet then raise exception 'Withdrawal exceeds provider wallet credit';end if;wallet:=wallet-amount;
  else if amount>case_pending then raise exception 'Refund resolution exceeds its own pending provider refund';end if;pending:=pending-amount;cases:=jsonb_set(cases,array[case_id],to_jsonb(case_pending-amount));if kind='wallet_credit' then wallet:=wallet+amount;end if;end if;
 elsif kind in('payment_reversal','cash_refund_reversal','wallet_withdrawal_reversal','noncash_reversal') then
  prior_id:=(p_req->>'prior_event_id')::uuid;select * into origin from public.bnpl_lifecycle_events where id=prior_id and plan_id=p_plan and user_id=u;if not found or origin.after_state is distinct from before_state or exists(select 1 from public.bnpl_lifecycle_events where prior_event_id=prior_id) then raise exception 'Only latest unchanged source event may be reversed; review later events first';end if;
  orig_kind:=origin.kind;if amount<>origin.amount_minor or (kind='payment_reversal' and orig_kind<>'payment') or (kind='cash_refund_reversal' and orig_kind<>'refund_cash') or (kind='wallet_withdrawal_reversal' and orig_kind<>'wallet_withdraw') or (kind='noncash_reversal' and origin.financial_transaction_id is not null) then raise exception 'Exact opposite source event required';end if;
  if origin.financial_transaction_id is not null and tx is null then raise exception 'Actual opposite financial posting required';end if;s:=origin.before_state->'schedule';wallet:=(origin.before_state->>'wallet_minor')::bigint;pending:=(origin.before_state->>'pending_refund_minor')::bigint;cases:=origin.before_state->'refund_cases';
 else raise exception 'Unsupported provider lifecycle event';end if;
 if pending<>coalesce((select sum(value::bigint) from jsonb_each_text(cases)),0) or exists(select 1 from jsonb_each_text(cases) where value::bigint<0) then raise exception 'Refund case partition differs';end if;
 update public.bnpl_lifecycle_states set schedule=s,wallet_minor=wallet,pending_refund_minor=pending,refund_cases=cases,version=version+1 where plan_id=p_plan;perform public.bnpl_sync_cache(p_plan,s);perform public.bnpl_assert_cache(p_plan);after_state:=public.bnpl_state(p_plan);
 insert into public.bnpl_lifecycle_events(id,plan_id,user_id,provider_reference,source_sha,source_occurrence,kind,amount_minor,financial_transaction_id,financial_transaction_before,prior_event_id,request,before_state,after_state) values(p_id,p_plan,u,ref,sha,ord,kind,amount,tx,txrow,prior_id,p_req,before_state,after_state);return after_state;
end$$;
create function public.guard_bnpl_financial_source() returns trigger language plpgsql security definer set search_path='' as $$declare o jsonb:=to_jsonb(OLD);begin if exists(select 1 from public.bnpl_lifecycle_events where financial_transaction_id=(o->>'id')::uuid) then raise exception 'Linked BNPL source transaction must be preserved; post an independent reversal';end if;if TG_OP='DELETE' then return OLD;end if;return NEW;end$$;
create trigger guard_bnpl_financial_source before update or delete on public.transactions for each row execute function public.guard_bnpl_financial_source();revoke all on function public.guard_bnpl_financial_source() from public,anon,authenticated,service_role;
create function public.read_my_bnpl_lifecycle() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r jsonb:='[]';p record;ev jsonb;begin if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then return r;end if;for p in select b.*,st.version,st.schedule,st.wallet_minor,st.pending_refund_minor,st.refund_cases,pl.metadata from public.bnpl_lifecycle_plans b join public.bnpl_lifecycle_states st on st.plan_id=b.plan_id join public.installment_plans pl on pl.id=b.plan_id where b.user_id=u order by b.plan_id loop begin perform public.bnpl_assert_cache(p.plan_id);if exists(select 1 from public.bnpl_lifecycle_events e left join public.transactions t on t.id=e.financial_transaction_id where e.plan_id=p.plan_id and e.financial_transaction_id is not null and to_jsonb(t) is distinct from e.financial_transaction_before) then raise exception 'Linked financial source changed';end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'kind',e.kind,'amount_minor',e.amount_minor::text,'event_date',e.request->>'event_date','provider_reference',e.provider_reference,'financial_transaction_id',e.financial_transaction_id,'prior_event_id',e.prior_event_id) order by e.created_at,e.id),'[]') into ev from public.bnpl_lifecycle_events e where e.plan_id=p.plan_id;
 r:=r||jsonb_build_array(jsonb_build_object('plan_id',p.plan_id,'provider',p.provider,'currency',p.currency,'description',p.metadata->>'description','category',p.metadata->>'budgetCategory','source_identity',p.source_identity,'imported_id',p.imported_id,'version',p.version,'schedule',p.schedule,'remaining_minor',public.bnpl_remaining(p.schedule)::text,'wallet_minor',p.wallet_minor::text,'pending_refund_minor',p.pending_refund_minor::text,'refund_cases',p.refund_cases,'events',ev,'status','verified_lifecycle','bank_expense_reposted',false,'historical_order_links_inferred',false));exception when others then r:=r||jsonb_build_array(jsonb_build_object('plan_id',p.plan_id,'status','stale'));end;end loop;return r;end$$;
revoke all on function public.enroll_imported_bnpl_lifecycle(uuid),public.create_bnpl_lifecycle_plan(uuid,text,text,text,text,text,jsonb),public.apply_bnpl_lifecycle_event(uuid,uuid,bigint,jsonb),public.read_my_bnpl_lifecycle() from public,anon,service_role;
grant execute on function public.enroll_imported_bnpl_lifecycle(uuid),public.create_bnpl_lifecycle_plan(uuid,text,text,text,text,text,jsonb),public.apply_bnpl_lifecycle_event(uuid,uuid,bigint,jsonb),public.read_my_bnpl_lifecycle() to authenticated;
-- The existing imported-obligation view now reflects an independently rescheduled
-- current due date, preserving original source observation in immutable source row.
create or replace function public.read_imported_installment_obligations() returns table(id uuid,provider text,merchant text,provider_sequence integer,observed_minor text,remaining_minor text,snapshot_date date,due_date date,due_in_days integer,source_sha256 text,source_ordinal integer)
 language sql stable security definer set search_path=public,pg_temp as $$
 select o.id,o.provider::text,o.merchant,o.provider_sequence,o.observed_minor::text,(-l.amount*100)::bigint::text,o.snapshot_date,i.due_date,case when i.due_date=o.due_date then o.due_in_days else null end,o.source_sha256,o.source_ordinal
 from imported_installment_obligations o join liabilities l on l.id=o.liability_id join installments i on i.id=o.installment_id where o.user_id=auth.uid() and exists(select 1 from users where users.id=auth.uid() and approved and role='Admin') order by i.due_date,o.source_ordinal $$;


-- 101 recovered_atm_duplicate_peer
-- TEST ONLY. One native issuer ATM occurrence with two duplicated whole imported groups.
-- Current physical cash and spend purpose are not certified by this historical source correction.
create table public.recovered_atm_duplicate_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_atm_duplicate_confirmations(review_id uuid primary key references public.recovered_atm_duplicate_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_atm_duplicate_commits(review_id uuid primary key references public.recovered_atm_duplicate_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),cash_account_id uuid not null references public.accounts(id),committed_at timestamptz not null default now());
create table public.recovered_atm_duplicate_members(review_id uuid primary key references public.recovered_atm_duplicate_commits(review_id),account_id uuid not null references public.accounts(id),document_sha256 text not null,source_ordinal int not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),cash_transaction_id uuid not null unique references public.transactions(id),source_row jsonb not null,applied_book jsonb not null,applied_cash jsonb not null,transfer_group_id uuid unique not null,unique(document_sha256,source_ordinal));
create table public.recovered_atm_duplicate_legacy(review_id uuid not null references public.recovered_atm_duplicate_commits(review_id),transaction_id uuid primary key references public.transactions(id),before_book jsonb not null,rejected_book jsonb not null);
do $$declare t text;begin foreach t in array array['reviews','confirmations','commits','members','legacy'] loop execute format('alter table public.recovered_atm_duplicate_%I enable row level security',t);execute format('revoke all on public.recovered_atm_duplicate_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_atm_peer before update or delete on public.recovered_atm_duplicate_%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.atm_duplicate_member_current(m public.recovered_atm_duplicate_members) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.transactions b join public.transactions c on c.id=m.cash_transaction_id join public.recovered_atm_duplicate_commits k on k.review_id=m.review_id where b.id=m.transaction_id and b.user_id=k.user_id and c.user_id=k.user_id and to_jsonb(b)=m.applied_book and to_jsonb(c)=m.applied_cash and b.status='Approved' and c.status='Approved' and b.amount*100=(m.source_row->>'signed_minor')::numeric and c.amount=-b.amount and coalesce(b."transferGroupId",b.transfer_group_id)=m.transfer_group_id and coalesce(c."transferGroupId",c.transfer_group_id)=m.transfer_group_id)$$;
revoke all on function public.atm_duplicate_member_current(public.recovered_atm_duplicate_members) from public,anon,authenticated,service_role;
create function public.validate_atm_duplicate_peer(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare bank uuid:=(p->>'account_id')::uuid;cash uuid:=(p->>'cash_account_id')::uuid;source public.recovered_native_bank_statement_rows%rowtype;c public.recovered_native_bank_statement_commits%rowtype;t public.transactions%rowtype;raw jsonb;g jsonb;tid uuid;gid uuid;ids uuid[]:='{}';groups uuid[]:='{}';amt numeric;bankdesc text;cashdesc text;bd text;cd text;bankn int;cashn int;minute_ text;
begin
 if bank is null or cash is null or bank=cash or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=bank and user_id=u and type='Checking' and currency='SAR') or not exists(select 1 from public.accounts where id=cash and user_id=u and currency='SAR' and lower(trim(name))='cash') or exists(select 1 from public.account_shares where account_id in(bank,cash) and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','transfer'))) or jsonb_array_length(p->'legacy_groups')<>2 then raise exception 'Exact own-bank ATM duplicate source scope required';end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'native_review_id')::uuid and user_id=u and account_id=bank and issuer_sha256=p->>'document_sha256';if not found then raise exception 'Independently reviewed issuer source required';end if;
 select * into source from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=(p->>'source_ordinal')::int and source_hash=p->>'source_hash';if not found or source.source->>'basis'<>'issuer' or source.source->>'source_kind'<>'ATM Withdrawal' or source.source->>'source_class'<>'atm_cash_withdrawal' or source.signed_minor>=0 or (select count(*) from public.recovered_native_bank_statement_rows x where x.review_id=c.review_id and x.source->>'source_kind'='ATM Withdrawal' and x.source->>'date'=source.source->>'date' and left(x.source->>'time',5)=left(source.source->>'time',5) and x.signed_minor=source.signed_minor)<>1 then raise exception 'Unique exact ATM native issuer occurrence required';end if;amt:=source.signed_minor/100;minute_:=left(source.source->>'time',5);
 for g in select value from jsonb_array_elements(p->'legacy_groups') loop gid:=(g->>'transfer_group_id')::uuid;if gid is null or gid=any(groups) or jsonb_array_length(g->'rows')<>2 or (select count(*) from public.transactions where coalesce("transferGroupId",transfer_group_id)=gid)<>2 then raise exception 'Exact whole duplicate ATM group required';end if;groups:=array_append(groups,gid);bankn:=0;cashn:=0;
  for raw in select value from jsonb_array_elements(g->'rows') loop tid:=(raw->>'id')::uuid;select * into t from public.transactions where id=tid and user_id=u;if not found or to_jsonb(t) is distinct from raw or tid=any(ids) or t.status<>'Approved' or t.category<>'Transfer' or t.date::date<>(source.source->>'date')::date or coalesce(t."transferGroupId",t.transfer_group_id)<>gid or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or t.reconciliation_adjustment_id is not null or public.own_bank_peer_conflict(tid,null,null,null) or exists(select 1 from public.recovered_atm_duplicate_legacy where transaction_id=tid) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(t.date,'YYYY-MM')) then raise exception 'Duplicate original group is linked/stale or immutable';end if;ids:=array_append(ids,tid);
   if t."accountId"=bank and t.amount=amt and coalesce(t."transferRole",t.transfer_role)='principal_out' then bankn:=bankn+1;bd:=t.description;elsif t."accountId"=cash and t.amount=-amt and coalesce(t."transferRole",t.transfer_role)='principal_in' then cashn:=cashn+1;cd:=t.description;else raise exception 'Original duplicate role/amount differs';end if;
  end loop;
  if bankn<>1 or cashn<>1 or bd is null or cd is null or strpos(bd,'sms:time='||minute_)=0 or strpos(cd,'sms:time='||minute_)=0 or substring(bd from 'sms:card=([0-9]{4})') is null or substring(bd from 'sms:card=([0-9]{4})') is distinct from substring(cd from 'sms:card=([0-9]{4})') or (bankdesc is not null and (bankdesc is distinct from bd or cashdesc is distinct from cd)) then raise exception 'Duplicate ATM import metadata differs';end if;bankdesc:=bd;cashdesc:=cd;
 end loop;
 if exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=bank and t.status='Approved' and t.date::date=(source.source->>'date')::date and t.amount=amt and strpos(coalesce(t.description,''),'sms:time='||minute_)>0 and t.id<>all(ids)) or exists(select 1 from public.transactions where id in((p->>'new_bank_id')::uuid,(p->>'new_cash_id')::uuid) or coalesce("transferGroupId",transfer_group_id)=(p->>'new_group_id')::uuid) or (p->>'new_bank_id')::uuid=(p->>'new_cash_id')::uuid or public.own_bank_peer_conflict((p->>'new_bank_id')::uuid,c.issuer_sha256,source.ordinal,source.source_hash) or exists(select 1 from public.recovered_atm_duplicate_members where document_sha256=c.issuer_sha256 and source_ordinal=source.ordinal) then raise exception 'Distinct source identity already claimed or additional matching ATM candidate';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_atm_duplicate_peer(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_atm_duplicate_peer(p_id uuid,p_user uuid,p_plan jsonb,p_doc bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=p_user or p_doc is null or encode(sha256(p_doc),'hex') is distinct from p_plan->>'document_sha256' then raise exception 'Independent original issuer custody required';end if;s:=public.validate_atm_duplicate_peer(p_user,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_user,p_plan,s)::text,'UTF8')),'hex');insert into public.recovered_atm_duplicate_reviews values(p_id,p_user,actor,p_plan,s,d);return d;end$$;
revoke all on function public.retain_atm_duplicate_peer(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_atm_duplicate_peer(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_atm_duplicate_peer(p_id uuid,p_digest text,p_doc bytea) returns void language plpgsql security definer set search_path='' as $$declare r public.recovered_atm_duplicate_reviews%rowtype;actor uuid:=auth.uid();begin select * into r from public.recovered_atm_duplicate_reviews where id=p_id;if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or p_doc is null or encode(sha256(p_doc),'hex') is distinct from r.plan->>'document_sha256' or public.validate_atm_duplicate_peer(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent reviewed exact ATM native source required';end if;insert into public.recovered_atm_duplicate_confirmations values(p_id,actor,p_digest);end$$;
revoke all on function public.confirm_atm_duplicate_peer(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_atm_duplicate_peer(uuid,text,bytea) to finova_source_reviewer;
create function public.read_atm_duplicate_peer(p_bank uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();m public.recovered_atm_duplicate_members%rowtype;begin if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where user_id=u and id=p_bank) then raise exception 'Owner scoped ATM source only';end if;select x.* into m from public.recovered_atm_duplicate_members x join public.recovered_atm_duplicate_commits c on c.review_id=x.review_id where c.user_id=u and x.account_id=p_bank order by c.committed_at desc limit 1;if not found then return null;end if;if not public.atm_duplicate_member_current(m) or exists(select 1 from public.recovered_atm_duplicate_legacy a join public.transactions t on t.id=a.transaction_id where a.review_id=m.review_id and to_jsonb(t) is distinct from a.rejected_book) then return jsonb_build_object('status','held_stale_atm_source');end if;return jsonb_build_object('status','exact_atm_source_duplicate_superseded','review_id',m.review_id,'bank_source_count',1,'source_ordinal',m.source_ordinal,'signed_minor',m.source_row->>'signed_minor','economic_date',m.source_row->>'economic_date','bank_transaction_id',m.transaction_id,'cash_transaction_id',m.cash_transaction_id,'legacy_count',(select count(*) from public.recovered_atm_duplicate_legacy where review_id=m.review_id),'cash_current_verified',false,'balances_changed',false);end$$;
revoke all on function public.read_atm_duplicate_peer(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_atm_duplicate_peer(uuid) to authenticated;
create function public.apply_atm_duplicate_peer(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.recovered_atm_duplicate_reviews%rowtype;p jsonb;s jsonb;post jsonb;g jsonb;raw jsonb;tid uuid;bank uuid;cash uuid;gid uuid;bid uuid;cid uuid;source public.recovered_native_bank_statement_rows%rowtype;book jsonb;bankbook jsonb;cashbook jsonb;ids uuid[]:='{}';result jsonb;amt numeric;begin
 if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_atm_duplicate_commits,public.recovered_atm_duplicate_members in share row exclusive mode;select * into r from public.recovered_atm_duplicate_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.recovered_atm_duplicate_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Owner independent review required';end if;p:=r.plan;bank:=(p->>'account_id')::uuid;cash:=(p->>'cash_account_id')::uuid;gid:=(p->>'new_group_id')::uuid;bid:=(p->>'new_bank_id')::uuid;cid:=(p->>'new_cash_id')::uuid;if exists(select 1 from public.recovered_atm_duplicate_commits where review_id=p_id) then return public.read_atm_duplicate_peer(bank);end if;s:=public.validate_atm_duplicate_peer(u,p);if s is distinct from r.snapshot then raise exception 'Reviewed ATM source graph stale';end if;select * into source from public.recovered_native_bank_statement_rows where review_id=(p->>'native_review_id')::uuid and ordinal=(p->>'source_ordinal')::int;amt:=source.signed_minor/100;
 insert into public.recovered_atm_duplicate_commits(review_id,user_id,account_id,cash_account_id) values(p_id,u,bank,cash);for g in select value from jsonb_array_elements(p->'legacy_groups') loop for raw in select value from jsonb_array_elements(g->'rows') loop tid:=(raw->>'id')::uuid;ids:=array_append(ids,tid);update public.transactions set status='Rejected',rejection_reason='Duplicate imported ATM group; original retained with exact native source successor',updated_at=now() where id=tid and user_id=u;select to_jsonb(t) into book from public.transactions t where id=tid;insert into public.recovered_atm_duplicate_legacy values(p_id,tid,raw,book);end loop;end loop;
 ids:=ids||array[bid,cid];insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,status,"transferGroupId",transfer_group_id,"transferRole",transfer_role,note,created_at,updated_at) values(bid,u,bank,(source.source->>'date')::date,'Verified single ATM historical withdrawal',amt,'expense','Transfer','Approved',gid,gid,'principal_out','principal_out','Exact issuer native row plus duplicated imported historical peer; current cash not verified',now(),now()),(cid,u,cash,(source.source->>'date')::date,'Verified historical ATM transfer peer',-amt,'income','Transfer','Approved',gid,gid,'principal_in','principal_in','Prior imported historical peer retained once; current physical cash not verified',now(),now());select to_jsonb(t) into bankbook from public.transactions t where id=bid;select to_jsonb(t) into cashbook from public.transactions t where id=cid;insert into public.recovered_atm_duplicate_members values(p_id,bank,p->>'document_sha256',source.ordinal,source.source_hash,bid,cid,source.source||jsonb_build_object('economic_date',source.source->>'date','cash_destination_authority','exact_prior_duplicate_imported_peer_not_independent_cash_statement'),bankbook,cashbook,gid);
 post:=public.recovered_bank_scope_snapshot(u);if s-'bank' is distinct from post-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'bank')x where (x->>'id')::uuid<>all(ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post->'bank')x where (x->>'id')::uuid<>all(ids)) then raise exception 'Unrelated financial graph changed; rollback';end if;result:=public.read_atm_duplicate_peer(bank);if result->>'status'<>'exact_atm_source_duplicate_superseded' then raise exception 'ATM exact source readback differs';end if;return result;end$$;
revoke all on function public.apply_atm_duplicate_peer(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_atm_duplicate_peer(uuid,text) to authenticated;
create function public.guard_atm_duplicate_history() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_atm_duplicate_members where transaction_id=old.id or cash_transaction_id=old.id) or exists(select 1 from public.recovered_atm_duplicate_legacy where transaction_id=old.id) then raise exception 'Reviewed ATM duplicate requires independent successor';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
revoke all on function public.guard_atm_duplicate_history() from public,anon,authenticated,service_role;
create trigger immutable_atm_duplicate_history before update or delete on public.transactions for each row execute function public.guard_atm_duplicate_history();
create function public.guard_atm_duplicate_other_claim() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;begin if exists(select 1 from public.recovered_atm_duplicate_members m where m.transaction_id=tid or m.cash_transaction_id=tid or (m.document_sha256=j->>'document_sha256' and m.source_ordinal::text=j->>'source_ordinal') or m.source_hash=j->>'source_hash') or exists(select 1 from public.recovered_atm_duplicate_legacy where transaction_id=tid) then raise exception 'Reviewed ATM source already claimed';end if;return new;end$$;
revoke all on function public.guard_atm_duplicate_other_claim() from public,anon,authenticated,service_role;
do $$declare tbl text;begin foreach tbl in array array['recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','third_party_reimbursement_claims'] loop if to_regclass('public.'||tbl) is not null then execute format('create trigger atm_duplicate_no_duplicate_claim before insert on public.%I for each row execute function public.guard_atm_duplicate_other_claim()',tbl);end if;end loop;end$$;


-- 102 recovered_broker_cash_lineage
-- TEST ONLY dated cash observation lineage. No transaction or account mutation; an existing
-- independently reconciled account balance may be certified against a later observed cash source.
-- Historical economic source projection remains anchored to historical mark; current ROI never inferred.
create table public.recovered_broker_cash_lineage(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 historical_mark_id uuid not null references public.broker_statement_snapshots(id),previous_id uuid unique references public.recovered_broker_cash_lineage(id),
 intake_actor uuid not null references auth.users(id),plan jsonb not null,result jsonb not null,digest text not null unique,
 created_at timestamptz not null default now(),check(user_id<>intake_actor),unique(user_id,account_id,portfolio_id,historical_mark_id,previous_id));
create unique index recovered_broker_cash_lineage_root_unique on public.recovered_broker_cash_lineage(user_id,account_id,portfolio_id,historical_mark_id) where previous_id is null;
create table public.recovered_broker_cash_lineage_confirmations(
 observation_id uuid primary key references public.recovered_broker_cash_lineage(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_broker_cash_lineage_receipts(
 observation_id uuid not null references public.recovered_broker_cash_lineage(id),source_identity text primary key references public.recovered_broker_observed_native_dividend_receipts(source_identity),amount_sar numeric not null);
do $$declare t text;begin foreach t in array array['recovered_broker_cash_lineage','recovered_broker_cash_lineage_confirmations','recovered_broker_cash_lineage_receipts'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_broker_cash_lineage before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);
end loop;end$$;

create function public.project_recovered_broker_cash_lineage(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m record;prev record;ac record;pre numeric;obs numeric;delta numeric;receipt_total numeric:=0;prior_date date;obs_date date;receipt_ids text[];expected_ids text[];root_id uuid;aid uuid;pid uuid;prev_id uuid;
begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['scope','account_id','portfolio_id','historical_mark_id','previous_id','source_sha256','source_message_id','observed_at','observed_cash_sar','expected_account_version','receipt_source_ids']<>'{}'::jsonb
 or p->>'scope' is distinct from 'independent_dated_cash_observation_not_equity_roi_not_transaction'
 or coalesce(p->>'source_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'source_message_id','')='' or coalesce(p->>'observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?[+\-]\d{2}:\d{2}$'
 or jsonb_typeof(p->'observed_cash_sar') is distinct from 'string' or coalesce(p->>'observed_cash_sar','')!~'^-?[0-9]{1,12}[.][0-9]{2}$'
 or jsonb_typeof(p->'receipt_source_ids') is distinct from 'array' or coalesce(p->>'expected_account_version','')='' then raise exception 'Exact independent dated cash source required';end if;
 root_id:=(p->>'historical_mark_id')::uuid;aid:=(p->>'account_id')::uuid;pid:=(p->>'portfolio_id')::uuid;prev_id:=(p->>'previous_id')::uuid;obs:=(p->>'observed_cash_sar')::numeric;obs_date:=timezone('Asia/Riyadh',(p->>'observed_at')::timestamptz)::date;
 select s.id,s.as_of_date,s.broker_cash,s.mark_hash,s.equities_value,s.net_capital,s.gain_loss into m from public.broker_statement_snapshots s where s.id=root_id and s.user_id=u and s.account_id=aid and s.portfolio_id=pid and s.currency='SAR' and not exists(select 1 from public.broker_statement_snapshots z where z.supersedes_id=s.id)
 and exists(select 1 from public.recovered_broker_source_reviews r join public.recovered_broker_source_confirmations c on c.review_id=r.id and c.manifest_hash=r.manifest_hash and c.reviewer_actor not in(r.user_id,r.intake_actor) where r.user_id=u and r.account_id=aid and r.portfolio_id=pid and r.manifest->>'mark_id'=s.id::text and r.manifest->>'mark_hash'=s.mark_hash);
 if not found then raise exception 'Independently reviewed historical root mark required';end if;
 if prev_id is null then pre:=m.broker_cash;prior_date:=m.as_of_date;
 else
  select r.result,r.plan into prev from public.recovered_broker_cash_lineage r join public.recovered_broker_cash_lineage_confirmations c on c.observation_id=r.id and c.digest=r.digest and c.reviewer_actor not in(r.user_id,r.intake_actor) where r.id=prev_id and r.user_id=u and r.account_id=aid and r.portfolio_id=pid and r.historical_mark_id=root_id;
  if not found then raise exception 'Confirmed previous cash observation required';end if;
  pre:=(prev.result->>'observed_cash_sar')::numeric;prior_date:=(prev.result->>'observed_date')::date;
 end if;
 if obs_date<=prior_date then raise exception 'Strict dated lineage; same-day ordering unproven';end if;
 select balance,updated_at into ac from public.accounts where id=aid and user_id=u and type='Investment' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null;
 if not found or ac.balance<>obs or ac.updated_at is distinct from (p->>'expected_account_version')::timestamptz then raise exception 'Current independently reconciled account cash preimage differs';end if;
 select coalesce(array_agg(value order by value),'{}') into receipt_ids from jsonb_array_elements_text(p->'receipt_source_ids');
 select coalesce(array_agg(r.source_identity order by r.source_identity),'{}'),coalesce(sum(r.amount_sar),0) into expected_ids,receipt_total from public.recovered_broker_observed_native_dividend_receipts r join public.recovered_broker_dividend_notice_resolutions z on z.id=r.resolution_id join public.recovered_broker_dividend_notice_resolution_confirmations c on c.resolution_id=z.id and c.digest=z.digest and c.reviewer_actor not in(z.user_id,z.intake_actor) where r.user_id=u and r.account_id=aid and r.portfolio_id=pid and r.observed_date>prior_date and r.observed_date<=obs_date;
 if receipt_ids is distinct from expected_ids then raise exception 'Complete exact post-cutoff source receipt coverage required';end if;
 delta:=obs-pre-receipt_total;
 return jsonb_build_object('status','independent_current_cash_observation','account_id',aid,'portfolio_id',pid,'historical_mark_id',root_id,'historical_mark_hash',m.mark_hash,'historical_mark_date',m.as_of_date,'historical_cash_sar',m.broker_cash::text,'historical_gain_sar',m.gain_loss::text,'historical_equities_sar',m.equities_value::text,'historical_net_capital_sar',m.net_capital::text,
 'previous_cash_sar',pre::text,'previous_observed_date',prior_date,'observed_date',obs_date,'observed_at',p->>'observed_at','observed_cash_sar',obs::text,'source_receipt_ids',to_jsonb(expected_ids),'observed_receipt_total_sar',receipt_total::text,'unclassified_observed_difference_sar',delta::text,'current_cash_confirmed',true,'current_equity_mark_available',false,'current_roi_available',false,'neutral_is_transaction',false,'financial_posting',false);
end;$$;
revoke all on function public.project_recovered_broker_cash_lineage(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_broker_cash_lineage(p_id uuid,p_owner uuid,p_plan jsonb,p_original bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;d text;old public.recovered_broker_cash_lineage%rowtype;
begin
 if actor is null or actor=p_owner or p_original is null or encode(sha256(p_original),'hex') is distinct from p_plan->>'source_sha256' then raise exception 'Original independent cash evidence required';end if;
 r:=public.project_recovered_broker_cash_lineage(p_owner,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,r)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_plan->>'account_id'),257003));
 select * into old from public.recovered_broker_cash_lineage where id=p_id or (user_id=p_owner and (plan->>'source_message_id'=p_plan->>'source_message_id' or plan->>'source_sha256'=p_plan->>'source_sha256'));
 if found then if old.id=p_id and old.intake_actor=actor and old.digest=d then return d;end if;raise exception 'Conflicting or duplicate cash observation';end if;
 insert into public.recovered_broker_cash_lineage(id,user_id,account_id,portfolio_id,historical_mark_id,previous_id,intake_actor,plan,result,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,(p_plan->>'portfolio_id')::uuid,(p_plan->>'historical_mark_id')::uuid,(p_plan->>'previous_id')::uuid,actor,p_plan,r,d);return d;
end;$$;
revoke all on function public.retain_recovered_broker_cash_lineage(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_broker_cash_lineage(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_broker_cash_lineage(p_id uuid,p_digest text,p_original bytea) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();o public.recovered_broker_cash_lineage%rowtype;prior public.recovered_broker_cash_lineage_confirmations%rowtype;rid text;
begin
 select * into o from public.recovered_broker_cash_lineage where id=p_id for update;
 if not found or actor is null or actor in(o.user_id,o.intake_actor) or p_digest is distinct from o.digest or p_original is null or encode(sha256(p_original),'hex') is distinct from o.plan->>'source_sha256' or public.project_recovered_broker_cash_lineage(o.user_id,o.plan) is distinct from o.result then raise exception 'Independent current source confirmation and cash preimage required';end if;
 select * into prior from public.recovered_broker_cash_lineage_confirmations where observation_id=p_id;
 if found then if prior.reviewer_actor=actor and prior.digest=o.digest then return o.result;end if;raise exception 'Conflicting cash confirmation';end if;
 insert into public.recovered_broker_cash_lineage_confirmations values(p_id,actor,o.digest,now());
 for rid in select value from jsonb_array_elements_text(o.result->'source_receipt_ids') loop
  insert into public.recovered_broker_cash_lineage_receipts(observation_id,source_identity,amount_sar) select p_id,r.source_identity,r.amount_sar from public.recovered_broker_observed_native_dividend_receipts r where r.source_identity=rid and r.user_id=o.user_id;
 end loop;return o.result;
end;$$;
revoke all on function public.confirm_recovered_broker_cash_lineage(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_broker_cash_lineage(uuid,text,bytea) to finova_source_reviewer;

-- Return NULL when no lineage exists; false if any confirmed chain is stale. Do not fall
-- back to historical cash merely because a changed account later coincidentally equals it.
create function public.recovered_broker_cash_lineage_matches(u uuid,a uuid,p uuid,h uuid) returns boolean language plpgsql stable security definer set search_path='' as $$
declare o record;last_id uuid;last_result jsonb;last_plan jsonb;n int:=0;prior_date date;prior_amount numeric;i_count int;
begin
 for o in select r.id,r.previous_id,r.result,r.plan from public.recovered_broker_cash_lineage r join public.recovered_broker_cash_lineage_confirmations c on c.observation_id=r.id and c.digest=r.digest and c.reviewer_actor not in(r.user_id,r.intake_actor) where r.user_id=u and r.account_id=a and r.portfolio_id=p and r.historical_mark_id=h order by (r.result->>'observed_at')::timestamptz loop
  if o.previous_id is distinct from last_id or (prior_date is not null and (o.result->>'observed_date')::date<=prior_date) or (prior_amount is not null and (o.result->>'previous_cash_sar')::numeric<>prior_amount) or
    (select count(*) from public.recovered_broker_cash_lineage_receipts rr where rr.observation_id=o.id)<>jsonb_array_length(o.result->'source_receipt_ids')
    or (select coalesce(sum(amount_sar),0) from public.recovered_broker_cash_lineage_receipts rr where rr.observation_id=o.id)<>(o.result->>'observed_receipt_total_sar')::numeric or
    (o.result->>'previous_cash_sar')::numeric+(o.result->>'observed_receipt_total_sar')::numeric+(o.result->>'unclassified_observed_difference_sar')::numeric<>(o.result->>'observed_cash_sar')::numeric then return false;end if;
  last_id:=o.id;last_result:=o.result;last_plan:=o.plan;prior_date:=(o.result->>'observed_date')::date;prior_amount:=(o.result->>'observed_cash_sar')::numeric;n:=n+1;
 end loop;
 if n=0 then return null;end if;
 begin return public.project_recovered_broker_cash_lineage(u,last_plan)=last_result;exception when others then return false;end;
end;$$;
revoke all on function public.recovered_broker_cash_lineage_matches(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.read_my_recovered_broker_cash_lineage() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o record;r jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner-only cash source required';end if;
 for o in select distinct on(s.account_id,s.portfolio_id,s.historical_mark_id) s.* from public.recovered_broker_cash_lineage s join public.recovered_broker_cash_lineage_confirmations c on c.observation_id=s.id and c.digest=s.digest where s.user_id=u order by s.account_id,s.portfolio_id,s.historical_mark_id,(s.result->>'observed_at')::timestamptz desc loop
  if public.recovered_broker_cash_lineage_matches(u,o.account_id,o.portfolio_id,o.historical_mark_id) then r:=r||jsonb_build_array(o.result||jsonb_build_object('observation_id',o.id));else r:=r||jsonb_build_array(jsonb_build_object('status','cash_observation_stale','observation_id',o.id,'current_cash_confirmed',false,'current_roi_available',false));end if;
 end loop;return r;
end;$$;
revoke all on function public.read_my_recovered_broker_cash_lineage() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_broker_cash_lineage() to authenticated;



-- 103 recovered_merged_source_expense
-- TEST ONLY. Reuse exact existing native source memberships; correct only independently reviewed category fields.
-- Historical merged import and proven duplicate stay immutable audit. No amount/date/description/source ID changes.
create table public.recovered_merged_expense_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_merged_expense_confirmations(review_id uuid primary key references public.recovered_merged_expense_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_merged_expense_commits(review_id uuid primary key references public.recovered_merged_expense_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),group_count int not null,component_count int not null,committed_at timestamptz not null default now());
create table public.recovered_merged_expense_transitions(review_id uuid not null references public.recovered_merged_expense_commits(review_id),transaction_id uuid primary key references public.transactions(id),source_scope_review uuid not null references public.recovered_bank_scope_commits(review_id),source_ordinal int not null,original_book jsonb not null,new_fields jsonb not null,application_xid bigint not null);
create table public.recovered_merged_expense_new_members(review_id uuid not null references public.recovered_merged_expense_commits(review_id),account_id uuid not null references public.accounts(id),document_sha256 text not null,source_ordinal int not null,source_hash text unique not null,transaction_id uuid unique not null references public.transactions(id),source_row jsonb not null,applied_book jsonb not null,primary key(document_sha256,source_ordinal));
create table public.recovered_merged_expense_legacy(review_id uuid not null references public.recovered_merged_expense_commits(review_id),transaction_id uuid primary key references public.transactions(id),disposition text not null,before_book jsonb not null,rejected_book jsonb not null);
do $$declare n text;begin foreach n in array array['reviews','confirmations','commits','transitions','legacy','new_members'] loop execute format('alter table public.recovered_merged_expense_%I enable row level security',n);execute format('revoke all on public.recovered_merged_expense_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',n);execute format('create trigger immutable_merged_expense before update or delete on public.recovered_merged_expense_%I for each row execute function public.reject_recovered_bank_scope_mutation()',n);end loop;end$$;
-- Same original guard, narrow exception only for private, immutable exact field transition created in this transaction.
-- An authenticated client cannot write this authorization record, nor spoof a server transaction id.
create or replace function public.guard_recovered_bank_scope_transaction() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=old.id) or exists(select 1 from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id where s.transaction_id=old.id and c.mode<>'source_identity_observation') then
  if tg_op='UPDATE' and exists(select 1 from public.recovered_merged_expense_transitions a join public.recovered_merged_expense_commits c on c.review_id=a.review_id where a.transaction_id=old.id and c.user_id=old.user_id and a.application_xid=txid_current() and a.original_book=to_jsonb(old) and (to_jsonb(new)-'updated_at')=((a.original_book-'updated_at')||a.new_fields)) then return new;end if;
  raise exception 'Reviewed source ledger requires audited correction';
 end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create function public.validate_merged_source_expense(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare a uuid:=(p->>'account_id')::uuid;nr public.recovered_native_bank_statement_commits%rowtype;g jsonb;m jsonb;p_src public.recovered_native_bank_statement_rows%rowtype;f_src public.recovered_native_bank_statement_rows%rowtype;native public.recovered_native_bank_statement_rows%rowtype;scope public.recovered_bank_scope_rows%rowtype;t public.transactions%rowtype;old public.transactions%rowtype;duplicate public.transactions%rowtype;tid uuid;seen uuid[]:='{}';old_ids uuid[]:='{}';ord_ int[]:='{}';budget text;alias_days int;raw jsonb;expected jsonb;principal_evidence jsonb;fee_evidence jsonb;
begin
 if a is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=a and user_id=u and type='Checking' and currency='SAR') or exists(select 1 from public.account_shares where account_id=a and (owner_user_id<>u or show_balance is distinct from false)) or jsonb_array_length(p->'groups')<1 then raise exception 'Independent approved source-expense review required';end if;
 select * into nr from public.recovered_native_bank_statement_commits where review_id=(p->>'native_review_id')::uuid and user_id=u and account_id=a and issuer_sha256=p->>'document_sha256';if not found then raise exception 'Exact native issuer review required';end if;
 for g in select value from jsonb_array_elements(p->'groups') loop
  select * into old from public.transactions where id=(g->'old_merged'->>'id')::uuid and user_id=u;
  if not found or old.id=any(old_ids) or old.id=any(seen) or to_jsonb(old) is distinct from g->'old_merged' or old."accountId"<>a or old.status<>'Approved' or old.type<>'expense' or old.amount>=0 or coalesce(old."transferGroupId",old.transfer_group_id) is not null or old.historical_transfer_restoration_id is not null or old.historical_false_transfer_reclassification_id is not null or old.reconciliation_adjustment_id is not null or public.own_bank_peer_conflict(old.id,null,null,null) or exists(select 1 from public.recovered_atm_duplicate_legacy where transaction_id=old.id) or exists(select 1 from public.recovered_merged_expense_legacy where transaction_id=old.id) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(old.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=old.id) or exists(select 1 from public.rewards_tx_links where financial_tx_id=old.id::text) then raise exception 'Exact unclaimed original merged expense required';end if;old_ids:=array_append(old_ids,old.id);budget:=coalesce(old.budget_category,old."budgetCategory",old.category);if budget is null or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all',lower(trim(budget)),lower(trim(old.category))))) then raise exception 'Shared expense classification requires separate authority';end if;
  if jsonb_array_length(g->'components')<>2 then raise exception 'Exact principal and fee source components required';end if;
  select value into principal_evidence from jsonb_array_elements(g->'components') where value->>'side'='principal';select value into fee_evidence from jsonb_array_elements(g->'components') where value->>'side'='fee';
  select * into p_src from public.recovered_native_bank_statement_rows where review_id=nr.review_id and ordinal=(principal_evidence->>'source_ordinal')::int and source_hash=principal_evidence->>'source_hash';if not found then raise exception 'Exact principal native source required';end if;select * into f_src from public.recovered_native_bank_statement_rows where review_id=nr.review_id and ordinal=(fee_evidence->>'source_ordinal')::int and source_hash=fee_evidence->>'source_hash';if not found then raise exception 'Exact fee native source required';end if;
  alias_days:=abs(old.date::date-(p_src.source->>'date')::date);
  if p_src.source->>'basis'<>'issuer' or f_src.source->>'basis'<>'issuer' or p_src.source->>'source_kind'<>'Outward IPS Credit Transfer' or f_src.source->>'source_kind'<>'Outward IPS Credit Transaction Charges' or p_src.signed_minor>=0 or f_src.signed_minor>=0 or p_src.signed_minor+f_src.signed_minor<>old.amount*100 or f_src.ordinal<>p_src.ordinal+1 or p_src.source->>'date' is distinct from f_src.source->>'date' or p_src.source->>'time' is distinct from f_src.source->>'time' or principal_evidence->>'native_payee' is distinct from fee_evidence->>'native_payee' or lower(trim(old.description)) is distinct from lower(trim(principal_evidence->>'native_payee')) or coalesce(principal_evidence->>'native_reference_sha256','')!~'^[a-f0-9]{64}$' or principal_evidence->>'native_reference_sha256' is distinct from fee_evidence->>'native_reference_sha256' or strpos(coalesce(old.note,''),'sms:time='||left(p_src.source->>'time',5))=0 or alias_days>7 or (alias_days>0 and (strpos(coalesce(old.note,''),'sms:kind=account_transfer')=0 or strpos(coalesce(old.note,''),'sms:fee='||trim(to_char(-f_src.signed_minor/100,'FM999999999990.00')))=0)) or (select count(*) from public.recovered_native_bank_statement_rows x where x.review_id=nr.review_id and x.source->>'source_kind'=p_src.source->>'source_kind' and left(x.source->>'time',5)=left(p_src.source->>'time',5) and x.signed_minor=p_src.signed_minor and abs((x.source->>'date')::date-old.date::date)<=7)<>1 then raise exception 'Native merged expense source/date/minute/payee/fee does not uniquely match';end if;
  for m in select value from jsonb_array_elements(g->'components') loop
   tid:=(m->>'transaction_id')::uuid;select * into native from public.recovered_native_bank_statement_rows where review_id=nr.review_id and ordinal=(m->>'source_ordinal')::int and source_hash=m->>'source_hash';if not found or native.ordinal=any(ord_) or tid=any(seen) or tid=any(old_ids) then raise exception 'Distinct exact source component required';end if;ord_:=array_append(ord_,native.ordinal);seen:=array_append(seen,tid);
   select b.* into scope from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits c on c.review_id=b.review_id join public.recovered_bank_scope_reviews r on r.id=c.review_id where c.user_id=u and c.account_id=a and b.transaction_id=tid and b.source_ordinal=native.ordinal and r.plan->>'issuer_sha256'=nr.issuer_sha256;
   if not found then
    if m->>'side'<>'fee' or m->'before_book' is distinct from 'null'::jsonb or (select count(*) from jsonb_array_elements_text(native.source->'book_candidate_ids'))<1 or exists(select 1 from jsonb_array_elements_text(native.source->'book_candidate_ids')x where not exists(select 1 from public.recovered_own_bank_peer_legacy l join public.transactions q on q.id=l.transaction_id where l.transaction_id=x.value::uuid and l.disposition='duplicate_whole_source_group' and q.status='Rejected' and to_jsonb(q)=l.rejected_book)) or exists(select 1 from public.transactions q where q.id=tid) or public.own_bank_peer_conflict(tid,nr.issuer_sha256,native.ordinal,native.source_hash) or exists(select 1 from public.recovered_bank_scope_rows b join public.recovered_bank_scope_reviews r on r.id=b.review_id where r.plan->>'issuer_sha256'=nr.issuer_sha256 and b.source_ordinal=native.ordinal) or exists(select 1 from public.recovered_merged_expense_new_members b where b.document_sha256=nr.issuer_sha256 and b.source_ordinal=native.ordinal) or public.native_bank_statement_book_link(u,a,nr.issuer_sha256,native.ordinal,(native.source->>'date')::date,native.signed_minor) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char((native.source->>'date')::date,'YYYY-MM')) or not exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=native.signed_minor and abs(t.date::date-(native.source->>'date')::date)<=3) or exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=native.signed_minor and abs(t.date::date-(native.source->>'date')::date)<=3 and not public.native_other_occurrence_claim(u,a,nr.issuer_sha256,native.ordinal,t.id)) then raise exception 'New native fee not uniquely distinct from audited old candidate and nearby source';end if;
    continue;
   end if;select * into t from public.transactions where id=tid and user_id=u;
   if not found or to_jsonb(t) is distinct from m->'before_book' or t."accountId"<>a or t.status<>'Approved' or t.type<>'expense' or t.amount*100<>native.signed_minor or t.date::date<>(native.source->>'date')::date or t.category<>'Source movement (classification held)' or t.budget_category is not null or t."budgetCategory" is not null or t.description is distinct from scope.source_row->>'description' or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or t.reconciliation_adjustment_id is not null or coalesce(t."transferGroupId",t.transfer_group_id) is not null or exists(select 1 from public.recovered_merged_expense_transitions where transaction_id=tid) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(t.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Prior neutral source component stale/linked or not independently held';end if;
  end loop;
  for raw in select value from jsonb_array_elements(g->'duplicate_imports') loop
   select * into duplicate from public.transactions where id=(raw->>'id')::uuid and user_id=u;
   if not found or to_jsonb(duplicate) is distinct from raw or duplicate.id=any(old_ids) or duplicate.id=any(seen) or duplicate."accountId"<>a or duplicate.status<>'Approved' or duplicate.type<>'expense' or duplicate.amount<>old.amount or duplicate.description is distinct from old.description or duplicate.note is distinct from old.note or duplicate.category is distinct from old.category or duplicate.date=old.date or duplicate.historical_transfer_restoration_id is not null or duplicate.historical_false_transfer_reclassification_id is not null or duplicate.reconciliation_adjustment_id is not null or coalesce(duplicate."transferGroupId",duplicate.transfer_group_id) is not null or public.own_bank_peer_conflict(duplicate.id,null,null,null) or exists(select 1 from public.recovered_merged_expense_legacy where transaction_id=duplicate.id) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(duplicate.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=duplicate.id) or exists(select 1 from public.rewards_tx_links where financial_tx_id=duplicate.id::text) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all',lower(trim(coalesce(duplicate.budget_category,duplicate."budgetCategory",duplicate.category)))))) or exists(select 1 from public.recovered_native_bank_statement_rows x where x.review_id=nr.review_id and x.source->>'source_kind'=p_src.source->>'source_kind' and x.source->>'date'=duplicate.date::text and left(x.source->>'time',5)=left(p_src.source->>'time',5) and x.signed_minor=p_src.signed_minor) then raise exception 'Duplicate import independently distinct or linked/shared; hold';end if;old_ids:=array_append(old_ids,duplicate.id);
  end loop;
 end loop;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_merged_source_expense(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.merged_expense_transition_current(m public.recovered_merged_expense_transitions) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.transactions t join public.recovered_merged_expense_commits c on c.review_id=m.review_id where t.id=m.transaction_id and t.user_id=c.user_id and t.status='Approved' and (to_jsonb(t)-'updated_at')=((m.original_book-'updated_at')||m.new_fields))$$;
revoke all on function public.merged_expense_transition_current(public.recovered_merged_expense_transitions) from public,anon,authenticated,service_role;
create function public.merged_expense_new_member_current(m public.recovered_merged_expense_new_members) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.transactions t join public.recovered_merged_expense_commits c on c.review_id=m.review_id where t.id=m.transaction_id and t.user_id=c.user_id and t."accountId"=m.account_id and t.status='Approved' and to_jsonb(t)=m.applied_book and t.amount*100=(m.source_row->>'signed_minor')::numeric)$$;
revoke all on function public.merged_expense_new_member_current(public.recovered_merged_expense_new_members) from public,anon,authenticated,service_role;
create function public.retain_merged_source_expense(p_id uuid,p_user uuid,p_plan jsonb,p_doc bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=p_user or p_doc is null or encode(sha256(p_doc),'hex') is distinct from p_plan->>'document_sha256' then raise exception 'Independent exact source custody required';end if;s:=public.validate_merged_source_expense(p_user,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_user,p_plan,s)::text,'UTF8')),'hex');insert into public.recovered_merged_expense_reviews values(p_id,p_user,actor,p_plan,s,d);return d;end$$;
revoke all on function public.retain_merged_source_expense(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_merged_source_expense(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_merged_source_expense(p_id uuid,p_digest text,p_doc bytea) returns void language plpgsql security definer set search_path='' as $$declare r public.recovered_merged_expense_reviews%rowtype;actor uuid:=auth.uid();begin select * into r from public.recovered_merged_expense_reviews where id=p_id;if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or p_doc is null or encode(sha256(p_doc),'hex') is distinct from r.plan->>'document_sha256' or public.validate_merged_source_expense(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact reviewed expense source required';end if;insert into public.recovered_merged_expense_confirmations values(p_id,actor,p_digest);end$$;
revoke all on function public.confirm_merged_source_expense(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_merged_source_expense(uuid,text,bytea) to finova_source_reviewer;
create function public.read_merged_source_expense(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();c public.recovered_merged_expense_commits%rowtype;current_count int;begin if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner scoped merged source review required';end if;select * into c from public.recovered_merged_expense_commits where user_id=u and account_id=p_account order by committed_at desc limit 1;if not found then return null;end if;select (select count(*) from public.recovered_merged_expense_transitions t where t.review_id=c.review_id and public.merged_expense_transition_current(t))+(select count(*) from public.recovered_merged_expense_new_members m where m.review_id=c.review_id and public.merged_expense_new_member_current(m)) into current_count;if current_count<>c.component_count or exists(select 1 from public.recovered_merged_expense_legacy l join public.transactions t on t.id=l.transaction_id where l.review_id=c.review_id and to_jsonb(t) is distinct from l.rejected_book) then return jsonb_build_object('status','held_stale_merged_source_expense');end if;return jsonb_build_object('status','exact_native_expense_components_reviewed','review_id',c.review_id,'group_count',c.group_count,'component_count',current_count,'new_source_count',(select count(*) from public.recovered_merged_expense_new_members where review_id=c.review_id),'legacy_count',(select count(*) from public.recovered_merged_expense_legacy where review_id=c.review_id),'source_amount_date_identity_unchanged',true,'current_balance_changed',false);end$$;
revoke all on function public.read_merged_source_expense(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_merged_source_expense(uuid) to authenticated;
create function public.apply_merged_source_expense(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare u uuid:=auth.uid();r public.recovered_merged_expense_reviews%rowtype;p jsonb;s jsonb;post jsonb;g jsonb;m jsonb;raw jsonb;old jsonb;book jsonb;tid uuid;a uuid;ids uuid[]:='{}';scope public.recovered_bank_scope_rows%rowtype;native public.recovered_native_bank_statement_rows%rowtype;fields jsonb;cat text;budget text;result jsonb;
begin
 if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_merged_expense_commits,public.recovered_merged_expense_transitions,public.recovered_merged_expense_new_members in share row exclusive mode;select * into r from public.recovered_merged_expense_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.recovered_merged_expense_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Owner independent review required';end if;p:=r.plan;a:=(p->>'account_id')::uuid;if exists(select 1 from public.recovered_merged_expense_commits where review_id=p_id) then return public.read_merged_source_expense(a);end if;s:=public.validate_merged_source_expense(u,p);if s is distinct from r.snapshot then raise exception 'Reviewed source-expense graph stale';end if;
 insert into public.recovered_merged_expense_commits(review_id,user_id,account_id,group_count,component_count) values(p_id,u,a,jsonb_array_length(p->'groups'),2*jsonb_array_length(p->'groups'));
 for g in select value from jsonb_array_elements(p->'groups') loop old:=g->'old_merged';budget:=coalesce(old->>'budget_category',old->>'budgetCategory',old->>'category');tid:=(old->>'id')::uuid;ids:=array_append(ids,tid);update public.transactions set status='Rejected',rejection_reason='Exact native principal and fee source components supersede merged import',updated_at=now() where id=tid and user_id=u;select to_jsonb(t) into book from public.transactions t where id=tid;insert into public.recovered_merged_expense_legacy values(p_id,tid,'merged_source_replaced',old,book);
  for raw in select value from jsonb_array_elements(g->'duplicate_imports') loop tid:=(raw->>'id')::uuid;ids:=array_append(ids,tid);update public.transactions set status='Rejected',rejection_reason='Same imported transfer metadata; no distinct issuer source occurrence',updated_at=now() where id=tid and user_id=u;select to_jsonb(t) into book from public.transactions t where id=tid;insert into public.recovered_merged_expense_legacy values(p_id,tid,'duplicate_import_without_distinct_source',raw,book);end loop;
  for m in select value from jsonb_array_elements(g->'components') loop tid:=(m->>'transaction_id')::uuid;ids:=array_append(ids,tid);cat:=case when m->>'side'='fee' then 'Fee' else old->>'category' end;fields:=jsonb_build_object('category',cat,'budgetCategory',budget,'budget_category',budget);
   select b.* into scope from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits c on c.review_id=b.review_id where b.transaction_id=tid and c.account_id=a and c.user_id=u;
   if found then insert into public.recovered_merged_expense_transitions values(p_id,tid,scope.review_id,(m->>'source_ordinal')::int,m->'before_book',fields,txid_current());update public.transactions set category=cat,"budgetCategory"=budget,budget_category=budget,updated_at=now() where id=tid and user_id=u;
   else select * into native from public.recovered_native_bank_statement_rows where review_id=(p->>'native_review_id')::uuid and ordinal=(m->>'source_ordinal')::int;insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,"budgetCategory",budget_category,status,note,created_at,updated_at) values(tid,u,a,(native.source->>'date')::date,'Independently reviewed native transfer fee',native.signed_minor/100,'expense',cat,budget,budget,'Approved','Exact distinct source fee; old merged import audit retained',now(),now());select to_jsonb(t) into book from public.transactions t where id=tid;insert into public.recovered_merged_expense_new_members values(p_id,a,p->>'document_sha256',native.ordinal,native.source_hash,tid,native.source||jsonb_build_object('economic_date',native.source->>'date'),book);end if;
  end loop;
 end loop;
 post:=public.recovered_bank_scope_snapshot(u);if s-'bank' is distinct from post-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'bank')x where (x->>'id')::uuid<>all(ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post->'bank')x where (x->>'id')::uuid<>all(ids)) then raise exception 'Unrelated financial graph changed; rollback';end if;result:=public.read_merged_source_expense(a);if result->>'status'<>'exact_native_expense_components_reviewed' then raise exception 'Exact expense source readback differs';end if;return result;
end$$;
revoke all on function public.apply_merged_source_expense(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_merged_source_expense(uuid,text) to authenticated;
create function public.guard_merged_source_history() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_merged_expense_legacy where transaction_id=old.id) or exists(select 1 from public.recovered_merged_expense_new_members where transaction_id=old.id) then raise exception 'Reviewed expense source requires independent successor';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
revoke all on function public.guard_merged_source_history() from public,anon,authenticated,service_role;
create trigger immutable_merged_source_history before update or delete on public.transactions for each row execute function public.guard_merged_source_history();
create function public.guard_merged_source_other_claim() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;begin if exists(select 1 from public.recovered_merged_expense_new_members m where m.transaction_id=tid or (m.document_sha256=j->>'document_sha256' and m.source_ordinal::text=j->>'source_ordinal') or m.source_hash=j->>'source_hash') or exists(select 1 from public.recovered_merged_expense_legacy where transaction_id=tid) then raise exception 'Reviewed merged source already claimed';end if;return new;end$$;
revoke all on function public.guard_merged_source_other_claim() from public,anon,authenticated,service_role;
do $$declare tbl text;begin foreach tbl in array array['recovered_atm_duplicate_members','recovered_atm_duplicate_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','third_party_reimbursement_claims'] loop if to_regclass('public.'||tbl) is not null then execute format('create trigger merged_expense_no_duplicate_claim before insert on public.%I for each row execute function public.guard_merged_source_other_claim()',tbl);end if;end loop;end$$;


-- 104 recovered_merged_canonical_legacy
-- TEST ONLY: recognize the same independently reviewed canonical legacy duplicate, not fallback activation.
create or replace function public.validate_merged_source_expense(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare a uuid:=(p->>'account_id')::uuid;nr public.recovered_native_bank_statement_commits%rowtype;g jsonb;m jsonb;p_src public.recovered_native_bank_statement_rows%rowtype;f_src public.recovered_native_bank_statement_rows%rowtype;native public.recovered_native_bank_statement_rows%rowtype;scope public.recovered_bank_scope_rows%rowtype;t public.transactions%rowtype;old public.transactions%rowtype;duplicate public.transactions%rowtype;tid uuid;seen uuid[]:='{}';old_ids uuid[]:='{}';ord_ int[]:='{}';budget text;alias_days int;raw jsonb;expected jsonb;principal_evidence jsonb;fee_evidence jsonb;
begin
 if a is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=a and user_id=u and type='Checking' and currency='SAR') or exists(select 1 from public.account_shares where account_id=a and (owner_user_id<>u or show_balance is distinct from false)) or jsonb_array_length(p->'groups')<1 then raise exception 'Independent approved source-expense review required';end if;
 select * into nr from public.recovered_native_bank_statement_commits where review_id=(p->>'native_review_id')::uuid and user_id=u and account_id=a and issuer_sha256=p->>'document_sha256';if not found then raise exception 'Exact native issuer review required';end if;
 for g in select value from jsonb_array_elements(p->'groups') loop
  select * into old from public.transactions where id=(g->'old_merged'->>'id')::uuid and user_id=u;
  if not found or old.id=any(old_ids) or old.id=any(seen) or to_jsonb(old) is distinct from g->'old_merged' or old."accountId"<>a or old.status<>'Approved' or old.type<>'expense' or old.amount>=0 or coalesce(old."transferGroupId",old.transfer_group_id) is not null or old.historical_transfer_restoration_id is not null or old.historical_false_transfer_reclassification_id is not null or old.reconciliation_adjustment_id is not null or public.own_bank_peer_conflict(old.id,null,null,null) or exists(select 1 from public.recovered_atm_duplicate_legacy where transaction_id=old.id) or exists(select 1 from public.recovered_merged_expense_legacy where transaction_id=old.id) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(old.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=old.id) or exists(select 1 from public.rewards_tx_links where financial_tx_id=old.id::text) then raise exception 'Exact unclaimed original merged expense required';end if;old_ids:=array_append(old_ids,old.id);budget:=coalesce(old.budget_category,old."budgetCategory",old.category);if budget is null or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all',lower(trim(budget)),lower(trim(old.category))))) then raise exception 'Shared expense classification requires separate authority';end if;
  if jsonb_array_length(g->'components')<>2 then raise exception 'Exact principal and fee source components required';end if;
  select value into principal_evidence from jsonb_array_elements(g->'components') where value->>'side'='principal';select value into fee_evidence from jsonb_array_elements(g->'components') where value->>'side'='fee';
  select * into p_src from public.recovered_native_bank_statement_rows where review_id=nr.review_id and ordinal=(principal_evidence->>'source_ordinal')::int and source_hash=principal_evidence->>'source_hash';if not found then raise exception 'Exact principal native source required';end if;select * into f_src from public.recovered_native_bank_statement_rows where review_id=nr.review_id and ordinal=(fee_evidence->>'source_ordinal')::int and source_hash=fee_evidence->>'source_hash';if not found then raise exception 'Exact fee native source required';end if;
  alias_days:=abs(old.date::date-(p_src.source->>'date')::date);
  if p_src.source->>'basis'<>'issuer' or f_src.source->>'basis'<>'issuer' or p_src.source->>'source_kind'<>'Outward IPS Credit Transfer' or f_src.source->>'source_kind'<>'Outward IPS Credit Transaction Charges' or p_src.signed_minor>=0 or f_src.signed_minor>=0 or p_src.signed_minor+f_src.signed_minor<>old.amount*100 or f_src.ordinal<>p_src.ordinal+1 or p_src.source->>'date' is distinct from f_src.source->>'date' or p_src.source->>'time' is distinct from f_src.source->>'time' or principal_evidence->>'native_payee' is distinct from fee_evidence->>'native_payee' or lower(trim(old.description)) is distinct from lower(trim(principal_evidence->>'native_payee')) or coalesce(principal_evidence->>'native_reference_sha256','')!~'^[a-f0-9]{64}$' or principal_evidence->>'native_reference_sha256' is distinct from fee_evidence->>'native_reference_sha256' or strpos(coalesce(old.note,''),'sms:time='||left(p_src.source->>'time',5))=0 or alias_days>7 or (alias_days>0 and (strpos(coalesce(old.note,''),'sms:kind=account_transfer')=0 or strpos(coalesce(old.note,''),'sms:fee='||trim(to_char(-f_src.signed_minor/100,'FM999999999990.00')))=0)) or (select count(*) from public.recovered_native_bank_statement_rows x where x.review_id=nr.review_id and x.source->>'source_kind'=p_src.source->>'source_kind' and left(x.source->>'time',5)=left(p_src.source->>'time',5) and x.signed_minor=p_src.signed_minor and abs((x.source->>'date')::date-old.date::date)<=7)<>1 then raise exception 'Native merged expense source/date/minute/payee/fee does not uniquely match';end if;
  for m in select value from jsonb_array_elements(g->'components') loop
   tid:=(m->>'transaction_id')::uuid;select * into native from public.recovered_native_bank_statement_rows where review_id=nr.review_id and ordinal=(m->>'source_ordinal')::int and source_hash=m->>'source_hash';if not found or native.ordinal=any(ord_) or tid=any(seen) or tid=any(old_ids) then raise exception 'Distinct exact source component required';end if;ord_:=array_append(ord_,native.ordinal);seen:=array_append(seen,tid);
   select b.* into scope from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits c on c.review_id=b.review_id join public.recovered_bank_scope_reviews r on r.id=c.review_id where c.user_id=u and c.account_id=a and b.transaction_id=tid and b.source_ordinal=native.ordinal and r.plan->>'issuer_sha256'=nr.issuer_sha256;
   if not found then
    if m->>'side'<>'fee' or m->'before_book' is distinct from 'null'::jsonb or (select count(*) from jsonb_array_elements_text(native.source->'book_candidate_ids'))<1 or exists(select 1 from jsonb_array_elements_text(native.source->'book_candidate_ids')x where not exists(select 1 from public.recovered_own_bank_peer_legacy l join public.transactions q on q.id=l.transaction_id where l.transaction_id=x.value::uuid and l.disposition='duplicate_whole_source_group' and q.status='Rejected' and to_jsonb(q)=l.rejected_book) and not exists(select 1 from public.recovered_complete_bank_economic_legacy l join public.recovered_complete_bank_economic_commits c on c.review_id=l.review_id join public.recovered_complete_bank_economic_confirmations cf on cf.review_id=c.review_id join public.recovered_complete_bank_economic_reviews rv on rv.id=c.review_id join public.transactions q on q.id=l.transaction_id where l.transaction_id=x.value::uuid and l.disposition='duplicate_whole_transfer_group' and q.status='Rejected' and q.user_id=u and q."accountId"=a and to_jsonb(q)=l.rejected_book and c.user_id=u and cf.digest=rv.digest and public.complete_bank_review_is_authorized(rv.id,rv.digest) and (l.before_book->>'id')::uuid=q.id and (l.before_book->>'accountId')::uuid=a and (l.before_book->>'amount')::numeric*100=native.signed_minor)) or exists(select 1 from public.transactions q where q.id=tid) or public.own_bank_peer_conflict(tid,nr.issuer_sha256,native.ordinal,native.source_hash) or exists(select 1 from public.recovered_bank_scope_rows b join public.recovered_bank_scope_reviews r on r.id=b.review_id where r.plan->>'issuer_sha256'=nr.issuer_sha256 and b.source_ordinal=native.ordinal) or exists(select 1 from public.recovered_merged_expense_new_members b where b.document_sha256=nr.issuer_sha256 and b.source_ordinal=native.ordinal) or public.native_bank_statement_book_link(u,a,nr.issuer_sha256,native.ordinal,(native.source->>'date')::date,native.signed_minor) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char((native.source->>'date')::date,'YYYY-MM')) or not exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=native.signed_minor and abs(t.date::date-(native.source->>'date')::date)<=3) or exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=native.signed_minor and abs(t.date::date-(native.source->>'date')::date)<=3 and not public.native_other_occurrence_claim(u,a,nr.issuer_sha256,native.ordinal,t.id)) then raise exception 'New native fee not uniquely distinct from audited old candidate and nearby source';end if;
    continue;
   end if;select * into t from public.transactions where id=tid and user_id=u;
   if not found or to_jsonb(t) is distinct from m->'before_book' or t."accountId"<>a or t.status<>'Approved' or t.type<>'expense' or t.amount*100<>native.signed_minor or t.date::date<>(native.source->>'date')::date or t.category<>'Source movement (classification held)' or t.budget_category is not null or t."budgetCategory" is not null or t.description is distinct from scope.source_row->>'description' or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or t.reconciliation_adjustment_id is not null or coalesce(t."transferGroupId",t.transfer_group_id) is not null or exists(select 1 from public.recovered_merged_expense_transitions where transaction_id=tid) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(t.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Prior neutral source component stale/linked or not independently held';end if;
  end loop;
  for raw in select value from jsonb_array_elements(g->'duplicate_imports') loop
   select * into duplicate from public.transactions where id=(raw->>'id')::uuid and user_id=u;
   if not found or to_jsonb(duplicate) is distinct from raw or duplicate.id=any(old_ids) or duplicate.id=any(seen) or duplicate."accountId"<>a or duplicate.status<>'Approved' or duplicate.type<>'expense' or duplicate.amount<>old.amount or duplicate.description is distinct from old.description or duplicate.note is distinct from old.note or duplicate.category is distinct from old.category or duplicate.date=old.date or duplicate.historical_transfer_restoration_id is not null or duplicate.historical_false_transfer_reclassification_id is not null or duplicate.reconciliation_adjustment_id is not null or coalesce(duplicate."transferGroupId",duplicate.transfer_group_id) is not null or public.own_bank_peer_conflict(duplicate.id,null,null,null) or exists(select 1 from public.recovered_merged_expense_legacy where transaction_id=duplicate.id) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(duplicate.date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=duplicate.id) or exists(select 1 from public.rewards_tx_links where financial_tx_id=duplicate.id::text) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all',lower(trim(coalesce(duplicate.budget_category,duplicate."budgetCategory",duplicate.category)))))) or exists(select 1 from public.recovered_native_bank_statement_rows x where x.review_id=nr.review_id and x.source->>'source_kind'=p_src.source->>'source_kind' and x.source->>'date'=duplicate.date::text and left(x.source->>'time',5)=left(p_src.source->>'time',5) and x.signed_minor=p_src.signed_minor) then raise exception 'Duplicate import independently distinct or linked/shared; hold';end if;old_ids:=array_append(old_ids,duplicate.id);
  end loop;
 end loop;
 return public.recovered_bank_scope_snapshot(u);
end$$;


-- 105 recovered_native_bank_exact_occurrences
-- TEST ONLY: preserve independently reviewed issuer/owner occurrences even when another
-- separately proven native occurrence has the same amount nearby. No duplicate ledger entry.
create function public.native_other_occurrence_claim(u uuid,a uuid,h text,target_ord integer,tx uuid) returns boolean language plpgsql stable security definer set search_path='' as $$
declare found_claim boolean;
begin
 if exists(select 1 from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits k on k.review_id=b.review_id join public.recovered_bank_scope_reviews v on v.id=k.review_id join public.recovered_native_bank_statement_commits c on c.issuer_sha256=v.plan->>'issuer_sha256' and c.user_id=u and c.account_id=a join public.recovered_native_bank_statement_rows n on n.review_id=c.review_id and n.ordinal=b.source_ordinal join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=n.signed_minor and t.date=(n.source->>'date')::date where k.user_id=u and k.account_id=a and v.plan->>'issuer_sha256'=h and n.ordinal<>target_ord and b.transaction_id=tx and public.native_bank_statement_book_link(u,a,h,n.ordinal,t.date,n.signed_minor)) then return true;end if;
 if to_regclass('public.recovered_rajhi_card_peer_members') is not null then
 execute 'select exists(select 1 from public.recovered_rajhi_card_peer_members m join public.recovered_rajhi_card_peer_commits k on k.review_id=m.review_id join public.recovered_native_bank_statement_commits c on c.issuer_sha256=m.document_sha256 and c.user_id=$1 and c.account_id=$2 join public.recovered_native_bank_statement_rows n on n.review_id=c.review_id and n.ordinal=m.source_ordinal where k.user_id=$1 and m.account_id=$2 and m.document_sha256=$3 and n.ordinal<>$4 and m.transaction_id=$5 and m.side=''bank'' and n.signed_minor=(m.source_row->>''signed_minor'')::numeric and n.source->>''date''=m.source_row->>''economic_date'' and public.rajhi_card_peer_member_current(m))' into found_claim using u,a,h,target_ord,tx;if found_claim then return true;end if;end if;
 if to_regclass('public.recovered_own_bank_peer_members') is not null then
 execute 'select exists(select 1 from public.recovered_own_bank_peer_members m join public.recovered_own_bank_peer_commits k on k.review_id=m.review_id join public.recovered_native_bank_statement_commits c on c.issuer_sha256=m.document_sha256 and c.user_id=$1 and c.account_id=$2 join public.recovered_native_bank_statement_rows n on n.review_id=c.review_id and n.ordinal=m.source_ordinal where k.user_id=$1 and m.account_id=$2 and m.document_sha256=$3 and n.ordinal<>$4 and m.transaction_id=$5 and n.signed_minor=(m.source_row->>''signed_minor'')::numeric and n.source->>''date''=m.source_row->>''economic_date'' and public.own_bank_peer_member_current(m))' into found_claim using u,a,h,target_ord,tx;if found_claim then return true;end if;end if;
 return false;
end$$;
revoke all on function public.native_other_occurrence_claim(uuid,uuid,text,integer,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
alter function public.recovered_bank_scope_validate(uuid,jsonb) rename to recovered_bank_scope_validate_pre_exact_occurrences;
revoke all on function public.recovered_bank_scope_validate_pre_exact_occurrences(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_bank_scope_validate(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a public.accounts%rowtype;c public.recovered_native_bank_statement_commits%rowtype;r public.recovered_native_bank_statement_rows%rowtype;book public.transactions%rowtype;s jsonb;v numeric;d date;idv uuid;ord int;ids uuid[]:='{}';ords int[]:='{}';mode text:=p->>'mode';
begin
 if mode not in('issuer_exact_distinct_cash_occurrence','owner_exact_existing_suffix_observation') or mode is null then return public.recovered_bank_scope_validate_pre_exact_occurrences(u,p);end if;
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['mode','account_id','account_name','source_identity_hash','issuer_sha256','owner_attestation_sha256','opening','closing','issuer_cutoff','owner_cutoff','rows','legacy_ids','reciprocal_bank_id']<>'{}'::jsonb or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'issuer_sha256','')!~'^[a-f0-9]{64}$' or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 4000 or p->'legacy_ids' is distinct from '[]'::jsonb or p->>'reciprocal_bank_id' is not null or exists(select 1 from public.recovered_bank_scope_commits where source_identity_hash=p->>'source_identity_hash') then raise exception 'Exact distinct native source scope required';end if;
 select * into a from public.accounts where id=(p->>'account_id')::uuid and user_id=u;if not found or a.type<>'Checking' or a.currency<>'SAR' or a.name is distinct from p->>'account_name' or exists(select 1 from public.account_shares where account_id=a.id and (owner_user_id<>u or show_balance is distinct from false)) or (mode='issuer_exact_distinct_cash_occurrence' and exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','source movement (classification held)')))) then raise exception 'Exact source owner/unshared neutral classification required';end if;
 select * into c from public.recovered_native_bank_statement_commits where user_id=u and account_id=a.id and issuer_sha256=p->>'issuer_sha256';if not found or c.owner_evidence_sha256 is distinct from p->>'owner_attestation_sha256' or c.opening_minor<>(p->>'opening')::numeric*100 or c.closing_minor<>(p->>'closing')::numeric*100 or a.balance*100<>c.closing_minor or c.issuer_through::text is distinct from p->>'issuer_cutoff' or c.owner_through::text is distinct from p->>'owner_cutoff' then raise exception 'Committed source chain and exact owner evidence differ';end if;
 for s in select value from jsonb_array_elements(p->'rows') loop
  ord:=(s->>'ordinal')::int;v:=(s->>'amount')::numeric;d:=(s->>'date')::date;idv:=(s->>'transaction_id')::uuid;
  select * into r from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=ord;
  if not found or ord=any(ords) or idv is null or idv=any(ids) or s->>'source_hash' is distinct from r.source_hash or v*100<>r.signed_minor or (s->>'running_balance')::numeric*100<>r.running_minor or d::text is distinct from r.source->>'date' or s->>'time' is distinct from r.source->>'time' or coalesce(trim(s->>'description'),'')='' or exists(select 1 from public.recovered_bank_scope_rows b join public.recovered_bank_scope_reviews rv on rv.id=b.review_id where b.transaction_id=idv or b.source_hash=r.source_hash or rv.plan->>'issuer_sha256'=c.issuer_sha256 and b.source_ordinal=ord) or public.native_bank_statement_book_link(u,a.id,c.issuer_sha256,ord,d,v*100) then raise exception 'Exact unclaimed native source occurrence required';end if;
  if mode='owner_exact_existing_suffix_observation' then
   select * into book from public.transactions where id=idv and user_id=u and "accountId"=a.id and status='Approved' and date=d and amount=v;
   if not found or ord<=c.issuer_count or r.source->>'basis' not in('owner_sms','owner_attestation_recovered') or s->>'basis'<>'owner_attested' or s->'existing' is distinct from 'true'::jsonb or s->>'kind'<>'owner_exact_existing_suffix_observed' or s->>'description' is distinct from book.description or not exists(select 1 from jsonb_array_elements_text(r.source->'book_candidate_ids')x where x.value=idv::text) then raise exception 'Exact authenticated owner suffix and existing approved row required';end if;
  else
   if ord>c.issuer_count or s->>'basis'<>'issuer' or s->'existing' is distinct from 'false'::jsonb or s->>'kind'<>'issuer_unclassified_cash_occurrence' or s->>'physical_page' is distinct from r.source->>'page' or s->>'physical_row' is distinct from r.source->>'physical_line' or r.source->'book_candidate_ids' is distinct from '[]'::jsonb or exists(select 1 from public.transactions where id=idv) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(d,'YYYY-MM')) then raise exception 'Exact separate issuer physical occurrence required';end if;
   if not exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=a.id and t.status='Approved' and t.amount=v and abs(t.date-d)<=3) or exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=a.id and t.status='Approved' and t.amount=v and abs(t.date-d)<=3 and not public.native_other_occurrence_claim(u,a.id,c.issuer_sha256,ord,t.id)) then raise exception 'Every near amount must be independently claimed by a distinct native occurrence';end if;
  end if;
  ids:=array_append(ids,idv);ords:=array_append(ords,ord);
 end loop;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.recovered_bank_scope_validate(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

-- The source report must expose every neutral distinct source occurrence as classification held.
create or replace function public.native_bank_statement_resolution(u uuid,a uuid,h text,o integer,d date,m numeric) returns text language plpgsql stable security definer set search_path='' as $$
declare k text;
begin
 select b.source_row->>'kind' into k from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits c on c.review_id=b.review_id join public.recovered_bank_scope_reviews v on v.id=c.review_id join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=m and t.date=d where c.user_id=u and c.account_id=a and c.mode in('issuer_exact_unlinked_cash_occurrence','issuer_exact_distinct_cash_occurrence') and v.plan->>'issuer_sha256'=h and b.source_ordinal=o;
 if k='owner_attested_investment_deposit_bank_side' then return 'owner_attested_investment_bank_side';end if;
 if k='issuer_unclassified_cash_occurrence' then return 'bank_side_classification_held';end if;
 if public.native_bank_statement_book_link(u,a,h,o,d,m) then return 'book_source_membership';end if;return 'unlinked';
end$$;
revoke all on function public.native_bank_statement_resolution(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;


-- 106 recovered_native_canonical_distinct_source
-- TEST ONLY: the canonical bank-first registry is the source of truth. A nearby
-- equal amount already bound to a DIFFERENT native occurrence is not a duplicate.
-- Prior fallback memberships may be read, but this does not authorize their creation.
alter function public.native_other_occurrence_claim(uuid,uuid,text,integer,uuid) rename to native_other_occurrence_claim_pre_canonical;
revoke all on function public.native_other_occurrence_claim_pre_canonical(uuid,uuid,text,integer,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.native_other_occurrence_claim(u uuid,a uuid,h text,target_ord integer,tx uuid) returns boolean language plpgsql stable security definer set search_path='' as $$
begin
 if public.native_other_occurrence_claim_pre_canonical(u,a,h,target_ord,tx) then return true;end if;
 return exists(select 1
 from public.recovered_complete_bank_economic_members b
 join public.recovered_complete_bank_economic_commits k on k.review_id=b.review_id and k.user_id=u
 join public.recovered_complete_bank_economic_reviews v on v.id=k.review_id and v.user_id=u
 join public.recovered_complete_bank_economic_confirmations i on i.review_id=v.id and i.digest=v.digest and public.complete_bank_review_is_authorized(v.id,v.digest)
 join public.recovered_native_bank_statement_commits c on c.user_id=u and c.account_id=a and c.issuer_sha256=h
 join public.recovered_native_bank_statement_rows n on n.review_id=c.review_id and n.ordinal=b.source_ordinal
 join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and to_jsonb(t)=b.applied_book
 where b.account_id=a and b.document_sha256=h and b.transaction_id=tx and b.source_ordinal<>target_ord
  and n.signed_minor=(b.source_row->>'signed_amount')::numeric*100 and n.source->>'date'=b.source_row->>'native_date' and t.amount*100=n.signed_minor
  and public.native_bank_statement_book_link(u,a,h,n.ordinal,(n.source->>'date')::date,n.signed_minor));
end$$;
revoke all on function public.native_other_occurrence_claim(uuid,uuid,text,integer,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;


-- 107 recovered_native_merchant_alias
-- TEST ONLY; exact single merchant date alias reuses reviewed category-only transition custody/guard.
create function public.validate_native_merchant_alias(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;old public.transactions%rowtype;t public.transactions%rowtype;n public.recovered_native_bank_statement_rows%rowtype;c public.recovered_native_bank_statement_commits%rowtype;s public.recovered_bank_scope_rows%rowtype;budget text;
begin
 if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=a and user_id=u and type='Checking' and currency='SAR') or exists(select 1 from public.account_shares where account_id=a and show_balance is distinct from false) or p->>'mode'<>'native_merchant_date_alias' then raise exception 'Owner merchant source exact scope required';end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(p->>'native_review_id')::uuid and user_id=u and account_id=a and issuer_sha256=p->>'document_sha256';if not found then raise exception 'Independent native issuer review required';end if;
 select * into n from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=(p->>'source_ordinal')::int and source_hash=p->>'source_hash';if not found or n.source->>'basis'<>'issuer' or n.source->>'source_class'<>'merchant_purchase' or n.signed_minor>=0 then raise exception 'Native merchant source required';end if;
 select * into old from public.transactions where id=(p->'old_book'->>'id')::uuid and user_id=u;if not found or to_jsonb(old) is distinct from p->'old_book' or old."accountId"<>a or old.status<>'Approved' or old.type<>'expense' or old.amount*100<>n.signed_minor or old.date::date=(n.source->>'date')::date or abs(old.date::date-(n.source->>'date')::date)>4 or date_trunc('month',old.date-interval '27 days') is distinct from date_trunc('month',(n.source->>'date')::date-interval '27 days') or length(trim(old.description))<5 or upper(trim(p->>'native_merchant')) not like upper(trim(old.description))||' %' or coalesce(p->>'native_line_sha256','')!~'^[a-f0-9]{64}$' or coalesce(old."transferGroupId",old.transfer_group_id) is not null or old.historical_transfer_restoration_id is not null or old.historical_false_transfer_reclassification_id is not null or old.reconciliation_adjustment_id is not null or public.own_bank_peer_conflict(old.id,null,null,null) or exists(select 1 from public.recovered_merged_expense_legacy where transaction_id=old.id) then raise exception 'Unique exact prior merchant date alias required';end if;budget:=coalesce(old.budget_category,old."budgetCategory",old.category);
 if exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all',lower(trim(budget)),lower(trim(old.category))))) or exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(old.date,'YYYY-MM'),to_char((n.source->>'date')::date,'YYYY-MM'))) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=old.id) or exists(select 1 from public.rewards_tx_links where financial_tx_id=old.id::text) or (select count(*) from public.recovered_native_bank_statement_rows x where x.review_id=c.review_id and x.signed_minor=n.signed_minor and abs((x.source->>'date')::date-old.date::date)<=4)<>1 then raise exception 'Shared/locked or ambiguous native merchant date alias';end if;
 select b.* into s from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits k on k.review_id=b.review_id join public.recovered_bank_scope_reviews r on r.id=k.review_id where k.user_id=u and k.account_id=a and b.transaction_id=(p->'component_book'->>'id')::uuid and b.source_ordinal=n.ordinal and r.plan->>'issuer_sha256'=c.issuer_sha256;if not found then raise exception 'Existing source membership required';end if;
 select * into t from public.transactions where id=s.transaction_id and user_id=u;if not found or to_jsonb(t) is distinct from p->'component_book' or t."accountId"<>a or t.status<>'Approved' or t.amount*100<>n.signed_minor or t.date::date<>(n.source->>'date')::date or t.category<>'Source movement (classification held)' or t.budget_category is not null or t."budgetCategory" is not null or t.description is distinct from s.source_row->>'description' or exists(select 1 from public.recovered_merged_expense_transitions where transaction_id=t.id) or exists(select 1 from public.transactions x where x.user_id=u and x."accountId"=a and x.status='Approved' and x.id not in(old.id,t.id) and x.amount=old.amount and abs(x.date::date-old.date::date)<=4) then raise exception 'Exact unclaimed source component or unique date alias differs';end if;return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_native_merchant_alias(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_native_merchant_alias(p_id uuid,p_user uuid,p_plan jsonb,p_doc bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin if actor is null or actor=p_user or p_doc is null or encode(sha256(p_doc),'hex') is distinct from p_plan->>'document_sha256' then raise exception 'Independent original issuer bytes required';end if;s:=public.validate_native_merchant_alias(p_user,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_user,p_plan,s)::text,'UTF8')),'hex');insert into public.recovered_merged_expense_reviews values(p_id,p_user,actor,p_plan,s,d);return d;end$$;
revoke all on function public.retain_native_merchant_alias(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_native_merchant_alias(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_native_merchant_alias(p_id uuid,p_digest text,p_doc bytea) returns void language plpgsql security definer set search_path='' as $$declare r public.recovered_merged_expense_reviews%rowtype;actor uuid:=auth.uid();begin select * into r from public.recovered_merged_expense_reviews where id=p_id;if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or p_doc is null or encode(sha256(p_doc),'hex') is distinct from r.plan->>'document_sha256' or public.validate_native_merchant_alias(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact reviewed merchant alias required';end if;insert into public.recovered_merged_expense_confirmations values(p_id,actor,p_digest);end$$;
revoke all on function public.confirm_native_merchant_alias(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_native_merchant_alias(uuid,text,bytea) to finova_source_reviewer;
create function public.read_native_merchant_alias(p_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.recovered_merged_expense_reviews%rowtype;m public.recovered_merged_expense_transitions%rowtype;begin if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner merchant source scope required';end if;select x.* into r from public.recovered_merged_expense_reviews x join public.recovered_merged_expense_commits c on c.review_id=x.id where x.id=p_id and x.user_id=u and x.plan->>'mode'='native_merchant_date_alias';if not found then return null;end if;select * into m from public.recovered_merged_expense_transitions where review_id=p_id;if not found or not public.merged_expense_transition_current(m) or not exists(select 1 from public.recovered_merged_expense_legacy l join public.transactions t on t.id=l.transaction_id where l.review_id=p_id and to_jsonb(t)=l.rejected_book) then return jsonb_build_object('status','held_stale_native_merchant_alias');end if;return jsonb_build_object('status','exact_native_merchant_alias_reviewed','source_ordinal',m.source_ordinal,'transaction_id',m.transaction_id,'old_book_date',r.plan->'old_book'->>'date','native_date',r.plan->'component_book'->>'date','new_source_count',0,'same_budget_cycle',true,'current_balance_changed',false);end$$;
revoke all on function public.read_native_merchant_alias(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_native_merchant_alias(uuid) to authenticated;
create function public.apply_native_merchant_alias(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.recovered_merged_expense_reviews%rowtype;p jsonb;s jsonb;post jsonb;old jsonb;prior jsonb;b uuid;t uuid;a uuid;budget text;cat text;fields jsonb;scope public.recovered_bank_scope_rows%rowtype;book jsonb;result jsonb;begin
 if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_merged_expense_commits,public.recovered_merged_expense_transitions in share row exclusive mode;select * into r from public.recovered_merged_expense_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.recovered_merged_expense_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent owner review required';end if;if exists(select 1 from public.recovered_merged_expense_commits where review_id=p_id) then return public.read_native_merchant_alias(p_id);end if;p:=r.plan;s:=public.validate_native_merchant_alias(u,p);if s is distinct from r.snapshot then raise exception 'Reviewed merchant source graph stale';end if;old:=p->'old_book';prior:=p->'component_book';a:=(p->>'account_id')::uuid;b:=(old->>'id')::uuid;t:=(prior->>'id')::uuid;budget:=coalesce(old->>'budget_category',old->>'budgetCategory',old->>'category');cat:=old->>'category';fields:=jsonb_build_object('category',cat,'budgetCategory',budget,'budget_category',budget);select * into scope from public.recovered_bank_scope_rows where transaction_id=t;
 insert into public.recovered_merged_expense_commits(review_id,user_id,account_id,group_count,component_count) values(p_id,u,a,1,1);update public.transactions set status='Rejected',rejection_reason='Exact native merchant occurrence supersedes imported date alias',updated_at=now() where id=b and user_id=u;select to_jsonb(x) into book from public.transactions x where id=b;insert into public.recovered_merged_expense_legacy values(p_id,b,'merchant_date_alias_replaced',old,book);insert into public.recovered_merged_expense_transitions values(p_id,t,scope.review_id,(p->>'source_ordinal')::int,prior,fields,txid_current());update public.transactions set category=cat,"budgetCategory"=budget,budget_category=budget,updated_at=now() where id=t and user_id=u;
 post:=public.recovered_bank_scope_snapshot(u);if s-'bank' is distinct from post-'bank' or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'bank')x where (x->>'id')::uuid not in(b,t)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post->'bank')x where (x->>'id')::uuid not in(b,t)) then raise exception 'Unrelated financial graph changed';end if;result:=public.read_native_merchant_alias(p_id);if result->>'status'<>'exact_native_merchant_alias_reviewed' then raise exception 'Exact merchant source readback differs';end if;return result;end$$;
revoke all on function public.apply_native_merchant_alias(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_native_merchant_alias(uuid,text) to authenticated;

-- Preserve prior merged expense scope.
create or replace function public.read_merged_source_expense(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();c public.recovered_merged_expense_commits%rowtype;current_count int;begin if not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner scoped merged source review required';end if;select k.* into c from public.recovered_merged_expense_commits k join public.recovered_merged_expense_reviews v on v.id=k.review_id where k.user_id=u and k.account_id=p_account and v.plan->>'mode' is distinct from 'native_merchant_date_alias' order by k.committed_at desc limit 1;if not found then return null;end if;select (select count(*) from public.recovered_merged_expense_transitions t where t.review_id=c.review_id and public.merged_expense_transition_current(t))+(select count(*) from public.recovered_merged_expense_new_members m where m.review_id=c.review_id and public.merged_expense_new_member_current(m)) into current_count;if current_count<>c.component_count or exists(select 1 from public.recovered_merged_expense_legacy l join public.transactions t on t.id=l.transaction_id where l.review_id=c.review_id and to_jsonb(t) is distinct from l.rejected_book) then return jsonb_build_object('status','held_stale_merged_source_expense');end if;return jsonb_build_object('status','exact_native_expense_components_reviewed','review_id',c.review_id,'group_count',c.group_count,'component_count',current_count,'new_source_count',(select count(*) from public.recovered_merged_expense_new_members where review_id=c.review_id),'legacy_count',(select count(*) from public.recovered_merged_expense_legacy where review_id=c.review_id),'source_amount_date_identity_unchanged',true,'current_balance_changed',false);end$$;


-- 108 recovered_owner_quarterly_broker_route
-- TEST ONLY. One owner-confirmed source relation uses an already existing exact
-- bank source membership and already existing broker deposit; raw links remain audit.
create table public.recovered_owner_quarterly_route_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,projection jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.recovered_owner_quarterly_route_confirmations(id uuid primary key references public.recovered_owner_quarterly_route_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.recovered_owner_quarterly_route_commits(id uuid primary key references public.recovered_owner_quarterly_route_reviews(id),user_id uuid not null references auth.users(id),bank_transaction_id uuid not null unique references public.transactions(id),broker_transaction_id uuid not null unique references public.investment_transactions(id),broker_review_id uuid not null references public.recovered_quarterly_broker_commits(id),broker_ordinal int not null,unique(broker_review_id,broker_ordinal),digest text not null);
do $$declare t text;begin foreach t in array array['recovered_owner_quarterly_route_reviews','recovered_owner_quarterly_route_confirmations','recovered_owner_quarterly_route_commits'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_source_route before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);end loop;end$$;
create function public.project_recovered_owner_quarterly_route(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare b public.recovered_bank_scope_commits%rowtype;bs public.recovered_bank_scope_rows%rowtype;r public.recovered_quarterly_broker_reviews%rowtype;c public.recovered_quarterly_broker_commits%rowtype;x jsonb;it public.investment_transactions%rowtype;t public.transactions%rowtype;conflict boolean;minor bigint;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or coalesce(p->>'owner_message_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_confirmation_ref','')='' then raise exception 'Exact owner-attested relationship required';end if;
 select * into b from public.recovered_bank_scope_commits where review_id=(p->>'bank_review_id')::uuid and user_id=u and mode='new_issuer_checking';
 if not found or not exists(select 1 from public.accounts where id=b.account_id and user_id=u and type='Checking' and currency='SAR') or not exists(select 1 from public.recovered_bank_scope_reviews z join public.recovered_bank_scope_confirmations f on f.review_id=z.id and f.digest=z.digest and f.reviewer_actor not in(u,z.intake_actor) where z.id=b.review_id and z.user_id=u and z.plan->>'issuer_sha256'=p->>'bank_document_sha') then raise exception 'Distinct independently reviewed checking source required';end if;
 select * into bs from public.recovered_bank_scope_rows where review_id=b.review_id and source_ordinal=(p->>'bank_ordinal')::int and source_hash=p->>'bank_source_sha' and transaction_id=(p->>'bank_transaction_id')::uuid;
 if not found or bs.source_row->>'basis'<>'issuer' or (bs.source_row->>'amount')::numeric>=0 or (bs.source_row->>'date')::date is distinct from (p->>'source_date')::date then raise exception 'Exact bank withdrawal occurrence required';end if;
 select * into t from public.transactions where id=bs.transaction_id and user_id=u and "accountId"=b.account_id and status='Approved';
 if not found or to_jsonb(t) is distinct from bs.book_snapshot or t.amount is distinct from (bs.source_row->>'amount')::numeric or t.date is distinct from (p->>'source_date')::date then raise exception 'Existing reviewed bank row differs';end if;
 select * into r from public.recovered_quarterly_broker_reviews where id=(p->>'broker_review_id')::uuid and owner_id=u;
 if not found or r.account_id=b.account_id or not exists(select 1 from public.recovered_quarterly_broker_confirmations f where f.id=r.id and f.digest=r.digest and f.actor not in(u,r.actor)) then raise exception 'Independently reviewed quarterly broker source required';end if;
 select * into c from public.recovered_quarterly_broker_commits where id=r.id;
 if not found or public.rqb_snapshot(u,r.account_id,r.portfolio_id) is distinct from c.raw_after then raise exception 'Current source authority stale';end if;
 select value into x from jsonb_array_elements(r.manifest->'rows') where (value->>'ordinal')::int=(p->>'broker_ordinal')::int;
 if not found or x->>'kind'<>'deposit' or x->>'symbol'<>'CASH' or x->>'source_hash' is distinct from p->>'broker_source_sha' or x->>'reference' is distinct from p->>'broker_reference' or x->>'date' is distinct from p->>'source_date' or x->>'doc_sha' is distinct from p->>'broker_document_sha' then raise exception 'Exact quarterly broker deposit occurrence differs';end if;
 minor:=(x->>'amount_minor')::bigint;if minor<=0 or minor<>-t.amount*100 or minor is distinct from (p->>'amount_minor')::bigint then raise exception 'Exact reciprocal source amount differs';end if;
 select * into it from public.investment_transactions where id=(p->>'broker_transaction_id')::uuid and user_id=u and account_id=r.account_id and portfolio_id=r.portfolio_id and date::date=(p->>'source_date')::date and type='deposit' and currency='SAR' and total*100=minor and symbol='CASH';
 if not found or (select count(*) from public.investment_transactions i where i.user_id=u and i.account_id=r.account_id and i.date=it.date and i.type='deposit' and i.currency='SAR' and i.total*100=minor)<>1 or it.linked_cash_account_id::text is distinct from p->>'prior_cash_account_id' or it.linked_cash_account_id::text=b.account_id::text then raise exception 'Unique existing broker deposit and explicit superseded raw origin required';end if;
 if to_regclass('public.recovered_bank_broker_economic_routes') is not null then execute 'select exists(select 1 from public.recovered_bank_broker_economic_routes where bank_transaction_id=$1 or broker_transaction_id=$2)' into conflict using t.id,it.id;if conflict then raise exception 'Bank or broker occurrence already claimed';end if;end if;
 return jsonb_build_object('bank_account_id',b.account_id,'bank_transaction_id',t.id,'broker_account_id',r.account_id,'broker_transaction_id',it.id,'broker_review_id',r.id,'broker_ordinal',(x->>'ordinal')::int,'bank_ordinal',bs.source_ordinal,'source_date',p->>'source_date','broker_reference',x->>'reference','amount_minor',minor::text,'prior_cash_account_id',it.linked_cash_account_id,'bank_name',(select name from public.accounts where id=b.account_id),'source_relationship_only',true,'financial_posting',false);
end$$;
revoke all on function public.project_recovered_owner_quarterly_route(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.review_recovered_owner_quarterly_route(p_id uuid,p_owner uuid,p_plan jsonb,p_owner_message bytea) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();v jsonb;d text;begin if a is null or a=p_owner or p_owner_message is null or encode(sha256(p_owner_message),'hex') is distinct from p_plan->>'owner_message_sha256' then raise exception 'Independent owner message custody required';end if;v:=public.project_recovered_owner_quarterly_route(p_owner,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,v)::text,'UTF8')),'hex');insert into public.recovered_owner_quarterly_route_reviews values(p_id,p_owner,a,p_plan,v,d);return d;end$$;
revoke all on function public.review_recovered_owner_quarterly_route(uuid,uuid,jsonb,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.review_recovered_owner_quarterly_route(uuid,uuid,jsonb,bytea) to finova_source_custodian;
create function public.confirm_recovered_owner_quarterly_route(p_id uuid,p_digest text,p_owner_message bytea) returns void language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.recovered_owner_quarterly_route_reviews%rowtype;begin select * into r from public.recovered_owner_quarterly_route_reviews where id=p_id;if not found or a is null or a in(r.user_id,r.intake_actor) or p_digest is distinct from r.digest or p_owner_message is null or encode(sha256(p_owner_message),'hex') is distinct from r.plan->>'owner_message_sha256' or public.project_recovered_owner_quarterly_route(r.user_id,r.plan) is distinct from r.projection then raise exception 'Independent source review required';end if;insert into public.recovered_owner_quarterly_route_confirmations values(p_id,a,p_digest);end$$;
revoke all on function public.confirm_recovered_owner_quarterly_route(uuid,text,bytea) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.confirm_recovered_owner_quarterly_route(uuid,text,bytea) to finova_source_reviewer;
create function public.commit_recovered_owner_quarterly_route(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.recovered_owner_quarterly_route_reviews%rowtype;v jsonb;begin perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.recovered_owner_quarterly_route_commits in share row exclusive mode;if to_regclass('public.recovered_bank_broker_economic_routes') is not null then execute 'lock table public.recovered_bank_broker_economic_routes in share row exclusive mode';end if;select * into r from public.recovered_owner_quarterly_route_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.recovered_owner_quarterly_route_confirmations f where f.id=p_id and f.digest=p_digest and f.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independently reviewed owner authorization required';end if;v:=public.project_recovered_owner_quarterly_route(u,r.plan);if v is distinct from r.projection then raise exception 'Reviewed relationship stale';end if;if exists(select 1 from public.recovered_owner_quarterly_route_commits where id=p_id) then return v||jsonb_build_object('status','already_committed');end if;insert into public.recovered_owner_quarterly_route_commits values(p_id,u,(v->>'bank_transaction_id')::uuid,(v->>'broker_transaction_id')::uuid,(v->>'broker_review_id')::uuid,(v->>'broker_ordinal')::int,p_digest);return v||jsonb_build_object('status','committed');end$$;
revoke all on function public.commit_recovered_owner_quarterly_route(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.commit_recovered_owner_quarterly_route(uuid,text) to authenticated;
create function public.reject_duplicate_owner_quarterly_route() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.recovered_owner_quarterly_route_commits where bank_transaction_id=new.bank_transaction_id or broker_transaction_id=new.broker_transaction_id) then raise exception 'Source occurrence already linked to quarterly broker';end if;return new;end$$;
revoke all on function public.reject_duplicate_owner_quarterly_route() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
do $$begin if to_regclass('public.recovered_bank_broker_economic_routes') is not null then execute 'create trigger reject_duplicate_owner_quarterly_route before insert on public.recovered_bank_broker_economic_routes for each row execute function public.reject_duplicate_owner_quarterly_route()';end if;end$$;
alter function public.read_my_recovered_quarterly_broker_ledgers() rename to read_my_recovered_quarterly_broker_ledgers_pre_owner_route;
revoke all on function public.read_my_recovered_quarterly_broker_ledgers_pre_owner_route() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.read_my_recovered_quarterly_broker_ledgers() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r jsonb;z record;v jsonb;routes jsonb;minor bigint;out jsonb:='[]';begin
 for r in select value from jsonb_array_elements(public.read_my_recovered_quarterly_broker_ledgers_pre_owner_route()) loop
  if r->>'status'='stale' then out:=out||jsonb_build_array(r);continue;end if;routes:='[]';minor:=0;
  for z in select a.* from public.recovered_owner_quarterly_route_reviews a join public.recovered_owner_quarterly_route_commits c on c.id=a.id and c.digest=a.digest and c.user_id=u join public.recovered_owner_quarterly_route_confirmations f on f.id=a.id and f.digest=a.digest and f.reviewer_actor not in(u,a.intake_actor) join public.recovered_quarterly_broker_reviews q on q.id=c.broker_review_id and q.account_id=(r->>'account_id')::uuid where a.user_id=u loop
   begin v:=public.project_recovered_owner_quarterly_route(u,z.plan);if v is distinct from z.projection then continue;end if;routes:=routes||jsonb_build_array(v);minor:=minor+(v->>'amount_minor')::bigint;exception when others then null;end;
  end loop;
  out:=out||jsonb_build_array(r||jsonb_build_object('owner_confirmed_source_routes',routes,'owner_confirmed_funding_minor',minor::text,'unlinked_funding_minor',((r->>'source_funding_minor')::bigint-minor)::text));
 end loop;return out;end$$;
revoke all on function public.read_my_recovered_quarterly_broker_ledgers() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.read_my_recovered_quarterly_broker_ledgers() to authenticated;


-- 109 recovered_native_bank_composite_ledger
-- TEST ONLY: actual canonical approved source ledger composed from independently reviewed
-- source registries. Source opening is used only when every source occurrence, actual
-- ledger row and noncash basis are individually verified. No new money or mutations.
create function public.native_bank_composite_source_ids(u uuid,a uuid,h text,o integer,d date,m numeric) returns uuid[] language plpgsql stable security definer set search_path='' as $$
declare ids uuid[]:='{}';p uuid[];name text;cm text;fn text;where_clause text;begin
 select coalesce(array_agg(b.transaction_id),'{}') into p from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits k on k.review_id=b.review_id join public.recovered_bank_scope_reviews r on r.id=k.review_id join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=m and t.date=d where k.user_id=u and k.account_id=a and r.plan->>'issuer_sha256'=h and b.source_ordinal=o and (b.source_row->>'amount')::numeric*100=m and b.source_row->>'date'=d::text;ids:=ids||p;
 if to_regclass('public.recovered_native_bank_payroll_components') is not null then execute 'select coalesce(array_agg(b.transaction_id),''{}'') from public.recovered_native_bank_payroll_components b join public.recovered_native_bank_payroll_commits k on k.review_id=b.review_id join public.recovered_native_bank_statement_commits c on c.review_id=k.source_review_id join public.transactions t on t.id=b.transaction_id and t.user_id=$1 and t."accountId"=$2 and t.status=''Approved'' and t.date=$4 and t.type=''income'' and t.amount=(b.component->>''amount'')::numeric and t.category=b.component->>''category'' where k.user_id=$1 and k.account_id=$2 and c.issuer_sha256=$3 and b.ordinal=$5' into p using u,a,h,d,o;ids:=ids||p;end if;
 if to_regclass('public.recovered_native_bank_repair_members') is not null then execute 'select coalesce(array_agg(b.transaction_id),''{}'') from public.recovered_native_bank_repair_members b join public.recovered_native_bank_repair_commits k on k.review_id=b.review_id join public.recovered_native_bank_statement_commits c on c.review_id=b.source_review_id join public.transactions t on t.id=b.transaction_id and t.user_id=$1 and t."accountId"=$2 and t.status=''Approved'' and t.date=$5 and t.amount*100=$6 and to_jsonb(t)=b.applied_book where k.user_id=$1 and k.account_id=$2 and c.issuer_sha256=$3 and b.ordinal=$4 and b.source_row->>''date''=$5::text and (b.source_row->>''signed_minor'')::numeric=$6' into p using u,a,h,o,d,m;ids:=ids||p;end if;
 if to_regclass('public.recovered_native_broker_date_members') is not null then execute 'select coalesce(array_agg(k.bank_id),''{}'') from public.recovered_native_broker_date_members k join public.recovered_native_bank_statement_commits c on c.review_id=k.source_review_id join public.transactions b on b.id=k.bank_id join public.transactions x on x.id=k.duplicate_id join public.investment_transactions t on t.id=k.provider_id where k.user_id=$1 and k.account_id=$2 and c.issuer_sha256=$3 and k.ordinal=$4 and b.date=$5 and b.amount*100=$6 and b.status=''Approved'' and x.status=''Rejected'' and to_jsonb(b)=k.applied_bank and to_jsonb(x)=k.applied_duplicate and to_jsonb(t)=k.applied_provider' into p using u,a,h,o,d,m;ids:=ids||p;end if;
 -- Exact reviewed source peers and component-specific successor registries are optional.
 for name,cm,fn,where_clause in select * from (values
 ('recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_commits','rajhi_card_peer_member_current',' and r.side=''bank'''),
 ('recovered_own_bank_peer_members','recovered_own_bank_peer_commits','own_bank_peer_member_current',''),
 ('recovered_atm_duplicate_members','recovered_atm_duplicate_commits','atm_duplicate_member_current',''),
 ('recovered_merged_expense_new_members','recovered_merged_expense_commits','merged_expense_new_member_current',''))v(n,c,f,w) loop
  if to_regclass('public.'||name) is not null and to_regprocedure('public.'||fn||'(public.'||name||')') is not null then execute format('select coalesce(array_agg(r.transaction_id),''{}'') from public.%I r join public.%I k on k.review_id=r.review_id where k.user_id=$1 and r.account_id=$2 and r.document_sha256=$3 and r.source_ordinal=$4 and r.source_row->>''economic_date''=$5::text and (r.source_row->>''signed_minor'')::numeric=$6 and public.%I(r)%s',name,cm,fn,where_clause) into p using u,a,h,o,d,m;ids:=ids||p;end if;
 end loop;
 if to_regclass('public.recovered_complete_bank_economic_members') is not null then execute 'select coalesce(array_agg(b.transaction_id),''{}'') from public.recovered_complete_bank_economic_members b join public.recovered_complete_bank_economic_commits k on k.review_id=b.review_id join public.transactions t on t.id=b.transaction_id where k.user_id=$1 and b.account_id=$2 and b.document_sha256=$3 and b.source_ordinal=$4 and b.source_row->>''native_date''=$5::text and (b.source_row->>''signed_amount'')::numeric*100=$6 and t.user_id=$1 and t."accountId"=$2 and t.status=''Approved'' and t.amount*100=$6' into p using u,a,h,o,d,m;ids:=ids||p;end if;
 return ids;
end$$;
revoke all on function public.native_bank_composite_source_ids(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Additional reviewed native registry rows affect source linkage, never inferred matches.
alter function public.native_bank_statement_book_link(uuid,uuid,text,integer,date,numeric) rename to native_bank_statement_book_link_pre_composite;
revoke all on function public.native_bank_statement_book_link_pre_composite(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.native_bank_statement_book_link(u uuid,a uuid,h text,o integer,d date,m numeric) returns boolean language plpgsql stable security definer set search_path='' as $$declare ok boolean;begin
 -- Source-display path uses previously guarded links plus new exact registries.
 -- The complete economic reader separately enumerates ALL IDs and rejects duplicate claims.
 if public.native_bank_statement_book_link_pre_composite(u,a,h,o,d,m) then return true;end if;
 if to_regclass('public.recovered_atm_duplicate_members') is not null then execute 'select exists(select 1 from public.recovered_atm_duplicate_members r join public.recovered_atm_duplicate_commits k on k.review_id=r.review_id where k.user_id=$1 and r.account_id=$2 and r.document_sha256=$3 and r.source_ordinal=$4 and r.source_row->>''economic_date''=$5::text and (r.source_row->>''signed_minor'')::numeric=$6 and public.atm_duplicate_member_current(r))' into ok using u,a,h,o,d,m;if ok then return true;end if;end if;
 if to_regclass('public.recovered_merged_expense_new_members') is not null then execute 'select exists(select 1 from public.recovered_merged_expense_new_members r join public.recovered_merged_expense_commits k on k.review_id=r.review_id where k.user_id=$1 and r.account_id=$2 and r.document_sha256=$3 and r.source_ordinal=$4 and r.source_row->>''economic_date''=$5::text and (r.source_row->>''signed_minor'')::numeric=$6 and public.merged_expense_new_member_current(r))' into ok using u,a,h,o,d,m;if ok then return true;end if;end if;return false;
end$$;
revoke all on function public.native_bank_statement_book_link(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
alter function public.native_bank_statement_resolution(uuid,uuid,text,integer,date,numeric) rename to native_bank_statement_resolution_pre_composite;
revoke all on function public.native_bank_statement_resolution_pre_composite(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.native_bank_statement_resolution(u uuid,a uuid,h text,o integer,d date,m numeric) returns text language plpgsql stable security definer set search_path='' as $$declare ok boolean;k text;begin
 if to_regclass('public.recovered_merged_expense_transitions') is not null then execute 'select exists(select 1 from public.recovered_merged_expense_transitions t join public.recovered_bank_scope_rows r on r.review_id=t.source_scope_review and r.source_ordinal=t.source_ordinal and r.transaction_id=t.transaction_id join public.recovered_bank_scope_commits c on c.review_id=r.review_id join public.recovered_bank_scope_reviews rv on rv.id=r.review_id where c.user_id=$1 and c.account_id=$2 and rv.plan->>''issuer_sha256''=$3 and r.source_ordinal=$4 and r.source_row->>''date''=$5::text and (r.source_row->>''amount'')::numeric*100=$6 and public.merged_expense_transition_current(t))' into ok using u,a,h,o,d,m;if ok then return 'book_source_membership';end if;end if;
 if to_regclass('public.recovered_merged_expense_new_members') is not null then execute 'select exists(select 1 from public.recovered_merged_expense_new_members r join public.recovered_merged_expense_commits c on c.review_id=r.review_id where c.user_id=$1 and r.account_id=$2 and r.document_sha256=$3 and r.source_ordinal=$4 and r.source_row->>''economic_date''=$5::text and (r.source_row->>''signed_minor'')::numeric=$6 and public.merged_expense_new_member_current(r))' into ok using u,a,h,o,d,m;if ok then return 'book_source_membership';end if;end if;
 if to_regclass('public.recovered_native_bank_repair_members') is not null then execute 'select r.kind from public.recovered_native_bank_repair_members r join public.recovered_native_bank_repair_commits c on c.review_id=r.review_id join public.recovered_native_bank_statement_commits n on n.review_id=r.source_review_id join public.transactions t on t.id=r.transaction_id and to_jsonb(t)=r.applied_book where c.user_id=$1 and c.account_id=$2 and n.issuer_sha256=$3 and r.ordinal=$4 and t.date=$5 and t.amount*100=$6 and t.status=''Approved''' into k using u,a,h,o,d,m;if k in('purpose_held_existing_observation','unverified_budget_raw_source_hold','issuer_cash_after_recurring_hold') then return 'bank_side_classification_held';end if;end if;
 return public.native_bank_statement_resolution_pre_composite(u,a,h,o,d,m);
end$$;
revoke all on function public.native_bank_statement_resolution(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Only actual immutable audit-linked opening/anchor basis may be excluded from cash replay.
create function public.native_bank_verified_basis(u uuid,a uuid,tid uuid) returns boolean language plpgsql stable security definer set search_path='' as $$declare b public.transactions%rowtype;ok boolean;begin
 select * into b from public.transactions where id=tid and user_id=u and "accountId"=a and status='Approved' and category='Reconciliation Adjustment';if not found then return false;end if;
 if b.reconciliation_adjustment_id is not null and exists(select 1 from public.reconciliation_adjustments r where r.id=b.reconciliation_adjustment_id and r.user_id=u and r.entity_id=a and r.entity_type='account' and r.generated_transaction_id=b.id and r.status='applied' and r.delta=b.amount and r.effective_date=b.date and r.reversed_by_adjustment_id is null) then return true;end if;
 if b.historical_transfer_restoration_id is not null and to_regclass('public.historical_transfer_restorations') is not null then execute 'select exists(select 1 from public.historical_transfer_restorations r where r.id=$1 and r.user_id=$2 and r.reversed_at is null and r.anchor_date=$3 and ((r.debit_account_id=$4 and not r.debit_is_investment and r.debit_basis_id=$5 and r.amount=$6) or(r.credit_account_id=$4 and not r.credit_is_investment and r.credit_basis_id=$5 and -r.amount=$6)))' into ok using b.historical_transfer_restoration_id,u,b.date,a,b.id,b.amount;if ok then return true;end if;end if;
 if b.historical_false_transfer_reclassification_id is not null and to_regclass('public.historical_false_transfer_reclassifications') is not null then execute 'select exists(select 1 from public.historical_false_transfer_reclassifications r where r.id=$1 and r.user_id=$2 and r.reversed_at is null and r.bank_basis_date=$3 and r.bank_account_id=$4 and r.bank_row_id=$5 and r.amount=$6)' into ok using b.historical_false_transfer_reclassification_id,u,b.date,a,b.id,b.amount;if ok then return true;end if;end if;return false;
end$$;
revoke all on function public.native_bank_verified_basis(uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.read_native_bank_composite_ledger(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_native_bank_statement_commits%rowtype;n public.recovered_native_bank_statement_rows%rowtype;ids uuid[]:='{}';rowids uuid[];basis uuid[]:='{}';cur numeric;net numeric;canonical jsonb;neutral jsonb;missing int[]:='{}';uncounted jsonb;duplicate boolean:=false;b public.transactions%rowtype;source_cnt int:=0;basis_count int;basis_minor numeric;raw_count int;v numeric;cnt int;peer_count int:=0;subcount int;tbl text;peer_col text;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u and type in('Checking','Savings')) then raise exception 'Owner scoped complete native source ledger required';end if;
 select * into c from public.recovered_native_bank_statement_commits where user_id=u and account_id=p_account order by owner_through desc,committed_at desc limit 1;if not found then return null;end if;
 select balance*100 into cur from public.accounts where id=p_account and user_id=u;
 for n in select * from public.recovered_native_bank_statement_rows where review_id=c.review_id order by ordinal loop
  rowids:=public.native_bank_composite_source_ids(u,p_account,c.issuer_sha256,n.ordinal,(n.source->>'date')::date,n.signed_minor);select count(*),coalesce(sum(t.amount*100),0) into cnt,v from public.transactions t where t.id=any(rowids) and t.user_id=u and t."accountId"=p_account and t.status='Approved';
  if cnt=0 or cnt<>cardinality(rowids) or v<>n.signed_minor then missing:=array_append(missing,n.ordinal);else if ids&&rowids then duplicate:=true;end if;ids:=ids||rowids;source_cnt:=source_cnt+1;end if;
 end loop;
 for b in select * from public.transactions where user_id=u and "accountId"=p_account and status='Approved' loop if not(b.id=any(ids)) and public.native_bank_verified_basis(u,p_account,b.id) then basis:=array_append(basis,b.id);end if;end loop;
 select count(*),coalesce(sum(amount*100),0),coalesce(jsonb_agg(jsonb_build_object('id',id,'amount_minor',(amount*100)::numeric(30,0)::text,'date',date::text,'category',category) order by id),'[]') into raw_count,net,canonical from public.transactions where id=any(ids) and user_id=u and "accountId"=p_account and status='Approved';
 select count(*),coalesce(sum(amount*100),0),coalesce(jsonb_agg(jsonb_build_object('id',id,'amount_minor',(amount*100)::numeric(30,0)::text,'date',date::text,'category',category) order by id),'[]') into basis_count,basis_minor,neutral from public.transactions where id=any(basis) and user_id=u and "accountId"=p_account and status='Approved';
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'amount_minor',(amount*100)::numeric(30,0)::text,'date',date::text,'category',category) order by id),'[]') into uncounted from public.transactions where user_id=u and "accountId"=p_account and status='Approved' and not(id=any(ids) or id=any(basis));
 if source_cnt<>c.row_count or duplicate or raw_count<>cardinality(ids) or jsonb_array_length(uncounted)<>0 or net+c.opening_minor<>c.closing_minor or cur<>c.closing_minor then return jsonb_build_object('account_id',p_account,'status','incomplete_native_source_economic_ledger','source_count',c.row_count,'current_identity_count',source_cnt,'canonical_row_count',raw_count,'approved_ledger_net_minor',net::numeric(30,0)::text,'historical_basis_minor',basis_minor::numeric(30,0)::text,'historical_basis_count',basis_count,'missing_source_ordinals',to_jsonb(missing),'duplicate_source_members',duplicate,'uncounted_approved_rows',uncounted,'expected_closing_minor',c.closing_minor::text,'source_opening_minor',c.opening_minor::text);end if;
 -- Only current exact registry members, not inferred reciprocal links.
 for tbl,peer_col in select * from (values('recovered_rajhi_card_peer_members','transaction_id'),('recovered_own_bank_peer_members','transaction_id'),('recovered_atm_duplicate_members','transaction_id'),('recovered_native_broker_date_members','bank_id'))q(t,c) loop
  if to_regclass('public.'||tbl) is not null then execute format('select count(*) from public.%I where %I=any($1)',tbl,peer_col) into subcount using ids;peer_count:=peer_count+subcount;end if;
 end loop;
 return jsonb_build_object('account_id',p_account,'status','complete_source_account_economic_ledger','opening',(c.opening_minor/100)::numeric(30,2)::text,'closing',(c.closing_minor/100)::numeric(30,2)::text,'current_balance',(cur/100)::numeric(30,2)::text,'previous_balance',(cur/100)::numeric(30,2)::text,'correction','0.00','issuer_start',c.from_date::text,'issuer_end',c.issuer_through::text,'owner_cutoff',c.owner_through::text,'source_count',c.row_count,'current_identity_count',source_cnt,'peer_identity_count',peer_count,'legacy_audit_count',basis_count,'peer_current_balances_changed',false,'no_cash_plug',true,'canonical_row_count',raw_count,'approved_ledger_net_minor',net::numeric(30,0)::text,'historical_basis_minor',basis_minor::numeric(30,0)::text,'economic_rows',canonical,'historical_basis_rows',neutral,'classification_open',true);
end$$;
revoke all on function public.read_native_bank_composite_ledger(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.read_native_bank_composite_ledger(uuid) to authenticated;
alter function public.read_my_complete_bank_economic_reconciliations() rename to read_my_complete_bank_economic_reconciliations_pre_composite;
revoke all on function public.read_my_complete_bank_economic_reconciliations_pre_composite() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.read_my_complete_bank_economic_reconciliations() returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();a uuid;r jsonb;outrows jsonb;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only complete source account reconciliation required';end if;
 outrows:=public.read_my_complete_bank_economic_reconciliations_pre_composite();
 for a in select distinct account_id from public.recovered_native_bank_statement_commits where user_id=u loop r:=public.read_native_bank_composite_ledger(a);if r->>'status'='complete_source_account_economic_ledger' then select coalesce(jsonb_agg(x),'[]') into outrows from jsonb_array_elements(outrows)x where x->>'account_id'<>a::text;outrows:=outrows||jsonb_build_array(r);end if;end loop;return outrows;
end$$;
revoke all on function public.read_my_complete_bank_economic_reconciliations() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.read_my_complete_bank_economic_reconciliations() to authenticated;


-- 110 recovered_native_canonical_peer_count
-- TEST ONLY: include authoritative canonical peers already verified by native source identity, not a fallback count.
create or replace function public.read_native_bank_composite_ledger(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_native_bank_statement_commits%rowtype;n public.recovered_native_bank_statement_rows%rowtype;ids uuid[]:='{}';rowids uuid[];basis uuid[]:='{}';cur numeric;net numeric;canonical jsonb;neutral jsonb;missing int[]:='{}';uncounted jsonb;duplicate boolean:=false;b public.transactions%rowtype;source_cnt int:=0;basis_count int;basis_minor numeric;raw_count int;v numeric;cnt int;peer_count int:=0;peer_ids uuid[]:='{}';sub_peer_ids uuid[];tbl text;peer_col text;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u and type in('Checking','Savings')) then raise exception 'Owner scoped complete native source ledger required';end if;
 select * into c from public.recovered_native_bank_statement_commits where user_id=u and account_id=p_account order by owner_through desc,committed_at desc limit 1;if not found then return null;end if;
 select balance*100 into cur from public.accounts where id=p_account and user_id=u;
 for n in select * from public.recovered_native_bank_statement_rows where review_id=c.review_id order by ordinal loop
  rowids:=public.native_bank_composite_source_ids(u,p_account,c.issuer_sha256,n.ordinal,(n.source->>'date')::date,n.signed_minor);select count(*),coalesce(sum(t.amount*100),0) into cnt,v from public.transactions t where t.id=any(rowids) and t.user_id=u and t."accountId"=p_account and t.status='Approved';
  if cnt=0 or cnt<>cardinality(rowids) or v<>n.signed_minor then missing:=array_append(missing,n.ordinal);else if ids&&rowids then duplicate:=true;end if;ids:=ids||rowids;source_cnt:=source_cnt+1;end if;
 end loop;
 for b in select * from public.transactions where user_id=u and "accountId"=p_account and status='Approved' loop if not(b.id=any(ids)) and public.native_bank_verified_basis(u,p_account,b.id) then basis:=array_append(basis,b.id);end if;end loop;
 select count(*),coalesce(sum(amount*100),0),coalesce(jsonb_agg(jsonb_build_object('id',id,'amount_minor',(amount*100)::numeric(30,0)::text,'date',date::text,'category',category) order by id),'[]') into raw_count,net,canonical from public.transactions where id=any(ids) and user_id=u and "accountId"=p_account and status='Approved';
 select count(*),coalesce(sum(amount*100),0),coalesce(jsonb_agg(jsonb_build_object('id',id,'amount_minor',(amount*100)::numeric(30,0)::text,'date',date::text,'category',category) order by id),'[]') into basis_count,basis_minor,neutral from public.transactions where id=any(basis) and user_id=u and "accountId"=p_account and status='Approved';
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'amount_minor',(amount*100)::numeric(30,0)::text,'date',date::text,'category',category) order by id),'[]') into uncounted from public.transactions where user_id=u and "accountId"=p_account and status='Approved' and not(id=any(ids) or id=any(basis));
 if source_cnt<>c.row_count or duplicate or raw_count<>cardinality(ids) or jsonb_array_length(uncounted)<>0 or net+c.opening_minor<>c.closing_minor or cur<>c.closing_minor then return jsonb_build_object('account_id',p_account,'status','incomplete_native_source_economic_ledger','source_count',c.row_count,'current_identity_count',source_cnt,'canonical_row_count',raw_count,'approved_ledger_net_minor',net::numeric(30,0)::text,'historical_basis_minor',basis_minor::numeric(30,0)::text,'historical_basis_count',basis_count,'missing_source_ordinals',to_jsonb(missing),'duplicate_source_members',duplicate,'uncounted_approved_rows',uncounted,'expected_closing_minor',c.closing_minor::text,'source_opening_minor',c.opening_minor::text);end if;
 -- Only current exact registry members, not inferred reciprocal links.
 for tbl,peer_col in select * from (values('recovered_rajhi_card_peer_members','transaction_id'),('recovered_own_bank_peer_members','transaction_id'),('recovered_complete_bank_economic_members','transaction_id'),('recovered_atm_duplicate_members','transaction_id'),('recovered_native_broker_date_members','bank_id'))q(t,c) loop
  if to_regclass('public.'||tbl) is not null then execute format('select coalesce(array_agg(distinct %I),''{}''::uuid[]) from public.%I where %I=any($1)',peer_col,tbl,peer_col) into sub_peer_ids using ids;peer_ids:=peer_ids||sub_peer_ids;end if;
 end loop;
 select count(distinct peer_id)::int into peer_count from unnest(peer_ids) peer_id;
 return jsonb_build_object('account_id',p_account,'status','complete_source_account_economic_ledger','opening',(c.opening_minor/100)::numeric(30,2)::text,'closing',(c.closing_minor/100)::numeric(30,2)::text,'current_balance',(cur/100)::numeric(30,2)::text,'previous_balance',(cur/100)::numeric(30,2)::text,'correction','0.00','issuer_start',c.from_date::text,'issuer_end',c.issuer_through::text,'owner_cutoff',c.owner_through::text,'source_count',c.row_count,'current_identity_count',source_cnt,'peer_identity_count',peer_count,'legacy_audit_count',basis_count,'peer_current_balances_changed',false,'no_cash_plug',true,'canonical_row_count',raw_count,'approved_ledger_net_minor',net::numeric(30,0)::text,'historical_basis_minor',basis_minor::numeric(30,0)::text,'economic_rows',canonical,'historical_basis_rows',neutral,'classification_open',true);
end$$;


-- 111 finova_salary_budget_plan_review
-- TEST ONLY. Owner-reviewed prospective plan; read-only and separate from booked budgets,
-- balances, investment transfers, and legacy period enforcement.
create table public.finova_salary_budget_plan_review (
  user_id uuid not null references auth.users(id),
  fiscal_year integer not null check (fiscal_year between 1900 and 9998),
  plan jsonb not null check (jsonb_typeof(plan)='object'),
  reviewed_at timestamptz not null default now(),
  primary key (user_id,fiscal_year),
  check (plan->>'year'=fiscal_year::text)
);
alter table public.finova_salary_budget_plan_review enable row level security;
revoke all on public.finova_salary_budget_plan_review from public,anon,authenticated,service_role;
create function public.read_my_salary_budget_plan_review(p_year integer) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 if auth.uid() is null or not public.finova_job_owner(auth.uid()) then raise exception 'Owner-only salary plan'; end if;
 select jsonb_build_object('plan',p.plan,'reviewed_at',p.reviewed_at,'status','reviewed_not_applied')
 into result from public.finova_salary_budget_plan_review p
 where p.user_id=auth.uid() and p.fiscal_year=p_year;
 return coalesce(result,jsonb_build_object('status','not_available'));
end $$;
revoke all on function public.read_my_salary_budget_plan_review(integer) from public,anon,service_role;
grant execute on function public.read_my_salary_budget_plan_review(integer) to authenticated;


-- 112 finova_education_reimbursements
-- TEST ONLY. Source-reviewed employer education claims reference existing financial occurrences.
-- No posting, category edit, earned income creation or claim of a liquid receivable.
create table public.finova_education_invoices(
 user_id uuid not null references auth.users(id), id uuid primary key,
 tx_id uuid not null references public.transactions(id), source_hash text not null check(source_hash~'^[a-f0-9]{64}$'),
 paid_minor bigint not null check(paid_minor>0), eligible_minor bigint not null check(eligible_minor>=0 and eligible_minor<=paid_minor),
 posted_on date not null, review_on date, recorded_at timestamptz not null default now(),
 unique(user_id,tx_id),unique(user_id,source_hash),unique(user_id,id)
);
create table public.finova_education_receipts(
 user_id uuid not null references auth.users(id), id uuid primary key,
 tx_id uuid not null references public.transactions(id), source_hash text not null check(source_hash~'^[a-f0-9]{64}$'),
 received_minor bigint not null check(received_minor>0), confirmed_excess_minor bigint check(confirmed_excess_minor>=0 and confirmed_excess_minor<=received_minor),
 excess_proof_hash text check(excess_proof_hash is null or excess_proof_hash~'^[a-f0-9]{64}$'),
 posted_on date not null, recorded_at timestamptz not null default now(),
 unique(user_id,tx_id),unique(user_id,source_hash),unique(user_id,id),unique(user_id,excess_proof_hash),
 check(coalesce(confirmed_excess_minor,0)=0 or excess_proof_hash is not null)
);
create table public.finova_education_allocations(
 user_id uuid not null references auth.users(id), receipt_id uuid not null, invoice_id uuid not null,
 amount_minor bigint not null check(amount_minor>0), proof_hash text not null check(proof_hash~'^[a-f0-9]{64}$'),
 primary key(receipt_id,invoice_id,proof_hash), unique(user_id,proof_hash),
 foreign key(user_id,receipt_id) references public.finova_education_receipts(user_id,id),
 foreign key(user_id,invoice_id) references public.finova_education_invoices(user_id,id)
);
create table public.finova_education_receipt_followups(
 user_id uuid not null references auth.users(id),id uuid primary key,receipt_id uuid not null,
 payload jsonb not null,recorded_at timestamptz not null default now(),
 foreign key(user_id,receipt_id) references public.finova_education_receipts(user_id,id)
);
alter table public.finova_education_receipt_followups enable row level security;
revoke all on public.finova_education_receipt_followups from public,anon,authenticated,service_role;
alter table public.finova_education_invoices enable row level security;
alter table public.finova_education_receipts enable row level security;
alter table public.finova_education_allocations enable row level security;
revoke all on public.finova_education_invoices,public.finova_education_receipts,public.finova_education_allocations from public,anon,authenticated,service_role;
-- Book-row validation is narrow and source-linked; missing account currency or pending entry fails closed.
create function public.finova_education_book_row(p_user uuid,p_tx uuid,p_amount_minor bigint,p_date date,p_direction text) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.transactions t join public.accounts a on a.id=t."accountId" and a.user_id=p_user
 where t.id=p_tx and t.user_id=p_user and a.currency='SAR' and lower(coalesce(t.status,''))='approved'
 and t.date=p_date and p_date<=timezone('Asia/Riyadh',now())::date and abs(t.amount)*100=p_amount_minor
 and (case p_direction when 'invoice' then lower(t.type)='expense' and t.amount<0
 when 'receipt' then lower(t.type)='income' and t.amount>0 else false end)
 and coalesce(t.transfer_group_id,t."transferGroupId") is null
 and lower(coalesce(t.category,'')) not in('transfer','reconciliation adjustment','third-party outlay','third-party reimbursement'))
$$;
revoke all on function public.finova_education_book_row(uuid,uuid,bigint,date,text) from public,anon,authenticated,service_role;
create function public.record_my_education_invoice(p_id uuid,p_tx uuid,p_source text,p_paid bigint,p_eligible bigint,p_posted date,p_review date,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); old public.finova_education_invoices%rowtype;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true then raise exception 'Approved owner and confirmed invoice evidence required';end if;
 if p_id is null or p_source is null or p_source!~'^[a-f0-9]{64}$' or p_paid<=0 or p_eligible<0 or p_eligible>p_paid or not public.finova_education_book_row(u,p_tx,p_paid,p_posted,'invoice') then raise exception 'Exact booked eligible invoice required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));
 select * into old from public.finova_education_invoices where id=p_id and user_id=u;
 if found then
  if (old.tx_id,old.source_hash,old.paid_minor,old.eligible_minor,old.posted_on,old.review_on) is not distinct from (p_tx,p_source,p_paid,p_eligible,p_posted,p_review) then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;
  raise exception 'Invoice identity conflict';
 end if;
 if exists(select 1 from public.finova_education_receipts r where r.user_id=u and (r.tx_id=p_tx or r.source_hash=p_source or r.excess_proof_hash=p_source))
 or exists(select 1 from public.finova_education_allocations a where a.user_id=u and a.proof_hash=p_source)
 or exists(select 1 from public.third_party_reimbursement_claims c where c.user_id=u and c.transaction_id=p_tx and c.reversed_at is null) then raise exception 'Existing source allocation';end if;
 insert into public.finova_education_invoices(user_id,id,tx_id,source_hash,paid_minor,eligible_minor,posted_on,review_on)
 values(u,p_id,p_tx,p_source,p_paid,p_eligible,p_posted,p_review);
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false);
end $$;
create function public.record_my_education_receipt(p_id uuid,p_tx uuid,p_source text,p_received bigint,p_posted date,p_allocations jsonb,p_excess bigint,p_excess_proof text,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); item jsonb; inv public.finova_education_invoices%rowtype; old public.finova_education_receipts%rowtype; total bigint:=0; amount bigint; applied bigint; ids uuid[]:='{}'; proof text;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true then raise exception 'Approved owner and confirmed receipt evidence required';end if;
 if p_id is null or p_source is null or p_source!~'^[a-f0-9]{64}$' or p_received<=0 or coalesce(p_excess,0)<0 or coalesce(p_excess,0)>p_received or (coalesce(p_excess,0)>0 and (p_excess_proof is null or p_excess_proof!~'^[a-f0-9]{64}$' or p_excess_proof=p_source)) or p_allocations is null or jsonb_typeof(p_allocations)<>'array' or not public.finova_education_book_row(u,p_tx,p_received,p_posted,'receipt') then raise exception 'Exact existing receipt and evidence required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));
 select * into old from public.finova_education_receipts where id=p_id and user_id=u;
 if found then
  if (old.tx_id,old.source_hash,old.received_minor,old.posted_on,old.confirmed_excess_minor,old.excess_proof_hash) is not distinct from (p_tx,p_source,p_received,p_posted,p_excess,p_excess_proof)
   and (select coalesce(jsonb_agg(jsonb_build_object('invoice_id',a.invoice_id,'amount_minor',a.amount_minor,'proof_hash',a.proof_hash) order by a.invoice_id,a.proof_hash),'[]'::jsonb) from public.finova_education_allocations a where a.user_id=u and a.receipt_id=p_id)
    =(select coalesce(jsonb_agg(value order by (value->>'invoice_id')::uuid),'[]'::jsonb) from jsonb_array_elements(p_allocations))
  then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;
  raise exception 'Receipt identity conflict';
 end if;
 if exists(select 1 from public.finova_education_invoices i where i.user_id=u and (i.tx_id=p_tx or i.source_hash in(p_source,p_excess_proof)))
 or exists(select 1 from public.finova_education_receipts r where r.user_id=u and (r.source_hash in(p_source,p_excess_proof) or r.excess_proof_hash in(p_source,p_excess_proof)))
 or exists(select 1 from public.finova_education_allocations a where a.user_id=u and a.proof_hash in(p_source,p_excess_proof))
 or exists(select 1 from public.third_party_reimbursement_claims c where c.user_id=u and c.transaction_id=p_tx and c.reversed_at is null) then raise exception 'Existing source allocation';end if;
 for item in select value from jsonb_array_elements(p_allocations) loop
  if item->>'amount_minor' is null or item->>'amount_minor'!~'^[1-9][0-9]{0,14}$' or item->>'proof_hash' is null or item->>'proof_hash'!~'^[a-f0-9]{64}$' then raise exception 'Exact allocation evidence required';end if;
  amount:=(item->>'amount_minor')::bigint;proof:=item->>'proof_hash';
  select * into inv from public.finova_education_invoices i where i.user_id=u and i.id=(item->>'invoice_id')::uuid for update;
  if not found or inv.id=any(ids) or p_posted<inv.posted_on or not public.finova_education_book_row(u,inv.tx_id,inv.paid_minor,inv.posted_on,'invoice') then raise exception 'Missing or stale eligible owner invoice';end if;
  if proof in(p_source,p_excess_proof) or exists(select 1 from public.finova_education_invoices i where i.user_id=u and i.source_hash=proof) or exists(select 1 from public.finova_education_receipts r where r.user_id=u and (r.source_hash=proof or r.excess_proof_hash=proof)) then raise exception 'Allocation proof duplicated';end if;
  select coalesce(sum(a.amount_minor),0)::bigint into applied from public.finova_education_allocations a where a.user_id=u and a.invoice_id=inv.id;
  if applied+amount>inv.eligible_minor then raise exception 'Allocation exceeds eligible claim';end if;
  ids:=array_append(ids,inv.id);total:=total+amount;
 end loop;
 if total+coalesce(p_excess,0)>p_received then raise exception 'Allocation exceeds receipt amount';end if;
 insert into public.finova_education_receipts(user_id,id,tx_id,source_hash,received_minor,posted_on,confirmed_excess_minor,excess_proof_hash)
 values(u,p_id,p_tx,p_source,p_received,p_posted,p_excess,p_excess_proof);
 for item in select value from jsonb_array_elements(p_allocations) loop
  insert into public.finova_education_allocations values(u,p_id,(item->>'invoice_id')::uuid,(item->>'amount_minor')::bigint,item->>'proof_hash');
 end loop;
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false);
end $$;
-- Later employer proof can allocate a previously unassigned receipt, without adding a new deposit.
create function public.followup_my_education_receipt(p_id uuid,p_receipt uuid,p_allocations jsonb,p_excess bigint,p_excess_proof text,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); r public.finova_education_receipts%rowtype; i public.finova_education_invoices%rowtype; prior public.finova_education_receipt_followups%rowtype;
 item jsonb; payload jsonb; amount bigint; existing bigint; total bigint; proof text; ids uuid[]:='{}';
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true or p_id is null or p_receipt is null or p_allocations is null or jsonb_typeof(p_allocations)<>'array' or (jsonb_array_length(p_allocations)=0 and p_excess is null) then raise exception 'Approved owner and confirmed follow-up evidence required';end if;
 payload:=jsonb_build_object('allocations',p_allocations,'excess',p_excess,'excess_proof',p_excess_proof);
 perform pg_advisory_xact_lock(hashtext(u::text));
 select * into prior from public.finova_education_receipt_followups f where f.user_id=u and f.id=p_id;
 if found then if prior.receipt_id=p_receipt and prior.payload=payload then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;raise exception 'Follow-up identity conflict';end if;
 select * into r from public.finova_education_receipts x where x.user_id=u and x.id=p_receipt for update;
 if not found or not public.finova_education_book_row(u,r.tx_id,r.received_minor,r.posted_on,'receipt') then raise exception 'Receipt is missing or stale';end if;
 if p_excess is not null and (r.confirmed_excess_minor is not null or p_excess<0 or p_excess_proof is null or p_excess_proof!~'^[a-f0-9]{64}$') then raise exception 'New confirmed excess requires previously unconfirmed allowance and exact proof';end if;
 if p_excess_proof is not null and (exists(select 1 from public.finova_education_invoices x where x.user_id=u and x.source_hash=p_excess_proof)
 or exists(select 1 from public.finova_education_receipts x where x.user_id=u and (x.source_hash=p_excess_proof or x.excess_proof_hash=p_excess_proof))
 or exists(select 1 from public.finova_education_allocations x where x.user_id=u and x.proof_hash=p_excess_proof)) then raise exception 'Excess proof already allocated';end if;
 select coalesce(sum(x.amount_minor),0)::bigint into total from public.finova_education_allocations x where x.user_id=u and x.receipt_id=r.id;
 for item in select value from jsonb_array_elements(p_allocations) loop
  if item->>'amount_minor' is null or item->>'amount_minor'!~'^[1-9][0-9]{0,14}$' or item->>'proof_hash' is null or item->>'proof_hash'!~'^[a-f0-9]{64}$' then raise exception 'Exact allocation proof required';end if;
  amount:=(item->>'amount_minor')::bigint;proof:=item->>'proof_hash';
  select * into i from public.finova_education_invoices x where x.user_id=u and x.id=(item->>'invoice_id')::uuid for update;
  if not found or i.id=any(ids) or r.posted_on<i.posted_on or not public.finova_education_book_row(u,i.tx_id,i.paid_minor,i.posted_on,'invoice') then raise exception 'Missing or stale eligible invoice';end if;
  if proof=p_excess_proof or exists(select 1 from public.finova_education_invoices x where x.user_id=u and x.source_hash=proof) or exists(select 1 from public.finova_education_receipts x where x.user_id=u and (x.source_hash=proof or x.excess_proof_hash=proof)) then raise exception 'Allocation proof already used';end if;
  select coalesce(sum(x.amount_minor),0)::bigint into existing from public.finova_education_allocations x where x.user_id=u and x.invoice_id=i.id;
  if existing+amount>i.eligible_minor then raise exception 'Allocation exceeds eligible invoice';end if;
  ids:=array_append(ids,i.id);total:=total+amount;
 end loop;
 if total+coalesce(p_excess,r.confirmed_excess_minor,0)>r.received_minor then raise exception 'Allocation exceeds receipt';end if;
 insert into public.finova_education_receipt_followups values(u,p_id,r.id,payload,now());
 for item in select value from jsonb_array_elements(p_allocations) loop
  insert into public.finova_education_allocations values(u,r.id,(item->>'invoice_id')::uuid,(item->>'amount_minor')::bigint,item->>'proof_hash');
 end loop;
 if p_excess is not null then update public.finova_education_receipts set confirmed_excess_minor=p_excess,excess_proof_hash=p_excess_proof where id=r.id and user_id=u;end if;
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false);
end $$;
-- A booked education source must never become a second third-party memo claim.
create function public.finova_education_guard_third_party() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.transaction_id is not null and new.reversed_at is null and
 (exists(select 1 from public.finova_education_invoices x where x.user_id=new.user_id and x.tx_id=new.transaction_id)
 or exists(select 1 from public.finova_education_receipts x where x.user_id=new.user_id and x.tx_id=new.transaction_id))
 then raise exception 'Source already linked to education reimbursement';end if;
 return new;
end $$;
create trigger finova_education_guard_third_party before insert or update on public.third_party_reimbursement_claims for each row execute function public.finova_education_guard_third_party();
revoke all on function public.finova_education_guard_third_party() from public,anon,authenticated,service_role;
-- Owner-attested service period is separate from the original cash posting date.
-- A prepayment may belong to the next salary cycle without moving cash twice.
create table public.finova_education_service_periods(
 user_id uuid not null references auth.users(id), invoice_id uuid not null references public.finova_education_invoices(id),
 service_start date not null, service_end date not null, evidence_hash text not null check(evidence_hash~'^[a-f0-9]{64}$'),
 reviewed_at timestamptz not null default now(), primary key(user_id,invoice_id),unique(user_id,evidence_hash),
 check(service_start<=service_end and service_end-service_start<=366)
);
alter table public.finova_education_service_periods enable row level security;
revoke all on public.finova_education_service_periods from public,anon,authenticated,service_role;
create function public.record_my_education_service_period(p_invoice uuid,p_start date,p_end date,p_proof text,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();i public.finova_education_invoices%rowtype;prev public.finova_education_service_periods%rowtype;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true or p_start is null or p_end is null or p_start>p_end or p_end-p_start>366 or p_proof is null or p_proof!~'^[a-f0-9]{64}$' then raise exception 'Exact explicitly confirmed education service period required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));select * into i from public.finova_education_invoices x where x.id=p_invoice and x.user_id=u for update;
 if not found or not public.finova_education_book_row(u,i.tx_id,i.paid_minor,i.posted_on,'invoice') then raise exception 'Missing or stale original education payment';end if;
 select * into prev from public.finova_education_service_periods x where x.user_id=u and x.invoice_id=p_invoice;
 if found then if prev.service_start=p_start and prev.service_end=p_end and prev.evidence_hash=p_proof then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;raise exception 'Service period already reviewed; changed evidence requires separate correction';end if;
 if exists(select 1 from public.finova_education_invoices x where x.user_id=u and x.source_hash=p_proof) or exists(select 1 from public.finova_education_receipts x where x.user_id=u and (x.source_hash=p_proof or x.excess_proof_hash=p_proof)) or exists(select 1 from public.finova_education_allocations x where x.user_id=u and x.proof_hash=p_proof) then raise exception 'Independent service-period evidence required';end if;
 insert into public.finova_education_service_periods(user_id,invoice_id,service_start,service_end,evidence_hash) values(u,p_invoice,p_start,p_end,p_proof);
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false);
end$$;
revoke all on function public.record_my_education_service_period(uuid,date,date,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.record_my_education_service_period(uuid,date,date,text,boolean) to authenticated;
create function public.read_my_education_reimbursement_evidence() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 if exists(select 1 from public.finova_education_invoices i where i.user_id=u and not public.finova_education_book_row(u,i.tx_id,i.paid_minor,i.posted_on,'invoice'))
 or exists(select 1 from public.finova_education_receipts r where r.user_id=u and not public.finova_education_book_row(u,r.tx_id,r.received_minor,r.posted_on,'receipt')) then
 return jsonb_build_object('status','held','reason','source_changed','invoices','[]'::jsonb,'receipts','[]'::jsonb,'new_cash_posting',false);end if;
 return jsonb_build_object('status','reviewed_linkage','new_cash_posting',false,
 'invoices',(select coalesce(jsonb_agg(jsonb_build_object('id',i.id,'sourceId',i.source_hash,'postedOn',i.posted_on,'paidMinor',i.paid_minor,'eligibleMinor',i.eligible_minor,'reviewOn',i.review_on,'servicePeriodStart',sp.service_start,'servicePeriodEnd',sp.service_end,'servicePeriodProofId',sp.evidence_hash) order by i.posted_on,i.id),'[]'::jsonb) from public.finova_education_invoices i left join public.finova_education_service_periods sp on sp.user_id=i.user_id and sp.invoice_id=i.id where i.user_id=u),
 'receipts',(select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'sourceId',r.source_hash,'postedOn',r.posted_on,'receivedMinor',r.received_minor,'confirmedExcessMinor',r.confirmed_excess_minor,'excessProofId',r.excess_proof_hash,'allocations',(select coalesce(jsonb_agg(jsonb_build_object('invoiceId',a.invoice_id,'minor',a.amount_minor,'proofId',a.proof_hash) order by a.invoice_id,a.proof_hash),'[]'::jsonb) from public.finova_education_allocations a where a.user_id=u and a.receipt_id=r.id)) order by r.posted_on,r.id),'[]'::jsonb) from public.finova_education_receipts r where r.user_id=u));
end $$;
revoke all on function public.record_my_education_invoice(uuid,uuid,text,bigint,bigint,date,date,boolean),public.record_my_education_receipt(uuid,uuid,text,bigint,date,jsonb,bigint,text,boolean),public.read_my_education_reimbursement_evidence(),public.followup_my_education_receipt(uuid,uuid,jsonb,bigint,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.record_my_education_invoice(uuid,uuid,text,bigint,bigint,date,date,boolean),public.record_my_education_receipt(uuid,uuid,text,bigint,date,jsonb,bigint,text,boolean),public.read_my_education_reimbursement_evidence(),public.followup_my_education_receipt(uuid,uuid,jsonb,bigint,text,boolean) to authenticated;


-- 113 finova_earmarked_commitment_review
-- TEST ONLY. Source-reviewed snapshot of asset designations for planned commitments.
-- It is not an account, holding, transaction, cash transfer, or posted expense.
create table public.finova_earmarked_commitment_reviews(
 user_id uuid not null references auth.users(id),
 fiscal_year integer not null check(fiscal_year between 1900 and 9998),
 as_of date not null,
 review jsonb not null check(jsonb_typeof(review)='object'),
 source_digest text not null check(source_digest~'^[a-f0-9]{64}$'),
 reviewed_at timestamptz not null default now(),
 primary key(user_id,fiscal_year,as_of),unique(user_id,source_digest),
 check((jsonb_typeof(review->'assets')='array' and jsonb_typeof(review->'allocations')='array' and jsonb_typeof(review->'needs')='array') is true)
);
alter table public.finova_earmarked_commitment_reviews enable row level security;
revoke all on public.finova_earmarked_commitment_reviews from public,anon,authenticated,service_role;
create function public.read_my_earmarked_commitment_review(p_year int) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare r jsonb;
begin
 if not public.finova_job_owner(auth.uid()) then raise exception 'Approved owner required';end if;
 select jsonb_build_object('status','reviewed_snapshot','as_of',x.as_of,'source_digest',x.source_digest,'review',x.review,'new_cash_posting',false,'new_asset',false)
 into r from public.finova_earmarked_commitment_reviews x where x.user_id=auth.uid() and x.fiscal_year=p_year
 and x.as_of<=timezone('Asia/Riyadh',now())::date order by x.as_of desc limit 1;
 return coalesce(r,jsonb_build_object('status','not_available','new_cash_posting',false,'new_asset',false));
end $$;
revoke all on function public.read_my_earmarked_commitment_review(integer) from public,anon,authenticated,service_role;
grant execute on function public.read_my_earmarked_commitment_review(integer) to authenticated;


-- 114 finova_salary_budget_plan_activation
-- TEST ONLY. Explicit prospective plan activation in isolated UAT.
-- Does not modify booked budget rows, transactions, balances, or investment transfers.
create table public.finova_salary_budget_plan_activation(
 user_id uuid not null references auth.users(id), fiscal_year int not null,
 plan_digest text not null check(plan_digest~'^[a-f0-9]{64}$'),
 effective_from date not null,effective_through date not null,
 activated_at timestamptz not null default now(),primary key(user_id,fiscal_year),
 foreign key(user_id,fiscal_year) references public.finova_salary_budget_plan_review(user_id,fiscal_year),
 check(effective_from<=effective_through)
);
alter table public.finova_salary_budget_plan_activation enable row level security;
revoke all on public.finova_salary_budget_plan_activation from public,anon,authenticated,service_role;
create function public.finova_salary_plan_bounds(p_year int,p_day int) returns table(start_date date,end_date date)
language sql immutable set search_path='' as $$
 select public.finova_threshold_month_start(case when p_day=1 then make_date(p_year,1,1) else make_date(p_year-1,12,1) end,p_day),
 public.finova_threshold_month_start(case when p_day=1 then make_date(p_year+1,1,1) else make_date(p_year,12,1) end,p_day)-1
$$;
create function public.finova_salary_plan_digest(p_plan jsonb) returns text
language sql immutable set search_path='' as $$select encode(sha256(convert_to(p_plan::text,'UTF8')),'hex')$$;
create function public.finova_salary_plan_for_date(u uuid,d date) returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('plan',r.plan,'digest',a.plan_digest,'start',a.effective_from,'end',a.effective_through,'valid',a.plan_digest=public.finova_salary_plan_digest(r.plan))
 from public.finova_salary_budget_plan_activation a join public.finova_salary_budget_plan_review r using(user_id,fiscal_year)
 where a.user_id=u and d between a.effective_from and a.effective_through

$$;
-- The dated plan's labels are authoritative for new owner expense mapping. The
-- original source category remains separate; do not relabel historical rows.
create function public.read_my_salary_budget_category_policy(p_date date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;labels jsonb;
begin
 if not public.finova_job_owner(u) or p_date is null then raise exception 'Approved owner and exact date required';end if;
 p:=public.finova_salary_plan_for_date(u,p_date);
 if p is null then return jsonb_build_object('status','no_active_plan','categories','[]'::jsonb);end if;
 if p->'valid' is distinct from 'true'::jsonb then return jsonb_build_object('status','held','reason','active_plan_source_changed','categories','[]'::jsonb);end if;
 select coalesce(jsonb_agg(i->>'label' order by i->>'label'),'[]'::jsonb) into labels from jsonb_array_elements(p->'plan'->'items') i where i->>'kind' in('monthly_living','annual_envelope');
 -- Explicit uncapped education reimbursement and an unresolved factual expense
 -- remain visible; the latter holds budget totals instead of becoming zero.
 return jsonb_build_object('status','active_policy','categories',labels||jsonb_build_array('Education','Unallocated Review'),'financial_year',p->'plan'->'year');
end$$;
revoke all on function public.read_my_salary_budget_category_policy(date) from public,anon,authenticated,service_role;
grant execute on function public.read_my_salary_budget_category_policy(date) to authenticated;
-- Existing manual and source intake paths share dated category validation.
create or replace function public.finova_manual_lines(p_req jsonb,p_amount numeric,p_user uuid,p_role text) returns jsonb language plpgsql stable security definer set search_path='' as $$declare arr jsonb;linev jsonb;cat text;v numeric;sumv numeric:=0;outv jsonb:='[]';notev text:=coalesce(p_req->>'note','');policy jsonb;begin
 if p_role='admin' and nullif(p_req->>'date','') is not null then policy:=public.finova_salary_plan_for_date(p_user,(p_req->>'date')::date);end if;
 if policy is not null and policy->'valid' is distinct from 'true'::jsonb then raise exception 'Active salary budget category policy revision held';end if;
 if position('__FINOVA_SPLITS__' in notev)>0 then arr:=(trim(split_part(notev,'__FINOVA_SPLITS__',2))::jsonb)->'lines';if jsonb_typeof(arr)<>'array' or jsonb_array_length(arr)<2 or position('__FINOVA_INSTALLMENT' in notev)>0 then raise exception 'Exact split source required; use specialized installment lifecycle';end if;
 else arr:=jsonb_build_array(jsonb_build_object('category',p_req->>'budgetCategory','amount',p_amount::text));end if;
 for linev in select value from jsonb_array_elements(arr) loop
  cat:=trim(coalesce(linev->>'category',''));v:=public.finova_manual_exact(linev->>'amount');
  if cat='' or length(cat)>140 or exists(select 1 from jsonb_array_elements(outv) z where lower(z->>'category')=lower(cat)) then raise exception 'Explicit distinct budget category required';end if;
  if policy is not null then
   if lower(cat) not in('education','unallocated review') and not exists(select 1 from jsonb_array_elements(policy->'plan'->'items') i where i->>'kind' in('monthly_living','annual_envelope') and lower(trim(i->>'label'))=lower(cat)) then raise exception 'Select an explicit active salary budget category or Unallocated Review';end if;
  else
  if not exists(select 1 from public.budgets where user_id=p_user and lower(trim(category))=lower(cat)) and not exists(select 1 from public.categories where lower(trim(name))=lower(cat)) and not exists(select 1 from public.budget_shares where shared_with_user_id=p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat))) then raise exception 'Budget category is not registered';end if;
  end if;
  if p_role='restricted' and not exists(select 1 from public.permissions p join public.categories c on c.id=p.category_id where p.user_id=p_user and lower(trim(c.name))=lower(cat)) and not exists(select 1 from public.budget_shares where shared_with_user_id=p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat))) then raise exception 'Restricted category denied';end if;
  sumv:=sumv+v;outv:=outv||jsonb_build_array(jsonb_build_object('category',cat,'amount',v::text));
 end loop;
 if sumv<>p_amount then raise exception 'Split allocation must exactly equal actual expense';end if;return outv;
end$$;
revoke all on function public.finova_manual_lines(jsonb,numeric,uuid,text) from public,anon,authenticated,service_role;
create function public.activate_my_salary_budget_plan_review(p_year int,p_digest text,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;bounds record;old public.finova_salary_budget_plan_activation%rowtype;
 n int;item jsonb;people jsonb;keys text[]:='{}';k text;typ text;v text;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true or p_year not between 1900 and 9998 or p_digest is null or p_digest!~'^[a-f0-9]{64}$' then raise exception 'Exact owner-reviewed plan and confirmation required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));
 select plan into p from public.finova_salary_budget_plan_review where user_id=u and fiscal_year=p_year for update;
 if not found or public.finova_salary_plan_digest(p)<>p_digest then raise exception 'Plan digest expired or unavailable';end if;
 if p->>'monthStartDay'!~'^(?:[1-9]|[12][0-9]|3[01])$' or p->>'salaryMinor'!~'^[0-9]{1,15}$'
 or jsonb_typeof(p->'items') is distinct from 'array' or jsonb_typeof(p->'investments') is distinct from 'array'
 or jsonb_array_length(p->'items')=0 or jsonb_array_length(p->'items')>100 then raise exception 'Invalid plan schema';end if;
 n:=(p->>'monthStartDay')::int;
 for item in select value from jsonb_array_elements(p->'items') loop
  k:=lower(trim(coalesce(item->>'label','')));typ:=item->>'kind';v:=item->>'minor';
  if k='' or k=any(keys) or typ not in('monthly_living','annual_envelope','protected_savings','retirement','emergency_reserve') or v is null or v!~'^[0-9]{1,15}$' then raise exception 'Invalid or duplicate plan envelope';end if;
  keys:=array_append(keys,k);
 end loop;
 select * into bounds from public.finova_salary_plan_bounds(p_year,n);
 select * into old from public.finova_salary_budget_plan_activation where user_id=u and fiscal_year=p_year;
 if found then if old.plan_digest=p_digest then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;raise exception 'Active plan revision requires new review';end if;
 if exists(select 1 from public.finova_salary_budget_plan_activation x where x.user_id=u and x.effective_from<=bounds.end_date and x.effective_through>=bounds.start_date) then raise exception 'Overlapping active fiscal plan';end if;
 insert into public.finova_salary_budget_plan_activation values(u,p_year,p_digest,bounds.start_date,bounds.end_date,now());
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false,'effective_from',bounds.start_date,'effective_through',bounds.end_date);
end $$;
create or replace function public.read_my_salary_budget_plan_review(p_year integer) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();result jsonb;
begin
 if not public.finova_job_owner(u) then raise exception 'Owner-only salary plan';end if;
 select jsonb_build_object('plan',p.plan,'reviewed_at',p.reviewed_at,
 'plan_digest',public.finova_salary_plan_digest(p.plan),
 'status',case when a.plan_digest=public.finova_salary_plan_digest(p.plan) then 'active_policy' when a.plan_digest is not null then 'held_revision_conflict' else 'reviewed_not_applied' end)
 into result from public.finova_salary_budget_plan_review p left join public.finova_salary_budget_plan_activation a using(user_id,fiscal_year)
 where p.user_id=u and p.fiscal_year=p_year;
 return coalesce(result,jsonb_build_object('status','not_available'));
end$$;
create function public.finova_salary_active_budget_scope(u uuid,d date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p jsonb;settings jsonb;n int;mo date;yr date;ye date;month_end date;item jsonb;rows_ jsonb:='[]';bk jsonb;cards jsonb;mw jsonb;yw jsonb;
 held text;actual numeric;cap bigint;per text;label text;cat text;lo date;th numeric;unknown_categories text[];
begin
 if u is distinct from auth.uid() or not public.finova_job_owner(u) then raise exception 'Owner-only active plan scope';end if;
 p:=public.finova_salary_plan_for_date(u,d);
 if p is null then return jsonb_build_object('status','no_active_plan','rows','[]'::jsonb);end if;
 if p->'valid' is distinct from 'true'::jsonb then return jsonb_build_object('status','held','reason','active_plan_source_changed','rows','[]'::jsonb);end if;
 n:=(p->'plan'->>'monthStartDay')::int;yr:=(p->>'start')::date;ye:=(p->>'end')::date;
 mo:=public.finova_threshold_month_start(d,n);if d<mo then mo:=public.finova_threshold_month_start((date_trunc('month',d)-interval '1 month')::date,n);end if;
 month_end:=public.finova_threshold_month_start((date_trunc('month',mo)+interval '1 month')::date,n)-1;
 select to_jsonb(x) into settings from public.settings x where x.user_id=u;
 if d>timezone('Asia/Riyadh',now())::date then held:='future_period';
 elsif coalesce(settings->>'month_start_day','')<>n::text then held:='financial_month_preference_conflict';
 elsif exists(select 1 from public.budget_shares x where x.owner_user_id=u or x.shared_with_user_id=u) or exists(select 1 from public.budget_shared_transactions x where x.owner_user_id=u or x.contributor_user_id=u) then held:='shared_budget_scope_unverified';
 else
  begin
   bk:=public.read_my_complete_bank_economic_reconciliations();cards:=public.read_my_recovered_card_issuer_ledgers();
   mw:=public.finova_threshold_budget_window(u,mo,d,bk,cards);yw:=case when yr=mo then mw else public.finova_threshold_budget_window(u,yr,d,bk,cards) end;
   if mw->>'status' is distinct from 'verified' or yw->>'status' is distinct from 'verified' then held:=coalesce(case when mw->>'status' is distinct from 'verified' then mw->>'reason' else yw->>'reason' end,'source_coverage_unverified');end if;
   if held is null then
    select array_agg(k order by k) into unknown_categories from jsonb_object_keys(yw->'spend_minor') k where k<>'education' and not exists(select 1 from jsonb_array_elements(p->'plan'->'items') i where i->>'kind' in('monthly_living','annual_envelope') and lower(trim(i->>'label'))=k);
    if cardinality(unknown_categories)>0 then held:='active_plan_unmapped_expense_categories';end if;
   end if;
  exception when others then held:='source_read_unavailable';end;
 end if;
 for item in select value from jsonb_array_elements(p->'plan'->'items') loop
  if item->>'kind' not in('monthly_living','annual_envelope') then continue;end if;
  label:=item->>'label';cat:=lower(trim(label));cap:=(item->>'minor')::bigint;
  per:=case when item->>'kind'='annual_envelope' then 'yearly' else 'monthly' end;
  lo:=case when per='yearly' then yr else mo end;
  actual:=null;if held is null then actual:=coalesce(((case when per='yearly' then yw else mw end)->'spend_minor'->>cat)::numeric,0);end if;
  rows_:=rows_||jsonb_build_array(jsonb_build_object('category',label,'period',per,'limit_minor',cap::text,'spent_minor',trim_scale(actual)::text,'remaining_minor',case when actual is null then null else trim_scale(cap-actual)::text end,'period_start',lo,'period_end',case when per='yearly' then ye else month_end end,'source_asof',d,'scope','salary-plan:'||(p->>'digest')||':'||cat||':'||lo::text));
 end loop;
 return jsonb_build_object('status',case when held is null then 'verified' else 'held' end,'reason',coalesce(held,'source_verified'),'financial_year',p->'plan'->'year','year_start',yr,'year_end',ye,'month_start',mo,'month_end',month_end,'source_asof',d,'rows',rows_,'available_cash_minor',null,'unmapped_expense_categories',coalesce(to_jsonb(unknown_categories),'[]'::jsonb),'education_gross_year_minor',case when held is null then trim_scale(coalesce((yw->'spend_minor'->>'education')::numeric,0))::text else null end,'education_gross_month_minor',case when held is null then trim_scale(coalesce((mw->'spend_minor'->>'education')::numeric,0))::text else null end);
end$$;
create function public.read_my_active_salary_budget_scope(p_date date) returns jsonb
language sql stable security definer set search_path='' as $$select public.finova_salary_active_budget_scope(auth.uid(),p_date)$$;
create function public.read_my_active_salary_policy_status() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;d date:=timezone('Asia/Riyadh',now())::date;
begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 p:=public.finova_salary_plan_for_date(u,d);
 if p is null then return jsonb_build_object('status','no_active_plan');end if;
 return jsonb_build_object('status',case when p->'valid'='true'::jsonb then 'active_policy' else 'held' end,'financial_year',p->'plan'->'year');
end $$;
revoke all on function public.read_my_active_salary_policy_status() from public,anon,authenticated,service_role;
grant execute on function public.read_my_active_salary_policy_status() to authenticated;
-- Prevent legacy edits from creating a second set of caps within an active plan.
create function public.finova_salary_plan_guard_legacy_budget() returns trigger
language plpgsql security definer set search_path='' as $$
declare row_ jsonb;u uuid;y int;m int;per text;n int;lo date;hi date;a record; list_ jsonb[]:='{}';
begin
 if tg_op<>'INSERT' then list_:=array_append(list_,to_jsonb(old));end if;
 if tg_op<>'DELETE' then list_:=array_append(list_,to_jsonb(new));end if;
 foreach row_ in array list_ loop
  u:=(row_->>'user_id')::uuid;y:=(row_->>'year')::int;m:=(row_->>'month')::int;per:=lower(coalesce(row_->>'period','monthly'));
  for a in select p.plan,x.effective_from,x.effective_through from public.finova_salary_budget_plan_activation x join public.finova_salary_budget_plan_review p using(user_id,fiscal_year) where x.user_id=u loop
   n:=(a.plan->>'monthStartDay')::int;
   if per='yearly' then lo:=public.finova_threshold_month_start(make_date(y,1,1),n);hi:=public.finova_threshold_month_start(make_date(y+1,1,1),n)-1;
   else lo:=public.finova_threshold_month_start(make_date(y,m,1),n);hi:=public.finova_threshold_month_start((make_date(y,m,1)+interval '1 month')::date,n)-1;end if;
   if lo<=a.effective_through and hi>=a.effective_from then raise exception 'Active salary-cycle policy controls this legacy budget window';end if;
  end loop;
 end loop;
 if tg_op='DELETE' then return old;else return new;end if;
end $$;
create trigger finova_salary_plan_legacy_budget_guard before insert or update or delete on public.budgets for each row execute function public.finova_salary_plan_guard_legacy_budget();
revoke all on function public.finova_salary_plan_guard_legacy_budget() from public,anon,authenticated,service_role;
-- Route source threshold checks through the exact active salary-plan window, never old calendar-key caps.
alter function public.finova_threshold_budget_candidates(uuid,date) rename to finova_threshold_budget_candidates_legacy;
create function public.finova_threshold_budget_candidates(u uuid,d date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare q jsonb;row_ jsonb;outv jsonb:='[]';th numeric;cap numeric;spent numeric;band int;
begin
 if public.finova_salary_plan_for_date(u,d) is null then return public.finova_threshold_budget_candidates_legacy(u,d);end if;
 q:=public.finova_salary_active_budget_scope(u,d);
 if q->>'status'<>'verified' then return public.finova_threshold_domain_result('held',coalesce(q->>'reason','salary_budget_scope_held'));end if;
 select budget_threshold into th from public.settings where user_id=u;
 if th is null or th<0 or th>100 then return public.finova_threshold_domain_result('held','threshold_not_verified');end if;
 for row_ in select value from jsonb_array_elements(q->'rows') loop
  cap:=(row_->>'limit_minor')::numeric;spent:=(row_->>'spent_minor')::numeric;
  if cap<=0 or spent is null then return public.finova_threshold_domain_result('held','salary_budget_cap_or_actual_held');end if;
  band:=case when spent>=cap then 2 when th>0 and spent*100>=cap*th then 1 else 0 end;
  outv:=outv||jsonb_build_array(row_||jsonb_build_object('scope',(row_->>'scope')||':'||trim_scale(th),'band',band,'kind','budget_gross','label',row_->>'category','threshold_pct',trim_scale(th)::text,'currency','SAR','source','native_sar_gross_approved_source'));
 end loop;
 return public.finova_threshold_domain_result('verified','salary_fiscal_plan_source_verified',outv);
end$$;
-- Legacy reallocation cannot edit legacy rows while an active salary plan controls the dates.
alter function public.finova_budget_reallocation_scope(uuid) rename to finova_budget_reallocation_scope_legacy;
create function public.finova_budget_reallocation_scope(u uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if u is distinct from auth.uid() or not public.finova_job_owner(u) then raise exception 'Owner-only budget reallocation';end if;
 if public.finova_salary_plan_for_date(u,timezone('Asia/Riyadh',now())::date) is not null then return jsonb_build_object('status','held','reason','active_salary_plan_legacy_reallocation_disabled','rows','[]'::jsonb);end if;
 return public.finova_budget_reallocation_scope_legacy(u);
end$$;
revoke all on function public.finova_salary_plan_bounds(int,int),public.finova_salary_plan_digest(jsonb),public.finova_salary_plan_for_date(uuid,date),public.finova_salary_active_budget_scope(uuid,date),public.finova_threshold_budget_candidates(uuid,date),public.finova_budget_reallocation_scope(uuid),public.finova_threshold_budget_candidates_legacy(uuid,date),public.finova_budget_reallocation_scope_legacy(uuid),public.activate_my_salary_budget_plan_review(int,text,boolean),public.read_my_active_salary_budget_scope(date) from public,anon,authenticated,service_role;
grant execute on function public.activate_my_salary_budget_plan_review(int,text,boolean),public.read_my_active_salary_budget_scope(date) to authenticated;


-- 115 finova_earmarked_funding_intents
-- TEST ONLY: Explicit planning-purpose designations on existing owned accounts.
-- A designation does not move money, make a trade, create an asset, assert liquidity, or certify provider marks.
create table public.finova_earmarked_funding_intents (
 user_id uuid not null references auth.users(id),id uuid primary key,fiscal_year int not null,
 plan_digest text not null check(plan_digest~'^[a-f0-9]{64}$'),commitment_key text not null,
 account_id uuid not null references public.accounts(id),basis text not null check(basis in('cash','investment','unknown')),
 principal_minor bigint not null check(principal_minor>0),confirmed_at timestamptz not null default now(),cancelled_at timestamptz,
 foreign key(user_id,fiscal_year) references public.finova_salary_budget_plan_review(user_id,fiscal_year)
);
alter table public.finova_earmarked_funding_intents enable row level security;
revoke all on public.finova_earmarked_funding_intents from public,anon,authenticated,service_role;
create function public.finova_earmark_plan_commitments(p_plan jsonb) returns jsonb language sql immutable set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('key',(i->>'key')||':'||(d->>'date'),'label',i->>'label','readyBy',d->>'date','requiredMinor',d->'minor','provisional',coalesce(i->'provisional','false'::jsonb),'basis',d->>'basis') order by d->>'date',i->>'key'),'[]')
 from jsonb_array_elements(p_plan->'items') i cross join lateral jsonb_array_elements(coalesce(i->'dues','[]')) d where i->>'kind'='annual_envelope'
$$;
create function public.read_my_earmarked_funding_intents(p_year int) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;digest text;bank jsonb:='[]';intents jsonb:='[]';r record;b jsonb;minor numeric;source_status text;owner_cutoff date;
begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 select plan into p from public.finova_salary_budget_plan_review where user_id=u and fiscal_year=p_year;
 if not found then return jsonb_build_object('status','not_available','intents','[]'::jsonb,'commitments','[]'::jsonb,'new_cash_posting',false,'new_asset',false);end if;
 digest:=public.finova_salary_plan_digest(p);
 if exists(select 1 from public.finova_salary_budget_plan_activation act where act.user_id=u and act.fiscal_year=p_year and act.plan_digest<>digest) then return jsonb_build_object('status','held','reason','plan_revision_conflict','intents','[]'::jsonb,'commitments','[]'::jsonb,'new_cash_posting',false,'new_asset',false);end if;
 begin bank:=public.read_my_complete_bank_economic_reconciliations();if jsonb_typeof(bank) is distinct from 'array' then bank:='[]';end if;exception when others then bank:='[]';end;
 for r in select x.*,a.name,a.balance,a.currency,a.type from public.finova_earmarked_funding_intents x left join public.accounts a on a.id=x.account_id and a.user_id=u where x.user_id=u and x.fiscal_year=p_year order by x.confirmed_at,x.id loop
  minor:=null;owner_cutoff:=null;source_status:='source_valuation_held';
  if r.basis='cash' and r.currency='SAR' and r.type in('Checking','Savings','Cash') then
   select value into b from jsonb_array_elements(bank) where value->>'account_id'=r.account_id::text;
   if found and b->>'status'='complete_source_account_economic_ledger' and b->>'owner_cutoff' ~ '^\d{4}-\d{2}-\d{2}$' and b->>'closing' ~ '^[0-9]{1,15}(\.[0-9]{1,8})?$' and (b->>'closing')::numeric=r.balance and trunc(r.balance*100)=r.balance*100 and r.balance>=0 then
    owner_cutoff:=(b->>'owner_cutoff')::date;minor:=r.balance*100;source_status:=case when owner_cutoff=timezone('Asia/Riyadh',now())::date then 'recorded_cash_mark_only' else 'historical_cash_mark_only' end;
   end if;
  end if;
  if r.plan_digest<>digest then source_status:='plan_revision_held';minor:=null;end if;
  intents:=intents||jsonb_build_array(jsonb_build_object('id',r.id,'commitmentKey',r.commitment_key,'accountId',r.account_id,'accountName',r.name,'basis',r.basis,'principalMinor',r.principal_minor::text,'cancelled',r.cancelled_at is not null,'markStatus',source_status,'observedAccountMinor',trim_scale(minor)::text,'observedOn',owner_cutoff,'currentDesignatedValueMinor',null,'confirmedCashMinor',null,'newAsset',false));
 end loop;
 return jsonb_build_object('status','planning_intent_only','plan_digest',digest,'commitments',public.finova_earmark_plan_commitments(p),'intents',intents,'new_cash_posting',false,'new_asset',false,'available_cash_minor',null);
end$$;
create function public.record_my_earmarked_funding_intent(p_id uuid,p_year int,p_digest text,p_commitment text,p_account uuid,p_minor bigint,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;due jsonb;existing public.finova_earmarked_funding_intents%rowtype;a public.accounts%rowtype;sumv numeric;basis text;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true or p_id is null or p_minor is null or p_minor<=0 or p_digest is null or p_digest!~'^[a-f0-9]{64}$' then raise exception 'Owner confirmation and exact plan funding intent required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));
 select plan into p from public.finova_salary_budget_plan_review where user_id=u and fiscal_year=p_year for update;
 if not found or public.finova_salary_plan_digest(p)<>p_digest or exists(select 1 from public.finova_salary_budget_plan_activation act where act.user_id=u and act.fiscal_year=p_year and act.plan_digest<>p_digest) then raise exception 'Reviewed plan changed';end if;
 select value into due from jsonb_array_elements(public.finova_earmark_plan_commitments(p)) where value->>'key'=p_commitment;
 if not found or due->>'requiredMinor' is null or due->>'requiredMinor'!~'^[1-9][0-9]{0,14}$' then raise exception 'Explicit reviewed commitment required';end if;
 select * into existing from public.finova_earmarked_funding_intents where id=p_id;
 if found then if existing.user_id=u and existing.fiscal_year=p_year and existing.plan_digest=p_digest and existing.commitment_key=p_commitment and existing.account_id=p_account and existing.principal_minor=p_minor and existing.cancelled_at is null then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false,'new_asset',false);end if;raise exception 'Intent ID conflict or cancelled';end if;
 select * into a from public.accounts where id=p_account and user_id=u and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null and type in('Checking','Savings','Cash','Investment');
 if not found then raise exception 'Existing owned SAR cash or investment account required';end if;
 basis:=case when a.type='Investment' then 'investment' else 'cash' end;
 select coalesce(sum(principal_minor),0) into sumv from public.finova_earmarked_funding_intents where user_id=u and fiscal_year=p_year and commitment_key=p_commitment and cancelled_at is null;
 if sumv+p_minor>(due->>'requiredMinor')::numeric then raise exception 'Planned designations exceed commitment';end if;
 -- Cash intents cannot overassign even the recorded reference balance; a mark is not spendable cash.
 if basis='cash' then select coalesce(sum(principal_minor),0) into sumv from public.finova_earmarked_funding_intents where user_id=u and account_id=a.id and cancelled_at is null;if a.balance is null or a.balance<0 or sumv+p_minor>a.balance*100 then raise exception 'Cash intent exceeds recorded balance reference';end if;end if;
 insert into public.finova_earmarked_funding_intents(user_id,id,fiscal_year,plan_digest,commitment_key,account_id,basis,principal_minor) values(u,p_id,p_year,p_digest,p_commitment,p_account,basis,p_minor);
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false,'new_asset',false,'confirmed_cash_minor',null);
end$$;
create function public.cancel_my_earmarked_funding_intent(p_id uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.finova_earmarked_funding_intents%rowtype;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true then raise exception 'Approved owner confirmation required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));select * into r from public.finova_earmarked_funding_intents where user_id=u and id=p_id for update;if not found then raise exception 'Owned intent not found';end if;
 if r.cancelled_at is null then update public.finova_earmarked_funding_intents set cancelled_at=clock_timestamp() where id=p_id;end if;
 return jsonb_build_object('ok',true,'already',r.cancelled_at is not null,'new_cash_posting',false,'new_asset',false);
end$$;
revoke all on function public.finova_earmark_plan_commitments(jsonb),public.read_my_earmarked_funding_intents(int),public.record_my_earmarked_funding_intent(uuid,int,text,text,uuid,bigint,boolean),public.cancel_my_earmarked_funding_intent(uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.read_my_earmarked_funding_intents(int),public.record_my_earmarked_funding_intent(uuid,int,text,text,uuid,bigint,boolean),public.cancel_my_earmarked_funding_intent(uuid,boolean) to authenticated;


commit;
