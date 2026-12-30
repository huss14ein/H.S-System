# Grouped BNPL settlement

This additive release supports a single already-posted bank/card movement allocated to two or more source-linked installment plans of the same provider and currency. It does not create financial transactions or modify account balances.

1. Record the actual receipt once in Transactions, including any necessary split across budget categories.
2. Open Installments → Grouped provider settlement.
3. Select the existing approved transaction, exact provider receipt reference/hash, distinct source occurrences and explicit allocations per open installment or pending refund case.
4. Submit only when the total matches the original posting exactly. The transaction and allocations are immutable audit evidence thereafter. A conflicting or stale member rolls back the entire group.
5. Record an exact full reversal of a grouped payment/refund only when the actual opposite posting exists and all original member states are unchanged. If subsequent provider events exist, resolve them in chronological order before reversal. Partial commercial refunds are separate confirmed refund cases, not invented reversals.
6. Earlier provider snapshots are commitments, not new purchases; do not infer old order IDs or prior payments where no provider evidence exists.

The migration `supabase/test-only/recovered_bnpl_grouped_settlements.sql` is additive, depends on the recovered BNPL lifecycle SQL being installed, and must be applied to a compatible database before publishing its UI. It adds no user financial records. Execute only through authenticated owner workflows after rollout.

Tests:
- `npm run verify:bnpl-grouped`: isolated PGlite exact group payment/reversal, refund/reversal, idempotency, rollbacks, owner-only access, existing single-plan path, source immutability and bank ledger invariants.
- `npm run verify:bnpl-grouped-browser`: application route at mobile + desktop widths against isolated PGlite, with synthetic receipt only; build with local synthetic Supabase URL and configure Chromium via FINOVA_CHROMIUM.
