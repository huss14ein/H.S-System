-- Apply only after recovered_bank_account_scope.sql and third_party_reimbursement_cases.sql.
-- No canonical source member may simultaneously become a separate reimbursement claim.
-- Holds/observational bank identities are intentionally conservative until jointly reviewed.
create function public.guard_recovered_reimbursement_source_conflict() returns trigger
language plpgsql security definer set search_path='' as $$
declare tid uuid; h text; oh text; r jsonb:=to_jsonb(new);
begin
 tid:=(r->>'transaction_id')::uuid; h:=r->>'source_hash'; oh:=r->>'obligation_hash';
 if tid is not null then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('finova:source-transaction:'||tid::text,0));end if;
 if h is not null then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('finova:source-occurrence:'||h,0));end if;
 if oh is not null and oh is distinct from h then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('finova:source-occurrence:'||oh,0));end if;
 if tg_table_name='third_party_reimbursement_claims' then
  if exists(select 1 from public.recovered_bank_scope_rows b where b.transaction_id=tid or b.source_hash=h or b.source_hash=oh)
    or exists(select 1 from public.recovered_bank_scope_legacy b where b.transaction_id=tid) then
     raise exception 'Reviewed bank source requires jointly audited reimbursement classification';
  end if;
 else
  if exists(select 1 from public.third_party_reimbursement_claims c where (c.transaction_id=tid and c.reversed_at is null) or c.source_hash=h or c.obligation_hash=h) then
   raise exception 'Existing reimbursement evidence requires jointly audited source classification';
  end if;
 end if;
 return new;
end $$;
revoke all on function public.guard_recovered_reimbursement_source_conflict() from public,anon,authenticated;
create trigger recovered_no_dual_claim before insert on public.third_party_reimbursement_claims for each row execute function public.guard_recovered_reimbursement_source_conflict();
create trigger recovered_no_dual_source before insert on public.recovered_bank_scope_rows for each row execute function public.guard_recovered_reimbursement_source_conflict();
create trigger recovered_no_dual_legacy before insert on public.recovered_bank_scope_legacy for each row execute function public.guard_recovered_reimbursement_source_conflict();
