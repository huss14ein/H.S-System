-- Owner-scoped access controls.
begin;

alter table public.notifications enable row level security;
revoke all privileges on table public.notifications from public, anon, authenticated;
grant select, insert, update, delete on table public.notifications to authenticated;
drop policy if exists notifications_owner_only on public.notifications;
create policy notifications_owner_only on public.notifications
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

alter table public.planned_trades enable row level security;
alter table public.trade_execution_audit enable row level security;
revoke all privileges on table public.trade_execution_audit from public, anon, authenticated;
grant select on table public.trade_execution_audit to authenticated;
drop policy if exists investment_execution_audit_read_own on public.trade_execution_audit;
create policy investment_execution_audit_read_own on public.trade_execution_audit
  for select to authenticated
  using ((select auth.uid()) = user_id);
create or replace view public.v_investment_signal_summary
  with (security_invoker = true) as
select
  pt.user_id,
  count(*) as planned_count,
  count(*) filter (where lower(coalesce(pt.status, '')) = 'executed') as executed_count,
  count(*) filter (where lower(coalesce(pt.status, '')) in ('planned', 'triggered')) as open_count,
  avg(case
    when tea.planned_price is null or tea.planned_price = 0 then null
    else ((tea.executed_price - tea.planned_price) / tea.planned_price) * 100
  end) as avg_slippage_pct
from public.planned_trades pt
left join public.trade_execution_audit tea
  on tea.planned_trade_id = pt.id and tea.user_id = pt.user_id
group by pt.user_id;
revoke all privileges on table public.v_investment_signal_summary from public, anon, authenticated;
grant select on table public.v_investment_signal_summary to authenticated;

create or replace function public.find_user_by_email(target_email text)
returns table (id uuid, email text)
language sql
security definer
set search_path = ''
as $$
  select usr.id, lower(trim(target_email))::text as email
  from public.users usr
  join auth.users au on au.id = usr.id
  where auth.uid() is not null
    and exists (
      select 1 from public.users caller
      where caller.id = auth.uid()
        and coalesce(caller.approved, false)
        and not coalesce(caller.signup_rejected, false)
    )
    and lower(au.email) = lower(trim(target_email))
    and length(trim(coalesce(target_email, ''))) >= 5
    and position('@' in trim(target_email)) > 1
    and coalesce(usr.approved, false)
    and not coalesce(usr.signup_rejected, false)
  limit 1;
$$;
revoke execute on function public.find_user_by_email(text) from public, anon;
grant execute on function public.find_user_by_email(text) to authenticated;

do $$
declare
  signature text;
  resolved regprocedure;
begin
  foreach signature in array array[
    'public.apply_reconciliation_adjustment(text,uuid,numeric,text,text,date,text,text)',
    'public.approve_pending_transaction(uuid)',
    'public.approve_signup_user(uuid)',
    'public.create_investment_cash_transfer_with_fee(uuid,uuid,text,numeric,numeric,date,text,text,uuid)',
    'public.create_linked_transfer_with_fee(uuid,uuid,numeric,numeric,numeric,date,text,text,text,uuid)',
    'public.ensure_own_user_profile()',
    'public.finalize_advance_budget_request(uuid,text,numeric,integer,integer,integer,integer)',
    'public.get_pending_transactions_for_admin()',
    'public.get_shared_accounts_for_me()',
    'public.get_shared_budget_consumed_for_me(integer,integer,date,date)',
    'public.get_shared_budgets_for_me()',
    'public.handle_new_user()',
    'public.list_shareable_users()',
    'public.reject_pending_transaction(uuid,text)',
    'public.reject_signup_user(uuid)',
    'public.reverse_reconciliation_adjustment(uuid,text)',
    'public.sync_budget_shared_transactions()'
  ] loop
    resolved := pg_catalog.to_regprocedure(signature);
    if resolved is not null then
      execute format('revoke execute on function %s from public, anon', resolved);
    end if;
  end loop;
end $$;

commit;
