-- Owner-scoped atomic cashback posting; only Card Cashback SAR wallets.
-- Existing providers and historic data are untouched. No inferred credits or expiry.
begin;

create function public.verified_cashback_result(
 p_uid uuid,p_wallet uuid,p_reward uuid,p_financial uuid,p_destination uuid,p_already boolean,p_delta numeric,p_linked boolean
) returns jsonb language sql security invoker set search_path='' as $$
 select jsonb_build_object(
  'ok',true,'already_posted',p_already,'reward_id',p_reward,'financial_id',p_financial,'financial_delta',p_delta,
  'linked_existing',p_linked,'wallet_balance',w.current_balance,'wallet_data',to_jsonb(w),
  'reward_data',(select to_jsonb(r) from public.rewards_transactions r where r.id=p_reward and r.user_id=p_uid),
  'lots_data',(select coalesce(jsonb_agg(to_jsonb(l)),'[]'::jsonb) from public.rewards_lots l where l.account_id=p_wallet and l.user_id=p_uid),
  'link_data',(select coalesce(jsonb_agg(to_jsonb(l)),'[]'::jsonb) from public.rewards_tx_links l where l.reward_tx_id=p_reward and l.user_id=p_uid),
  'financial_data',(select to_jsonb(t) from public.transactions t where t.id=p_financial and t.user_id=p_uid),
  'destination_data',(select to_jsonb(a) from public.accounts a where a.id=p_destination and a.user_id=p_uid),
  'liability_data',(select coalesce(jsonb_agg(to_jsonb(l)),'[]'::jsonb) from public.liabilities l where l.account_id=p_destination and l.user_id=p_uid and l.type='Credit Card' and coalesce(l.status,'Active')='Active')
 ) from public.rewards_accounts w where w.id=p_wallet and w.user_id=p_uid;
$$;
revoke all on function public.verified_cashback_result(uuid,uuid,uuid,uuid,uuid,boolean,numeric,boolean) from public,anon,authenticated,service_role;

create function public.post_verified_cashback_notice(
  p_wallet_id uuid, p_kind text, p_source_reference text, p_effective_date date,
  p_amount numeric, p_expires_on date default null, p_destination_kind text default null,
  p_destination_id uuid default null, p_confirmed boolean default false,
  p_expected_destination_balance numeric default null
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  uid uuid:=auth.uid(); w public.rewards_accounts%rowtype; prior public.rewards_transactions%rowtype;
  dest public.accounts%rowtype; liab public.liabilities%rowtype; leg public.transactions%rowtype;
  r public.rewards_lots%rowtype; prior_link public.rewards_tx_links%rowtype;
  key text; memo text; cat text; reward_id uuid; leg_id uuid; lot_sum numeric; history_sum numeric;
  next_wallet numeric; next_destination numeric; remaining numeric; take_qty numeric; n integer;
  linked_existing boolean:=false;
begin
  if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
    then raise exception 'Approved Admin required.'; end if;
  if p_confirmed is distinct from true then raise exception 'Confirm the original bank posting.'; end if;
  if p_kind is null or p_kind not in ('earn','redeem') or p_source_reference is null
    or length(p_source_reference)>200 or p_source_reference !~ '^[A-Za-z0-9_-][A-Za-z0-9_.:-]*$'
    or p_effective_date is null or p_effective_date>(timezone('Asia/Riyadh',now()))::date
    or p_amount is null or p_amount='NaN'::numeric or p_amount<=0 or p_amount>100000000 or p_amount<>round(p_amount,2)
    then raise exception 'Invalid verified cashback reference, posting date, or amount.'; end if;
  if (p_kind='earn' and (p_destination_id is not null or p_destination_kind is not null
      or (p_expires_on is not null and p_expires_on<p_effective_date)))
    or (p_kind='redeem' and (p_expires_on is not null or p_destination_id is null
      or p_destination_kind is null or p_destination_kind not in ('statement_credit','cash_deposit')))
    then raise exception 'Invalid cashback event destination or expiry.'; end if;
  select * into w from public.rewards_accounts where id=p_wallet_id and user_id=uid for update;
  if not found or w.archived or w.reward_type<>'cash' or w.fiat_currency<>'SAR'
    or w.points_per_fiat_unit<>1 or w.template_key is distinct from 'card_cashback'
    then raise exception 'Verified SAR cashback wallet not found.'; end if;
  if w.linked_account_id is not null and exists(select 1 from public.rewards_accounts a
      where a.user_id=uid and a.id<>w.id and a.template_key='card_cashback' and not a.archived
        and a.linked_account_id=w.linked_account_id)
    then raise exception 'Multiple cashback wallets linked to this card; reconcile first.'; end if;
  key:='cashback/v1|'||w.id::text||'|'||p_kind||'|'||p_source_reference;
  memo:='redemption_group:'||key;
  if exists(select 1 from public.rewards_transactions where user_id=uid and
    idempotency_key in ('cashback/v1|'||w.id::text||'|'||(case when p_kind='earn' then 'redeem' else 'earn' end)||'|'||p_source_reference, 'cashback/v1|'||w.id::text||'|expire|'||p_source_reference,'cashback/v1|'||w.id::text||'|clawback|'||p_source_reference))
    then raise exception 'Conflicting cashback source event type.'; end if;

  -- The linked card (if configured) must belong to this owner and use SAR.
  if w.linked_account_id is null or not exists(select 1 from public.accounts
    where id::text=w.linked_account_id and user_id=uid and type='Credit' and currency='SAR')
    then raise exception 'Link the verified owner SAR cashback card first.'; end if;
  if p_kind='redeem' then
    select * into dest from public.accounts where id=p_destination_id and user_id=uid for update;
    if not found or dest.currency is distinct from 'SAR'
      or (p_destination_kind='statement_credit' and (dest.type<>'Credit' or w.linked_account_id is distinct from dest.id::text))
      or (p_destination_kind='cash_deposit' and dest.type not in ('Checking','Savings'))
      then raise exception 'Verified redemption destination not found or does not match linked card.'; end if;
    cat:=case when p_destination_kind='statement_credit' then 'Rewards Statement Credit' else 'Rewards Cash Deposit' end;
  end if;

  -- Fail closed on incomplete or legacy inconsistent histories; a balance cannot prove earned events.
  if w.current_balance is null or w.current_balance<0 or w.current_balance<>round(w.current_balance,2)
    or exists(select 1 from public.rewards_transactions t where t.account_id=w.id
      and (t.user_id<>uid or t.status='incomplete' or t.amount='NaN'::numeric or t.amount<>round(t.amount,2)
         or (t.transaction_type<>'adjust' and t.amount<0)))
    or exists(select 1 from public.rewards_lots l where l.account_id=w.id
      and (l.user_id<>uid or l.quantity_remaining<0 or l.quantity_remaining<>round(l.quantity_remaining,2)))
    then raise exception 'Cashback wallet history requires reconciliation.'; end if;
  select coalesce(sum(case when transaction_type in ('redeem','expire','transfer_out') then -amount else amount end),0)
    into history_sum from public.rewards_transactions where user_id=uid and account_id=w.id;
  select coalesce(sum(quantity_remaining),0) into lot_sum from public.rewards_lots where user_id=uid and account_id=w.id;
  if history_sum<>w.current_balance or lot_sum<>w.current_balance
    then raise exception 'Cashback wallet history or lots do not match its balance.'; end if;

  select * into prior from public.rewards_transactions where user_id=uid and idempotency_key=key;
  if found then
    if prior.account_id<>w.id or prior.status<>'posted' or prior.transaction_type<>p_kind
      or prior.amount is distinct from p_amount or prior.fiat_equivalent is distinct from p_amount or prior.effective_date is distinct from p_effective_date
      or prior.expires_on is distinct from p_expires_on
      then raise exception 'Conflicting or incomplete cashback source reference.'; end if;
    if p_kind='earn' then
      if not exists(select 1 from public.rewards_lots where user_id=uid and account_id=w.id and earn_tx_id=prior.id)
        or exists(select 1 from public.rewards_tx_links where reward_tx_id=prior.id and (financial_tx_id is not null or investment_tx_id is not null))
        then raise exception 'Cashback earn audit incomplete.'; end if;
    else
      select count(*) into n from public.rewards_tx_links where reward_tx_id=prior.id;
      if n<>1 then raise exception 'Cashback redemption audit incomplete.'; end if;
      select * into prior_link from public.rewards_tx_links where user_id=uid and reward_tx_id=prior.id;
      if not found or prior_link.link_kind<>p_destination_kind or prior_link.investment_tx_id is not null
        then raise exception 'Cashback redemption destination conflict.'; end if;
      select * into leg from public.transactions where user_id=uid and id::text=prior_link.financial_tx_id;
      if not found or leg."accountId" is distinct from dest.id or leg.amount is distinct from p_amount or leg.date::date is distinct from p_effective_date
        or leg.type is distinct from 'income' or leg.category is distinct from cat or leg.note is distinct from memo or leg.status is distinct from 'Approved'
        then raise exception 'Cashback redemption financial leg not verified.'; end if;
      leg_id:=leg.id;
    end if;
    return public.verified_cashback_result(uid,w.id,prior.id,leg_id,p_destination_id,true,0,false);
  end if;

  if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(p_effective_date,'YYYY-MM'))
    then raise exception 'Cashback posting period locked.'; end if;
  next_wallet:=w.current_balance+case when p_kind='earn' then p_amount else -p_amount end;
  if next_wallet<0 then raise exception 'Insufficient cashback wallet balance.'; end if;
  if p_kind='redeem' then
    if dest.type='Credit' then
      select count(*) into n from public.liabilities where user_id=uid and account_id=dest.id
        and type='Credit Card' and coalesce(status,'Active')='Active';
      if n>1 then raise exception 'Multiple linked credit liabilities; reconcile first.'; end if;
      select * into liab from public.liabilities where user_id=uid and account_id=dest.id
        and type='Credit Card' and coalesce(status,'Active')='Active' for update;
      if found and liab.amount is distinct from dest.balance
        then raise exception 'Linked card liability balance differs; reconcile first.'; end if;
      if dest.balance>0 then raise exception 'Credit-card surplus requires separate signed-balance reconciliation.'; end if;
    end if;
    if exists(select 1 from public.rewards_lots where user_id=uid and account_id=w.id
      and quantity_remaining>0 and expires_on<p_effective_date)
      then raise exception 'Past-due cashback lots require reconciliation.'; end if;
    -- Never replay an already-posted financial leg. Require exact stable reference and details.
    select count(*) into n from public.transactions where user_id=uid and note=memo;
    if n>1 then raise exception 'Conflicting cashback ledger references.'; end if;
    if n=1 then
      select * into leg from public.transactions where user_id=uid and note=memo for update;
      if leg."accountId" is distinct from dest.id or leg.amount is distinct from p_amount or leg.date::date is distinct from p_effective_date
        or leg.type is distinct from 'income' or leg.category is distinct from cat or leg.status is distinct from 'Approved'
        or exists(select 1 from public.rewards_tx_links where financial_tx_id=leg.id::text)
        then raise exception 'Conflicting or already-linked cashback ledger leg.'; end if;
      leg_id:=leg.id; linked_existing:=true;
    else
      if p_expected_destination_balance is distinct from dest.balance
        then raise exception 'Redemption destination balance changed; refresh and verify.'; end if;
      if exists(select 1 from public.transactions where user_id=uid and "accountId"=dest.id
        and amount=p_amount and date::date=p_effective_date and type='income'
        and coalesce(note,'') not like 'redemption_group:cashback/v1|%')
        then raise exception 'Possible already-booked credit; reconcile without guessing.'; end if;
      if exists(select 1 from public.reconciliation_adjustments where user_id=uid and entity_type='account'
        and entity_id=dest.id and status in ('applied','noop') and reversed_by_adjustment_id is null
        and effective_date>=p_effective_date)
        then raise exception 'Historical redemption may already be in reconciled balance; verify existing leg.'; end if;
      next_destination:=dest.balance+p_amount;
      if next_destination is null or next_destination<>round(next_destination,2)
        then raise exception 'Destination balance requires reconciliation.'; end if;
      if dest.type='Credit' and next_destination>0
        then raise exception 'Credit-card surplus requires separate signed-balance reconciliation.'; end if;
      leg_id:=gen_random_uuid();
      insert into public.transactions(id,user_id,date,description,amount,type,"accountId",category,note,status)
        values(leg_id,uid,p_effective_date,'Verified cashback redemption — '||w.provider_name,p_amount,'income',dest.id,cat,memo,'Approved');
      update public.accounts set balance=next_destination where id=dest.id and user_id=uid;
      if liab.id is not null then
        update public.liabilities set amount=next_destination where id=liab.id and user_id=uid;
      end if;
    end if;
  end if;

  reward_id:=gen_random_uuid();
  insert into public.rewards_transactions(id,user_id,account_id,transaction_type,amount,fiat_equivalent,rate_snapshot,
    effective_date,expires_on,reason,idempotency_key,redemption_group_id,status)
    values(reward_id,uid,w.id,p_kind,p_amount,p_amount,1,p_effective_date,p_expires_on,
      'Verified cashback bank posting',key,case when p_kind='redeem' then key else null end,'posted');
  if p_kind='earn' then
    insert into public.rewards_lots(user_id,account_id,earn_tx_id,quantity_remaining,expires_on)
      values(uid,w.id,reward_id,p_amount,p_expires_on);
  else
    remaining:=p_amount;
    for r in select * from public.rewards_lots where user_id=uid and account_id=w.id and quantity_remaining>0
      order by expires_on nulls last,created_at,id for update loop
      exit when remaining=0;
      take_qty:=least(remaining,r.quantity_remaining);
      update public.rewards_lots set quantity_remaining=quantity_remaining-take_qty where id=r.id and user_id=uid;
      remaining:=remaining-take_qty;
    end loop;
    if remaining<>0 then raise exception 'Cashback lot debit incomplete.'; end if;
    insert into public.rewards_tx_links(user_id,reward_tx_id,financial_tx_id,link_kind)
      values(uid,reward_id,leg_id::text,p_destination_kind);
  end if;
  update public.rewards_accounts set current_balance=next_wallet,updated_at=now() where id=w.id and user_id=uid;
  return public.verified_cashback_result(uid,w.id,reward_id,leg_id,p_destination_id,false,case when p_kind='redeem' and not linked_existing then p_amount else 0 end,linked_existing);
end;
$$;
revoke all on function public.post_verified_cashback_notice(uuid,text,text,date,numeric,date,text,uuid,boolean,numeric) from public,anon,authenticated,service_role;
grant execute on function public.post_verified_cashback_notice(uuid,text,text,date,numeric,date,text,uuid,boolean,numeric) to authenticated;

-- Explicit issuer-confirmed wallet-only debits from a uniquely identified earned lot.
-- A redeemed lot or a refund of a card/account credit requires separate receipt evidence.
create function public.post_verified_cashback_wallet_debit(
 p_wallet_id uuid,p_kind text,p_source_reference text,p_original_earn_reference text,p_effective_date date,
 p_amount numeric,p_confirmed boolean,p_expected_wallet_balance numeric
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); w public.rewards_accounts%rowtype; earned public.rewards_transactions%rowtype;
 prior public.rewards_transactions%rowtype; lot public.rewards_lots%rowtype;
 key text; earned_key text; memo text; typ text; signed_amount numeric; history_sum numeric; lot_sum numeric;
 n integer; reward_id uuid;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
 then raise exception 'Approved Admin required.'; end if;
 if p_confirmed is distinct from true then raise exception 'Confirm the original bank posting.'; end if;
 if p_kind is null or p_kind not in ('expire','clawback') or p_source_reference is null or p_original_earn_reference is null
  or length(p_source_reference)>200 or length(p_original_earn_reference)>200
  or p_source_reference !~ '^[A-Za-z0-9_-][A-Za-z0-9_.:-]*$' or p_original_earn_reference !~ '^[A-Za-z0-9_-][A-Za-z0-9_.:-]*$'
  or p_source_reference=p_original_earn_reference or p_effective_date is null or p_effective_date>(timezone('Asia/Riyadh',now()))::date
  or p_amount is null or p_amount='NaN'::numeric or p_amount<=0 or p_amount>100000000 or p_amount<>round(p_amount,2)
 then raise exception 'Invalid verified cashback debit details.'; end if;
 select * into w from public.rewards_accounts where id=p_wallet_id and user_id=uid for update;
 if not found or w.archived or w.reward_type<>'cash' or w.fiat_currency<>'SAR'
  or w.points_per_fiat_unit<>1 or w.template_key is distinct from 'card_cashback'
  or w.linked_account_id is null or not exists(select 1 from public.accounts where id::text=w.linked_account_id and user_id=uid and type='Credit' and currency='SAR')
  or exists(select 1 from public.rewards_accounts a where a.user_id=uid and a.id<>w.id and a.template_key='card_cashback' and not a.archived and a.linked_account_id=w.linked_account_id)
 then raise exception 'Verified linked SAR cashback wallet not found.'; end if;
 key:='cashback/v1|'||w.id::text||'|'||p_kind||'|'||p_source_reference;
 earned_key:='cashback/v1|'||w.id::text||'|earn|'||p_original_earn_reference;
 memo:='Verified cashback debit against '||earned_key;
 typ:=case when p_kind='expire' then 'expire' else 'adjust' end;
 signed_amount:=case when p_kind='expire' then p_amount else -p_amount end;
 if exists(select 1 from public.rewards_transactions t where t.user_id=uid and t.account_id=w.id
  and t.idempotency_key in (
    'cashback/v1|'||w.id::text||'|earn|'||p_source_reference,
    'cashback/v1|'||w.id::text||'|redeem|'||p_source_reference,
    'cashback/v1|'||w.id::text||'|'||(case when p_kind='expire' then 'clawback' else 'expire' end)||'|'||p_source_reference))
 then raise exception 'Conflicting cashback source event type.'; end if;
 select * into earned from public.rewards_transactions where user_id=uid and account_id=w.id and idempotency_key=earned_key;
 if not found or earned.transaction_type<>'earn' or earned.status<>'posted'
  or earned.effective_date>p_effective_date or earned.amount<=0 or earned.fiat_equivalent<>earned.amount
  or (p_kind='expire' and (earned.expires_on is null or earned.expires_on>p_effective_date))
  or exists(select 1 from public.rewards_tx_links where reward_tx_id=earned.id and (financial_tx_id is not null or investment_tx_id is not null))
 then raise exception 'Original earned lot or verified expiry is not established.'; end if;
 select count(*) into n from public.rewards_lots where user_id=uid and account_id=w.id and earn_tx_id=earned.id;
 if n<>1 then raise exception 'Original earned lot identity is ambiguous.'; end if;
 select * into lot from public.rewards_lots where user_id=uid and account_id=w.id and earn_tx_id=earned.id for update;
 if lot.expires_on is distinct from earned.expires_on or lot.quantity_remaining>earned.amount
 then raise exception 'Original earned lot evidence is inconsistent.'; end if;
 if w.current_balance is null or w.current_balance<0 or w.current_balance<>round(w.current_balance,2)
  or w.current_balance='NaN'::numeric
  or exists(select 1 from public.rewards_transactions t where t.account_id=w.id and
   (t.user_id<>uid or t.status is distinct from 'posted' or t.amount='NaN'::numeric or t.amount<>round(t.amount,2)
    or (t.transaction_type<>'adjust' and t.amount<0)))
  or exists(select 1 from public.rewards_lots l where l.account_id=w.id and
   (l.user_id<>uid or l.quantity_remaining<0 or l.quantity_remaining='NaN'::numeric or l.quantity_remaining<>round(l.quantity_remaining,2)))
 then raise exception 'Cashback wallet history requires reconciliation.'; end if;
 select coalesce(sum(case when transaction_type in ('redeem','expire','transfer_out') then -amount else amount end),0) into history_sum
 from public.rewards_transactions where user_id=uid and account_id=w.id;
 select coalesce(sum(quantity_remaining),0) into lot_sum from public.rewards_lots where user_id=uid and account_id=w.id;
 if history_sum<>w.current_balance or lot_sum<>w.current_balance then raise exception 'Cashback wallet history or lots do not match its balance.'; end if;
 select * into prior from public.rewards_transactions where user_id=uid and idempotency_key=key;
 if found then
  if prior.account_id<>w.id or prior.status<>'posted' or prior.transaction_type<>typ or prior.amount is distinct from signed_amount
   or prior.fiat_equivalent is distinct from p_amount or prior.effective_date is distinct from p_effective_date or prior.reason is distinct from memo or prior.reverses_tx_id is distinct from earned.id
   or exists(select 1 from public.rewards_tx_links where reward_tx_id=prior.id)
  then raise exception 'Conflicting or incomplete cashback debit source reference.'; end if;
  return public.verified_cashback_result(uid,w.id,prior.id,null,null,true,0,false);
 end if;
 if p_expected_wallet_balance is distinct from w.current_balance then raise exception 'Cashback wallet balance changed; refresh and verify.'; end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(p_effective_date,'YYYY-MM'))
  then raise exception 'Cashback posting period locked.'; end if;
 if lot.quantity_remaining<p_amount or w.current_balance<p_amount then
  raise exception 'Insufficient identified unspent lot; redemption reversal or already consumed rewards require separate evidence.';
 end if;
 -- Expiry is the verified removal of the entire remaining lot, never an inferred partial expiry.
 if p_kind='expire' and lot.quantity_remaining<>p_amount then raise exception 'Expiry amount must match the verified remaining lot.'; end if;
 reward_id:=gen_random_uuid();
 insert into public.rewards_transactions(id,user_id,account_id,transaction_type,amount,fiat_equivalent,rate_snapshot,effective_date,reason,idempotency_key,status,reverses_tx_id)
 values(reward_id,uid,w.id,typ,signed_amount,p_amount,1,p_effective_date,memo,key,'posted',earned.id);
 update public.rewards_lots set quantity_remaining=lot.quantity_remaining-p_amount where id=lot.id and user_id=uid;
 update public.rewards_accounts set current_balance=w.current_balance-p_amount,updated_at=now() where id=w.id and user_id=uid;
 return public.verified_cashback_result(uid,w.id,reward_id,null,null,false,0,false);
end;
$$;
revoke all on function public.post_verified_cashback_wallet_debit(uuid,text,text,text,date,numeric,boolean,numeric) from public,anon,authenticated,service_role;
grant execute on function public.post_verified_cashback_wallet_debit(uuid,text,text,text,date,numeric,boolean,numeric) to authenticated;

create function public.link_verified_cashback_card(p_wallet_id uuid,p_card_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); w public.rewards_accounts%rowtype;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
   then raise exception 'Approved Admin required.'; end if;
 select * into w from public.rewards_accounts where id=p_wallet_id and user_id=uid for update;
 if not found or w.archived or w.template_key is distinct from 'card_cashback' or w.reward_type<>'cash'
   or w.fiat_currency<>'SAR' or w.points_per_fiat_unit<>1 then raise exception 'Verified SAR cashback wallet not found.'; end if;
 perform 1 from public.accounts where id=p_card_id and user_id=uid and type='Credit' and currency='SAR' for update;
 if not found then raise exception 'Owner SAR credit card not found.'; end if;
 if exists(select 1 from public.rewards_accounts where user_id=uid and id<>w.id and template_key='card_cashback'
  and not archived and linked_account_id=p_card_id::text) then raise exception 'A cashback wallet is already linked to this card.'; end if;
 if w.linked_account_id=p_card_id::text then return jsonb_build_object('ok',true,'already_linked',true); end if;
 if w.linked_account_id is not null or exists(select 1 from public.rewards_transactions where account_id=w.id and transaction_type='redeem')
   then raise exception 'Existing cashback link/history requires separate reconciliation.'; end if;
 update public.rewards_accounts set linked_account_id=p_card_id::text,updated_at=now() where id=w.id and user_id=uid;
 return jsonb_build_object('ok',true,'already_linked',false);
end;
$$;
revoke all on function public.link_verified_cashback_card(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.link_verified_cashback_card(uuid,uuid) to authenticated;

-- Restrict ordinary client/expiry scan writes on the scoped wallet so the verified
-- path cannot be bypassed by a stale UI or a sequential manual rewards operation.
-- The RPC executes as its owner; the guards execute as invoker, never elevate.
create function public.guard_verified_cashback_wallet() returns trigger language plpgsql security invoker set search_path='' as $$
declare wallet_ids uuid[]; w public.rewards_accounts%rowtype; scoped boolean:=false; uid uuid:=auth.uid();
  privileged boolean:=current_user=pg_get_userbyid((select proowner from pg_proc where oid=
    'public.post_verified_cashback_notice(uuid,text,text,date,numeric,date,text,uuid,boolean,numeric)'::regprocedure));
begin
  if tg_table_name='rewards_accounts' then
    if tg_op='INSERT' then
      if new.template_key is distinct from 'card_cashback' then return new; end if;
      if not privileged and (new.current_balance<>0 or new.reward_type<>'cash' or new.fiat_currency<>'SAR'
        or new.points_per_fiat_unit<>1 or new.user_id is distinct from uid
        or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
        or (new.linked_account_id is not null and not exists(select 1 from public.accounts where id::text=new.linked_account_id
          and user_id=uid and type='Credit' and currency='SAR')))
        then raise exception 'Create a zero-opening verified cashback wallet with owner SAR card only.'; end if;
      if new.linked_account_id is not null and not privileged then
        perform 1 from public.accounts where id::text=new.linked_account_id and user_id=uid and type='Credit' and currency='SAR' for update;
        if not found then raise exception 'Owner SAR credit card not found.'; end if;
        if exists(select 1 from public.rewards_accounts where user_id=uid and template_key='card_cashback'
          and not archived and linked_account_id=new.linked_account_id) then raise exception 'A cashback wallet is already linked to this card.'; end if;
      end if;
      return new;
    end if;
    scoped:=old.template_key='card_cashback' or (tg_op='UPDATE' and new.template_key='card_cashback');
  elsif tg_table_name='rewards_tx_links' then
    if tg_op<>'INSERT' then
      wallet_ids:=array(select account_id from public.rewards_transactions where id=old.reward_tx_id);
    end if;
    if tg_op<>'DELETE' then
      wallet_ids:=coalesce(wallet_ids,'{}'::uuid[])||array(select account_id from public.rewards_transactions where id=new.reward_tx_id);
    end if;
    scoped:=exists(select 1 from public.rewards_accounts where id=any(wallet_ids) and template_key='card_cashback');
  else
    if tg_op<>'INSERT' then wallet_ids:=array[old.account_id]; end if;
    if tg_op<>'DELETE' then wallet_ids:=coalesce(wallet_ids,'{}'::uuid[])||new.account_id; end if;
    scoped:=exists(select 1 from public.rewards_accounts where id=any(wallet_ids) and template_key='card_cashback');
  end if;
  if tg_table_name<>'rewards_accounts' and not privileged and uid is not null
    and (coalesce(cardinality(wallet_ids),0)=0
      or exists(select 1 from unnest(wallet_ids) x(id)
        where not exists(select 1 from public.rewards_accounts a where a.id=x.id and a.user_id=uid)))
    then raise exception 'Reward wallet ownership mismatch.'; end if;
  if scoped and not privileged then raise exception 'Use verified cashback notice posting; reversal, expiry, and direct edits require separate evidence.'; end if;
  if tg_op='DELETE' then return old; end if; return new;
end;
$$;
revoke execute on function public.guard_verified_cashback_wallet() from public,anon,authenticated,service_role;
create trigger verified_cashback_account_guard before insert or update or delete on public.rewards_accounts
  for each row execute function public.guard_verified_cashback_wallet();
create trigger verified_cashback_transaction_guard before insert or update or delete on public.rewards_transactions
  for each row execute function public.guard_verified_cashback_wallet();
create trigger verified_cashback_lot_guard before insert or update or delete on public.rewards_lots
  for each row execute function public.guard_verified_cashback_wallet();
create trigger verified_cashback_link_guard before insert or update or delete on public.rewards_tx_links
  for each row execute function public.guard_verified_cashback_wallet();

-- Protect posted linked redemption legs from ordinary individual edits/deletion.
create function public.guard_verified_cashback_financial_leg() returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if exists(select 1 from public.rewards_tx_links l join public.rewards_transactions r on r.id=l.reward_tx_id
    where l.financial_tx_id=old.id::text and r.idempotency_key like 'cashback/v1|%')
    then raise exception 'Verified cashback leg cannot be edited or removed individually.'; end if;
  if tg_op='DELETE' then return old; end if; return new;
end;
$$;
revoke execute on function public.guard_verified_cashback_financial_leg() from public,anon,authenticated,service_role;
create trigger verified_cashback_financial_guard before update or delete on public.transactions
  for each row execute function public.guard_verified_cashback_financial_leg();
commit;
