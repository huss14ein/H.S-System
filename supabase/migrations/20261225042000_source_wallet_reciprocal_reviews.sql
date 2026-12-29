-- Evidence-only cross-source memberships. No transaction, cash, income, capital,
-- legal position or source-consumption claim is posted. Do not infer generic
-- merchant identity from amount/date; independent review is required.
create table public.source_wallet_route_reviews (
 report_id uuid not null,user_id uuid not null,wallet_ordinal integer not null,wallet_sha text not null check(wallet_sha~'^[a-f0-9]{64}$'),
 peer_account_id uuid not null references public.accounts(id),peer_document_sha text not null check(peer_document_sha~'^[a-f0-9]{64}$'),
 peer_source_sha text not null check(peer_source_sha~'^[a-f0-9]{64}$'),peer_ordinal text not null check(length(trim(peer_ordinal)) between 1 and 80),
 peer_page integer,peer_line integer,peer_date date not null,peer_signed_minor bigint not null check(peer_signed_minor<>0),
 peer_reference text not null check(length(trim(peer_reference)) between 1 and 250),peer_provider_name text not null check(length(trim(peer_provider_name)) between 1 and 100),
 proof_kind text not null check(proof_kind in ('issuer_named_receipt','owner_explicit_book_pair')),
 bank_tx_id uuid references public.transactions(id),investment_tx_id uuid references public.investment_transactions(id),book_transfer_group uuid,
 owner_confirmation_reference text,reviewed_by uuid not null references auth.users(id),review_sha text not null check(review_sha~'^[a-f0-9]{64}$'),
 created_at timestamptz not null default now(),
 primary key(report_id,wallet_ordinal),unique(user_id,peer_document_sha,peer_ordinal),unique(user_id,peer_source_sha),unique(user_id,bank_tx_id),unique(user_id,investment_tx_id),
 foreign key(report_id,user_id) references public.source_native_recovery_reports(id,user_id),
 foreign key(report_id,wallet_ordinal) references public.source_native_recovery_rows(report_id,ordinal),
 check(reviewed_by<>user_id),
 check((proof_kind='issuer_named_receipt' and peer_page>0 and peer_line>0 and peer_signed_minor>0 and bank_tx_id is null and investment_tx_id is null and book_transfer_group is null and owner_confirmation_reference is null)
 or (proof_kind='owner_explicit_book_pair' and peer_page is null and peer_line is null and peer_signed_minor<0 and bank_tx_id is not null and investment_tx_id is not null and book_transfer_group is not null and owner_confirmation_reference is not null and length(trim(owner_confirmation_reference)) between 1 and 250))
);
alter table public.source_wallet_route_reviews enable row level security;
revoke all on public.source_wallet_route_reviews from public,anon,authenticated,service_role;
grant select on public.source_wallet_route_reviews to authenticated;
create policy own_source_wallet_route on public.source_wallet_route_reviews for select to authenticated using(user_id=(select auth.uid()));
create trigger immutable_source_wallet_route before update or delete on public.source_wallet_route_reviews for each row execute function public.deny_source_native_recovery_mutation();
create function public.source_wallet_route_current(v public.source_wallet_route_reviews) returns boolean language sql stable security invoker set search_path='' as $$
 select exists(
  select 1 from public.source_native_recovery_reports r join public.source_native_recovery_rows w on w.report_id=r.id and w.user_id=r.user_id
  join public.accounts a on a.id=v.peer_account_id and a.user_id=r.user_id
  where r.id=v.report_id and r.user_id=v.user_id and r.source_type='wallet' and a.id<>r.account_id and a.type='Checking' and (a.currency='SAR' or a.currency is null)
   and w.ordinal=v.wallet_ordinal and w.sha=v.wallet_sha and w.event_date=v.peer_date and w.amount_minor=-v.peer_signed_minor
   and (
    (v.proof_kind='issuer_named_receipt' and w.kind='external_withdrawal' and v.peer_signed_minor>0 and v.peer_page is not null and v.peer_line is not null and v.peer_reference<>v.peer_provider_name)
    or (v.proof_kind='owner_explicit_book_pair' and w.kind in('external_deposit','cash_deposit') and exists(
      select 1 from public.transactions t join public.investment_transactions i on i.id=v.investment_tx_id and i.user_id=t.user_id
      where t.id=v.bank_tx_id and t.user_id=v.user_id and t."accountId"=v.peer_account_id and coalesce(t."transferGroupId",t.transfer_group_id)=v.book_transfer_group
       and t.date=v.peer_date and t.status='Approved' and t.amount*100=v.peer_signed_minor and i.account_id=r.account_id
       and i.linked_cash_account_id=v.peer_account_id and i.date~'^\d{4}-\d{2}-\d{2}$' and i.date::date=v.peer_date and i.type='deposit' and i.currency='SAR' and i.total*100=w.amount_minor
    ))
   )
 )
$$;
revoke all on function public.source_wallet_route_current(public.source_wallet_route_reviews) from public,anon,service_role;
grant execute on function public.source_wallet_route_current(public.source_wallet_route_reviews) to authenticated;
create function public.validate_source_wallet_route_review() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if public.source_wallet_route_current(NEW) is not true then raise exception 'Reviewed reciprocal wallet source identity or existing book pair mismatch';end if;
 return NEW;
end$$;
revoke all on function public.validate_source_wallet_route_review() from public,anon,authenticated,service_role;
create trigger validate_source_wallet_route_review before insert on public.source_wallet_route_reviews for each row execute function public.validate_source_wallet_route_review();
create function public.read_source_wallet_route_reviews() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('account_id',g.account_id,'reviewed_routes',g.reviewed,'external_routes',g.total,'held_routes',g.total-g.reviewed,
 'issuer_receipts_minor',g.receipts::text,'owner_book_funding_minor',g.funding::text,'whole_account_closed',false,'route_evidence_only',true) order by g.account_id),'[]')
 from (
 select r.account_id,(select count(*) from public.source_native_recovery_rows w where w.report_id=r.id and w.user_id=r.user_id and w.kind in('external_deposit','cash_deposit','external_withdrawal')) as total,
 (select count(*) from public.source_wallet_route_reviews v where v.report_id=r.id and v.user_id=r.user_id and public.source_wallet_route_current(v)) as reviewed,
 coalesce((select sum(v.peer_signed_minor) from public.source_wallet_route_reviews v where v.report_id=r.id and v.user_id=r.user_id and v.proof_kind='issuer_named_receipt' and public.source_wallet_route_current(v)),0) as receipts,
 coalesce((select sum(-v.peer_signed_minor) from public.source_wallet_route_reviews v where v.report_id=r.id and v.user_id=r.user_id and v.proof_kind='owner_explicit_book_pair' and public.source_wallet_route_current(v)),0) as funding
 from public.source_native_recovery_reports r where r.user_id=auth.uid() and r.source_type='wallet'
 ) g
$$;
revoke all on function public.read_source_wallet_route_reviews() from public,anon,service_role;
grant execute on function public.read_source_wallet_route_reviews() to authenticated;
