-- TEST ONLY effective broker economic ledger. Raw book remains immutable audit; exact source
-- source occurrences drive the authoritative broker transaction view. No account or ledger mutation.
begin;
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
commit;
