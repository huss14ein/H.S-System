# Finova Phase 1B — Stock Research & Decision Intelligence

Base: released Phase 1 commit `829296995ceef496174b79ae00d49511a0139fdd`.
Scope: investment research only; no data migration, trade execution, financial posting, new API subscription, or change to aggregate ROI authority.

## Implemented workflow

- Stock detail (recorded owner scope, ordinary owner holding, explicitly verified equity workbook): six labeled research tabs. Non-equity/unknown instruments are not relabeled as stocks. The long detail dialog uses a body portal and a bounded scroll area, avoiding the existing section-card CSS that disables internal scrolling.
- Evidence: Finnhub Basic Financials dated annual series retrieved only on user action, matching exact source instrument symbol, at most ten observed years per named metric; zeros/negative values preserved, conflicting or ambiguous dates omitted, missing years disclosed, no assumed currency or unit. Provider observations are not independently certified. Optional official SEC companyfacts JSON fallback for US-listed issuers: exact ticker mapping/CIK, annual forms and complete duration, native USD or USD/share tags, source date and filing accession link; no mixing revenue tags or quarterly periods. Imported file authenticity is not certified.
- Quality: existing seven-part business/competitive advantage, record, cash generation, liquidity, management/capital allocation, risk/resilience and conservative valuation worksheet scoped to the selected instrument; source-backed owner judgments, not automatic fabricated scores. Private archive cannot mix other instruments in a scoped worksheet.
- Fair value: independent per-share FCFE and discounted earnings-multiple scenario methods, explicit dated price and source, financial basis and source, user-entered bear/base/bull cases, exact decimal arithmetic, discount/terminal-rate validation, ascending case ordering and separately labeled margin of safety versus upside. No price forecast or trade recommendation.
- Technical: existing verified native OHLCV, chart, support/resistance, confirmed patterns, Fibonacci/Dow/Gann retained and scoped to exact instrument and currency. Ambiguous identities held, no auto source acceptance within detail. Explain alignment, conflicts, mixed/RSI extremity, and insufficient history; no order or signal probability.
- Screener: public ticker input (up to 10), up to five explicit dated comparable rules, sort by a selected metric within match/unassessed/non-match groups, rather than guessing quality ranks. No substitute for missing evidence. Sharia screening needs an explicitly supplied source and applicability through the current date; unknown remains unassessed, not falsely compliant.
- Risk: editable recorded references for whole-share scenarios, native cost/fee and new average, hypothetical mark and stress, concentration with comparable other equity marks, protected house SAR buffer with explicit same-date FX for USD. Unknown scope holds concentration or affordability assessment separately. No execution.
- Thesis: source-dated report review, investment rationale, risks/invalidation and owner assessment, optional comparable prior/current metric delta. Existing owner-scoped investment journal stores one content-addressed review through authenticated UI, exact readback, duplicate-safe on retry. Other entries are untouched and the existing Journal remains available. This panel never edits or deletes prior entries; historical journal entries remain governed by existing application controls, not a new immutable database guarantee.

## Source and release discipline

No subscription or credentials were added. SEC import is a fallback, not an automated SEC feed. Finnhub live provider access, coverage, source units and eligibility can vary by issuer/account; unavailable data never becomes a fabricated valuation. Actual technical analysis is held without independently reviewed complete source series. Actual consolidated investment ROI/cash/wealth is still subject to existing source gates. No financial data or user balances embedded in code, tests or fixtures.

The production journal schema was checked read-only: required columns exist; authenticated select/insert grants, owner RLS, restrictive approved/principal/session and no-anonymous rules are present. No Production metadata or financial records were changed by this check. Synthetic UAT uses one test-only journal metadata entry, never live data.

UAT test entry point: `FINOVA_PHASE1B_RESEARCH_TEST=1 FINOVA_PHASE1B_SEC_TEST=1 node scripts/verify-phase1-recorded-workspace-browser.mjs http://127.0.0.1:5421 dist-phase1b-final`. Build only with synthetic local fixtures for UAT; this UAT dist must NOT be deployed. Final releases use the existing GitHub/Netlify CI pipeline and require the owner's specific Phase 1B approval before any live code publication.

## Final UAT acceptance

- Lint passed (1,422 TypeScript files); typecheck and synthetic Vite build passed.
- Full unit suite: 409/409 files, 2,457/2,457 tests passed.
- Actual built-app synthetic browser workflow: owner mobile 390px and desktop 1,280px; restricted member mobile/desktop; owner privacy mobile — 5/5. Each owner path exercises explicit dated provider metrics (zero and missing year), SEC mapping/filing import and accession link, three-case values and margin vs upside, concentration and house-funding stress, journal save/retry/readback, no-source TA and scoped synthetic OHLCV chart/confluence without cross-instrument or source mutation, symbol comparison and unknown Sharia status. Existing Phase 1 holding history, nine-section navigation and dated wealth archive still pass.
- Synthetic journal repeats across owner desktop/mobile produced exactly one research metadata record; existing financial tables unchanged, financial/preview/reallocation writes zero.
- Visual review found clipped mobile scenario table and card-scoped scroll interference; fixed with responsive scenario cards and bounded portal scroll. Re-tested resulting layouts and modal interaction at mobile and desktop widths, including width assertion and screenshots.
- Production main and HTTP build stamp remained `8292969` after tests; no publication performed.
