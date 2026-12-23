# Verified cashback release checklist (test-only, no production changes)

## Exact financial contract
- **Earn** records the bank-confirmed actual posting to its separate SAR rewards wallet, once by stable source reference and issuer posting date. Exact decimal amount is preserved; no inferred MCC/rate, scheduled accrual, bank account change, card debt change, expense, budget or investment contribution.
- **Redeem** records an already posted bank redemption, never initiates payment or redemption. Wallet goes down exactly once. Destination is the verified linked credit card (or a cash account only when evidenced); card balance increases by the verified credit and its active linked liability is set to the exact resulting signed balance, not incremented independently. Existing matched posted financial leg is linked with zero account movement.
- **Repeated/conflicting event** same stable reference and identical facts is a no-op; differing amount, date, event type, expiry or destination is rejected. Same date/amount with distinct verified issuer refs is independent. Missing stable ref, malformed amount, incomplete wallet history, expired unresolved lots, ambiguous candidate or period lock is blocked.
- **Opening** zero is the start of a *recorded* ledger, not an assertion that the bank wallet is zero. Historical balances require the verified bank wallet statement, cutoff, complete earned/expiry/redemption history, and reconciliation. Do not invent an opening adjustment or infer prior accruals from purchase amounts. Historical card credits may already be absorbed in reconciliation; only exact existing leg linking is permitted at/behind an active account reconciliation anchor.
- **Wallet-only debit:** issuer-confirmed expiry of an entire remaining earned lot, or a verified unspent earned reward clawback, requires the original earn reference, independent new bank event reference, original date, exact amount, and wallet CAS. Both append a typed event with original earn linkage; no card or bank changes. **Unsupported** actual posted positive card surplus, already-redeemed reward reversal, restoration of a disputed lot, and unknown expiry/clawback must remain blocked until verified signed-credit/reversal models exist. No automated expiry mutation on protected wallets. Other providers retain the legacy route unchanged.

## Before release
1. Confirm the integration base and migration history. The candidate filename `20261223190000_verified_cashback_notices.sql` follows existing reward-domain, liabilities/card, account currency, transaction note and reconciliation migrations plus all Dec 22 historical repair migrations, Dec23 exact read, execution writer, and exact closed monetary correction. Check migration history and dependency columns in the actual production database (read-only); do not assume a repo file was applied. Do not run migrations against a different project or push any real test rows.
2. Check the production schema's exact column types and constraints. Required: owners/roles in users; account balance, currency, type; liabilities account_id, amount and status; transactions id/date/amount/type/"accountId"/category/note/status; rewards tables and unique (user_id,idempotency_key); period_locks; reconciliation_adjustments entity_type/entity_id/status/reversed_by_adjustment_id/effective_date. RLS should be enabled on all owner tables. Confirm credit balance zero is allowed by actual constraints. Verify all existing triggers affecting these rows: no trigger may reapply the account/credit delta (SQL function does it once).
3. Read-only inventory of scoped active cashback wallets: check that every existing `card_cashback` template is in fact cash/SAR/ratio 1. The DB guard covers this template; an older incompatible USD or points wallet must be explicitly addressed before deployment rather than silently losing its old route. Check for no duplicate linked card wallets, no foreign or non-SAR card links, no incomplete rows, sum signed reward history = recorded wallet = sum remaining reward lots. Any unmatched opening/account currency or duplicate is a reconciliation blocker, not an automatic write. No wallet should be created or linked as part of deployment itself.
4. Verify grants after candidate migration in a disposable schema. Only authenticated role may execute the three public posting/link/debit RPCs; both require approved Admin and owner ids. PUBLIC, anon and service role lack direct EXECUTE; helper not callable externally. Guard triggers protect scoped wallets and linked receipts; other wallet providers remain unaffected. Verify trusted function owners, empty search_path, no bypass through foreign account ids. Service-role automated expiry must exclude protected wallet ids before its legacy loop.
5. Test exact earnings/redeem twice with independently verified source refs, same date equal amounts distinct refs, wrong owner/role, payout destination and currency, linked liability mismatch, positive credit surplus, locked and historical reconciled period, expired lots, existing posted exact credit link, and a forced final write failure. Verify balance, reward/lot rows and ledger receipt ref all rollback on failure. Use synthetic IDs only. Test actual browser modal confirmation/cancel and retry; then separately verify full authenticated application entry point, post-RPC rehydration/cache accumulator, financial metric and budget views. Test concurrency on independent real PostgreSQL sessions in a disposable project; single PGlite connection proves transaction rollback but not all multi-client races (legacy transactions are not fully atomic).
6. Before production approval, provide full repo typecheck/lint/unit results, integration test evidence, rollout/rollback plan and a private production backup under existing security posture. Deploy migration and compatible frontend in an approved coordinated release; no legacy route fallback when new RPC unavailable. Smoke-check with read-only wallet/account/budget views; do not fabricate a live reward event for a test. If any critical check fails, stop. Verify account/liability balances and actual historical ledger with real bank evidence before recording any user rewards.

## Read-only preflight examples
These queries are diagnostic only. Run only against the verified intended database using an authorized read-only connection; output aggregate counts, not identifiers or personal values.

```sql
select table_name, column_name, data_type, is_nullable
from information_schema.columns
where table_schema='public' and table_name in
('users','accounts','liabilities','transactions','rewards_accounts','rewards_transactions','rewards_lots','rewards_tx_links','period_locks','reconciliation_adjustments')
order by table_name,ordinal_position;

select relname, relrowsecurity from pg_class
where relnamespace='public'::regnamespace and relname in
('accounts','liabilities','transactions','rewards_accounts','rewards_transactions','rewards_lots','rewards_tx_links','period_locks','reconciliation_adjustments');

select count(*) as incompatible_cashback_template_count from public.rewards_accounts
where template_key='card_cashback' and (reward_type is distinct from 'cash' or fiat_currency is distinct from 'SAR' or points_per_fiat_unit is distinct from 1);
select count(*) as duplicate_link_groups from (
 select user_id, linked_account_id from public.rewards_accounts
 where template_key='card_cashback' and not archived and linked_account_id is not null
 group by user_id,linked_account_id having count(*)>1
) x;
select count(*) as unresolved_link_count from public.rewards_accounts w
where w.template_key='card_cashback' and not w.archived and
 (w.linked_account_id is null or not exists(select 1 from public.accounts a
   where a.id::text=w.linked_account_id and a.user_id=w.user_id and a.type='Credit' and a.currency='SAR'));

select count(*) as wallet_history_or_lot_mismatch_count
from public.rewards_accounts w
where w.template_key='card_cashback' and not w.archived and
 (w.current_balance is distinct from (select coalesce(sum(case when t.transaction_type in ('redeem','expire','transfer_out') then -t.amount else t.amount end),0)
  from public.rewards_transactions t where t.account_id=w.id and t.user_id=w.user_id)
 or w.current_balance is distinct from (select coalesce(sum(l.quantity_remaining),0) from public.rewards_lots l where l.account_id=w.id and l.user_id=w.user_id)
 or exists(select 1 from public.rewards_transactions t where t.account_id=w.id and (t.user_id<>w.user_id or t.status='incomplete'))
 or exists(select 1 from public.rewards_lots l where l.account_id=w.id and l.user_id<>w.user_id));

-- AFTER migration in the disposable target; do not execute the RPCs against production just to test permissions.
select p.proname, p.prosecdef, p.proconfig, pg_get_userbyid(p.proowner) as owner,
 has_function_privilege('anon',p.oid,'EXECUTE') as anon_execute,
 has_function_privilege('authenticated',p.oid,'EXECUTE') as authenticated_execute,
 has_function_privilege('service_role',p.oid,'EXECUTE') as service_execute
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname in ('post_verified_cashback_notice','post_verified_cashback_wallet_debit','link_verified_cashback_card','verified_cashback_result','guard_verified_cashback_wallet','guard_verified_cashback_financial_leg');
```

This does not prove bank ownership of an actual wallet or current bank cashback amount. Evidence must come from the bank notice/wallet history and the corresponding statement.
