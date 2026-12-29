-- TEST ONLY: independently reviewed, source-complete historical bank reconstruction.
-- Reconciles the primary checking account to a dated independent current mark;
-- transfers get actual reciprocal source ledger members, not invented capital or expenses.
-- Legacy rows and prior adjustments remain immutable audit evidence. Peer current balances
-- are deliberately NOT changed by historical reconstruction of one bank account.
create table public.recovered_complete_bank_economic_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,preimage jsonb not null,digest text not null,created_at timestamptz not null default now(),review_mode text not null default 'independent' check(review_mode in('independent','owner_verified')),check((review_mode='independent' and user_id<>intake_actor) or (review_mode='owner_verified' and user_id=intake_actor)));
create table public.recovered_complete_bank_economic_confirmations(
 review_id uuid primary key references public.recovered_complete_bank_economic_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default now());
create table public.recovered_complete_bank_economic_commits(
 review_id uuid primary key references public.recovered_complete_bank_economic_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),opening numeric not null,closing numeric not null,previous_balance numeric not null,issuer_start date not null,issuer_end date not null,owner_cutoff date not null,source_count int not null,peer_count int not null,source_identity_hash text not null unique,account_before jsonb not null,account_after jsonb not null,committed_at timestamptz not null default now());
create table public.recovered_complete_bank_economic_members(
 review_id uuid not null references public.recovered_complete_bank_economic_commits(review_id),account_id uuid not null references public.accounts(id),document_sha256 text not null,source_ordinal int not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),source_row jsonb not null,original_book jsonb,applied_book jsonb not null,primary key(document_sha256,source_ordinal));
create table public.recovered_complete_bank_economic_legacy(
 review_id uuid not null references public.recovered_complete_bank_economic_commits(review_id),transaction_id uuid primary key references public.transactions(id),disposition text not null,before_book jsonb not null,rejected_book jsonb not null);
-- Reject arbitrary changes to reviews, approvals and source membership.
do $$declare t text;begin foreach t in array array['recovered_complete_bank_economic_reviews','recovered_complete_bank_economic_confirmations','recovered_complete_bank_economic_commits','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_complete_bank_economic before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.complete_bank_reviewed_docs(p jsonb,b bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare i integer:=0;d jsonb;h text[]:='{}';begin
 if jsonb_typeof(p->'documents') is distinct from 'array' or cardinality(b) is distinct from jsonb_array_length(p->'documents') or cardinality(b) not between 3 and 50 then return false;end if;
 for d in select value from jsonb_array_elements(p->'documents') loop i:=i+1;if coalesce(d->>'sha256','')!~'^[a-f0-9]{64}$' or d->>'sha256'=any(h) or b[i] is null or encode(sha256(b[i]),'hex') is distinct from d->>'sha256' or d->>'kind' not in('primary_bank','peer_bank','peer_card','issuer_alert','owner_current_mark','owner_attestation') then return false;end if;h:=array_append(h,d->>'sha256');end loop;return true;end$$;
revoke all on function public.complete_bank_reviewed_docs(jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.validate_complete_bank_economic(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;acct public.accounts%rowtype;member jsonb;src jsonb;doc jsonb;l jsonb;grp jsonb;prior_group uuid;g uuid;v numeric;running numeric;credit numeric:=0;debit numeric:=0;n int:=0;peer_n int:=0;tid uuid;book public.transactions%rowtype;old_ids uuid[]:='{}';member_ids uuid[]:='{}';all_ids uuid[]:='{}';hashes text[]:='{}';keys text[]:='{}';primary_keys text[]:='{}';groups uuid[]:='{}';old_groups uuid[]:='{}';source_key text;existing boolean;doc_count int;old_vec jsonb;new_vec jsonb;target_date date;other uuid;third_conflict boolean;before_scope jsonb;old_grade text;source_account uuid;expected_primary_ids uuid[];row_count int;out_source jsonb;in_source jsonb;fee_source jsonb;card_chain jsonb;peer_card_net numeric;peer_card_row_count int;
begin
 if u is null or a is null or jsonb_typeof(p) is distinct from 'object' or p-array['scope','account_id','account_before','issuer_start','issuer_end','owner_cutoff','primary_document_sha256','owner_mark_sha256','owner_attestation_sha256','source_identity_hash','opening','closing','previous_balance','credit_total','debit_total','source_count','peer_count','documents','source_universe','members','legacy','group_dispositions','historical_anchor_ids','coverage_basis','classification_memo','peer_card_chain']<>'{}'::jsonb or p->>'scope' is distinct from 'complete_source_economic_bank_reconciliation' or coalesce(p->>'coverage_basis','')<>'complete_issuer_plus_reviewed_owner_suffix_and_current_mark' or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved complete owner source review required';end if;
 if (p->>'issuer_start')::date>(p->>'issuer_end')::date or (p->>'issuer_end')::date>(p->>'owner_cutoff')::date or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'primary_document_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_mark_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_attestation_sha256','')!~'^[a-f0-9]{64}$' or jsonb_typeof(p->'members') is distinct from 'array' or jsonb_typeof(p->'source_universe') is distinct from 'array' or jsonb_typeof(p->'legacy') is distinct from 'array' or jsonb_typeof(p->'group_dispositions') is distinct from 'array' or jsonb_typeof(p->'historical_anchor_ids') is distinct from 'array' or (p->>'source_count')::int not between 1 and 5000 or (p->>'peer_count')::int not between 0 and 10000 then raise exception 'Exact complete source interval and manifest required';end if;
 foreach old_grade in array array['opening','closing','previous_balance','credit_total','debit_total'] loop if coalesce(p->>old_grade,'')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' then raise exception 'Exact native monetary precision required';end if;end loop;
 select * into acct from public.accounts where id=a and user_id=u;
 if not found or acct.type<>'Checking' or acct.currency<>'SAR' or coalesce(trim(acct.owner),'')<>'' or acct.balance<>(p->>'previous_balance')::numeric or to_jsonb(acct) is distinct from p->'account_before' or exists(select 1 from public.account_shares where account_id=a and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category))='all')) then raise exception 'Owned current account preimage, hidden account share, and scoped budget audience required';end if;
 if exists(select 1 from public.recovered_complete_bank_economic_commits where source_identity_hash=p->>'source_identity_hash') then raise exception 'Source account scope already applied';end if;
 if not exists(select 1 from jsonb_array_elements(p->'documents') d where d->>'sha256'=p->>'primary_document_sha256' and d->>'kind'='primary_bank' and d->>'account_id'=a::text and (d->>'expected_rows')::int=(p->>'source_count')::int) or not exists(select 1 from jsonb_array_elements(p->'documents') d where d->>'sha256'=p->>'owner_mark_sha256' and d->>'kind'='owner_current_mark' and d->>'account_id'=a::text and (d->>'closing')::numeric=(p->>'closing')::numeric and d->>'as_of'=p->>'owner_cutoff') or not exists(select 1 from jsonb_array_elements(p->'documents') d where d->>'sha256'=p->>'owner_attestation_sha256' and d->>'kind'='owner_attestation') then raise exception 'Independently retained issuer, owner interval and current mark required';end if;
 -- Every universe occurrence belongs to a retained original document and has a unique native ordinal.
 for src in select value from jsonb_array_elements(p->'source_universe') loop
  source_key:=(src->>'document_sha256')||':'||(src->>'source_ordinal');source_account:=(src->>'account_id')::uuid;
  select value into doc from jsonb_array_elements(p->'documents') where value->>'sha256'=src->>'document_sha256';
  if not found or source_account is null or doc->>'account_id' is distinct from source_account::text or doc->>'kind' not in('primary_bank','peer_bank','peer_card','issuer_alert') or source_key=any(keys) or coalesce(src->>'source_hash','')!~'^[a-f0-9]{64}$' or src->>'source_hash'=any(hashes) or coalesce(src->>'source_ordinal','')!~'^[1-9][0-9]*$' or coalesce(src->>'physical_page','')!~'^[1-9][0-9]*$' or coalesce(src->>'physical_row','')!~'^[1-9][0-9]*$' or coalesce(src->>'signed_amount','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or (src->>'signed_amount')::numeric=0 or coalesce(src->>'native_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(src->>'economic_date','')!~'^\d{4}-\d{2}-\d{2}$' or not exists(select 1 from public.accounts where id=source_account and user_id=u and type in('Checking','Credit') and currency='SAR' and coalesce(trim(owner),'')='') then raise exception 'Exact unique native source universe occurrence required';end if;
  keys:=array_append(keys,source_key);hashes:=array_append(hashes,src->>'source_hash');
  if source_account=a then
   if src->>'document_sha256'<>p->>'primary_document_sha256' or (src->>'native_date')::date not between (p->>'issuer_start')::date and (p->>'issuer_end')::date or (src->>'economic_date')::date not between (p->>'issuer_start')::date and (p->>'owner_cutoff')::date or coalesce(src->>'running_balance','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' then raise exception 'Primary bank native physical occurrence outside reviewed coverage';end if;
   primary_keys:=array_append(primary_keys,source_key);
  end if;
 end loop;
 for doc in select value from jsonb_array_elements(p->'documents') where value->>'kind' in('primary_bank','peer_bank','peer_card','issuer_alert') loop
  select count(*) into doc_count from jsonb_array_elements(p->'source_universe') s where s->>'document_sha256'=doc->>'sha256';
  if doc_count is distinct from (doc->>'expected_rows')::int or doc_count<1 or (select min((z->>'source_ordinal')::int) from jsonb_array_elements(p->'source_universe') z where z->>'document_sha256'=doc->>'sha256')<>1 or (select max((z->>'source_ordinal')::int) from jsonb_array_elements(p->'source_universe') z where z->>'document_sha256'=doc->>'sha256')<>doc_count then raise exception 'Incomplete original peer or primary issuer occurrence coverage';end if;
  if doc->>'kind'='peer_bank' then
   if coalesce(doc->>'opening','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(doc->>'closing','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' then raise exception 'Complete peer bank opening and closing required';end if;
   running:=(doc->>'opening')::numeric;
   for src in select value from jsonb_array_elements(p->'source_universe') where value->>'document_sha256'=doc->>'sha256' order by (value->>'source_ordinal')::int loop running:=running+(src->>'signed_amount')::numeric;if running is distinct from (src->>'running_balance')::numeric then raise exception 'Complete peer bank source running chain differs';end if;end loop;
   if running<>(doc->>'closing')::numeric then raise exception 'Complete peer bank source closing differs';end if;
  end if;
 end loop;
 -- The complete posted card corpus (not current pending/available exposure) establishes
 -- both genuine repayment occurrences and absence of the unsupported historical groups.
 card_chain:=p->'peer_card_chain';
 if jsonb_typeof(card_chain) is distinct from 'object' or coalesce(card_chain->>'opening','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(card_chain->>'closing','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' then raise exception 'Complete independently reviewed card posting chain required';end if;
 select count(*),coalesce(sum((z->>'signed_amount')::numeric),0) into peer_card_row_count,peer_card_net from jsonb_array_elements(p->'source_universe') z join lateral jsonb_array_elements(p->'documents') d on d->>'sha256'=z->>'document_sha256' and d->>'kind'='peer_card' where z->>'account_id'=card_chain->>'account_id';
 if peer_card_row_count<>(card_chain->>'row_count')::int or peer_card_row_count<1 or (card_chain->>'opening')::numeric+peer_card_net<>(card_chain->>'closing')::numeric then raise exception 'Complete card issuer posting coverage or cash chain differs';end if;
 running:=(p->>'opening')::numeric;
 for src in select value from jsonb_array_elements(p->'source_universe') where value->>'account_id'=a::text order by (value->>'source_ordinal')::int loop
  n:=n+1;v:=(src->>'signed_amount')::numeric;running:=running+v;if v>0 then credit:=credit+v;else debit:=debit+v;end if;
  if (src->>'source_ordinal')::int<>n or running<>(src->>'running_balance')::numeric then raise exception 'Physical primary source running chain differs';end if;
 end loop;
 if n<>(p->>'source_count')::int or running<>(p->>'closing')::numeric or credit<>(p->>'credit_total')::numeric or debit<>(p->>'debit_total')::numeric then raise exception 'Complete primary source opening, totals or closing differ';end if;
 -- Every existing old or new financial identity is explicit and ownership-locked.
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;select * into book from public.transactions where id=tid and user_id=u;
  if not found or tid=any(old_ids) or book.status<>'Approved' or to_jsonb(book) is distinct from l->'before_book' or l->>'disposition' not in('unsupported_unissued_schedule','unsupported_whole_transfer_group','duplicate_whole_transfer_group','historical_adjustment_observation') or exists(select 1 from public.recovered_complete_bank_economic_members where transaction_id=tid) or exists(select 1 from public.recovered_complete_bank_economic_legacy where transaction_id=tid) or exists(select 1 from public.recovered_bank_scope_rows where transaction_id=tid) or exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=tid) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(book.date,'YYYY-MM')) or book.historical_transfer_restoration_id is not null or book.historical_false_transfer_reclassification_id is not null then raise exception 'Legacy original preimage, source custody or linked audit conflict';end if;
  if l->>'disposition'='historical_adjustment_observation' then
   if book."accountId"<>a or book.category<>'Reconciliation Adjustment' or book.reconciliation_adjustment_id is null or not exists(select 1 from public.reconciliation_adjustments x where x.id=book.reconciliation_adjustment_id and x.user_id=u and x.entity_id=a and x.generated_transaction_id=tid and x.status='applied' and x.id::text in(select jsonb_array_elements_text(p->'historical_anchor_ids')) and exists(select 1 from jsonb_array_elements(p->'source_universe') z where z->>'account_id'=a::text and (z->>'running_balance')::numeric=x.actual_value)) then raise exception 'Historical adjustment is an immutable source-supported observation, not a cash movement';end if;
  elsif l->>'disposition'='unsupported_unissued_schedule' then
   if book."accountId"<>a or coalesce(book."recurringId",book.recurring_id) is null or coalesce(book."transferGroupId",book.transfer_group_id) is not null or exists(select 1 from jsonb_array_elements(p->'source_universe') z where z->>'account_id'=a::text and (z->>'signed_amount')::numeric=book.amount and abs((z->>'economic_date')::date-book.date)<=3) then raise exception 'Unissued scheduled row absence or exact source conflict';end if;
  else if coalesce(book."transferGroupId",book.transfer_group_id) is null then raise exception 'Whole transfer group disposition required';end if;end if;
  if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'select exists(select 1 from public.third_party_reimbursement_claims where transaction_id=$1)' into third_conflict using tid;if third_conflict then raise exception 'Conflicting independently reviewed legacy reimbursement source';end if;end if;
  old_ids:=array_append(old_ids,tid);
 end loop;
 -- Exact full-group disposition, no arbitrary winner among duplicate originals.
 for grp in select value from jsonb_array_elements(p->'group_dispositions') loop
  if grp->>'kind' not in('unsupported_whole_transfer_group','duplicate_whole_transfer_group') or jsonb_typeof(grp->'old_group_ids') is distinct from 'array' or (grp->>'kind'='unsupported_whole_transfer_group' and jsonb_array_length(grp->'old_group_ids')<>1) or (grp->>'kind'='duplicate_whole_transfer_group' and jsonb_array_length(grp->'old_group_ids')<2) then raise exception 'Exact reviewed original group disposition required';end if;
  new_vec:=null;
  if grp->>'kind'='duplicate_whole_transfer_group' then
   if grp->>'replacement_group_id' is null or exists(select 1 from public.transactions where coalesce("transferGroupId",transfer_group_id)=(grp->>'replacement_group_id')::uuid) then raise exception 'Fresh canonical replacement group required';end if;
   select jsonb_agg(jsonb_build_array(m->>'account_id',(m->>'signed_amount')::numeric,m->>'transfer_role') order by m->>'account_id',m->>'transfer_role') into new_vec from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=grp->>'replacement_group_id';
   if new_vec is null then raise exception 'Missing replacement source group';end if;
  end if;
  for prior_group in select value::uuid from jsonb_array_elements_text(grp->'old_group_ids') loop
   if prior_group=any(old_groups) or not exists(select 1 from public.transactions where user_id=u and coalesce("transferGroupId",transfer_group_id)=prior_group and "accountId"=a) or exists(select 1 from public.transactions where coalesce("transferGroupId",transfer_group_id)=prior_group and (user_id<>u or id<>all(old_ids))) or exists(select 1 from public.transactions t join lateral jsonb_array_elements(p->'legacy') ll on ll->>'transaction_id'=t.id::text where coalesce(t."transferGroupId",t.transfer_group_id)=prior_group and ll->>'disposition'<>grp->>'kind') then raise exception 'Every original peer leg must be included in one reviewed disposition';end if;
   if grp->>'kind'='duplicate_whole_transfer_group' then
    select jsonb_agg(jsonb_build_array("accountId"::text,amount,coalesce("transferRole",transfer_role)) order by "accountId"::text,coalesce("transferRole",transfer_role)) into old_vec from public.transactions where coalesce("transferGroupId",transfer_group_id)=prior_group;
    if old_vec is distinct from new_vec then raise exception 'Duplicate original economic group is not identical to single verified replacement';end if;
   else
    if exists(select 1 from public.transactions t join lateral jsonb_array_elements(p->'source_universe') s on s->>'account_id'=t."accountId"::text and (s->>'signed_amount')::numeric=t.amount and abs((s->>'economic_date')::date-t.date)<=3 where coalesce(t."transferGroupId",t.transfer_group_id)=prior_group and coalesce(t."transferRole",t.transfer_role)<>'fee') then raise exception 'Unsupported transfer has a competing native source occurrence';end if;
   end if;
   old_groups:=array_append(old_groups,prior_group);
  end loop;
 end loop;
 if exists(select 1 from public.transactions t where t.id=any(old_ids) and coalesce(t."transferGroupId",t.transfer_group_id) is not null and coalesce(t."transferGroupId",t.transfer_group_id)<>all(old_groups)) then raise exception 'Unreviewed legacy group';end if;
 -- Validate source-member commitment against exact independently reviewed native occurrence.
 n:=0;hashes:='{}';
 for member in select value from jsonb_array_elements(p->'members') loop
  tid:=(member->>'transaction_id')::uuid;source_account:=(member->>'account_id')::uuid;source_key:=(member->>'document_sha256')||':'||(member->>'source_ordinal');v:=(member->>'signed_amount')::numeric;target_date:=(member->>'accounting_date')::date;existing:=(member->>'existing')::boolean;
  select value into src from jsonb_array_elements(p->'source_universe') where value->>'document_sha256'=member->>'document_sha256' and value->>'source_ordinal'=member->>'source_ordinal';
  if not found or tid is null or source_account is null or tid=any(member_ids) or tid=any(old_ids) or source_key=any(hashes) or src->>'source_hash' is distinct from member->>'source_hash' or src->>'account_id' is distinct from member->>'account_id' or src->>'signed_amount' is distinct from member->>'signed_amount' or target_date not in((src->>'native_date')::date,(src->>'economic_date')::date) or jsonb_typeof(member->'existing') is distinct from 'boolean' or member->>'category' is null or member->>'description' is null or member->>'classification_basis' not in('exact_existing_category','owner_confirmed_spouse_allowance','issuer_merchant_matched_taxonomy','issuer_explicit_traffic','issuer_explicit_charity','issuer_explicit_bookstore','issuer_provider_payment_unallocated','independently_matched_transfer','independently_matched_fee') or exists(select 1 from public.recovered_complete_bank_economic_members x where x.source_hash=member->>'source_hash' or (x.document_sha256=member->>'document_sha256' and x.source_ordinal=(member->>'source_ordinal')::int) or x.transaction_id=tid) or exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=tid) or exists(select 1 from public.recovered_bank_scope_rows where transaction_id=tid or source_hash=member->>'source_hash') then raise exception 'One exact native source occurrence and one unique canonical transaction required';end if;
  if source_account=a then n:=n+1;else peer_n:=peer_n+1;if member->>'classification_basis' not in('independently_matched_transfer','independently_matched_fee') then raise exception 'Only independently matched reciprocal peers may be applied';end if;end if;
  if exists(select 1 from public.account_shares where account_id=source_account and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(target_date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Source member audience or linked historical period is not reviewed';end if;
  if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'select exists(select 1 from public.third_party_reimbursement_claims where transaction_id=$1 or source_hash=$2 or obligation_hash=$2)' into third_conflict using tid,member->>'source_hash';if third_conflict then raise exception 'Conflicting separately reviewed source claim';end if;end if;
  select * into book from public.transactions where id=tid;
  if existing then
   if not found or book.user_id<>u or book."accountId"<>source_account or book.status<>'Approved' or book.amount<>v or to_jsonb(book) is distinct from member->'original_book' or book.type<>(case when v>0 then 'income' else 'expense' end) or book.category is distinct from member->>'category' or book.description is distinct from member->>'description' or coalesce(book."budgetCategory",book.budget_category) is distinct from member->>'budget_category' or ((coalesce(book."transferGroupId",book.transfer_group_id)::text is distinct from member->>'transfer_group_id' or coalesce(book."transferRole",book.transfer_role) is distinct from member->>'transfer_role') and not (coalesce(member->>'existing_group_link_required','false')='true' and coalesce(book."transferGroupId",book.transfer_group_id) is null and coalesce(book."transferRole",book.transfer_role) is null and book.category='Fee' and member->>'transfer_role'='fee' and member->>'classification_basis'='independently_matched_fee' and src->>'source_kind'='bank_fee' and book.date=target_date and member->>'transfer_group_id' is not null)) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(book.date,'YYYY-MM')) or book.historical_transfer_restoration_id is not null or book.historical_false_transfer_reclassification_id is not null then raise exception 'Existing exact source transaction preimage or classification differs';end if;
  else
   if found or member->'original_book'<>'null'::jsonb then raise exception 'New source member cannot overwrite any existing row';end if;
   if exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=source_account and t.status='Approved' and t.amount=v and abs(t.date-target_date)<=2 and t.id<>all(old_ids) and not exists(select 1 from jsonb_array_elements(p->'members') m where m->>'transaction_id'=t.id::text and (m->>'existing')::boolean)) then raise exception 'Competing close-date existing source transaction is unresolved';end if;
  end if;
  g:=(member->>'transfer_group_id')::uuid;
  if g is null then
   if member->>'transfer_role' is not null or member->>'classification_basis' in('independently_matched_transfer','independently_matched_fee') or member->>'category' in('Transfer','Transfers') then raise exception 'Transfer source missing exact group';end if;
  else
   if member->>'transfer_role' not in('principal_out','principal_in','fee') or (member->>'transfer_role'='principal_in' and v<=0) or (member->>'transfer_role' in('principal_out','fee') and v>=0) or (member->>'transfer_role'='fee' and (member->>'category'<>'Fee' or member->>'classification_basis'<>'independently_matched_fee')) or (member->>'transfer_role'<>'fee' and (member->>'category'<>'Transfer' or member->>'classification_basis'<>'independently_matched_transfer')) then raise exception 'Exact reciprocal source role and sign required';end if;
   if not g=any(groups) then groups:=array_append(groups,g);end if;
  end if;
  member_ids:=array_append(member_ids,tid);hashes:=array_append(hashes,source_key);
 end loop;
 if n<>(p->>'source_count')::int or peer_n<>(p->>'peer_count')::int or exists(select 1 from unnest(primary_keys)x where x<>all(hashes)) then raise exception 'All primary native source rows and reviewed peers must map exactly once';end if;
 -- Every historical source group has one primary and one independently sourced counterpart.
 foreach g in array groups loop
  if (select count(*) from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=g::text and m->>'transfer_role'='principal_out')<>1 or (select count(*) from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=g::text and m->>'transfer_role'='principal_in')<>1 or (select sum((m->>'signed_amount')::numeric) from jsonb_array_elements(p->'members')m where m->>'transfer_group_id'=g::text and m->>'transfer_role'<>'fee')<>0 or (select count(*) from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=g::text and m->>'account_id'=a::text and m->>'transfer_role'<>'fee')<>1 or (select count(*) from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=g::text and m->>'transfer_role'='fee')>1 or exists(select 1 from jsonb_array_elements(p->'members') f where f->>'transfer_group_id'=g::text and f->>'transfer_role'='fee' and not exists(select 1 from jsonb_array_elements(p->'members') o where o->>'transfer_group_id'=g::text and o->>'transfer_role'='principal_out' and o->>'account_id'=f->>'account_id')) or exists(select 1 from public.transactions where coalesce("transferGroupId",transfer_group_id)=g and id<>all(member_ids)) then raise exception 'Verified reciprocal whole group does not balance or existing group has unstaged legs';end if;
  select z into out_source from jsonb_array_elements(p->'members') m join lateral jsonb_array_elements(p->'source_universe') z on z->>'document_sha256'=m->>'document_sha256' and z->>'source_ordinal'=m->>'source_ordinal' where m->>'transfer_group_id'=g::text and m->>'transfer_role'='principal_out';
  select z into in_source from jsonb_array_elements(p->'members') m join lateral jsonb_array_elements(p->'source_universe') z on z->>'document_sha256'=m->>'document_sha256' and z->>'source_ordinal'=m->>'source_ordinal' where m->>'transfer_group_id'=g::text and m->>'transfer_role'='principal_in';
  if out_source is null or in_source is null or abs((out_source->>'native_date')::date-(in_source->>'native_date')::date)>1 or not ((out_source->>'source_kind'='outbound_bank_transfer' and in_source->>'source_kind'='external_inbound') or (out_source->>'source_kind'='card_repayment' and in_source->>'source_kind' in('payment','payment_alert_not_statement_posting'))) then raise exception 'Reciprocal independent issuer source kind or actual date differs';end if;
  select z into fee_source from jsonb_array_elements(p->'members') m join lateral jsonb_array_elements(p->'source_universe') z on z->>'document_sha256'=m->>'document_sha256' and z->>'source_ordinal'=m->>'source_ordinal' where m->>'transfer_group_id'=g::text and m->>'transfer_role'='fee';
  if fee_source is not null and (fee_source->>'source_kind'<>'bank_fee' or fee_source->>'document_sha256'<>out_source->>'document_sha256' or (fee_source->>'source_ordinal')::int<>(out_source->>'source_ordinal')::int+1 or fee_source->>'native_date'<>out_source->>'native_date') then raise exception 'Explicit source-adjacent payer transfer fee required';end if;
 end loop;
 all_ids:=member_ids||old_ids;
 if exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=a and t.status='Approved' and t.id<>all(all_ids)) then raise exception 'Original primary account history not fully disposed';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_complete_bank_economic(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_complete_bank_economic_review(p_id uuid,p_owner uuid,p_plan jsonb,p_documents bytea[]) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();s jsonb;h text;
begin
 if actor is null or actor=p_owner or p_id is null or not public.complete_bank_reviewed_docs(p_plan,p_documents) then raise exception 'Independent original source document bytes required';end if;
 s:=public.validate_complete_bank_economic(p_owner,p_plan);h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,s)::text,'UTF8')),'hex');
 insert into public.recovered_complete_bank_economic_reviews values(p_id,p_owner,(p_plan->>'account_id')::uuid,actor,p_plan,s,h,now());return h;
end$$;
revoke all on function public.retain_complete_bank_economic_review(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_complete_bank_economic_review(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.confirm_complete_bank_economic_review(p_id uuid,p_digest text,p_documents bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r public.recovered_complete_bank_economic_reviews%rowtype;
begin
 select * into r from public.recovered_complete_bank_economic_reviews where id=p_id;
 if not found or r.review_mode<>'independent' or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or not public.complete_bank_reviewed_docs(r.plan,p_documents) or public.validate_complete_bank_economic(r.user_id,r.plan) is distinct from r.preimage then raise exception 'Independent complete issuer source review or preimage changed';end if;
 insert into public.recovered_complete_bank_economic_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_complete_bank_economic_review(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_complete_bank_economic_review(uuid,text,bytea[]) to finova_source_reviewer;

-- Explicit owner-authorized review route. Distinct reviewer mode remains unchanged.
-- Owner review NEVER substitutes for source completeness or stale-preimage checks.
create function public.complete_bank_review_is_authorized(p_id uuid,p_digest text) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.recovered_complete_bank_economic_reviews r join public.recovered_complete_bank_economic_confirmations c on c.review_id=r.id and c.digest=r.digest
 where r.id=p_id and r.digest=p_digest and ((r.review_mode='independent' and c.reviewer_actor not in(r.user_id,r.intake_actor)) or (r.review_mode='owner_verified' and r.intake_actor=r.user_id and c.reviewer_actor=r.user_id)))
$$;
revoke all on function public.complete_bank_review_is_authorized(uuid,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.stage_my_owner_bank_source_review(p_id uuid,p_plan jsonb,p_documents bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();s jsonb;h text;
begin
 if u is null or p_id is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not public.complete_bank_reviewed_docs(p_plan,p_documents) then raise exception 'Approved owner and exact original source documents required';end if;
 s:=public.validate_complete_bank_economic(u,p_plan);
 h:=encode(sha256(convert_to(jsonb_build_array('owner_verified',u,p_plan,s)::text,'UTF8')),'hex');
 insert into public.recovered_complete_bank_economic_reviews(id,user_id,account_id,intake_actor,plan,preimage,digest,review_mode) values(p_id,u,(p_plan->>'account_id')::uuid,u,p_plan,s,h,'owner_verified');
 return jsonb_build_object('review_id',p_id,'digest',h,'review_mode','owner_verified','status','awaiting_owner_confirmation','account_id',p_plan->>'account_id','opening',p_plan->>'opening','closing',p_plan->>'closing','owner_cutoff',p_plan->>'owner_cutoff','source_count',p_plan->'source_count','peer_count',p_plan->'peer_count','legacy_count',jsonb_array_length(p_plan->'legacy'),'documents',p_plan->'documents');
end$$;
revoke all on function public.stage_my_owner_bank_source_review(uuid,jsonb,bytea[]) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.stage_my_owner_bank_source_review(uuid,jsonb,bytea[]) to authenticated;
create function public.confirm_my_owner_bank_source_review(p_id uuid,p_digest text,p_documents bytea[],p_accept_exact_source boolean) returns void language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_complete_bank_economic_reviews%rowtype;s jsonb;
begin
 if u is null or p_accept_exact_source is distinct from true or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Explicit authenticated owner source approval required';end if;
 select * into r from public.recovered_complete_bank_economic_reviews where id=p_id and user_id=u and intake_actor=u and review_mode='owner_verified' and digest=p_digest;
 if not found or not public.complete_bank_reviewed_docs(r.plan,p_documents) then raise exception 'Owner exact source review missing or digest/documents changed';end if;
 s:=public.validate_complete_bank_economic(u,r.plan);
 if s is distinct from r.preimage or r.digest is distinct from encode(sha256(convert_to(jsonb_build_array('owner_verified',u,r.plan,s)::text,'UTF8')),'hex') then raise exception 'Owner source preimage changed';end if;
 insert into public.recovered_complete_bank_economic_confirmations values(p_id,u,p_digest,now());
end$$;
revoke all on function public.confirm_my_owner_bank_source_review(uuid,text,bytea[],boolean) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.confirm_my_owner_bank_source_review(uuid,text,bytea[],boolean) to authenticated;

create function public.read_my_complete_bank_economic_reconciliation(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_complete_bank_economic_commits%rowtype;members int;peers int;legacy int;actual numeric;source_net numeric;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only complete source account reconciliation required';end if;
 select * into c from public.recovered_complete_bank_economic_commits where user_id=u and account_id=p_account order by committed_at desc limit 1;
 if not found then return jsonb_build_object('status','unavailable');end if;
 select count(*) filter(where m.account_id=p_account),count(*) filter(where m.account_id<>p_account),sum(t.amount) filter(where m.account_id=p_account) into members,peers,source_net from public.recovered_complete_bank_economic_members m join public.transactions t on t.id=m.transaction_id and t.user_id=u and to_jsonb(t)=m.applied_book where m.review_id=c.review_id;
 select count(*) into legacy from public.recovered_complete_bank_economic_legacy l join public.transactions t on t.id=l.transaction_id and t.user_id=u and to_jsonb(t)=l.rejected_book where l.review_id=c.review_id;
 select balance into actual from public.accounts where id=p_account and user_id=u;
 if members<>c.source_count or peers<>c.peer_count or legacy<>(select count(*) from public.recovered_complete_bank_economic_legacy where review_id=c.review_id) or c.opening+coalesce(source_net,0)<>c.closing then return jsonb_build_object('status','source_identity_stale','source_count',c.source_count,'current_identity_count',members,'peer_identity_count',peers);end if;
 return jsonb_build_object('status',case when actual=c.closing and not exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=p_account and t.status='Approved' and not exists(select 1 from public.recovered_complete_bank_economic_members m where m.review_id=c.review_id and m.transaction_id=t.id)) then 'complete_source_account_economic_ledger' else 'historical_source_ledger_current_mark_changed' end,'source_count',c.source_count,'current_identity_count',members,'peer_identity_count',peers,'legacy_audit_count',legacy,'issuer_start',c.issuer_start::text,'issuer_end',c.issuer_end::text,'owner_cutoff',c.owner_cutoff::text,'opening',c.opening::text,'closing',c.closing::text,'previous_balance',c.previous_balance::text,'correction',(c.closing-c.previous_balance)::text,'current_balance',actual::text,'peer_current_balances_changed',false,'no_cash_plug',true,'review_mode',(select review_mode from public.recovered_complete_bank_economic_reviews where id=c.review_id),'classification_memo',(select plan->'classification_memo' from public.recovered_complete_bank_economic_reviews where id=c.review_id));
end$$;
revoke all on function public.read_my_complete_bank_economic_reconciliation(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_complete_bank_economic_reconciliation(uuid) to authenticated;
create function public.apply_complete_bank_economic_review(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_complete_bank_economic_reviews%rowtype;p jsonb;s jsonb;post_s jsonb;a uuid;tid uuid;v numeric;d date;member jsonb;l jsonb;src jsonb;before_book jsonb;applied_book jsonb;after_account jsonb;changed_ids uuid[]:='{}';result jsonb;g uuid;transfer_role_value text;shared_before jsonb;shared_after jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner account source application required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_bank_scope_rows,public.recovered_bank_scope_legacy,public.recovered_complete_bank_economic_members,public.recovered_complete_bank_economic_legacy,public.recovered_complete_bank_economic_commits in share row exclusive mode;
 if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'lock table public.third_party_reimbursement_claims in share row exclusive mode';end if;
 select * into r from public.recovered_complete_bank_economic_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not public.complete_bank_review_is_authorized(p_id,p_digest) then raise exception 'Approved complete source review required';end if;
 a:=r.account_id;p:=r.plan;
 if exists(select 1 from public.recovered_complete_bank_economic_commits where review_id=p_id) then
  result:=public.read_my_complete_bank_economic_reconciliation(a);if result->>'status'<>'complete_source_account_economic_ledger' then raise exception 'Previously applied source account no longer matches current readback';end if;return result||jsonb_build_object('status','already_applied');
 end if;
 s:=public.validate_complete_bank_economic(u,p);if s is distinct from r.preimage then raise exception 'Reviewed source graph changed';end if;
 select coalesce(jsonb_agg(z order by z->>'month',z->>'category'),'[]') into shared_before from (select jsonb_build_object('month',to_char(t.date,'YYYY-MM'),'category',lower(coalesce(t.budget_category,t.category)),'amount',sum(abs(t.amount))::text) z from public.transactions t where user_id=u and t.type='expense' and t.status='Approved' and exists(select 1 from public.budget_shares bs where bs.owner_user_id=u and lower(bs.category)=lower(coalesce(t.budget_category,t.category))) group by to_char(t.date,'YYYY-MM'),lower(coalesce(t.budget_category,t.category))) x;
 update public.accounts set balance=(p->>'closing')::numeric,updated_at=now() where id=a and user_id=u and balance=(p->>'previous_balance')::numeric;
 if not found then raise exception 'Current source account compare-and-swap failed';end if;
 select to_jsonb(t) into after_account from public.accounts t where id=a and user_id=u;
 insert into public.recovered_complete_bank_economic_commits values(p_id,u,a,(p->>'opening')::numeric,(p->>'closing')::numeric,(p->>'previous_balance')::numeric,(p->>'issuer_start')::date,(p->>'issuer_end')::date,(p->>'owner_cutoff')::date,(p->>'source_count')::int,(p->>'peer_count')::int,p->>'source_identity_hash',p->'account_before',after_account,now());
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;before_book:=l->'before_book';changed_ids:=array_append(changed_ids,tid);
  update public.transactions set status='Rejected',rejection_reason='Superseded by complete source ledger ('||r.review_mode||'): '||(l->>'disposition'),updated_at=now() where id=tid and user_id=u and status='Approved';
  if not found then raise exception 'Legacy source disposition compare-and-swap failed';end if;
  select to_jsonb(t) into applied_book from public.transactions t where t.id=tid and t.user_id=u;
  insert into public.recovered_complete_bank_economic_legacy values(p_id,tid,l->>'disposition',before_book,applied_book);
 end loop;
 for member in select value from jsonb_array_elements(p->'members') loop
  tid:=(member->>'transaction_id')::uuid;v:=(member->>'signed_amount')::numeric;d:=(member->>'accounting_date')::date;g:=(member->>'transfer_group_id')::uuid;transfer_role_value:=member->>'transfer_role';changed_ids:=array_append(changed_ids,tid);
  select value into src from jsonb_array_elements(p->'source_universe') where value->>'document_sha256'=member->>'document_sha256' and value->>'source_ordinal'=member->>'source_ordinal';
  if (member->>'existing')::boolean then
   before_book:=member->'original_book';
   if coalesce(member->>'existing_group_link_required','false')='true' then update public.transactions set date=d,"transferGroupId"=g,transfer_group_id=g,"transferRole"=transfer_role_value,transfer_role=transfer_role_value,updated_at=now() where id=tid and user_id=u and coalesce("transferGroupId",transfer_group_id) is null and coalesce("transferRole",transfer_role) is null and category='Fee';if not found then raise exception 'Existing standalone exact fee changed';end if;else update public.transactions set date=d,updated_at=now() where id=tid and user_id=u and date is distinct from d;end if;
  else
   before_book:=null;
   insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,"budgetCategory",budget_category,status,"transferGroupId",transfer_group_id,"transferRole",transfer_role,note,created_at,updated_at) values(tid,u,(member->>'account_id')::uuid,d,member->>'description',v,case when v>0 then 'income' else 'expense' end,member->>'category',member->>'budget_category',member->>'budget_category','Approved',g,g,transfer_role_value,transfer_role_value,'Verified native source ledger ('||r.review_mode||')',now(),now());
  end if;
  select to_jsonb(t) into applied_book from public.transactions t where t.id=tid and t.user_id=u;
  if applied_book is null or applied_book->>'status'<>'Approved' or (applied_book->>'amount')::numeric<>v or applied_book->>'date'<>d::text or applied_book->>'accountId'<>member->>'account_id' or applied_book->>'category'<>member->>'category' or coalesce(applied_book->>'transferGroupId',applied_book->>'transfer_group_id') is distinct from member->>'transfer_group_id' or coalesce(applied_book->>'transferRole',applied_book->>'transfer_role') is distinct from transfer_role_value then raise exception 'Exact source member ledger readback differs';end if;
  insert into public.recovered_complete_bank_economic_members values(p_id,(member->>'account_id')::uuid,member->>'document_sha256',(member->>'source_ordinal')::int,member->>'source_hash',tid,src||jsonb_build_object('classification_basis',member->>'classification_basis'),before_book,applied_book);
 end loop;
 post_s:=public.recovered_bank_scope_snapshot(u);
 if s-array['accounts','bank'] is distinct from post_s-array['accounts','bank'] or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'accounts')x where x->>'id'<>a::text) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post_s->'accounts')x where x->>'id'<>a::text) or (p->'account_before')-array['balance','updated_at'] is distinct from after_account-array['balance','updated_at'] or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'bank')x where (x->>'id')::uuid<>all(changed_ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post_s->'bank')x where (x->>'id')::uuid<>all(changed_ids)) then raise exception 'Unrelated financial source, peer current balance, investment or share changed; rollback';end if;
 result:=public.read_my_complete_bank_economic_reconciliation(a);
 if result->>'status'<>'complete_source_account_economic_ledger' then raise exception 'Complete source account readback differs; rollback';end if;
 select coalesce(jsonb_agg(z order by z->>'month',z->>'category'),'[]') into shared_after from (select jsonb_build_object('month',to_char(t.date,'YYYY-MM'),'category',lower(coalesce(t.budget_category,t.category)),'amount',sum(abs(t.amount))::text) z from public.transactions t where user_id=u and t.type='expense' and t.status='Approved' and exists(select 1 from public.budget_shares bs where bs.owner_user_id=u and lower(bs.category)=lower(coalesce(t.budget_category,t.category))) group by to_char(t.date,'YYYY-MM'),lower(coalesce(t.budget_category,t.category))) x;
 return result||jsonb_build_object('shared_owner_budget_before',shared_before,'shared_owner_budget_after',shared_after,'share_audience_unchanged',true);
end$$;
revoke all on function public.apply_complete_bank_economic_review(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_complete_bank_economic_review(uuid,text) to authenticated;
-- Keep canonical source identities and superseded originals immutable once applied;
-- future corrections need their own verified successor, not the ordinary row editor.
create function public.guard_complete_bank_economic_ledger() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.recovered_complete_bank_economic_members where transaction_id=old.id) or exists(select 1 from public.recovered_complete_bank_economic_legacy where transaction_id=old.id) then raise exception 'Complete reviewed source ledger requires independent audited correction';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
revoke all on function public.guard_complete_bank_economic_ledger() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_complete_bank_economic_ledger before update or delete on public.transactions for each row execute function public.guard_complete_bank_economic_ledger();
create function public.guard_complete_bank_source_cross_claim() returns trigger language plpgsql security definer set search_path='' as $$
declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;h text:=j->>'source_hash';oh text:=j->>'obligation_hash';
begin
 if exists(select 1 from public.recovered_complete_bank_economic_members m where m.transaction_id=tid or m.source_hash=h or m.source_hash=oh) or exists(select 1 from public.recovered_complete_bank_economic_legacy l where l.transaction_id=tid) then raise exception 'Complete reviewed source ledger requires jointly audited successor, no duplicate claim';end if;return new;
end$$;
revoke all on function public.guard_complete_bank_source_cross_claim() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger complete_bank_no_duplicate_scope before insert on public.recovered_bank_scope_rows for each row execute function public.guard_complete_bank_source_cross_claim();
create trigger complete_bank_no_duplicate_legacy before insert on public.recovered_bank_scope_legacy for each row execute function public.guard_complete_bank_source_cross_claim();
do $$begin if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'create trigger complete_bank_no_duplicate_reimbursement before insert on public.third_party_reimbursement_claims for each row execute function public.guard_complete_bank_source_cross_claim()';end if;end$$;
-- Narrow owner-only list supplies the independently reviewed opening basis to actual
-- reconciliation consumers; no documents, source rows or review identity exposed.
create function public.read_my_complete_bank_economic_reconciliations() returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a uuid;outrows jsonb:='[]';begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only complete source account reconciliation required';end if;
 for a in select distinct account_id from public.recovered_complete_bank_economic_commits where user_id=u loop
  outrows:=outrows||jsonb_build_array(public.read_my_complete_bank_economic_reconciliation(a)||jsonb_build_object('account_id',a));
 end loop;return outrows;
end$$;
revoke all on function public.read_my_complete_bank_economic_reconciliations() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_complete_bank_economic_reconciliations() to authenticated;
