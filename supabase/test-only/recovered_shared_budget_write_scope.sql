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
