-- Owner-scoped access controls.
begin;

alter policy account_shares_owner_write on public.account_shares
  using ((select auth.uid()) = owner_user_id)
  with check (
    (select auth.uid()) = owner_user_id
    and exists (
      select 1 from public.accounts a
      where a.id = account_shares.account_id and a.user_id = account_shares.owner_user_id
    )
  );
create or replace function public.get_shared_accounts_for_me()
returns table (
  id uuid,
  account_id uuid,
  user_id uuid,
  name text,
  type text,
  balance numeric,
  owner text,
  owner_user_id uuid,
  owner_email text,
  show_balance boolean
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  return query
  select a.id, a.id as account_id, a.user_id, a.name::text,
    a.type::text,
    case when coalesce(s.show_balance, true) then a.balance else null end,
    a.owner::text, s.owner_user_id,
    coalesce(owner_u.email::text, s.owner_user_id::text),
    coalesce(s.show_balance, true)
  from public.account_shares s
  join public.accounts a on a.id = s.account_id and a.user_id = s.owner_user_id
  left join auth.users owner_u on owner_u.id = s.owner_user_id
  where auth.uid() is not null and s.shared_with_user_id = auth.uid();
end;
$$;
revoke execute on function public.get_shared_accounts_for_me() from public, anon;
grant execute on function public.get_shared_accounts_for_me() to authenticated;

commit;
