-- Candidate only. Depends on finova_scheduled_job_controls and rewards_domain.
-- Exact source lot expiry, single owner transaction/receipt; no cron install,
-- automatic enable, legacy earn fallback, cash posting, or external invocation.
begin;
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
commit;
