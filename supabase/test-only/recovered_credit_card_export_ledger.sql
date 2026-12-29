-- TEST ONLY. Source-complete dated credit-card export with an independently
-- attested zero closing exposure. Opening is an accounting identity, not an
-- observed issuer opening, cash transaction, fee, or adjustment. The reciprocal
-- bank/card source membership is owned by the independent joint peer module.
begin;
create table public.recovered_card_export_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 intake_actor uuid not null references auth.users(id),plan jsonb not null,preimage_hash text not null check(preimage_hash~'^[a-f0-9]{64}$'),
 digest text not null check(digest~'^[a-f0-9]{64}$'),created_at timestamptz default now(),check(intake_actor<>user_id));
create table public.recovered_card_export_confirmations(
 review_id uuid primary key references public.recovered_card_export_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,created_at timestamptz default now());
create table public.recovered_card_export_commits(
 review_id uuid primary key references public.recovered_card_export_reviews(id),user_id uuid not null references auth.users(id),
 account_id uuid not null unique references public.accounts(id),before_account jsonb not null,after_account jsonb not null,receipt jsonb not null,created_at timestamptz default now());
create table public.recovered_card_export_members(
 review_id uuid not null references public.recovered_card_export_commits(review_id),user_id uuid not null references auth.users(id),
 document_sha256 text not null,source_ordinal int not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),
 source_row jsonb not null,original_book jsonb,applied_book jsonb not null,primary key(document_sha256,source_ordinal));
create table public.recovered_card_export_legacy(
 review_id uuid not null references public.recovered_card_export_commits(review_id),user_id uuid not null references auth.users(id),
 transaction_id uuid primary key references public.transactions(id),reason text not null,original_book jsonb not null,rejected_book jsonb not null,prior_adjustment jsonb);
do $$declare t text;begin foreach t in array array['recovered_card_export_reviews','recovered_card_export_confirmations','recovered_card_export_commits','recovered_card_export_members','recovered_card_export_legacy'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_card_export before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);
end loop;end$$;
create function public.recovered_card_export_minor(p jsonb,k text) returns bigint language plpgsql immutable set search_path='' as $$
begin if jsonb_typeof(p->k) is distinct from 'number' or coalesce(p->>k,'')!~'^-?(0|[1-9][0-9]{0,12})$' then raise exception 'Exact integer minor unit required: %',k;end if;return (p->>k)::bigint;end$$;
revoke all on function public.recovered_card_export_minor(jsonb,text) from public,anon,authenticated,service_role;
create function public.recovered_card_export_math(p jsonb) returns jsonb language plpgsql immutable set search_path='' as $$
declare r jsonb;g jsonb;o jsonb:=p->'owner_observation';n int:=0;ord int;amt bigint;net bigint:=0;run bigint;opening bigint;credits bigint:=0;debits bigint:=0;rep bigint:=0;out_amt bigint:=0;merchant_credit bigint:=0;charges bigint:=0;vat bigint:=0;peer_n int:=0;refund_n int:=0;matched int:=0;held int:=0;fee_count int:=0;used int[]:='{}';source_ids int[]:='{}';source_hashes text[]:='{}';physical text[]:='{}';group_ids uuid[]:='{}';raw jsonb;m text;category text;
begin
 if jsonb_typeof(p) is distinct from 'object' or p->>'scope' is distinct from 'complete_credit_card_export_owner_zero_derived_opening' or p->>'issuer_sha256'!~'^[a-f0-9]{64}$' or p->>'issuer_start'!~'^\d{4}-01-01$' or p->>'issuer_cutoff'!~'^\d{4}-\d{2}-\d{2}$' or p->>'owner_cutoff' is distinct from p->>'issuer_cutoff' or p->>'card_suffix'!~'^[0-9]{4}$' or p->>'bank_sha256'!~'^[a-f0-9]{64}$'
 or jsonb_typeof(p->'issuer_rows') is distinct from 'array' or jsonb_array_length(p->'issuer_rows') not between 1 and 3000 or jsonb_typeof(p->'groups') is distinct from 'array' or jsonb_typeof(p->'legacy') is distinct from 'array' or jsonb_typeof(p->'owner_documents') is distinct from 'array' or jsonb_array_length(p->'owner_documents')<2
 or o->>'basis' is distinct from 'owner_explicit_fully_paid_no_amount_owed_and_complete_export_no_unreported_card_activity' or o->'source_export_complete' is distinct from 'true'::jsonb or o->'owner_confirmed_fully_paid' is distinct from 'true'::jsonb or o->'no_unreported_card_activity_after_export' is distinct from 'true'::jsonb or public.recovered_card_export_minor(o,'signed_current_minor')<>0 or public.recovered_card_export_minor(o,'pending_minor')<>0 or public.recovered_card_export_minor(p,'credit_limit_minor')<=0
 then raise exception 'Exact complete issuer export and explicit zero owner anchor required';end if;
 for r in select value from jsonb_array_elements(p->'issuer_rows') loop
  n:=n+1;ord:=public.recovered_card_export_minor(r,'ordinal');amt:=public.recovered_card_export_minor(r,'amount_minor');m:=r->>'merchant';
  if ord<>n or amt=0 or public.recovered_card_export_minor(r,'page')<1 or public.recovered_card_export_minor(r,'line')<1 or r->>'physical_sha'!~'^[a-f0-9]{64}$' or r->>'source_hash'!~'^[a-f0-9]{64}$' or r->>'source_hash'=any(source_hashes)
   or ((r->>'page')||':'||(r->>'line'))=any(physical) or (r->>'source_hash_basis')::jsonb is distinct from r-array['source_hash_basis','source_hash','running_minor'] or encode(sha256(convert_to(r->>'source_hash_basis','UTF8')),'hex') is distinct from r->>'source_hash'
   or r->>'underlying'!~'^\d{4}-\d{2}-\d{2}$' or r->>'posted'!~'^\d{4}-\d{2}-\d{2}$' or (r->>'posted')::date not between (p->>'issuer_start')::date and (p->>'issuer_cutoff')::date or (r->>'underlying')::date>(r->>'posted')::date or coalesce(m,'')='' or r->>'source_currency'!~'^[A-Z]{3}$' or r->>'source_amount'!~'^-?\d+[.]\d{2}$'
   then raise exception 'Exact unique issuer export physical source occurrence required';end if;
  if (r->>'kind'='repayment') is distinct from (m like 'Advance Payment%') or (r->>'kind'='transfer_to_bank') is distinct from (m='Transfer to Account') or (r->>'kind'='vat_charge') is distinct from (m='VAT on Markup') or not((r->>'kind' in('merchant_charge','vat_charge','transfer_to_bank') and amt<0) or (r->>'kind' in('repayment','merchant_credit') and amt>0)) then raise exception 'Issuer movement kind/sign differs';end if;
  if r ? 'joint_peer_source_hash' and (r->>'kind' not in('repayment','transfer_to_bank') or coalesce(r->>'joint_peer_source_hash','')!~'^[a-f0-9]{64}$') then raise exception 'Explicit distinct peer source identity must be valid and confined to a peer movement';end if;
  source_ids:=array_append(source_ids,ord);source_hashes:=array_append(source_hashes,r->>'source_hash');physical:=array_append(physical,((r->>'page')||':'||(r->>'line')));
  net:=net+amt;if amt>0 then credits:=credits+amt;else debits:=debits-amt;end if;
  case r->>'kind' when 'repayment' then rep:=rep+amt;peer_n:=peer_n+1;when 'transfer_to_bank' then out_amt:=out_amt-amt;refund_n:=refund_n+1;when 'merchant_credit' then merchant_credit:=merchant_credit+amt;when 'vat_charge' then vat:=vat-amt;fee_count:=fee_count+1;else charges:=charges-amt;end case;
 end loop;
 opening:=-net;run:=opening;
 if n<>public.recovered_card_export_minor(p,'expected_source_count') or public.recovered_card_export_minor(p,'derived_signed_opening_minor')<>opening or credits-debits<>net or credits<>rep+merchant_credit or debits<>charges+vat+out_amt then raise exception 'Exact accounting-derived opening/source movement totals differ';end if;
 for r in select value from jsonb_array_elements(p->'issuer_rows') order by (value->>'posted')::date,(value->>'ordinal')::int desc loop run:=run+public.recovered_card_export_minor(r,'amount_minor');if run<>public.recovered_card_export_minor(r,'running_minor') then raise exception 'Exact accounting-derived running balance differs';end if;end loop;
 if run<>0 then raise exception 'Owner zero closing does not reconcile';end if;
 for g in select value from jsonb_array_elements(p->'groups') loop
  ord:=(g->>'source_ordinal')::int;select value into r from jsonb_array_elements(p->'issuer_rows') where (value->>'ordinal')::int=ord;
  if not found or ord=any(used) or r->>'kind' in('repayment','transfer_to_bank') or jsonb_typeof(g->'existing') is distinct from 'boolean' or (g->>'transaction_id')::uuid=any(group_ids) or coalesce(g->>'category','')='' or coalesce(g->>'description','')='' then raise exception 'Unique approved nonpeer issuer economic group required';end if;
  used:=array_append(used,ord);group_ids:=array_append(group_ids,(g->>'transaction_id')::uuid);amt:=public.recovered_card_export_minor(r,'amount_minor');
  if (g->'existing')::boolean then
   raw:=g->'prior_book';matched:=matched+1;
   if jsonb_typeof(raw) is distinct from 'object' or raw->>'id'<>g->>'transaction_id' or raw->>'accountId'<>p->>'account_id' or raw->>'status'<>'Approved' or raw->>'type'<>'expense' or r->>'kind'<>'merchant_charge' or (raw->>'amount')::numeric*100<>amt or g->>'category' is distinct from raw->>'category' or g->>'description' is distinct from raw->>'description' or lower(r->>'merchant') not like lower(raw->>'description')||'%' or least(abs((raw->>'date')::date-(r->>'underlying')::date),abs((raw->>'date')::date-(r->>'posted')::date))>7 then raise exception 'Exact original unique issuer merchant/amount/date identity and category required';end if;
   if (select count(*) from jsonb_array_elements(p->'issuer_rows') z where z->>'kind'='merchant_charge' and (z->>'amount_minor')::bigint=amt and lower(z->>'merchant') like lower(raw->>'description')||'%')<>1 then raise exception 'Ambiguous issuer merchant association';end if;
  else
   if g->'prior_book' is distinct from 'null'::jsonb or g->>'description' is distinct from r->>'merchant' or g->>'category' is distinct from (case when r->>'kind'='vat_charge' then 'Fee' else 'Source movement (classification held)' end) then raise exception 'Unclassified new source purpose must not be invented';end if;
   if r->>'kind'<>'vat_charge' then held:=held+1;end if;
  end if;
 end loop;
 if cardinality(used)+peer_n+refund_n<>n then raise exception 'Complete issuer nonpeer and peer coverage required';end if;
 return jsonb_build_object('opening_minor',-opening,'opening_basis','accounting_derived_from_complete_export_owner_zero','issuer_closing_basis','owner_attested_zero_not_issuer_printed_closing','issuer_closing_minor',0,'issuer_cycles',1,'issuer_rows',n,'issuer_charge_minor',charges+vat,'issuer_payment_minor',rep,'issuer_credit_minor',merchant_credit,'issuer_transfer_out_minor',out_amt,'post_completed_authorized_minor',0,'post_pending_minor',0,'post_payment_minor',0,'post_payment_groups',0,'computed_completed_minor',0,'completed_exposure_minor',0,'pending_exposure_minor',0,'credit_limit_minor',public.recovered_card_export_minor(p,'credit_limit_minor'),'available_minor',public.recovered_card_export_minor(p,'credit_limit_minor'),'available_basis','calculated_from_printed_limit_and_owner_zero','utilized_minor',0,'unclassified_observed_difference_minor',0,'canonical_groups',n,'peer_payment_groups',peer_n,'peer_transfer_out_groups',refund_n,'owner_observation_rows',0,'legacy_superseded_count',jsonb_array_length(p->'legacy'),'matched_existing_groups',matched,'classification_held_groups',held,'approved_ledger_net_minor',net,'budget_classification_complete',held=0,'neutral_observation_is_transaction',false);
end$$;
revoke all on function public.recovered_card_export_math(jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Joint registry is created by the independent peer scope. No extra economic
-- occurrence is created or claimed here for repayments or card-to-bank refunds.
create function public.recovered_card_export_peer_read(u uuid,a uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare r jsonb;m jsonb;card public.transactions%rowtype;bank public.transactions%rowtype;gid uuid;outv jsonb:='[]';amt numeric;peer_a uuid:=(p->>'peer_bank_id')::uuid;
begin
 if to_regclass('public.recovered_rajhi_card_peer_members') is null then raise exception 'Independently verified joint peer registry required';end if;
 for r in select value from jsonb_array_elements(p->'issuer_rows') where value->>'kind' in('repayment','transfer_to_bank') loop
  execute 'select to_jsonb(x) from public.recovered_rajhi_card_peer_members x where x.account_id=$1 and x.document_sha256=$2 and x.source_ordinal=$3 and x.source_hash=$4' into m using a,p->>'issuer_sha256',(r->>'ordinal')::int,coalesce(r->>'joint_peer_source_hash',r->>'source_hash');
  if m is null then raise exception 'Exact independently reviewed card peer source membership missing';end if;
  -- The independently reviewed joint registry can use a separate canonical
  -- hash encoding. Bind both immutable digests to the same physical issuer
  -- occurrence, never rely on amount/date similarity or a fallback hash.
  if r ? 'joint_peer_source_hash' then
   if m->>'source_hash' is distinct from r->>'joint_peer_source_hash' or encode(sha256(convert_to(m->'source_row'->>'source_hash_basis','UTF8')),'hex') is distinct from m->>'source_hash' or (m->'source_row'->>'source_hash_basis')::jsonb is distinct from (m->'source_row')-array['source_hash_basis','source_hash'] or m->'source_row'->>'source_hash' is distinct from m->>'source_hash' or m->'source_row'->>'document_sha256' is distinct from p->>'issuer_sha256' or m->'source_row'->>'account_id' is distinct from a::text or m->'source_row'->>'source_ordinal' is distinct from r->>'ordinal' or m->'source_row'->>'signed_minor' is distinct from r->>'amount_minor' or m->'source_row'->>'source_kind' is distinct from r->>'merchant' or m->'source_row'->>'physical_page' is distinct from r->>'page' or m->'source_row'->>'physical_line' is distinct from r->>'line' or m->'source_row'->>'kind' is distinct from (case when r->>'kind'='repayment' then 'repayment' else 'card_to_bank' end) then raise exception 'Independent joint source physical identity or digest differs';end if;
  end if;
  select * into card from public.transactions where id=(m->>'transaction_id')::uuid and user_id=u and "accountId"=a;
  amt:=(r->>'amount_minor')::numeric/100;gid:=coalesce(card."transferGroupId",card.transfer_group_id);
  if not found or to_jsonb(card) is distinct from m->'applied_book' or card.amount<>amt or card.status<>'Approved' or card.category<>'Transfer' or gid is null or card.type<>(case when amt>0 then 'income' else 'expense' end) or coalesce(card."transferRole",card.transfer_role)<>(case when amt>0 then 'principal_in' else 'principal_out' end) or m->'source_row'->>'economic_date' is distinct from r->>'underlying' or m->'source_row'->>'posting_date' is distinct from r->>'posted' then raise exception 'Active exact card peer leg differs';end if;
  select * into bank from public.transactions where user_id=u and "accountId"=peer_a and coalesce("transferGroupId",transfer_group_id)=gid and status='Approved' and amount=-amt and category='Transfer' and coalesce("transferRole",transfer_role)<>(coalesce(card."transferRole",card.transfer_role));
  if not found or (select count(*) from public.transactions where user_id=u and coalesce("transferGroupId",transfer_group_id)=gid and status='Approved' and coalesce("transferRole",transfer_role) in('principal_in','principal_out'))<>2 then raise exception 'Exact two-leg reciprocal peer required';end if;
  if not exists(select 1 from public.accounts where id=peer_a and user_id=u and type='Checking' and currency='SAR') then raise exception 'Owned bank peer required';end if;
  execute 'select to_jsonb(x) from public.recovered_rajhi_card_peer_members x where x.account_id=$1 and x.transaction_id=$2 and x.document_sha256=$3 and x.review_id=$4' into m using peer_a,bank.id,p->>'bank_sha256',(m->>'review_id')::uuid;
  if m is null or to_jsonb(bank) is distinct from m->'applied_book' then raise exception 'Active exact original bank peer source differs';end if;
  outv:=outv||jsonb_build_array(jsonb_build_object('card_transaction_id',card.id,'bank_transaction_id',bank.id,'source_ordinal',r->>'ordinal','card_book',to_jsonb(card),'bank_book',to_jsonb(bank)));
 end loop;return outv;
end$$;
revoke all on function public.recovered_card_export_peer_read(uuid,uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_card_export_assert_free(tid uuid,d text,ord int,h text) returns void language plpgsql security definer set search_path='' as $$
declare busy boolean;
begin
 perform public.recovered_card_assert_source_free(null,tid,d,ord,h);
 if exists(select 1 from public.recovered_card_export_members where transaction_id=tid or (document_sha256=d and source_ordinal=ord) or source_hash=h) or exists(select 1 from public.recovered_card_export_legacy where transaction_id=tid) then raise exception 'Existing export source claim';end if;
 if to_regclass('public.recovered_rajhi_card_peer_members') is not null then execute 'select exists(select 1 from public.recovered_rajhi_card_peer_members where transaction_id=$1 or (document_sha256=$2 and source_ordinal=$3) or source_hash=$4)' into busy using tid,d,ord,h;if busy then raise exception 'Existing joint peer source claim';end if;end if;
end$$;
revoke all on function public.recovered_card_export_assert_free(uuid,text,int,text) from public,anon,authenticated,service_role;
create function public.recovered_card_export_preimage(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;acc public.accounts%rowtype;g jsonb;l jsonb;r jsonb;tx public.transactions%rowtype;tid uuid;ids uuid[]:='{}';peer_ids uuid[];actual_ids uuid[];expected_ids uuid[];peer jsonb;prior_adj jsonb;calc jsonb;why text;competing int;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(role)='admin') then raise exception 'Approved owner-only export scope required';end if;
 calc:=public.recovered_card_export_math(p);
 select * into acc from public.accounts where user_id=u and id=a and type='Credit' and currency='SAR' and balance=0 and nullif(trim(coalesce(owner,'')),'') is null and platform_details->>'cardLast4'=p->>'card_suffix';
 if not found or to_jsonb(acc) is distinct from p->'account_before' or exists(select 1 from public.account_shares where account_id=a) or exists(select 1 from public.recovered_card_issuer_commits where account_id=a) or exists(select 1 from public.recovered_card_export_commits where account_id=a) then raise exception 'Exact unshared card zero anchor/preimage required';end if;
 peer:=public.recovered_card_export_peer_read(u,a,p);select coalesce(array_agg((z->>'card_transaction_id')::uuid),'{}') into peer_ids from jsonb_array_elements(peer) z;
 for g in select value from jsonb_array_elements(p->'groups') loop
  tid:=(g->>'transaction_id')::uuid;select value into r from jsonb_array_elements(p->'issuer_rows') where value->>'ordinal'=g->>'source_ordinal';
  if tid=any(ids) or tid=any(peer_ids) then raise exception 'Duplicate export transaction membership';end if;
  if (g->>'existing')::boolean then
   select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
   if not found or to_jsonb(tx) is distinct from g->'prior_book' or tx.status<>'Approved' or coalesce(tx."transferGroupId",tx.transfer_group_id) is not null or tx.reconciliation_adjustment_id is not null or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null or coalesce(tx."recurringId",tx.recurring_id) is not null then raise exception 'Existing exact nonpeer export source preimage differs';end if;
   select count(*) into competing from public.transactions q where q.user_id=u and q."accountId"=a and q.status='Approved' and q.amount=tx.amount and lower(q.description)=lower(tx.description) and least(abs(q.date-(r->>'underlying')::date),abs(q.date-(r->>'posted')::date))<=7;
   if competing<>1 then raise exception 'Ambiguous current merchant identity';end if;ids:=array_append(ids,tid);
  elsif exists(select 1 from public.transactions where id=tid) then raise exception 'New issuer occurrence identity already exists';end if;
  if exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month in(to_char((r->>'underlying')::date,'YYYY-MM'),coalesce(to_char(tx.date,'YYYY-MM'),'!'))) then raise exception 'Linked owner group requires separate review';end if;
  perform public.recovered_card_export_assert_free(tid,p->>'issuer_sha256',(r->>'ordinal')::int,r->>'source_hash');
 end loop;
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;why:=l->>'reason';select * into tx from public.transactions where id=tid and user_id=u and "accountId"=a;
  if not found or tid=any(ids) or tid=any(peer_ids) or to_jsonb(tx) is distinct from l->'prior_book' or tx.status<>'Approved' or coalesce(tx."transferGroupId",tx.transfer_group_id) is not null and why<>'historical_non_cash_basis' or coalesce(tx."recurringId",tx.recurring_id) is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(tx.date,'YYYY-MM')) then raise exception 'Original card legacy preimage/linkage differs';end if;
  if why='prior_adjustment_observation' then
   select to_jsonb(z) into prior_adj from public.reconciliation_adjustments z where z.id=tx.reconciliation_adjustment_id and z.user_id=u and z.entity_id=a and z.entity_type='account' and z.mechanism='reconcile_balance' and z.status='applied' and z.generated_transaction_id=tid and z.reversed_by_adjustment_id is null;
   if not found or prior_adj is distinct from l->'prior_adjustment' or (prior_adj->>'delta')::numeric<>tx.amount then raise exception 'Exact prior adjustment observation differs';end if;
  elsif why='historical_non_cash_basis' then
   if tx.historical_transfer_restoration_id is null or tx.category<>'Reconciliation Adjustment' or tx.description<>'Historical transfer basis — not actual cash movement' or tx.amount>=0 or not exists(select 1 from public.historical_transfer_restorations h join public.transactions q on q.id=h.credit_principal_id where h.id=tx.historical_transfer_restoration_id and h.user_id=u and h.reversed_at is null and h.credit_account_id=a and h.credit_basis_id=tid and h.amount=-tx.amount and h.currency='SAR' and not h.credit_is_investment and q.id=any(peer_ids) and q.user_id=u and q."accountId"=a and q.historical_transfer_restoration_id=h.id and q.amount=h.amount) then raise exception 'Exact original noncash basis and source peer required';end if;
  elsif why='unsupported_issuer_occurrence' then
   if tx.reconciliation_adjustment_id is not null or tx.historical_transfer_restoration_id is not null or tx.historical_false_transfer_reclassification_id is not null then raise exception 'Unsupported old occurrence has independent linked audit';end if;
  else raise exception 'Unsupported legacy disposition';end if;
  perform public.recovered_card_export_assert_free(tid,'-',0,encode(sha256(convert_to('export-legacy:'||tid::text,'UTF8')),'hex'));ids:=array_append(ids,tid);
 end loop;
 select coalesce(array_agg(id order by id),'{}') into actual_ids from public.transactions where user_id=u and "accountId"=a and status='Approved';
 select coalesce(array_agg(x order by x),'{}') into expected_ids from unnest(ids||peer_ids) x;
 if actual_ids is distinct from expected_ids then raise exception 'Complete approved old card population differs; unknown prior records held';end if;
 return jsonb_build_object('account',to_jsonb(acc),'peer',peer,'math',calc,'unrelated_hash',encode(sha256(convert_to(public.recovered_card_unrelated_snapshot(u,a)::text,'UTF8')),'hex'),'shared_hash',encode(sha256(convert_to(public.recovered_card_shared_spend(u)::text,'UTF8')),'hex'));
end$$;
revoke all on function public.recovered_card_export_preimage(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_card_export_document_custody(p jsonb,issuer bytea,bank bytea,owner_docs bytea[]) returns boolean language plpgsql immutable set search_path='' as $$
declare h text;i int:=0;seen text[]:='{}';
begin
 if issuer is null or bank is null or encode(sha256(issuer),'hex') is distinct from p->>'issuer_sha256' or encode(sha256(bank),'hex') is distinct from p->>'bank_sha256' or cardinality(owner_docs) is distinct from jsonb_array_length(p->'owner_documents') then return false;end if;
 for h in select value from jsonb_array_elements_text(p->'owner_documents') loop i:=i+1;if h=any(seen) or owner_docs[i] is null or encode(sha256(owner_docs[i]),'hex') is distinct from h then return false;end if;seen:=array_append(seen,h);end loop;return true;
end$$;
revoke all on function public.recovered_card_export_document_custody(jsonb,bytea,bytea,bytea[]) from public,anon,authenticated,service_role;
create function public.retain_recovered_card_export(p_id uuid,p_owner uuid,p_plan jsonb,p_issuer bytea,p_bank bytea,p_owner_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();pre text;h text;
begin if actor is null or actor=p_owner or not public.recovered_card_export_document_custody(p_plan,p_issuer,p_bank,p_owner_docs) then raise exception 'Original issuer/bank and owner evidence bytes required';end if;
 pre:=encode(sha256(convert_to(public.recovered_card_export_preimage(p_owner,p_plan)::text,'UTF8')),'hex');h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,pre)::text,'UTF8')),'hex');
 insert into public.recovered_card_export_reviews(id,user_id,account_id,intake_actor,plan,preimage_hash,digest) values(p_id,p_owner,(p_plan->>'account_id')::uuid,actor,p_plan,pre,h);return h;
end$$;
revoke all on function public.retain_recovered_card_export(uuid,uuid,jsonb,bytea,bytea,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_card_export(uuid,uuid,jsonb,bytea,bytea,bytea[]) to finova_source_custodian;
create function public.confirm_recovered_card_export(p_id uuid,p_digest text,p_issuer bytea,p_bank bytea,p_owner_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_card_export_reviews%rowtype;actor uuid:=auth.uid();h text;
begin select * into r from public.recovered_card_export_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or not public.recovered_card_export_document_custody(r.plan,p_issuer,p_bank,p_owner_docs) then raise exception 'Independent identical original source confirmation required';end if;
 h:=encode(sha256(convert_to(public.recovered_card_export_preimage(r.user_id,r.plan)::text,'UTF8')),'hex');if h is distinct from r.preimage_hash or r.digest is distinct from encode(sha256(convert_to(jsonb_build_array(r.user_id,r.plan,h)::text,'UTF8')),'hex') then raise exception 'Source reviewed preimage changed';end if;
 insert into public.recovered_card_export_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_recovered_card_export(uuid,text,bytea,bytea,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_card_export(uuid,text,bytea,bytea,bytea[]) to finova_source_reviewer;
create function public.read_my_recovered_card_export_ledger(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_card_export_commits%rowtype;r public.recovered_card_export_reviews%rowtype;acc public.accounts%rowtype;math jsonb;peer jsonb;actual uuid[];expected uuid[];net numeric;outrows jsonb;stale boolean;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(role)='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only card export ledger required';end if;
 select * into c from public.recovered_card_export_commits where account_id=p_account and user_id=u;
 if not found then return jsonb_build_object('status','not_reviewed','account_id',p_account);end if;
 select * into r from public.recovered_card_export_reviews where id=c.review_id;math:=public.recovered_card_export_math(r.plan);
 begin peer:=public.recovered_card_export_peer_read(u,p_account,r.plan);exception when others then return jsonb_build_object('status','source_identity_stale','account_id',p_account);end;
 select * into acc from public.accounts where id=p_account and user_id=u;
 select coalesce(array_agg(id order by id),'{}'),coalesce(sum(amount),0) into actual,net from public.transactions where user_id=u and "accountId"=p_account and status='Approved' and id not in(select transaction_id from public.recovered_card_export_legacy where review_id=r.id and reason in('historical_non_cash_basis','prior_adjustment_observation'));
 select coalesce(array_agg(x order by x),'{}') into expected from (select transaction_id x from public.recovered_card_export_members where review_id=r.id union all select (z->>'card_transaction_id')::uuid from jsonb_array_elements(peer)z) q;
 stale:=actual is distinct from expected or net*100<>public.recovered_card_export_minor(math,'approved_ledger_net_minor') or acc.balance<>0 or acc.type<>'Credit' or acc.currency<>'SAR' or acc.platform_details->>'cardLast4' is distinct from r.plan->>'card_suffix'
 or exists(select 1 from public.account_shares where account_id=p_account) or not exists(select 1 from public.recovered_card_export_confirmations where review_id=r.id and digest=r.digest and reviewer_actor not in(r.intake_actor,u))
 or exists(select 1 from public.recovered_card_export_members m left join public.transactions t on t.id=m.transaction_id where m.review_id=r.id and to_jsonb(t) is distinct from m.applied_book)
 or exists(select 1 from public.recovered_card_export_legacy l left join public.transactions t on t.id=l.transaction_id where l.review_id=r.id and (to_jsonb(t) is distinct from l.rejected_book or (l.reason='historical_non_cash_basis' and not exists(select 1 from public.historical_transfer_restorations h where h.id=t.historical_transfer_restoration_id and h.credit_basis_id=t.id and h.reversed_at is null)) or (l.reason='prior_adjustment_observation' and not exists(select 1 from public.reconciliation_adjustments ra where ra.id=t.reconciliation_adjustment_id and to_jsonb(ra)=l.prior_adjustment))))
 or cardinality(expected)<>public.recovered_card_export_minor(math,'canonical_groups');
 select jsonb_agg(jsonb_build_object('source_ordinal',z->'ordinal','type',z->'kind','date',z->'underlying','posting_date',z->'posted','description',z->'merchant','amount_minor',z->'amount_minor','running_exposure_minor',-(z->>'running_minor')::bigint) order by (z->>'posted')::date,(z->>'ordinal')::int desc) into outrows from jsonb_array_elements(r.plan->'issuer_rows')z;
 return math||jsonb_build_object('status',case when stale then 'historical_source_ledger_current_mark_changed' else 'complete_source_card_economic_ledger' end,'account_id',p_account,'account_name',acc.name,'issuer_cutoff',r.plan->>'issuer_cutoff','issuer_start',r.plan->>'issuer_start','owner_cutoff',r.plan->>'owner_cutoff','current_balance_minor',acc.balance*100,'no_cash_plug',true,'peer_current_balances_changed',false,'excluded_observation_ids',(select coalesce(jsonb_agg(transaction_id order by transaction_id),'[]') from public.recovered_card_export_legacy where review_id=r.id and reason in('historical_non_cash_basis','prior_adjustment_observation')),'source_rows',outrows,'post_rows','[]'::jsonb,'post_payment_rows','[]'::jsonb);
end$$;
revoke all on function public.read_my_recovered_card_export_ledger(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_card_export_ledger(uuid) to authenticated;
-- Keep old monthly-cycle read route and existing consumer contract unchanged.
alter function public.read_my_recovered_card_issuer_ledger(uuid) rename to read_my_recovered_card_issuer_cycle_ledger;
alter function public.read_my_recovered_card_issuer_ledgers() rename to read_my_recovered_card_issuer_cycle_ledgers;
revoke all on function public.read_my_recovered_card_issuer_cycle_ledger(uuid),public.read_my_recovered_card_issuer_cycle_ledgers() from public,anon,authenticated,service_role;
create function public.read_my_recovered_card_issuer_ledger(p_account uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
begin if exists(select 1 from public.recovered_card_export_commits where account_id=p_account and user_id=auth.uid()) then return public.read_my_recovered_card_export_ledger(p_account);end if;return public.read_my_recovered_card_issuer_cycle_ledger(p_account);end$$;
create function public.read_my_recovered_card_issuer_ledgers() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;acc uuid;
begin result:=public.read_my_recovered_card_issuer_cycle_ledgers();for acc in select account_id from public.recovered_card_export_commits where user_id=auth.uid() loop result:=result||jsonb_build_array(public.read_my_recovered_card_export_ledger(acc)-'source_rows'-'post_rows'-'post_payment_rows');end loop;return result;end$$;
revoke all on function public.read_my_recovered_card_issuer_ledger(uuid),public.read_my_recovered_card_issuer_ledgers() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_card_issuer_ledger(uuid),public.read_my_recovered_card_issuer_ledgers() to authenticated;
create function public.apply_recovered_card_export(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare rv public.recovered_card_export_reviews%rowtype;u uuid:=auth.uid();p jsonb;a uuid;pre jsonb;g jsonb;l jsonb;r jsonb;tid uuid;applied jsonb;result jsonb;amt numeric;
begin
 select * into rv from public.recovered_card_export_reviews where id=p_id and user_id=u;
 if not found or rv.digest is distinct from p_digest or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(role)='admin') or not exists(select 1 from public.recovered_card_export_confirmations where review_id=p_id and digest=p_digest and reviewer_actor not in(u,rv.intake_actor)) then raise exception 'Independent owner-approved source export required';end if;
 p:=rv.plan;a:=rv.account_id;perform pg_advisory_xact_lock(hashtextextended('finova:complete-bank-economic:'||u::text,0));
 lock table public.accounts,public.transactions,public.reconciliation_adjustments,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.period_locks,public.recovered_complete_bank_economic_members,public.recovered_bank_scope_rows in share row exclusive mode;
 if exists(select 1 from public.recovered_card_export_commits where review_id=p_id) then return public.read_my_recovered_card_export_ledger(a)||jsonb_build_object('idempotent',true);end if;
 pre:=public.recovered_card_export_preimage(u,p);
 if rv.preimage_hash is distinct from encode(sha256(convert_to(pre::text,'UTF8')),'hex') then raise exception 'Reviewed export preimage changed';end if;
 -- Current card balance is already independently confirmed zero. No account or
 -- cash write is needed, and no opening or offset transaction is inserted.
 insert into public.recovered_card_export_commits(review_id,user_id,account_id,before_account,after_account,receipt) values(p_id,u,a,pre->'account',pre->'account',pre->'math');
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;if l->>'reason' in('historical_non_cash_basis','prior_adjustment_observation') then select to_jsonb(t) into applied from public.transactions t where id=tid and user_id=u and status='Approved';else update public.transactions set status='Rejected',rejection_reason='Superseded from approved economic ledger by complete independently reviewed issuer export; original retained.',updated_at=now() where id=tid and user_id=u and status='Approved' returning to_jsonb(transactions) into applied;end if;
  if not found then raise exception 'Original legacy disposition failed';end if;
  insert into public.recovered_card_export_legacy values(p_id,u,tid,l->>'reason',l->'prior_book',applied,case when l->'prior_adjustment'='null'::jsonb then null else l->'prior_adjustment' end);
 end loop;
 for g in select value from jsonb_array_elements(p->'groups') loop
  tid:=(g->>'transaction_id')::uuid;select value into r from jsonb_array_elements(p->'issuer_rows') where value->>'ordinal'=g->>'source_ordinal';amt:=(r->>'amount_minor')::numeric/100;
  if (g->>'existing')::boolean then
   update public.transactions set date=(r->>'underlying')::date,updated_at=now() where id=tid and user_id=u and date is distinct from (r->>'underlying')::date;
  else insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,status,note,created_at,updated_at) values(tid,u,a,(r->>'underlying')::date,g->>'description',amt,case when amt>0 then 'income' else 'expense' end,g->>'category','Approved','Independently reviewed issuer export physical source',now(),now());end if;
  select to_jsonb(t) into applied from public.transactions t where id=tid and user_id=u and status='Approved' and amount=amt and "accountId"=a and date=(r->>'underlying')::date;
  if not found then raise exception 'Issuer source economic readback failed';end if;
  perform public.recovered_card_export_assert_free(tid,p->>'issuer_sha256',(r->>'ordinal')::int,r->>'source_hash');
  insert into public.recovered_card_export_members values(p_id,u,p->>'issuer_sha256',(r->>'ordinal')::int,r->>'source_hash',tid,r,case when g->'prior_book'='null'::jsonb then null else g->'prior_book' end,applied);
 end loop;
 if pre->>'unrelated_hash' is distinct from encode(sha256(convert_to(public.recovered_card_unrelated_snapshot(u,a)::text,'UTF8')),'hex') or pre->>'shared_hash' is distinct from encode(sha256(convert_to(public.recovered_card_shared_spend(u)::text,'UTF8')),'hex') then raise exception 'Unrelated cash/wealth/peer row or shared budget changed';end if;
 result:=public.read_my_recovered_card_export_ledger(a);if result->>'status'<>'complete_source_card_economic_ledger' then raise exception 'Applied complete issuer export readback failed';end if;return result;
end$$;
revoke all on function public.apply_recovered_card_export(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_card_export(uuid,text) to authenticated;
create function public.guard_card_export_member_raw() returns trigger language plpgsql security definer set search_path='' as $$
begin if exists(select 1 from public.recovered_card_export_members where transaction_id=old.id) or exists(select 1 from public.recovered_card_export_legacy where transaction_id=old.id) then raise exception 'Reviewed card export requires an independently audited successor';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger guard_card_export_member_raw before update or delete on public.transactions for each row execute function public.guard_card_export_member_raw();
create function public.guard_card_export_cross_claim() returns trigger language plpgsql security definer set search_path='' as $$
declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;h text:=j->>'source_hash';
begin if exists(select 1 from public.recovered_card_export_members where transaction_id=tid or source_hash=h or (document_sha256=j->>'document_sha256' and source_ordinal::text=j->>'source_ordinal')) or exists(select 1 from public.recovered_card_export_legacy where transaction_id=tid) then raise exception 'Reviewed card export duplicate economic source claim';end if;return new;end$$;
do $$declare t text;begin foreach t in array array['recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','recovered_rajhi_card_peer_members','third_party_reimbursement_claims'] loop
 if to_regclass('public.'||t) is not null then execute format('create trigger guard_card_export_cross_claim before insert on public.%I for each row execute function public.guard_card_export_cross_claim()',t);end if;
end loop;end$$;
revoke all on function public.guard_card_export_member_raw(),public.guard_card_export_cross_claim() from public,anon,authenticated,service_role;
commit;
