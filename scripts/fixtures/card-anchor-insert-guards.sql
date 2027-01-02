-- Synthetic test fixture: exact generic transaction INSERT guards from reviewed production schema.
-- No production user, account, statement, or financial rows; never a migration.
CREATE OR REPLACE FUNCTION public.guard_false_historical_transfer_leg()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare a public.historical_false_transfer_reclassifications%rowtype; base jsonb; is_invest boolean:=tg_table_name='investment_transactions';
begin
 if tg_op='DELETE' then
   if old.historical_false_transfer_reclassification_id is not null then raise exception 'Reverse the audited false transfer, not its row.';end if;return old;
 end if;
 if tg_op='UPDATE' and old.historical_false_transfer_reclassification_id is not null then
   select * into a from public.historical_false_transfer_reclassifications where id=old.historical_false_transfer_reclassification_id;
   if not found or a.reversed_at is null or new.historical_false_transfer_reclassification_id is not null then raise exception 'Reverse the audited false transfer, not its row.';end if;
   base:=case when is_invest then a.investment_snapshot else a.bank_snapshot end;
   if (to_jsonb(new)-'updated_at')<>(base-'updated_at') then raise exception 'Original row restoration differs from audit.';end if;
   return new;
 end if;
 if new.historical_false_transfer_reclassification_id is null then return new;end if;
 if tg_op<>'UPDATE' then raise exception 'Reclassification must retain the original row.';end if;
 select * into a from public.historical_false_transfer_reclassifications where id=new.historical_false_transfer_reclassification_id;
 if not found or a.reversed_at is not null or new.user_id<>a.user_id or new.id<>old.id then raise exception 'Invalid reclassification audit.';end if;
 base:=case when is_invest then a.investment_snapshot else a.bank_snapshot end;
 if to_jsonb(old)<>base then raise exception 'Original row changed before reclassification.';end if;
 if is_invest then
   if new.id<>a.investment_row_id or new.type<>'withdrawal' or new.symbol<>'CASH' or new.total<>a.amount
     or new.account_id<>a.investment_account_id or new.portfolio_id<>a.portfolio_id or new.currency<>a.currency
     or new.date<>a.original_date::text or new.linked_cash_account_id is not null
     or new.note is distinct from 'reconciliation:historical_transfer_basis: verified historical cash correction, not a withdrawal'
     then raise exception 'Investment basis differs from audit.';end if;
 else
   if new.id<>a.bank_row_id or new.type<>'income' or new.status<>'Approved' or new.amount<>a.amount
     or new."accountId"<>a.bank_account_id or new.date<>a.bank_basis_date or new.category<>'Reconciliation Adjustment'
     or new."transferGroupId" is not null or new."transferRole" is not null or new.transfer_group_id is not null or new.transfer_role is not null
     or coalesce(new."budgetCategory",new.budget_category,'')<>''
     or new.note is distinct from 'reconciliation:historical_transfer_basis: no external receipt; balance basis only'
     then raise exception 'Bank basis differs from audit.';end if;
 end if;
 return new;
end;$function$;
CREATE OR REPLACE FUNCTION public.finova_guard_closed_ledger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r jsonb;u uuid;dt date;
begin
 for r in select value from jsonb_array_elements(case tg_op when 'INSERT' then jsonb_build_array(to_jsonb(new)) when 'DELETE' then jsonb_build_array(to_jsonb(old)) else jsonb_build_array(to_jsonb(old),to_jsonb(new)) end) loop
  u:=(r->>'user_id')::uuid;dt:=(r->>'date')::date;
  if u is not null and dt is not null and exists(select 1 from public.finova_fiscal_closes x where x.user_id=u and x.state='closed' and dt between x.starts_on and x.ends_on) then raise exception 'Fiscal period closed; formally reopen before correction';end if;
 end loop;
 if tg_op='DELETE' then return old;end if;return new;
end$function$;
CREATE OR REPLACE FUNCTION public.guard_archived_own_account_transfer()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if lower(trim(coalesce(new.category,'')))<>'archived own-account transfer' then return new;end if;
 if tg_op<>'INSERT' or not exists(select 1 from public.recovered_bank_scope_commits c join public.recovered_bank_scope_reviews v on v.id=c.review_id cross join lateral jsonb_array_elements(v.plan->'rows')x where c.user_id=new.user_id and c.account_id=new."accountId" and c.mode='confirmed_archived_own_transfer' and (x->>'transaction_id')::uuid=new.id and (x->>'amount')::numeric=new.amount and (x->>'date')::date=new.date and x->>'description'=new.description and new.status='Approved' and new.type=case when new.amount>0 then 'income' else 'expense' end and new."transferGroupId" is null and new.transfer_group_id is null) then raise exception 'Archived own-account transfer requires independently reviewed source';end if;return new;
end$function$;
CREATE OR REPLACE FUNCTION public.guard_exception_economic_transaction()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$declare m public.exception_economic_members%rowtype;begin
 if tg_op='INSERT' then if public.exception_economic_reserved(new.category) then raise exception 'Use independently verified exceptional recognition';end if;return new;end if;
 select * into m from public.exception_economic_members where transaction_id=old.id;
 if found then
  if tg_op='DELETE' then raise exception 'Immutable exceptional recognition history';end if;
  if exists(select 1 from public.exception_economic_reversals where review_id=m.review_id) then if to_jsonb(old)-'updated_at'=m.expected_book and to_jsonb(new)-'updated_at'=m.before_book then return new;end if;if not public.exception_economic_reserved(old.category) and not public.exception_economic_reserved(new.category) then return new;end if;end if;
  if not exists(select 1 from public.exception_economic_reversals where review_id=m.review_id) and to_jsonb(old)-'updated_at'=m.before_book and to_jsonb(new)-'updated_at'=m.expected_book then return new;end if;
  raise exception 'Reverse independently verified exceptional recognition first';
 end if;
 if tg_op='DELETE' then return old;end if;if public.exception_economic_reserved(new.category) or public.exception_economic_reserved(old.category) then raise exception 'Use independently reviewed exceptional recognition';end if;return new;
end$function$;
CREATE OR REPLACE FUNCTION public.guard_native_bank_payroll_history()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$begin
 if tg_op in('UPDATE','DELETE') and (exists(select 1 from public.recovered_native_bank_payroll_components where transaction_id=old.id) or exists(select 1 from public.recovered_native_bank_payroll_legacy where transaction_id=old.id)) then raise exception 'Reviewed native payroll history requires independent correction';end if;
 if tg_op='INSERT' and new.type='income' and new.category='Salary' and coalesce(new."recurringId",new.recurring_id) is not null and exists(select 1 from public.recovered_native_bank_payroll_commits k join public.recovered_native_bank_statement_commits c on c.review_id=k.source_review_id where k.user_id=new.user_id and k.account_id=new."accountId" and new.date between c.from_date and c.owner_through) then raise exception 'Historical payroll source already reviewed; recurring replay denied';end if;
 if tg_op='DELETE' then return old;else return new;end if;
end$function$;
CREATE OR REPLACE FUNCTION public.guard_original_refund_book()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$declare m public.original_refund_commits%rowtype;begin
 if tg_op='INSERT' then if public.original_refund_category(new.category) then raise exception 'Use independently verified original-purchase refund';end if;return new;end if;
 if exists(select 1 from public.original_refund_commits c where purchase_id=old.id and not exists(select 1 from public.original_refund_reversals r where r.id=c.id)) then raise exception 'Reverse verified refund attributions before changing original purchase';end if;
 select * into m from public.original_refund_commits where receipt_id=old.id;
 if found then if tg_op='DELETE' then raise exception 'Immutable refund source history';end if;
  if exists(select 1 from public.original_refund_reversals where id=m.id) then if to_jsonb(old)-'updated_at'=m.receipt_after and to_jsonb(new)-'updated_at'=m.receipt_before then return new;end if;if not public.original_refund_category(old.category) and not public.original_refund_category(new.category) then return new;end if;else if to_jsonb(old)-'updated_at'=m.receipt_before and to_jsonb(new)-'updated_at'=m.receipt_after then return new;end if;end if;raise exception 'Reverse verified refund before changing source';end if;
 if tg_op='DELETE' then return old;end if;if public.original_refund_category(new.category) or public.original_refund_category(old.category) then raise exception 'Use independently verified refund';end if;return new;
end$function$;
CREATE OR REPLACE FUNCTION public.guard_owner_unmatched_bill_reimbursement()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if lower(trim(coalesce(new.category,'')))<>'reimbursement (original bill unmatched)' then return new;end if;
 if tg_op='INSERT' then raise exception 'Unmatched bill reimbursement requires independently reviewed existing source';end if;
 if not exists(select 1 from public.recovered_bank_scope_commits c join public.recovered_bank_scope_reviews r on r.id=c.review_id where c.user_id=new.user_id and c.mode='existing_owner_confirmed_account_supersession' and (r.plan->'rows'->0->>'transaction_id')::uuid=new.id and r.snapshot->'bank' @> jsonb_build_array(to_jsonb(old)) and (to_jsonb(new)-array['category','updated_at'])=(to_jsonb(old)-array['category','updated_at'])) then raise exception 'Unmatched bill reimbursement requires independently reviewed existing source';end if;
 return new;
end$function$;
CREATE OR REPLACE FUNCTION public.guard_retirement_provider_transaction()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$declare m public.retirement_provider_recognitions%rowtype;begin
 if tg_op='INSERT' then if public.retirement_provider_neutral(new.category) then raise exception 'Use independently reviewed retirement source';end if;return new;end if;
 select * into m from public.retirement_provider_recognitions where transaction_id=old.id;
 if found then if tg_op='DELETE' then raise exception 'Immutable retirement recognition history';end if;if exists(select 1 from public.retirement_provider_recognition_reversals where event_id=m.event_id) then if to_jsonb(old)-'updated_at'=m.after_book and to_jsonb(new)-'updated_at'=m.before_book then return new;end if;if not public.retirement_provider_neutral(old.category) and not public.retirement_provider_neutral(new.category) then return new;end if;else if to_jsonb(old)-'updated_at'=m.before_book and to_jsonb(new)-'updated_at'=m.after_book then return new;end if;end if;raise exception 'Reverse verified retirement source recognition first';end if;
 if tg_op='DELETE' then return old;end if;if public.retirement_provider_neutral(old.category) or public.retirement_provider_neutral(new.category) then raise exception 'Use independently reviewed retirement source';end if;return new;
end$function$;
CREATE OR REPLACE FUNCTION public.guard_reviewed_source_wallet_cache()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare oldj jsonb;newj jsonb;old_account text;new_account text;
begin
 if TG_OP<>'INSERT' then oldj:=to_jsonb(OLD);end if;
 if TG_OP<>'DELETE' then newj:=to_jsonb(NEW);end if;
 if TG_TABLE_NAME='accounts' then old_account:=oldj->>'id';new_account:=newj->>'id';
 elsif TG_TABLE_NAME='transactions' then old_account:=oldj->>'accountId';new_account:=newj->>'accountId';
 elsif TG_TABLE_NAME='investment_transactions' then old_account:=oldj->>'account_id';new_account:=newj->>'account_id';
 else old_account:=oldj->>'investment_account_id';new_account:=newj->>'investment_account_id';end if;
 if exists(select 1 from public.source_wallet_cache_applied j join public.source_native_recovery_reports r on r.id=j.report_id and r.user_id=j.user_id where r.account_id::text in(old_account,new_account)) then raise exception 'Source-native wallet authority requires independently reviewed continuation';end if;
 if TG_OP='DELETE' then return OLD;else return NEW;end if;
end$function$;
CREATE OR REPLACE FUNCTION public.guard_unverified_recurring_expense_post()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$declare rid uuid:=coalesce(new."recurringId",new.recurring_id);begin if rid is not null and new.type='expense' and exists(select 1 from public.recurring_transactions r where r.id=rid and r.user_id=new.user_id and r.type='expense' and lower(trim(r.category))<>'transfer') then raise exception 'Recurring expense is expected only; record an actual posting once and link the bill receipt';end if;return new;end$function$;
CREATE OR REPLACE FUNCTION public.guard_historical_transfer_legs()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare j public.historical_transfer_restorations%rowtype;
  leg_account uuid; expected_signed numeric; expected_date date; expected_investment boolean; is_principal boolean;
  is_debit boolean; expected_other uuid; is_investment boolean:=tg_table_name='investment_transactions';
begin
  if tg_op='UPDATE' and old.historical_transfer_restoration_id is not null then
    select * into j from public.historical_transfer_restorations where id=old.historical_transfer_restoration_id;
    if found and not is_investment and j.existing_debit_snapshot is not null and j.reversed_at is not null
      and old.id=j.debit_principal_id and new.historical_transfer_restoration_id is null
      and (to_jsonb(new)-'updated_at')=(j.existing_debit_snapshot-'updated_at') then return new; end if;
    raise exception 'Reverse the complete historical transfer instead of editing a leg.';
  end if;
  if tg_op='DELETE' then
    if old.historical_transfer_restoration_id is null then return old; end if;
    select * into j from public.historical_transfer_restorations where id=old.historical_transfer_restoration_id;
    if not found or j.reversed_at is null then raise exception 'Reverse the complete historical transfer instead of deleting a leg.'; end if;
    if not is_investment and j.existing_debit_snapshot is not null and old.id=j.debit_principal_id
      then raise exception 'The original bank debit must be restored, never deleted.'; end if;
    return old;
  end if;
  if new.historical_transfer_restoration_id is null then return new; end if;
  select * into j from public.historical_transfer_restorations where id=new.historical_transfer_restoration_id;
  if not found or j.reversed_at is not null or new.user_id is distinct from j.user_id then raise exception 'Historical transfer audit is not valid.'; end if;
  if tg_op='UPDATE' and (is_investment or j.existing_debit_snapshot is null or old.id<>j.debit_principal_id
    or new.id<>old.id or to_jsonb(old)<>j.existing_debit_snapshot)
    then raise exception 'Cannot attach restoration to an unverified existing row.'; end if;
  if tg_op='INSERT' and j.existing_debit_snapshot is not null and new.id in(j.debit_principal_id,j.debit_basis_id)
    then raise exception 'A repaired bank debit cannot be inserted twice.'; end if;
  if new.id=j.debit_principal_id or new.id=j.debit_basis_id then
    is_debit:=true; leg_account:=j.debit_account_id; expected_other:=j.credit_account_id; expected_investment:=j.debit_is_investment;
    is_principal:=new.id=j.debit_principal_id; expected_signed:=case when is_principal then -j.amount else j.amount end;
    expected_date:=case when is_principal then j.debit_date else j.anchor_date end;
  elsif new.id=j.credit_principal_id or new.id=j.credit_basis_id then
    is_debit:=false; leg_account:=j.credit_account_id; expected_other:=j.debit_account_id; expected_investment:=j.credit_is_investment;
    is_principal:=new.id=j.credit_principal_id; expected_signed:=case when is_principal then j.amount else -j.amount end;
    expected_date:=case when is_principal then j.credit_date else j.anchor_date end;
  else raise exception 'Unexpected historical transfer leg.'; end if;
  if is_investment<>expected_investment or new.date::date is distinct from expected_date then raise exception 'Historical transfer leg differs from audit.'; end if;
  if is_investment then
    if new.account_id is distinct from leg_account or new.portfolio_id is distinct from j.investment_portfolio_id or new.currency is distinct from j.currency
      or new.symbol<>'CASH' or new.total<>abs(expected_signed) or new.quantity<>0 or new.price<>0
      or new.type is distinct from (case when expected_signed<0 then 'withdrawal' else 'deposit' end)
      or (is_principal and new.linked_cash_account_id is distinct from expected_other)
      or (not is_principal and (new.linked_cash_account_id is not null or coalesce(new.note,'') not like 'reconciliation:historical_transfer_basis:%'))
    then raise exception 'Investment transfer leg differs from audit.'; end if;
  else
    if new."accountId" is distinct from leg_account or new.amount is distinct from expected_signed or new.status is distinct from 'Approved'
      or new.type is distinct from (case when expected_signed<0 then 'expense' else 'income' end)
      or (is_principal and (new.category is distinct from 'Transfer' or new."transferGroupId" is distinct from j.id
        or new."transferRole" is distinct from (case when is_debit then 'principal_out' else 'principal_in' end)))
      or (not is_principal and (new.category is distinct from 'Reconciliation Adjustment' or new."transferGroupId" is not null or new."transferRole" is not null
        or coalesce(new.note,'') not like 'reconciliation:historical_transfer_basis:%'))
    then raise exception 'Cash transfer leg differs from audit.'; end if;
  end if;
  return new;
end;
$function$;
CREATE OR REPLACE FUNCTION public.assert_historical_transfer_legs()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare k uuid; j public.historical_transfer_restorations%rowtype; n integer;
begin
  if tg_table_name='historical_transfer_restorations' then k:=new.id;
  elsif tg_op='DELETE' then k:=old.historical_transfer_restoration_id;
  else k:=new.historical_transfer_restoration_id; end if;
  if k is null then return null; end if;
  select * into j from public.historical_transfer_restorations where id=k;
  if not found then raise exception 'Historical transfer audit is missing.'; end if;
  select (select count(*) from public.transactions where historical_transfer_restoration_id=k and user_id=j.user_id)
    +(select count(*) from public.investment_transactions where historical_transfer_restoration_id=k and user_id=j.user_id) into n;
  if (j.reversed_at is null and n<>(case when j.existing_debit_snapshot is null then 4 else 3 end)) or (j.reversed_at is not null and n<>0) then raise exception 'Historical transfer group is incomplete.'; end if;
  return null;
end;
$function$;
CREATE OR REPLACE FUNCTION finova_security.guard_legacy_payroll_history()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if tg_op in('UPDATE','DELETE') and exists(select 1 from public.finova_legacy_payroll_members m where m.transaction_id=old.id) then raise exception 'Reviewed legacy payroll history requires independently reviewed successor';end if;
 if tg_op<>'DELETE' and new.status='Approved' and new.type='income' and exists(select 1 from public.finova_legacy_payroll_members m join public.finova_legacy_payroll_reviews r on r.id=m.review_id where r.user_id=new.user_id and r.account_id=new."accountId" and m.transaction_id<>new.id and (m.before_row->>'date')::date=new.date and (m.before_row->>'amount')::numeric=new.amount and (lower(trim(m.before_row->>'description'))=lower(trim(new.description)) or (coalesce(new."recurringId",new.recurring_id) is not null and coalesce(m.before_row->>'recurringId',m.before_row->>'recurring_id')=coalesce(new."recurringId",new.recurring_id)::text))) then raise exception 'Previously reviewed payroll instance; replay denied';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$function$;
CREATE OR REPLACE FUNCTION public.guard_third_party_reimbursement_transaction()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare j public.third_party_reimbursement_claims%rowtype; desired jsonb;
begin
 if tg_op='INSERT' then if lower(trim(coalesce(new.category,''))) in ('third-party outlay','third-party reimbursement') then raise exception 'Use verified reimbursement claim.';end if;return new;end if;
 select * into j from public.third_party_reimbursement_claims where transaction_id=old.id and reversed_at is null;
 if found then
   if tg_op='DELETE' then raise exception 'Reverse reimbursement claim first.';end if;
   desired:=j.before_snapshot || jsonb_build_object('category',public.third_party_confirmed_category(j.kind),'budgetCategory',null,'budget_category',null,'category_id',null,'subcategory',null);
   if (to_jsonb(old)-'updated_at')=(j.before_snapshot-'updated_at') and (to_jsonb(new)-'updated_at')=(desired-'updated_at') then return new;end if;
   raise exception 'Reverse reimbursement claim before editing its booked transaction.';
 end if;
 if lower(trim(coalesce(old.category,''))) in ('third-party outlay','third-party reimbursement') then
   if tg_op='DELETE' then raise exception 'Reverse reimbursement claim first.';end if;
   select * into j from public.third_party_reimbursement_claims where transaction_id=old.id and reversed_at is not null order by reversed_at desc limit 1;
   if found and (to_jsonb(new)-'updated_at')=(j.before_snapshot-'updated_at') then return new;end if;
   raise exception 'Invalid reimbursement reversal.';
 end if;
 if tg_op='DELETE' then return old;end if;
 if lower(trim(coalesce(new.category,''))) in ('third-party outlay','third-party reimbursement') then raise exception 'Use verified reimbursement claim.';end if;
 return new;
end $function$;
CREATE OR REPLACE FUNCTION public.sync_budget_shared_transactions()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  tx_json jsonb;
  budget_category_name text;
  tx_amount numeric;
  tx_date date;
  tx_desc text;
  effective_type text;
  effective_status text;
  share_rec record;
begin
  tx_json := to_jsonb(NEW);

  budget_category_name := coalesce(
    tx_json->>'budgetCategory',
    tx_json->>'budget_category'
  );

  if budget_category_name is null or trim(budget_category_name) = '' then
    return NEW;
  end if;

  effective_type := coalesce(NEW.type, tx_json->>'type');
  if effective_type is distinct from 'expense' then
    return NEW;
  end if;

  effective_status := coalesce(NEW.status, tx_json->>'status', 'Approved');
  tx_amount := abs(coalesce(NEW.amount, (tx_json->>'amount')::numeric, 0));
  tx_date := coalesce(NEW.date::date, (tx_json->>'date')::date);
  tx_desc := coalesce(NEW.description, tx_json->>'description', '');

  -- If transaction is Approved: insert/update shared rows for each matching share
  if effective_status = 'Approved' then
    for share_rec in
      select *
      from public.budget_shares bs
      where bs.shared_with_user_id = NEW.user_id
        and (
          bs.category is null
          or lower(bs.category) = 'all'
          or lower(coalesce(budget_category_name, '')) = lower(bs.category)
        )
    loop
      insert into public.budget_shared_transactions (
        owner_user_id,
        contributor_user_id,
        contributor_email,
        source_transaction_id,
        budget_category,
        amount,
        transaction_date,
        description,
        status
      )
      values (
        share_rec.owner_user_id,
        NEW.user_id,
        null,
        NEW.id,
        budget_category_name,
        tx_amount,
        tx_date,
        tx_desc,
        'Approved'
      )
      on conflict (owner_user_id, contributor_user_id, source_transaction_id)
      do update set
        budget_category   = excluded.budget_category,
        amount            = excluded.amount,
        transaction_date  = excluded.transaction_date,
        description       = excluded.description,
        status            = excluded.status;
    end loop;

  elsif effective_status in ('Rejected','Pending') then
    -- Keep shared view status aligned when transaction is rejected or pending again
    update public.budget_shared_transactions
    set status = effective_status
    where source_transaction_id = NEW.id;
  end if;

  return NEW;
end;
$function$;
create trigger false_transfer_cash_guard before insert or update or delete on public.transactions for each row execute function public.guard_false_historical_transfer_leg();
create trigger finova_fiscal_guard before insert or update or delete on public.transactions for each row execute function public.finova_guard_closed_ledger();
create trigger guard_archived_own_account_transfer before insert or update on public.transactions for each row execute function public.guard_archived_own_account_transfer();
create trigger guard_exception_economic_transaction before insert or update or delete on public.transactions for each row execute function public.guard_exception_economic_transaction();
create trigger guard_native_bank_payroll_history before insert or update or delete on public.transactions for each row execute function public.guard_native_bank_payroll_history();
create trigger guard_original_refund_book before insert or update or delete on public.transactions for each row execute function public.guard_original_refund_book();
create trigger guard_owner_unmatched_bill_reimbursement before insert or update on public.transactions for each row execute function public.guard_owner_unmatched_bill_reimbursement();
create trigger guard_retirement_provider_transaction before insert or update or delete on public.transactions for each row execute function public.guard_retirement_provider_transaction();
create trigger guard_reviewed_source_wallet_cache before insert or update or delete on public.transactions for each row execute function public.guard_reviewed_source_wallet_cache();
create trigger guard_unverified_recurring_expense_post before insert on public.transactions for each row execute function public.guard_unverified_recurring_expense_post();
create trigger historical_transfer_cash_guard before insert or update or delete on public.transactions for each row execute function public.guard_historical_transfer_legs();
create constraint trigger historical_transfer_cash_integrity after insert or delete on public.transactions deferrable initially deferred for each row execute function public.assert_historical_transfer_legs();
create trigger legacy_payroll_history_guard before insert or update or delete on public.transactions for each row execute function finova_security.guard_legacy_payroll_history();
create trigger third_party_reimbursement_transaction_guard before insert or update or delete on public.transactions for each row execute function public.guard_third_party_reimbursement_transaction();
create trigger trg_sync_budget_shared_transactions after insert or update on public.transactions for each row execute function public.sync_budget_shared_transactions();
