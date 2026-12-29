# Finova — Phase 1: Investments & Wealth
**Candidate:** exact published base `7f8d48966cecad8f2589880ccac1543f04a9f87a`; changes isolated from Phases 2–4.
**Status:** UAT verified 23:33 Saudi Dec 29, 2026. Await owner approval of Phase 1 code only. No Production deployment or database migration.
## Acceptance inventory
| Area | Functional change | Authority boundary |
|---|---|---|
| Overview | Dated recorded wealth/investment history, 1D/1W/1M/3M/6M/YTD/1Y/All/Custom, observed change in SAR and percent | Missing observations shown as gaps; no current consolidated return claimed |
| Portfolios | Owner-scoped holdings search/filter, click-through position details, explicitly linked execution history and separate provider observations | Recorded book vs dated provider evidence distinguished; no inferred account, currency, fee, trade or market value |
| Stock detail | Target Average Calculator; Recovery & Exit Scenario | Exact scenario arithmetic, optional fee and tick; no price forecast, trade, alert, or recommendation; no-loss threshold on scenario book basis, not actual FIFO accounting |
| Sukuk | Dedicated tab with reviewed contract lifecycle and dated valuation source | Owner approval, exact readback and correction reason; no payment or posting |
| Investment Plan | Dedicated reviewed management, independent research and verified market evidence | Allocation recommendations held without complete exposure and cash |
| Recovery Plan | Recorded positions, hypothetical break-even/exit plan, reviewed risk and source-graded market evidence | No automatic sale or buy at a loss, and no guaranteed recovery |
| Dividend Tracker | Dedicated original source notices, distributions and dated receipt evidence | Missing settlement or historical source links remain held; no double counting |
| AI Rebalancer | Separate reviewed research and risk measures | No AI allocation based on incomplete portfolio data |
| Watchlist | Owner-scoped saved symbol add, label edit, verified delete, search | Metadata only; no quote certification, alert activation or ledger changes |
| Execution History | Scoped recorded history and review source events, lots and corporate-action evidence | Explicit owner/portfolio/account/instrument link only |
| Wealth Ultra & Wealth Analytics | Same recorded archive with period selectors; current source aggregate remains separate | No forward fill, invented current marks or synthetic ROI |
| Managed portfolios / consolidated returns | Exact reviewed scope commit/void readback and uncertainty hold | Preserve all source contracts and data; no financial posting |
| Unquoted valuations | Exact date, positive units × NAV, explicit zero, FX reference and confirmed original history readback | No live mark assumed; duplicate or unknown requests held |
| Quote and entry workflow | Unavailable instead of simulated for absent source; explicit trade destination and raw decimal inputs with existing US session guard preserved | Record only through existing authenticated workflows; no brokerage order submission |
## Low-value / duplicate candidates for owner review
- Legacy order-routing/VWAP/NBBO illustrative stubs are not venue quotes or order execution and add little to a record-only trade form; review removal or conversion to clearly documented research after owner agreement.
- Legacy aggregate charts and unsupported current returns must stay behind the existing source-coverage guard. Old observations are not a substitute for a certified current portfolio. Do not remove original source records.
- AI recommendations or automated rebalancing from incomplete exposure, quote or cash evidence remain held. Independently reviewed evidence and hypothetical planning tools stay usable.
## Release gates
1. Final candidate exact source manifest and private backup.
2. TypeScript, Vite, full unit regression, actual synthetic owner/mobile/desktop/restricted/privacy browser proofs.
3. Confirm no missing source evidence is represented as actual current net worth or consolidated ROI; previously approved later provider/current-balance follow-ups remain separate.
4. Owner approval of Phase 1 only, then code-only Production publication and authenticated read-only smoke verification. No direct financial database writes, no unrelated enhancement, no Phase 2 until successful release.

## Final UAT evidence
- TypeScript, Vite and lint passed. Full unit suite: 402/402 files, 2,432/2,432 tests.
- Six actual synthetic built-app workflows (recorded holding/portfolio/provider/archive and nine tabs, valuation readback, target average, reviewed lifecycle, wealth pages and watchlist) × five owner/member mobile/desktop/privacy scenarios = 30/30. All financial ledger/table writes remained zero; metadata actions were synthetic fixtures only.
- Mobile and desktop layout inspected, recorded archive explicitly does not draw fabricated gap values. User-approved dated source follow-ups and current aggregate return remain separately held. Normal historical source recording is guarded; no broker order is submitted.
