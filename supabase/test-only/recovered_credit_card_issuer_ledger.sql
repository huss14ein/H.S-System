-- TEST ONLY. Complete source-native credit card accounting. Requires the independently
-- reviewed complete reciprocal bank economic member registry. No Production.
-- The issuer documents, owner's sent authorizations and observed available/pending
-- amounts establish exact accounting; no fabricated charge or reconciliation transaction.
begin;
create table public.recovered_card_issuer_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),intake_actor uuid not null references auth.users(id),
 plan jsonb not null,preimage_hash text not null check(preimage_hash~'^[a-f0-9]{64}$'),digest text not null check(digest~'^[a-f0-9]{64}$'),created_at timestamptz not null default now(),
 review_mode text not null default 'independent' check(review_mode in('independent','owner_verified')),check((review_mode='independent' and user_id<>intake_actor) or (review_mode='owner_verified' and user_id=intake_actor)),unique(account_id,digest));
create table public.recovered_card_issuer_confirmations(
 review_id uuid primary key references public.recovered_card_issuer_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_card_issuer_commits(
 review_id uuid primary key references public.recovered_card_issuer_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null unique references public.accounts(id),
 before_account jsonb not null,after_account jsonb not null,receipt jsonb not null,committed_at timestamptz not null default now());
create table public.recovered_card_issuer_groups(
 review_id uuid not null references public.recovered_card_issuer_commits(review_id),transaction_id uuid primary key references public.transactions(id),user_id uuid not null references auth.users(id),
 group_plan jsonb not null,original_book jsonb,applied_book jsonb not null);
create table public.recovered_card_issuer_occurrences(
 review_id uuid not null references public.recovered_card_issuer_commits(review_id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 document_sha256 text not null check(document_sha256~'^[a-f0-9]{64}$'),source_ordinal integer not null check(source_ordinal>0),source_hash text not null unique check(source_hash~'^[a-f0-9]{64}$'),
 transaction_id uuid not null references public.recovered_card_issuer_groups(transaction_id),source_row jsonb not null,source_kind text not null check(source_kind in('issuer_posted','owner_authorization_observation')),primary key(document_sha256,source_ordinal));
create table public.recovered_card_issuer_peer_links(
 review_id uuid not null references public.recovered_card_issuer_commits(review_id),transaction_id uuid primary key references public.transactions(id),user_id uuid not null references auth.users(id),
 document_sha256 text not null,source_ordinal integer not null,source_hash text not null,peer_snapshot jsonb not null,
 unique(document_sha256,source_ordinal),foreign key(document_sha256,source_ordinal) references public.recovered_complete_bank_economic_members(document_sha256,source_ordinal));
create table public.recovered_card_issuer_legacy(
 review_id uuid not null references public.recovered_card_issuer_commits(review_id),transaction_id uuid primary key references public.transactions(id),user_id uuid not null references auth.users(id),
 original_book jsonb not null,superseded_book jsonb not null,reason text not null,prior_adjustment jsonb);
do $$declare t text;begin foreach t in array array['recovered_card_issuer_reviews','recovered_card_issuer_confirmations','recovered_card_issuer_commits','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_peer_links','recovered_card_issuer_legacy'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_card_issuer_review before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);
end loop;end$$;

-- Strict integer halalas and physical source hash bound to reviewed raw extraction.
create function public.recovered_card_minor(p jsonb,k text) returns bigint language plpgsql immutable security invoker set search_path='' as $$
begin if coalesce(p->>k,'')!~'^-?(0|[1-9][0-9]{0,12})$' or jsonb_typeof(p->k) is distinct from 'number' then raise exception 'Exact integer halala required: %',k;end if;return (p->>k)::bigint;end;$$;
revoke all on function public.recovered_card_minor(jsonb,text) from public,anon,authenticated,service_role;
create function public.recovered_card_assert_issuer_row(r jsonb) returns void language plpgsql immutable security invoker set search_path='' as $$
declare raw jsonb;
begin
 if jsonb_typeof(r) is distinct from 'object' or coalesce(r->>'document_sha256','')!~'^[a-f0-9]{64}$' or coalesce(r->>'source_hash','')!~'^[a-f0-9]{64}$' or coalesce(r->>'amount_sar','')!~'^-?[0-9]{1,12}[.][0-9]{2}$'
 or public.recovered_card_minor(r,'physical_page')<1 or public.recovered_card_minor(r,'physical_line')<1 or public.recovered_card_minor(r,'row_in_cycle')<1 or public.recovered_card_minor(r,'amount_minor')=0 or (r->>'amount_sar')::numeric*100<>public.recovered_card_minor(r,'amount_minor')
 or coalesce(r->>'transaction_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(r->>'posting_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(r->>'statement_date','')!~'^\d{4}-\d{2}-\d{2}$'
 or coalesce(r->>'description','')='' or coalesce(r->>'fee_display','')!~'^[0-9]{1,10}[.][0-9]{2}$'
 then raise exception 'Complete exact native physical source row required';end if;
 raw:=(r->>'source_hash_basis')::jsonb;
 if raw is distinct from r-array['source_hash_basis','source_hash','row_in_cycle','kind','amount_minor','running_minor','ordinal'] or encode(sha256(convert_to(r->>'source_hash_basis','UTF8')),'hex') is distinct from r->>'source_hash' then raise exception 'Source occurrence extraction digest differs';end if;
 if (r->>'kind'='payment') is distinct from (r->>'description' in('Account to Card Transfer','Direct Debit Payment')) or not ((r->>'kind' in('payment','refund_or_credit') and public.recovered_card_minor(r,'amount_minor')<0) or (r->>'kind'='purchase_or_explicit_charge' and public.recovered_card_minor(r,'amount_minor')>0)) then raise exception 'Native issuer movement kind/sign differs';end if;
end;$$;
revoke all on function public.recovered_card_assert_issuer_row(jsonb) from public,anon,authenticated,service_role;

-- Validate complete statement cycles, prior opening certificate, and separately dated
-- owner sent authorizations/current issuer display. One halala is an observed
-- source reconciliation difference only, never a synthetic transaction or fee.
create function public.recovered_card_issuer_plan_math(p jsonb) returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare c jsonb;r jsonb;m jsonb;ownerobs jsonb:=p->'owner_observation';opening bigint;running bigint;cycle_d date;last_d date;rows_count int:=0;cycle_n int:=0;n int;idx int;pos bigint;neg bigint;amount bigint;posted bigint;repay bigint:=0;credits bigint:=0;charges bigint:=0;completed_suffix bigint:=0;pending bigint:=0;used bigint;gap bigint;available bigint;limit_minor bigint;
 hashes text[]:='{}';physical text[]:='{}';docs text[]:='{}';h text;owner_hashes text[]:='{}';post_n int:=0;peer_n int:=0;peer_total bigint:=0;peer_usage int[]:='{}';group_usage int[]:='{}';group_post int[]:='{}';group_ids uuid[]:='{}';group_amt bigint;g jsonb;ordinal int;group_ref text;group_date date;group_posted date;group_desc text;first boolean;post_g jsonb;source_rows jsonb;raw_prior jsonb;legacy jsonb;matched_count int:=0;legacy_count int:=0;classification_held int:=0;source_receipt jsonb;
begin
 if jsonb_typeof(p) is distinct from 'object' or p-array['scope','account_id','peer_bank_id','expected_book_balance_minor','expected_book_updated_at','currency','card_suffix','issuer_cutoff','owner_cutoff','opening_minor','issuer_closing_minor','expected_issuer_row_count','issuer_documents','owner_documents','cycles','opening_prior_rows','issuer_rows','post_rows','payments','groups','legacy','owner_observation']<>'{}'::jsonb
 or p->>'scope' is distinct from 'complete_exact_credit_card_account_issuer_and_owner_observed_suffix' or p->>'currency' is distinct from 'SAR' or coalesce(p->>'card_suffix','')!~'^[0-9]{4}$' or coalesce(p->>'issuer_cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(p->>'owner_cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or (p->>'owner_cutoff')::date<(p->>'issuer_cutoff')::date
 or jsonb_typeof(p->'cycles') is distinct from 'array' or jsonb_array_length(p->'cycles') not between 2 and 24 or jsonb_typeof(p->'issuer_documents') is distinct from 'array' or jsonb_typeof(p->'owner_documents') is distinct from 'array' or jsonb_array_length(p->'owner_documents')<2
 or jsonb_typeof(p->'opening_prior_rows') is distinct from 'array' or jsonb_typeof(p->'issuer_rows') is distinct from 'array' or jsonb_array_length(p->'issuer_rows') not between 1 and 3000
 or jsonb_typeof(p->'post_rows') is distinct from 'array' or jsonb_typeof(p->'payments') is distinct from 'array' or jsonb_typeof(p->'groups') is distinct from 'array' or jsonb_typeof(p->'legacy') is distinct from 'array'
 then raise exception 'Complete exact credit card source review required';end if;
 opening:=public.recovered_card_minor(p,'opening_minor');running:=opening;
 limit_minor:=public.recovered_card_minor(ownerobs,'credit_limit_minor');available:=public.recovered_card_minor(ownerobs,'available_minor');used:=public.recovered_card_minor(ownerobs,'utilized_minor');gap:=public.recovered_card_minor(ownerobs,'unclassified_observed_difference_minor');
 if ownerobs-array['credit_limit_minor','available_minor','completed_exposure_minor','pending_exposure_minor','utilized_minor','unclassified_observed_difference_minor','neutral_observation_basis','source_hashes','no_new_events_beyond_sent_owner_confirmation']<>'{}'::jsonb or limit_minor<=0 or available+used<>limit_minor or used<>public.recovered_card_minor(ownerobs,'completed_exposure_minor')+public.recovered_card_minor(ownerobs,'pending_exposure_minor') or available<0 or abs(gap)>1 or ownerobs->>'neutral_observation_basis' is distinct from 'exact_difference_between_authorized_native_history_and_latest_owner_issuer_exposure_not_a_transaction' or ownerobs->'no_new_events_beyond_sent_owner_confirmation' is distinct from 'true'::jsonb or ownerobs->'source_hashes' is distinct from p->'owner_documents' then raise exception 'Exact observed issuer limit, completed/pending exposure and neutral difference required';end if;
 for h in select value from jsonb_array_elements_text(p->'owner_documents') loop if h!~'^[a-f0-9]{64}$' or h=any(owner_hashes) then raise exception 'Distinct owner source documents required';end if;owner_hashes:=array_append(owner_hashes,h);end loop;
 for c in select value from jsonb_array_elements(p->'cycles') loop
  cycle_n:=cycle_n+1;cycle_d:=(c->>'statement_date')::date;
  if cycle_d is null or (last_d is not null and cycle_d<>(last_d+interval '1 month')::date) or c->>'document_sha256' is distinct from p->'issuer_documents'->>(cycle_n-1) or coalesce(c->>'document_sha256','')!~'^[a-f0-9]{64}$' or c->>'document_sha256'=any(docs) or c->>'document_sha256'=any(owner_hashes) or public.recovered_card_minor(c,'due_minor')+public.recovered_card_minor(c,'available_minor')<>limit_minor then raise exception 'Exact continuous issuer cycle/credit limit required';end if;
  docs:=array_append(docs,c->>'document_sha256');last_d:=cycle_d;pos:=0;neg:=0;n:=0;
  if cycle_n=1 then
   if public.recovered_card_minor(c,'due_minor')<>opening then raise exception 'Issuer opening balance not proven';end if;source_rows:=p->'opening_prior_rows';
  else
   if public.recovered_card_minor(c,'validated_opening_minor')<>running then raise exception 'Issuer cycle opening differs';end if;select coalesce(jsonb_agg(z order by (z->>'ordinal')::int),'[]'::jsonb) into source_rows from jsonb_array_elements(p->'issuer_rows') z where z->>'statement_date'=c->>'statement_date';
  end if;
  for r in select value from jsonb_array_elements(source_rows) loop
   perform public.recovered_card_assert_issuer_row(r);n:=n+1;amount:=public.recovered_card_minor(r,'amount_minor');
   h:=(r->>'document_sha256')||':'||(r->>'physical_page')||':'||(r->>'physical_line');
   if r->>'document_sha256' is distinct from c->>'document_sha256' or r->>'statement_date' is distinct from c->>'statement_date' or public.recovered_card_minor(r,'row_in_cycle')<>n or h=any(physical) or r->>'source_hash'=any(hashes) or (r->>'posting_date')::date>cycle_d or (r->>'posting_date')::date<(cycle_d-interval '1 month')::date then raise exception 'Distinct chronological issuer cycle physical occurrence required';end if;
   physical:=array_append(physical,h);hashes:=array_append(hashes,r->>'source_hash');if amount>0 then pos:=pos+amount;else neg:=neg-amount;end if;
   if cycle_n>1 then
    rows_count:=rows_count+1;running:=running+amount;
    if public.recovered_card_minor(r,'ordinal')<>rows_count or public.recovered_card_minor(r,'running_minor')<>running then raise exception 'Exact issuer source running liability differs';end if;
    case r->>'kind' when 'payment' then repay:=repay-amount;when 'refund_or_credit' then credits:=credits-amount;else charges:=charges+amount;end case;
   end if;
  end loop;
  if n<>public.recovered_card_minor(c,'row_count') or pos<>public.recovered_card_minor(c,'purchase_header_minor') or neg<>public.recovered_card_minor(c,'payments_header_minor') or (cycle_n>1 and running<>public.recovered_card_minor(c,'due_minor')) then raise exception 'Exact issuer cycle row totals or closing balance differs';end if;
 end loop;
 if last_d<>(p->>'issuer_cutoff')::date or cycle_n<>jsonb_array_length(p->'issuer_documents') or rows_count<>jsonb_array_length(p->'issuer_rows') or rows_count<>public.recovered_card_minor(p,'expected_issuer_row_count') or running<>public.recovered_card_minor(p,'issuer_closing_minor') or opening+charges-repay-credits<>running then raise exception 'Complete issuer liability chain differs';end if;

 for r in select value from jsonb_array_elements(p->'post_rows') loop
  post_n:=post_n+1;amount:=public.recovered_card_minor(r,'amount_minor');
  if public.recovered_card_minor(r,'post_ordinal')<>post_n or amount<=0 or coalesce(r->>'source_hash','')!~'^[a-f0-9]{64}$' or r->>'source_hash'=any(hashes) or (r->>'source_hash_basis')::jsonb is distinct from r-array['source_hash','source_hash_basis'] or encode(sha256(convert_to(r->>'source_hash_basis','UTF8')),'hex') is distinct from r->>'source_hash'
  or coalesce(r->>'authorized_date','')!~'^\d{4}-\d{2}-\d{2}$' or (r->>'authorized_date')::date not between (p->>'issuer_cutoff')::date and (p->>'owner_cutoff')::date or coalesce(r->>'completed_or_pending_observed_date','')!~'^\d{4}-\d{2}-\d{2}$' or (r->>'completed_or_pending_observed_date')::date>(p->>'owner_cutoff')::date
  or coalesce(r->>'message_id','')='' or not ((r->>'sms_evidence_sha256')=any(owner_hashes)) or not ((r->>'observation_sha256')=any(owner_hashes))
  or r->>'state' not in('completed_observed','completed_observed_native_authorization_only','pending_observed') then raise exception 'Distinct owner authorization and observed card state required';end if;
  hashes:=array_append(hashes,r->>'source_hash');if r->>'state'='pending_observed' then pending:=pending+amount;else completed_suffix:=completed_suffix+amount;end if;
 end loop;
 for m in select value from jsonb_array_elements(p->'payments') loop
  peer_n:=peer_n+1;amount:=public.recovered_card_minor(m,'signed_minor');peer_total:=peer_total+amount;
  if amount<=0 or coalesce(m->>'source_hash','')!~'^[a-f0-9]{64}$' or coalesce(m->>'document_sha256','')!~'^[a-f0-9]{64}$' or public.recovered_card_minor(m,'source_ordinal')<=0 or m->>'bank_peer_expected' is distinct from p->>'peer_bank_id' or coalesce(m->>'accounting_date','')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact reciprocal source payment reference required';end if;
  if m->>'evidence_kind'='issuer_posted' then
   ordinal:=(m->>'issuer_ordinal')::int;select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ordinal;
   if not found or ordinal=any(peer_usage) or r->>'kind'<>'payment' or public.recovered_card_minor(r,'amount_minor')<>-amount or r->>'document_sha256' is distinct from m->>'document_sha256' or public.recovered_card_minor(r,'row_in_cycle')<>public.recovered_card_minor(m,'source_ordinal') or r->>'source_hash' is distinct from m->>'source_hash' or m->>'accounting_date' not in(r->>'transaction_date',r->>'posting_date') then raise exception 'Issuer reciprocal occurrence differs';end if;peer_usage:=array_append(peer_usage,ordinal);
  elsif m->>'evidence_kind'='issuer_alert_and_bank_native' then
   if m->>'issuer_ordinal' is not null or coalesce(m->>'message_id','')='' or (m->>'accounting_date')::date not between (p->>'issuer_cutoff')::date and (p->>'owner_cutoff')::date then raise exception 'Separate post-statement repayment alert proof required';end if;
  else raise exception 'Unsupported repayment evidence';end if;
 end loop;
 if cardinality(peer_usage)<>(select count(*) from jsonb_array_elements(p->'issuer_rows') x where x->>'kind'='payment') or (select count(distinct (x->>'document_sha256',x->>'source_ordinal')) from jsonb_array_elements(p->'payments')x)<>peer_n or (select count(distinct x->>'transaction_id') from jsonb_array_elements(p->'payments')x)<>peer_n then raise exception 'Every issuer payment must have exactly one verified reciprocal reference';end if;
 posted:=running+completed_suffix-(peer_total-repay);
 if pending<>public.recovered_card_minor(ownerobs,'pending_exposure_minor') or posted+gap<>public.recovered_card_minor(ownerobs,'completed_exposure_minor') or posted+pending+gap<>used then raise exception 'Completed/pending issuer exposure or observed exact difference does not reconcile';end if;

 for g in select value from jsonb_array_elements(p->'groups') loop
  if jsonb_typeof(g) is distinct from 'object' or g-array['transaction_id','existing','prior_book','issuer_ordinals','post_ordinal','authority','amount_minor','date','category','subcategory','budget_category','budgetCategory','description','transaction_type','classification_state','source_state']<>'{}'::jsonb or (g->>'transaction_id')::uuid=any(group_ids) or jsonb_typeof(g->'existing') is distinct from 'boolean' or jsonb_typeof(g->'issuer_ordinals') is distinct from 'array' or coalesce(g->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(g->>'description','')='' or coalesce(g->>'category','')='' then raise exception 'Exact unique economic card group required';end if;
  group_ids:=array_append(group_ids,(g->>'transaction_id')::uuid);group_amt:=0;first:=true;group_ref:=null;
  if g->>'post_ordinal' is not null then
   ordinal:=(g->>'post_ordinal')::int;select value into post_g from jsonb_array_elements(p->'post_rows') where (value->>'post_ordinal')::int=ordinal;
   if not found or ordinal=any(group_post) or jsonb_array_length(g->'issuer_ordinals')<>0 or g->>'date' is distinct from post_g->>'authorized_date' or g->>'source_state' is distinct from post_g->>'state' or g->>'authority' is distinct from 'exact_owner_sent_authorization_and_observed_card_state' or g->'existing' is distinct from 'true'::jsonb then raise exception 'Exact distinct owner post-statement economic group required';end if;group_post:=array_append(group_post,ordinal);group_amt:=public.recovered_card_minor(post_g,'amount_minor');
  else
   if jsonb_array_length(g->'issuer_ordinals') not between 1 and 5 or g->>'source_state'<>'issuer_posted' then raise exception 'Independent issuer group required';end if;
   for ordinal in select value::int from jsonb_array_elements_text(g->'issuer_ordinals') loop
    select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ordinal;
    if not found or ordinal=any(group_usage) or r->>'kind'='payment' then raise exception 'Issuer economic occurrence cannot be reused';end if;
    if first then group_ref:=r->>'reference';group_desc:=r->>'description';group_date:=(r->>'transaction_date')::date;group_posted:=(r->>'posting_date')::date;first:=false;
    elsif group_ref is null or r->>'reference' is distinct from group_ref or r->>'description' is distinct from group_desc or (r->>'transaction_date')::date<>group_date or (r->>'posting_date')::date<>group_posted then raise exception 'Only same issuer reference/date/merchant charge and fee rows may aggregate';end if;
    group_usage:=array_append(group_usage,ordinal);group_amt:=group_amt+public.recovered_card_minor(r,'amount_minor');
   end loop;
   if (g->>'date')::date<>group_date then raise exception 'Canonical expense date differs from issuer transaction date';end if;
  end if;
  if public.recovered_card_minor(g,'amount_minor')<>-group_amt or group_amt=0 or g->>'transaction_type' is distinct from (case when group_amt>0 then 'expense' else 'income' end) then raise exception 'Exact canonical signed economic group amount differs';end if;
  if g->'existing'='true'::jsonb then
   raw_prior:=g->'prior_book';matched_count:=matched_count+1;
   if jsonb_typeof(raw_prior) is distinct from 'object' or raw_prior->>'id' is distinct from g->>'transaction_id' or raw_prior->>'accountId' is distinct from p->>'account_id' or raw_prior->>'type' is distinct from g->>'transaction_type' or raw_prior->>'status'<>'Approved'
   or raw_prior->>'category' is distinct from g->>'category' or raw_prior->>'subcategory' is distinct from g->>'subcategory' or raw_prior->>'budget_category' is distinct from g->>'budget_category' or raw_prior->>'budgetCategory' is distinct from g->>'budgetCategory' or raw_prior->>'description' is distinct from g->>'description' or g->>'classification_state' not in('existing_reviewed_category','classification_held') then raise exception 'Preserve exact previously reviewed purpose/category and legacy source identity';end if;
   if g->>'authority'='unique_native_amount_and_exact_transaction_or_posted_date' then
    if (raw_prior->>'amount')::numeric*100<>-group_amt or (raw_prior->>'date')::date not in(group_date,group_posted) then raise exception 'Unique exact prior amount/date group differs';end if;
   elsif g->>'authority'='reviewed_unique_exact_merchant_amount_date_alias' then
    if (raw_prior->>'amount')::numeric*100<>-group_amt or least(abs((raw_prior->>'date')::date-group_date),abs((raw_prior->>'date')::date-group_posted))>7 or jsonb_array_length(g->'issuer_ordinals')<>1 then raise exception 'Reviewed exact source merchant date alias differs';end if;
   elsif g->>'authority'='unique_explicit_merchant_principal_plus_issuer_fee_and_vat' then
    select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=(g->'issuer_ordinals'->>0)::int;
    if jsonb_array_length(g->'issuer_ordinals')<>2 or (r->>'fee_display')::numeric<=0 or public.recovered_card_minor(r,'amount_minor')-(r->>'fee_display')::numeric*100<>-(raw_prior->>'amount')::numeric*100 or least(abs((raw_prior->>'date')::date-group_date),abs((raw_prior->>'date')::date-group_posted))>7 then raise exception 'Explicit source principal and fee/VAT component proof differs';end if;
   elsif g->>'authority'='exact_owner_sent_authorization_and_observed_card_state' then
    if (raw_prior->>'amount')::numeric*100<>-group_amt or raw_prior->>'date' is distinct from g->>'date' or g->>'post_ordinal' is null then raise exception 'Owner-sent source exactly matches original raw charge required';end if;
   else raise exception 'Unsupported preexisting raw source association';end if;
  else
   if g->'prior_book' is distinct from 'null'::jsonb or g->>'authority'<>'new_independent_issuer_source_group' or g->>'post_ordinal' is not null or g->>'budget_category' is not null or g->>'budgetCategory' is not null or g->>'subcategory' is not null or g->>'description' is distinct from group_desc
   or not ((g->>'classification_state'='classification_held' and g->>'category'='Source movement (classification held)') or (g->>'classification_state'='explicit_issuer_cashback' and g->>'category'='Cashback' and group_desc='Cashback Received' and group_amt<0) or (g->>'classification_state'='explicit_issuer_charge' and g->>'category'='Card Charges' and group_desc='PROFIT TRX' and group_amt>0)) then raise exception 'New source merchant purpose may not be invented';end if;
  end if;
  if g->>'classification_state'='classification_held' then classification_held:=classification_held+1;end if;
 end loop;
 if cardinality(group_usage)+cardinality(peer_usage)<>rows_count or cardinality(group_post)<>post_n or exists(select 1 from jsonb_array_elements(p->'payments') x where (x->>'transaction_id')::uuid=any(group_ids)) then raise exception 'Every source economic movement must occur exactly once';end if;
 for legacy in select value from jsonb_array_elements(p->'legacy') loop
  legacy_count:=legacy_count+1;
  if (legacy->>'transaction_id')::uuid=any(group_ids) or jsonb_typeof(legacy->'prior_book') is distinct from 'object' or legacy->'prior_book'->>'id' is distinct from legacy->>'transaction_id' or legacy->'prior_book'->>'accountId' is distinct from p->>'account_id' or legacy->'prior_book'->>'status'<>'Approved' or legacy->>'reason' not in('issuer_account_membership_unproven_preserve_original_in_audit','prior_adjustment_superseded_by_complete_issuer_history') then raise exception 'Unsupported original history requires explicit immutable supersession';end if;
  group_ids:=array_append(group_ids,(legacy->>'transaction_id')::uuid);
  if legacy->>'reason'='prior_adjustment_superseded_by_complete_issuer_history' then
   select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=(legacy->>'prior_adjustment_source_ordinal')::int;
   if not found or legacy->'prior_adjustment'->>'generated_transaction_id' is distinct from legacy->>'transaction_id' or legacy->'prior_adjustment'->>'id' is distinct from legacy->'prior_book'->>'reconciliation_adjustment_id' or legacy->'prior_adjustment'->>'status'<>'applied' or (legacy->'prior_adjustment'->>'actual_value')::numeric*100<>-public.recovered_card_minor(r,'running_minor') or (r->>'posting_date')::date>(legacy->'prior_adjustment'->>'effective_date')::date then raise exception 'Prior reconciliation audit preserved as exact issuer source balance observation and superseded from economic ledger';end if;
  elsif not (legacy->'prior_book'->>'reconciliation_adjustment_id' is null and legacy->'prior_book'->>'transferGroupId' is null and legacy->'prior_book'->>'transfer_group_id' is null) then raise exception 'Unsupported grouped or adjustment record cannot be silently superseded';end if;
 end loop;
 if (select coalesce(sum((x->>'amount_minor')::bigint),0) from jsonb_array_elements(p->'groups')x)+peer_total<>opening-(used-gap) then raise exception 'Canonical transaction ledger does not lead to source exposure';end if;
 return jsonb_build_object('opening_minor',opening,'issuer_closing_minor',running,'issuer_cycles',cycle_n,'issuer_rows',rows_count,'issuer_charge_minor',charges,'issuer_payment_minor',repay,'issuer_credit_minor',credits,'post_completed_authorized_minor',completed_suffix,'post_pending_minor',pending,'post_payment_minor',peer_total-repay,'post_payment_groups',peer_n-cardinality(peer_usage),'computed_completed_minor',posted,'completed_exposure_minor',posted+gap,'pending_exposure_minor',pending,'credit_limit_minor',limit_minor,'available_minor',available,'utilized_minor',used,'unclassified_observed_difference_minor',gap,'canonical_groups',jsonb_array_length(p->'groups')+peer_n,'peer_payment_groups',peer_n,'owner_observation_rows',post_n,'legacy_superseded_count',legacy_count,'matched_existing_groups',matched_count,'classification_held_groups',classification_held,'approved_ledger_net_minor',opening-(used-gap),'budget_classification_complete',classification_held=0,'neutral_observation_is_transaction',false);
end;$$;
revoke all on function public.recovered_card_issuer_plan_math(jsonb) from public,anon,authenticated,service_role;

create function public.recovered_card_document_custody(p jsonb,issuer_bytes bytea[],owner_bytes bytea[]) returns boolean language plpgsql immutable security invoker set search_path='' as $$
declare i int:=0;h text;
begin
 if cardinality(issuer_bytes) is distinct from jsonb_array_length(p->'issuer_documents') or cardinality(owner_bytes) is distinct from jsonb_array_length(p->'owner_documents') then return false;end if;
 for h in select value from jsonb_array_elements_text(p->'issuer_documents') loop i:=i+1;if issuer_bytes[i] is null or encode(sha256(issuer_bytes[i]),'hex') is distinct from h then return false;end if;end loop;i:=0;
 for h in select value from jsonb_array_elements_text(p->'owner_documents') loop i:=i+1;if owner_bytes[i] is null or encode(sha256(owner_bytes[i]),'hex') is distinct from h then return false;end if;end loop;
 return true;
end;$$;
revoke all on function public.recovered_card_document_custody(jsonb,bytea[],bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

-- Entire owner snapshot excluding only the reviewed card raw rows/account. Shared
-- RPC calculates exact category/day owner spend from snake legacy fields, not source
-- guesses. Do not change member-visible historical amounts in this scope.
create function public.recovered_card_unrelated_snapshot(u uuid,a uuid) returns jsonb language sql volatile security definer set search_path='' as $$
select (public.recovered_bank_scope_snapshot(u)-'accounts'-'bank')||jsonb_build_object('other_accounts',(select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from public.accounts x where x.user_id=u and x.id<>a),'other_transactions',(select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from public.transactions x where x.user_id=u and x."accountId" is distinct from a))
$$;
revoke all on function public.recovered_card_unrelated_snapshot(uuid,uuid) from public,anon,authenticated,service_role;
create function public.recovered_card_shared_spend(u uuid) returns jsonb language sql stable security definer set search_path='' as $$
select coalesce(jsonb_agg(jsonb_build_array(x.category,x.date,x.amount) order by x.category,x.date),'[]'::jsonb) from (
 select lower(coalesce(t.budget_category,t.category,'')) category,t.date,sum(abs(t.amount)) amount
 from public.transactions t where t.user_id=u and t.type='expense' and coalesce(t.status,'Approved')='Approved' and exists(select 1 from public.budget_shares b where b.owner_user_id=u and (b.category is null or lower(trim(b.category))='all' or lower(b.category)=lower(coalesce(t.budget_category,t.category,''))))
 group by 1,2
)x
$$;
revoke all on function public.recovered_card_shared_spend(uuid) from public,anon,authenticated,service_role;

create function public.recovered_card_peer_validate(u uuid,a uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m jsonb;member public.recovered_complete_bank_economic_members%rowtype;commit_row public.recovered_complete_bank_economic_commits%rowtype;card public.transactions%rowtype;bank public.transactions%rowtype;bankmember public.recovered_complete_bank_economic_members%rowtype;gid uuid;v numeric;out_rows jsonb:='[]';
begin
 for m in select value from jsonb_array_elements(p->'payments') loop
  select * into member from public.recovered_complete_bank_economic_members where document_sha256=m->>'document_sha256' and source_ordinal=(m->>'source_ordinal')::integer and account_id=a and transaction_id=(m->>'transaction_id')::uuid and source_hash=m->>'source_hash';
  if not found then raise exception 'Independent reciprocal card source membership missing';end if;
  select * into commit_row from public.recovered_complete_bank_economic_commits where review_id=member.review_id and user_id=u and account_id=(p->>'peer_bank_id')::uuid;
  if not found then raise exception 'Owner reviewed bank counterpart lineage missing';end if;
  if not exists(select 1 from public.recovered_complete_bank_economic_reviews z join public.recovered_complete_bank_economic_confirmations q on q.review_id=z.id and q.digest=z.digest and public.complete_bank_review_is_authorized(z.id,z.digest) where z.id=commit_row.review_id and z.user_id=u) then raise exception 'Independent reciprocal source confirmation missing';end if;
  select * into card from public.transactions where id=member.transaction_id and user_id=u and "accountId"=a;
  if not found or to_jsonb(card) is distinct from member.applied_book then raise exception 'Active exact card peer source book changed';end if;
  gid:=coalesce(card."transferGroupId",card.transfer_group_id);v:=public.recovered_card_minor(m,'signed_minor')::numeric/100;
  if gid is null or gid<>(m->>'transfer_group_id')::uuid or card.amount<>v or card.date is distinct from (m->>'accounting_date')::date or card.type<>'income' or card.status<>'Approved' or coalesce(card."transferRole",card.transfer_role)<>'principal_in' or card.category<>'Transfer' then raise exception 'Exact card repayment economic leg differs';end if;
  select * into bank from public.transactions where user_id=u and "accountId"=(p->>'peer_bank_id')::uuid and coalesce("transferGroupId",transfer_group_id)=gid and status='Approved' and type='expense' and amount=-v and coalesce("transferRole",transfer_role)='principal_out' and category='Transfer';
  if not found or (select count(*) from public.transactions where coalesce("transferGroupId",transfer_group_id)=gid and status='Approved')<>2 then raise exception 'Exactly two reciprocal source payment economic legs required';end if;
  select * into bankmember from public.recovered_complete_bank_economic_members where review_id=member.review_id and transaction_id=bank.id and account_id=bank."accountId";
  if not found or to_jsonb(bank) is distinct from bankmember.applied_book then raise exception 'Confirmed source bank repayment leg missing or changed';end if;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('card_transaction_id',card.id,'bank_transaction_id',bank.id,'review_id',member.review_id,'document_sha256',member.document_sha256,'source_ordinal',member.source_ordinal,'source_hash',member.source_hash,'transfer_group_id',gid,'card_book',to_jsonb(card),'bank_book',to_jsonb(bank),'bank_source_native_date',bankmember.source_row->'native_date'));
 end loop;
 return out_rows;
end;$$;
revoke all on function public.recovered_card_peer_validate(uuid,uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.recovered_card_assert_source_free(p_review uuid,p_tx uuid,p_doc text,p_ord int,p_hash text) returns void language plpgsql security definer set search_path='' as $$
declare conflict boolean;
begin
 perform pg_advisory_xact_lock(hashtextextended('finova:source-transaction:'||p_tx::text,0));
 perform pg_advisory_xact_lock(hashtextextended('finova:source-occurrence:'||p_hash,0));
 if exists(select 1 from public.recovered_complete_bank_economic_members where transaction_id=p_tx or (document_sha256=p_doc and source_ordinal=p_ord) or source_hash=p_hash) or exists(select 1 from public.recovered_complete_bank_economic_legacy where transaction_id=p_tx)
 or exists(select 1 from public.recovered_bank_scope_rows where transaction_id=p_tx or source_hash=p_hash) or exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=p_tx)
 or exists(select 1 from public.recovered_card_issuer_occurrences where (transaction_id=p_tx and review_id is distinct from p_review) or (document_sha256=p_doc and source_ordinal=p_ord) or source_hash=p_hash) or exists(select 1 from public.recovered_card_issuer_legacy where transaction_id=p_tx) then raise exception 'Existing immutable source occurrence/transaction claim conflict';end if;
 if to_regclass('public.third_party_reimbursement_claims') is not null then
  execute 'select exists(select 1 from public.third_party_reimbursement_claims where (transaction_id=$1 and reversed_at is null) or source_hash=$2 or obligation_hash=$2)' into conflict using p_tx,p_hash;
  if conflict then raise exception 'Existing third-party reimbursement must be jointly reviewed before card source economic reassignment';end if;
 end if;
end;$$;
revoke all on function public.recovered_card_assert_source_free(uuid,uuid,text,int,text) from public,anon,authenticated,service_role;

create function public.recovered_card_validate_preimage(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;acc public.accounts%rowtype;g jsonb;l jsonb;r jsonb;tx public.transactions%rowtype;tid uuid;ordinal int;ids uuid[]:='{}';peer_ids uuid[]:='{}';peer jsonb;actual_approved uuid[];expected_approved uuid[];f jsonb;calc jsonb;old_adjust jsonb;h text;source_date date;before_shared jsonb;competing int;
begin
 if u is null or a is null or a=(p->>'peer_bank_id')::uuid or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner-only card scope required';end if;
 calc:=public.recovered_card_issuer_plan_math(p);
 select * into acc from public.accounts where user_id=u and id=a;
 if not found or acc.type<>'Credit' or acc.currency<>'SAR' or nullif(trim(coalesce(acc.owner,'')),'') is not null or acc.platform_details->>'cardLast4' is distinct from p->>'card_suffix' or acc.balance*100<>public.recovered_card_minor(p,'expected_book_balance_minor') or acc.updated_at is distinct from (p->>'expected_book_updated_at')::timestamptz or exists(select 1 from public.account_shares where account_id=a) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category))='all')) then raise exception 'Exact owned unshared credit card identity/current preimage required';end if;
 if not exists(select 1 from public.accounts where id=(p->>'peer_bank_id')::uuid and user_id=u and type='Checking' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null) then raise exception 'Owned card repayment peer required';end if;
 if exists(select 1 from public.recovered_card_issuer_commits where account_id=a) then raise exception 'Card already has an active complete source review';end if;
 peer:=public.recovered_card_peer_validate(u,a,p);select coalesce(array_agg((z->>'card_transaction_id')::uuid),'{}') into peer_ids from jsonb_array_elements(peer)z;
 for g in select value from jsonb_array_elements(p->'groups') loop
  tid:=(g->>'transaction_id')::uuid;
  if tid=any(ids) or tid=any(peer_ids) then raise exception 'Card group cannot reuse peer financial row';end if;
  if (g->>'existing')::boolean then
   select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
   if not found or to_jsonb(tx) is distinct from g->'prior_book' or tx.status<>'Approved' or coalesce(tx."transferGroupId",tx.transfer_group_id) is not null or coalesce(tx."transferRole",tx.transfer_role) is not null or tx.reconciliation_adjustment_id is not null or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null or (coalesce(tx."recurringId",tx.recurring_id) is not null and (g->>'authority'<>'unique_explicit_merchant_principal_plus_issuer_fee_and_vat' or to_char(tx.date,'YYYY-MM')<>to_char((g->>'date')::date,'YYYY-MM') or (tx."recurringId" is not null and tx.recurring_id is not null and tx."recurringId"<>tx.recurring_id))) then raise exception 'Exact original nonpayment card group preimage or linkage differs';end if;
   if g->>'authority'='unique_native_amount_and_exact_transaction_or_posted_date' then
    select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=(g->'issuer_ordinals'->>0)::int;
    select count(*) into competing from public.transactions q where q.user_id=u and q."accountId"=a and q.status='Approved' and q.amount=tx.amount and q.date in((r->>'transaction_date')::date,(r->>'posting_date')::date) and coalesce(q."transferGroupId",q.transfer_group_id) is null and q.reconciliation_adjustment_id is null;
    if competing<>1 then raise exception 'Exact amount/date old source association is ambiguous';end if;
   end if;
   ids:=array_append(ids,tid);
  elsif exists(select 1 from public.transactions where id=tid) then raise exception 'New issuer group identity already exists';end if;
  if exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char((g->>'date')::date,'YYYY-MM')) or ((g->>'existing')::boolean and exists(select 1 from public.period_locks where user_id=u and year_month=to_char(tx.date,'YYYY-MM'))) then raise exception 'Source group has a linked contribution/reward/locked period requiring separate review';end if;
  if g->>'post_ordinal' is not null then
   select value into r from jsonb_array_elements(p->'post_rows') where (value->>'post_ordinal')::int=(g->>'post_ordinal')::int;
   perform public.recovered_card_assert_source_free(null,tid,r->>'sms_evidence_sha256',(r->>'post_ordinal')::int,r->>'source_hash');
  else for ordinal in select value::int from jsonb_array_elements_text(g->'issuer_ordinals') loop
   select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ordinal;
   perform public.recovered_card_assert_source_free(null,tid,r->>'document_sha256',(r->>'row_in_cycle')::int,r->>'source_hash');
  end loop;end if;
 end loop;
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
  if not found or tid=any(ids) or tid=any(peer_ids) or to_jsonb(tx) is distinct from l->'prior_book' or tx.status<>'Approved' or coalesce(tx."transferGroupId",tx.transfer_group_id) is not null or (tx."recurringId" is not null and tx.recurring_id is not null and tx."recurringId"<>tx.recurring_id) or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(tx.date,'YYYY-MM')) then raise exception 'Unsupported old card row must be exact unlinked audited preimage';end if;
  if l->>'reason'='prior_adjustment_superseded_by_complete_issuer_history' then
   select to_jsonb(z) into old_adjust from public.reconciliation_adjustments z where z.id=tx.reconciliation_adjustment_id and z.user_id=u and z.entity_id=a and z.entity_type='account' and z.mechanism='reconcile_balance' and z.status='applied' and z.generated_transaction_id=tid and z.reversed_by_adjustment_id is null;
   if not found or old_adjust is distinct from l->'prior_adjustment' or (old_adjust->>'delta')::numeric<>tx.amount then raise exception 'Prior adjustment audit changed or unsupported';end if;
  elsif tx.reconciliation_adjustment_id is not null then raise exception 'Unexpected adjustment history';end if;
  -- The original unsupported economic record is retained, not silently removed.
  perform public.recovered_card_assert_source_free(null,tid,'',0,encode(sha256(convert_to('card-legacy:'||tid::text,'UTF8')),'hex'));
  ids:=array_append(ids,tid);
 end loop;
 select coalesce(array_agg(id order by id),'{}') into actual_approved from public.transactions where user_id=u and "accountId"=a and status='Approved';
 select coalesce(array_agg(id order by id),'{}') into expected_approved from unnest(ids||peer_ids)id;
 if actual_approved is distinct from expected_approved then raise exception 'Complete approved legacy/source/peer card population differs; cannot hide an extra transaction';end if;
 before_shared:=public.recovered_card_shared_spend(u);f:=public.recovered_card_unrelated_snapshot(u,a);
 return jsonb_build_object('account',to_jsonb(acc),'peer',peer,'math',calc,'unrelated_hash',encode(sha256(convert_to(f::text,'UTF8')),'hex'),'shared_spend_hash',encode(sha256(convert_to(before_shared::text,'UTF8')),'hex'));
end;$$;
revoke all on function public.recovered_card_validate_preimage(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.retain_recovered_card_issuer(p_id uuid,p_owner uuid,p_plan jsonb,p_issuer bytea[],p_owner_documents bytea[])
returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();s jsonb;h text;pre_hash text;
begin
 if actor is null or actor=p_owner or p_id is null or not public.recovered_card_document_custody(p_plan,p_issuer,p_owner_documents) then raise exception 'Original issuer PDFs and owner evidence bytes required for independent custody';end if;
 s:=public.recovered_card_validate_preimage(p_owner,p_plan);pre_hash:=encode(sha256(convert_to(s::text,'UTF8')),'hex');h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,pre_hash)::text,'UTF8')),'hex');
 insert into public.recovered_card_issuer_reviews(id,user_id,account_id,intake_actor,plan,preimage_hash,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,actor,p_plan,pre_hash,h);return h;
end;$$;
revoke all on function public.retain_recovered_card_issuer(uuid,uuid,jsonb,bytea[],bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_card_issuer(uuid,uuid,jsonb,bytea[],bytea[]) to finova_source_custodian;
create function public.confirm_recovered_card_issuer(p_id uuid,p_digest text,p_issuer bytea[],p_owner_documents bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_card_issuer_reviews%rowtype;actor uuid:=auth.uid();h text;
begin
 select * into r from public.recovered_card_issuer_reviews where id=p_id;
 if not found or r.review_mode<>'independent' or actor is null or actor in(r.user_id,r.intake_actor) or p_digest is distinct from r.digest or not public.recovered_card_document_custody(r.plan,p_issuer,p_owner_documents) then raise exception 'Independent same original issuer and owner source review required';end if;
 h:=encode(sha256(convert_to(public.recovered_card_validate_preimage(r.user_id,r.plan)::text,'UTF8')),'hex');
 if h is distinct from r.preimage_hash or r.digest is distinct from encode(sha256(convert_to(jsonb_build_array(r.user_id,r.plan,h)::text,'UTF8')),'hex') then raise exception 'Reviewed exact source card preimage changed';end if;
 insert into public.recovered_card_issuer_confirmations values(p_id,actor,p_digest,now());
end;$$;
revoke all on function public.confirm_recovered_card_issuer(uuid,text,bytea[],bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_card_issuer(uuid,text,bytea[],bytea[]) to finova_source_reviewer;


create function public.card_issuer_review_is_authorized(p_id uuid,p_digest text) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.recovered_card_issuer_reviews r join public.recovered_card_issuer_confirmations c on c.review_id=r.id and c.digest=r.digest
 where r.id=p_id and r.digest=p_digest and ((r.review_mode='independent' and c.reviewer_actor not in(r.user_id,r.intake_actor)) or (r.review_mode='owner_verified' and r.intake_actor=r.user_id and c.reviewer_actor=r.user_id)))
$$;
revoke all on function public.card_issuer_review_is_authorized(uuid,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.stage_my_owner_card_issuer_review(p_id uuid,p_plan jsonb,p_issuer bytea[],p_owner_documents bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();s jsonb;h text;pre_hash text;
begin
 if u is null or p_id is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not public.recovered_card_document_custody(p_plan,p_issuer,p_owner_documents) then raise exception 'Approved owner and exact original issuer PDFs and owner evidence required';end if;
 s:=public.recovered_card_validate_preimage(u,p_plan);pre_hash:=encode(sha256(convert_to(s::text,'UTF8')),'hex');h:=encode(sha256(convert_to(jsonb_build_array('owner_verified',u,p_plan,pre_hash)::text,'UTF8')),'hex');
 insert into public.recovered_card_issuer_reviews(id,user_id,account_id,intake_actor,plan,preimage_hash,digest,review_mode) values(p_id,u,(p_plan->>'account_id')::uuid,u,p_plan,pre_hash,h,'owner_verified');
 return jsonb_build_object('review_id',p_id,'review_mode','owner_verified','status','awaiting_owner_confirmation','digest',h,'account_id',p_plan->>'account_id','issuer_cutoff',p_plan->>'issuer_cutoff','owner_cutoff',p_plan->>'owner_cutoff','math',s->'math');
end$$;
revoke all on function public.stage_my_owner_card_issuer_review(uuid,jsonb,bytea[],bytea[]) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.stage_my_owner_card_issuer_review(uuid,jsonb,bytea[],bytea[]) to authenticated;
create function public.confirm_my_owner_card_issuer_review(p_id uuid,p_digest text,p_issuer bytea[],p_owner_documents bytea[],p_accept_exact_source boolean) returns void language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_card_issuer_reviews%rowtype;h text;
begin
 if u is null or p_accept_exact_source is distinct from true or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Explicit authenticated owner issuer approval required';end if;
 select * into r from public.recovered_card_issuer_reviews where id=p_id and user_id=u and intake_actor=u and review_mode='owner_verified' and digest=p_digest;
 if not found or not public.recovered_card_document_custody(r.plan,p_issuer,p_owner_documents) then raise exception 'Owner exact issuer review missing or digest/documents changed';end if;
 h:=encode(sha256(convert_to(public.recovered_card_validate_preimage(u,r.plan)::text,'UTF8')),'hex');
 if h is distinct from r.preimage_hash or r.digest is distinct from encode(sha256(convert_to(jsonb_build_array('owner_verified',u,r.plan,h)::text,'UTF8')),'hex') then raise exception 'Owner issuer preimage changed';end if;
 insert into public.recovered_card_issuer_confirmations values(p_id,u,p_digest,now());
end$$;
revoke all on function public.confirm_my_owner_card_issuer_review(uuid,text,bytea[],bytea[],boolean) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.confirm_my_owner_card_issuer_review(uuid,text,bytea[],bytea[],boolean) to authenticated;

create function public.read_my_recovered_card_issuer_ledger(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_card_issuer_commits%rowtype;r public.recovered_card_issuer_reviews%rowtype;acc public.accounts%rowtype;m jsonb;peer jsonb;actual_ids uuid[];expected_ids uuid[];net numeric;stale boolean;rows_out jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only card issuer ledger required';end if;
 select * into c from public.recovered_card_issuer_commits where account_id=p_account and user_id=u;
 if not found then return jsonb_build_object('status','not_reviewed','account_id',p_account);end if;
 select * into r from public.recovered_card_issuer_reviews where id=c.review_id;
 m:=public.recovered_card_issuer_plan_math(r.plan);
 begin peer:=public.recovered_card_peer_validate(u,p_account,r.plan);exception when others then return jsonb_build_object('status','source_identity_stale','account_id',p_account);end;
 if not public.card_issuer_review_is_authorized(r.id,r.digest) or exists(select 1 from public.recovered_card_issuer_groups g left join public.transactions t on t.id=g.transaction_id where g.review_id=r.id and to_jsonb(t) is distinct from g.applied_book) or exists(select 1 from public.recovered_card_issuer_legacy g left join public.transactions t on t.id=g.transaction_id where g.review_id=r.id and to_jsonb(t) is distinct from g.superseded_book) or (select count(*) from public.recovered_card_issuer_groups where review_id=r.id)+(select count(*) from public.recovered_card_issuer_peer_links where review_id=r.id)<>public.recovered_card_minor(m,'canonical_groups') or (select count(*) from public.recovered_card_issuer_occurrences where review_id=r.id)+(select count(*) from public.recovered_card_issuer_peer_links where review_id=r.id)<>public.recovered_card_minor(m,'issuer_rows')+public.recovered_card_minor(m,'owner_observation_rows')+public.recovered_card_minor(m,'post_payment_groups') then return jsonb_build_object('status','source_identity_stale','account_id',p_account);end if;
 select * into acc from public.accounts where user_id=u and id=p_account;
 select coalesce(array_agg(id order by id),'{}'),coalesce(sum(amount),0) into actual_ids,net from public.transactions where user_id=u and "accountId"=p_account and status='Approved';
 select coalesce(array_agg(transaction_id order by transaction_id),'{}') into expected_ids from (select transaction_id from public.recovered_card_issuer_groups where review_id=r.id union all select transaction_id from public.recovered_card_issuer_peer_links where review_id=r.id) q;
 stale:=actual_ids is distinct from expected_ids or net*100<>public.recovered_card_minor(m,'approved_ledger_net_minor') or acc.balance*100<>-public.recovered_card_minor(m,'utilized_minor') or acc.type<>'Credit' or acc.currency<>'SAR' or acc.platform_details->>'cardLast4' is distinct from r.plan->>'card_suffix' or exists(select 1 from public.account_shares where account_id=p_account);
 select coalesce(jsonb_agg(jsonb_build_object('source_ordinal',z->'ordinal','type',z->'kind','date',z->'transaction_date','posting_date',z->'posting_date','description',z->'description','amount_minor',-(z->>'amount_minor')::bigint,'running_exposure_minor',z->'running_minor') order by (z->>'ordinal')::integer),'[]') into rows_out from jsonb_array_elements(r.plan->'issuer_rows') z;
 return m||jsonb_build_object('status',case when stale then 'historical_source_ledger_current_mark_changed' else 'complete_source_card_economic_ledger' end,'account_id',p_account,'review_mode',r.review_mode,'account_name',acc.name,'issuer_cutoff',r.plan->'issuer_cutoff','owner_cutoff',r.plan->'owner_cutoff','current_balance_minor',acc.balance*100,'no_cash_plug',true,'peer_current_balances_changed',false,'source_rows',rows_out,'post_payment_rows',(select coalesce(jsonb_agg(jsonb_build_object('card_date',x->'accounting_date','bank_posting_date',y->'bank_source_native_date','amount_minor',x->'signed_minor') order by x->>'accounting_date'),'[]') from jsonb_array_elements(r.plan->'payments')x join jsonb_array_elements(peer)y on x->>'transaction_id'=y->>'card_transaction_id' where x->>'evidence_kind'='issuer_alert_and_bank_native'),'post_rows',(select jsonb_agg(z-array['source_hash_basis','source_hash','sms_evidence_sha256','observation_sha256','message_id','source_context'] order by (z->>'post_ordinal')::int) from jsonb_array_elements(r.plan->'post_rows')z));
end;$$;
revoke all on function public.read_my_recovered_card_issuer_ledger(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_card_issuer_ledger(uuid) to authenticated;
create function public.read_my_recovered_card_issuer_ledgers() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();a uuid;v jsonb:='[]';begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only card issuer ledger required';end if;
 for a in select account_id from public.recovered_card_issuer_commits where user_id=u loop v:=v||jsonb_build_array(public.read_my_recovered_card_issuer_ledger(a)-'source_rows'-'post_rows'-'post_payment_rows');end loop;return v;
end$$;
revoke all on function public.read_my_recovered_card_issuer_ledgers() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_card_issuer_ledgers() to authenticated;

create function public.apply_recovered_card_issuer(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.recovered_card_issuer_reviews%rowtype;u uuid:=auth.uid();p jsonb;a uuid;pre jsonb;math jsonb;after_acc jsonb;g jsonb;l jsonb;z jsonb;tid uuid;ordinal integer;applied jsonb;result jsonb;
begin
 select * into r from public.recovered_card_issuer_reviews where id=p_id and user_id=u;
 if not found or p_digest is distinct from r.digest or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not public.card_issuer_review_is_authorized(p_id,p_digest) then raise exception 'Independent owner-approved source review required';end if;
 p:=r.plan;a:=r.account_id;perform pg_advisory_xact_lock(hashtextextended('finova:complete-bank-economic:'||u::text,0));
 lock table public.accounts,public.transactions,public.reconciliation_adjustments,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.period_locks,public.recovered_complete_bank_economic_members,public.recovered_complete_bank_economic_legacy,public.recovered_bank_scope_rows,public.recovered_bank_scope_legacy in share row exclusive mode;
 if exists(select 1 from public.recovered_card_issuer_commits where review_id=p_id) then return public.read_my_recovered_card_issuer_ledger(a)||jsonb_build_object('idempotent',true);end if;
 pre:=public.recovered_card_validate_preimage(u,p);math:=pre->'math';
 if r.preimage_hash is distinct from encode(sha256(convert_to(pre::text,'UTF8')),'hex') then raise exception 'Reviewed card source preimage changed';end if;
 update public.accounts set balance=-public.recovered_card_minor(math,'utilized_minor')::numeric/100,updated_at=now() where id=a and user_id=u returning to_jsonb(accounts) into after_acc;
 insert into public.recovered_card_issuer_commits(review_id,user_id,account_id,before_account,after_account,receipt) values(p_id,u,a,pre->'account',after_acc,math);
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;
  update public.transactions set status='Rejected',rejection_reason='Superseded by complete issuer accounting ('||r.review_mode||'); retained original evidence.',updated_at=now() where id=tid returning to_jsonb(transactions) into applied;
  insert into public.recovered_card_issuer_legacy values(p_id,tid,u,l->'prior_book',applied,l->>'reason',case when l->'prior_adjustment'='null'::jsonb then null else l->'prior_adjustment' end);
 end loop;
 for g in select value from jsonb_array_elements(p->'groups') loop
  tid:=(g->>'transaction_id')::uuid;
  if (g->>'existing')::boolean then
   if exists(select 1 from public.transactions where id=tid and (date is distinct from (g->>'date')::date or amount<>public.recovered_card_minor(g,'amount_minor')::numeric/100)) then update public.transactions set date=(g->>'date')::date,amount=public.recovered_card_minor(g,'amount_minor')::numeric/100,updated_at=now() where id=tid;end if;
  else
   insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,subcategory,"budgetCategory",budget_category,status,note,created_at,updated_at) values(tid,u,a,(g->>'date')::date,g->>'description',public.recovered_card_minor(g,'amount_minor')::numeric/100,g->>'transaction_type',g->>'category',g->>'subcategory',g->>'budgetCategory',g->>'budget_category','Approved','Verified exact issuer source ('||r.review_mode||'); see immutable physical source record.',now(),now());
  end if;
  select to_jsonb(t) into applied from public.transactions t where id=tid;
  insert into public.recovered_card_issuer_groups values(p_id,tid,u,g,case when g->'prior_book'='null'::jsonb then null else g->'prior_book' end,applied);
  if g->>'post_ordinal' is not null then
   select value into z from jsonb_array_elements(p->'post_rows') where (value->>'post_ordinal')::int=(g->>'post_ordinal')::int;
   perform public.recovered_card_assert_source_free(p_id,tid,z->>'sms_evidence_sha256',(z->>'post_ordinal')::int,z->>'source_hash');
   insert into public.recovered_card_issuer_occurrences values(p_id,u,a,z->>'sms_evidence_sha256',(z->>'post_ordinal')::int,z->>'source_hash',tid,z,'owner_authorization_observation');
  else for ordinal in select value::int from jsonb_array_elements_text(g->'issuer_ordinals') loop
   select value into z from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ordinal;
   perform public.recovered_card_assert_source_free(p_id,tid,z->>'document_sha256',(z->>'row_in_cycle')::int,z->>'source_hash');
   insert into public.recovered_card_issuer_occurrences values(p_id,u,a,z->>'document_sha256',(z->>'row_in_cycle')::int,z->>'source_hash',tid,z,'issuer_posted');
  end loop;end if;
 end loop;
 for z in select value from jsonb_array_elements(pre->'peer') loop
  insert into public.recovered_card_issuer_peer_links values(p_id,(z->>'card_transaction_id')::uuid,u,z->>'document_sha256',(z->>'source_ordinal')::int,z->>'source_hash',z);
 end loop;
 if pre->>'unrelated_hash' is distinct from encode(sha256(convert_to(public.recovered_card_unrelated_snapshot(u,a)::text,'UTF8')),'hex') or pre->>'shared_spend_hash' is distinct from encode(sha256(convert_to(public.recovered_card_shared_spend(u)::text,'UTF8')),'hex') then raise exception 'Unrelated balance, investment, audit, or shared spending changed';end if;
 result:=public.read_my_recovered_card_issuer_ledger(a);
 if result->>'status'<>'complete_source_card_economic_ledger' then raise exception 'Applied exact issuer ledger failed readback';end if;return result;
end;$$;
revoke all on function public.apply_recovered_card_issuer(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_card_issuer(uuid,text) to authenticated;

create function public.guard_recovered_card_economic_member_raw() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.recovered_card_issuer_groups where transaction_id=old.id) or exists(select 1 from public.recovered_card_issuer_legacy where transaction_id=old.id) then raise exception 'Reviewed card issuer ledger requires independent audited successor';end if;if tg_op='DELETE' then return old;end if;return new;
end$$;
revoke all on function public.guard_recovered_card_economic_member_raw() from public,anon,authenticated,service_role;
create trigger guard_recovered_card_economic_member_raw before update or delete on public.transactions for each row execute function public.guard_recovered_card_economic_member_raw();
create function public.guard_recovered_card_cross_claim() returns trigger language plpgsql security definer set search_path='' as $$
declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;h text:=j->>'source_hash';oh text:=j->>'obligation_hash';begin
 if exists(select 1 from public.recovered_card_issuer_occurrences m where m.transaction_id=tid or m.source_hash=h or m.source_hash=oh or (m.document_sha256=j->>'document_sha256' and m.source_ordinal::text=j->>'source_ordinal')) or exists(select 1 from public.recovered_card_issuer_legacy where transaction_id=tid) then raise exception 'Reviewed card issuer ledger requires jointly audited successor, no duplicate claim';end if;return new;
end$$;
revoke all on function public.guard_recovered_card_cross_claim() from public,anon,authenticated,service_role;
create trigger complete_card_no_duplicate_bank before insert on public.recovered_complete_bank_economic_members for each row execute function public.guard_recovered_card_cross_claim();
create trigger complete_card_no_duplicate_bank_legacy before insert on public.recovered_complete_bank_economic_legacy for each row execute function public.guard_recovered_card_cross_claim();
create trigger complete_card_no_duplicate_scope before insert on public.recovered_bank_scope_rows for each row execute function public.guard_recovered_card_cross_claim();
create trigger complete_card_no_duplicate_scope_legacy before insert on public.recovered_bank_scope_legacy for each row execute function public.guard_recovered_card_cross_claim();
do $$begin if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'create trigger complete_card_no_duplicate_reimbursement before insert on public.third_party_reimbursement_claims for each row execute function public.guard_recovered_card_cross_claim()';end if;end$$;
commit;
