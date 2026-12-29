# Phase 2 — Reports & Dashboards

**Release baseline:** Phase 1B commit `82b6da4a8324e5ce757f4f5063661410c4e2d1de`. This is a code-only UAT candidate; separate owner approval is required before publishing. No database migration or financial record mutation is included.

## Delivered workflows

- **What Changed?** on Dashboard and report-oriented overview pages: adjacent equal-length completed Riyadh-date windows; 7/30/90-day presets and custom date ranges; exact recorded approved debits by category. Native currency and card-liability versus cash-account basis remain separate. Drill down to contributing transactions and, where navigation is available, open the exact ledger row. Print and CSV export retain dates and scope.
- **Period Financial Report workspace:** Recorded ledger, Source coverage, Salary & budget, Exceptions; organized into separately navigable views. Ledger evidence filters by native scope, purpose, category and debit/credit order, with filtered/full CSV and print plus JSON. Source coverage distinguishes known dated anchors, held scopes and unavailable evidence, not just account counts.
- **Wealth/report accuracy:** observed history only; no synthetic starting wealth or interpolated missing days. Conflicting duplicate observations are held. Source-held consolidated net worth/ROI and unsupported values remain N/A. Percentage-point formatting and signed comparative chart baseline corrected.
- **Independent goal forecast:** a no-return baseline alongside an explicitly entered annual-return scenario; initial dedicated funds, monthly additions, annual extras and target. Date and balances are hypothetical, not an assertion of current wealth or a financial posting.
- **Presentation:** bounded modal scrolling, responsive cards/filters, consistent financial precision, right-aligned print numeric columns and repeated headers. Owner authorization and privacy masking apply to private reports and exports; CSV text is safely escaped.

## UAT acceptance evidence

Synthetic PGlite-backed browser run on the final source build passed owner and restricted-member sessions at 390px and 1280px, including report tabs, exact recorded values, JSON/CSV exports, expense comparison, drill-through, print capture, goal calculation, privacy masking and restricted-role denial. Synthetic cash groceries: 12.34 then 25.30 SAR, +12.96 difference; 9.50 SAR card and 5.00 USD cash remain separate. Goal scenario reaches 2,000 SAR on 2027-07-31 with the specified synthetic inputs. Database transaction and account snapshots unchanged; zero writes/apply calls. Actual generated PDF output: native report 2 pages, comparison 1 page, for each viewport. All six rendered pages visually reviewed for alignment, pagination and legibility, with mobile/desktop screenshots inspected. Synthetic evidence is not Hussein's personal financial data.

No live financial totals are certified by this release: a report describes available recorded/source evidence only, and outstanding financial workflows remain in their scheduled phase. The production approval covers this phase's exact tested code, not later enhancement work or database changes.
