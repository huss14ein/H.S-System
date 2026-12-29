import {usePrivacyMask} from '../context/PrivacyContext';
import {type SourceRecoveryReport,formatSourceMinor,completeWalletAuthority,exactSourceCarryingReturn} from '../hooks/useSourceNativeRecovery';
export function SourceNativeRecoveryPanel({reports}:{reports:SourceRecoveryReport[]}){
 const {maskBalance}=usePrivacyMask();
 const money=(value:string|null|undefined)=>maskBalance(formatSourceMinor(value??null));
 return <div className="space-y-4">
 {reports.map(r=>{const authority=completeWalletAuthority(r),carryingReturn=exactSourceCarryingReturn(r);return <section key={r.account_id} aria-label={r.source_type==='wallet'?'Reconstructed source wallet':'Dated broker source'} className="space-y-3 rounded-xl border border-slate-200 bg-white p-4">
 <h2 className="font-semibold text-lg">{r.account_name} · {authority?'Complete provider account ledger':'source review'}</h2><p className="text-sm text-slate-600">Source cutoff {r.cutoff}. {r.hold_reason} No additional financial posting or current market ROI.</p>{authority&&<p className="text-sm text-emerald-700" role="status">Provider-native account economics reconciled: {authority.native_rows} source movements, {authority.source_contracts} source-native contract groups. Account cash drift {money(authority.cash_drift_minor)}. Global bank-origin, legal terms and market ROI held separately.</p>}
 {!r.valid?<p role="alert">Source evidence incomplete — reconciliation held.</p>:<>
 <dl className="grid grid-cols-1 sm:grid-cols-2 gap-2">
 <div><dt>Source cash</dt><dd>{money(r.cash_minor)}</dd></div>
 {r.source_type==='wallet'?<>
 <div><dt>Outstanding source principal</dt><dd>{money(r.principal_minor)}</dd></div>
 <div><dt>Net realized source profit</dt><dd>{money(r.realized_minor)}</dd></div>
 <div><dt>Net wallet funding, not household capital</dt><dd>{money(r.funding_minor)}</dd></div>
 <div><dt>Statement carrying value</dt><dd>{money(r.carrying_minor)}</dd></div>
 <div><dt>Exact carrying return (not market ROI)</dt><dd>{carryingReturn?<><span>{maskBalance(carryingReturn.display)} <span className="text-xs text-slate-600">(display rounded)</span></span><details className="text-xs break-words"><summary>Exact return calculation</summary>{maskBalance(carryingReturn.exact)}</details></>:'N/A'}</dd></div>
 <div><dt>Projected profit excluded</dt><dd>{money(r.projected_profit_minor)}</dd></div>
 {authority&&<>
 <div><dt>Stored account cash (source-derived)</dt><dd>{money(authority.stored_cash_minor)}</dd></div>
 <div><dt>Net funded contract principal (not household capital)</dt><dd>{money(authority.net_funded_contract_minor)}</dd></div>
 <div><dt>Principal returned</dt><dd>{money(authority.returned_principal_minor)}</dd></div>
 <div><dt>Gross realized profit</dt><dd>{money(authority.gross_profit_minor)}</dd></div>
 <div><dt>Agency fees</dt><dd>{money(authority.fee_minor)}</dd></div>
 <div><dt>VAT</dt><dd>{money(authority.vat_minor)}</dd></div>
 <div><dt>All received principal + net profit</dt><dd>{money(authority.all_receipts_minor)}</dd></div>
 <div><dt>Receipts on outstanding source contracts</dt><dd>{money(authority.active_receipts_minor)}</dd></div>
 <div><dt>Remaining contractual future amount (not current value)</dt><dd>{money(authority.reported_remaining_future_total_minor)}</dd></div>
 </>}
 </>:<>
 <div><dt>Last issued posted cash</dt><dd>{money(r.posted_minor)}</dd></div><div><dt>Pending issued statement settlement</dt><dd>{money(r.pending_minor)}</dd></div>
 <div><dt>Book-only later cash bridge, unverified execution</dt><dd>{money(r.conditional_book_minor)}</dd></div>
 <div><dt>Dated owner aggregate market mark</dt><dd>{money(r.mark_minor)}</dd></div>
 </>}
 </dl>
 {r.wallet_route_review&&<section aria-label="Reviewed reciprocal wallet source relationships" className="rounded-lg border border-slate-200 p-3 text-sm"><h3 className="font-semibold">{r.wallet_route_review.reviewed_routes}/{r.wallet_route_review.external_routes} reviewed source routes · {r.wallet_route_review.held_routes} held</h3><p>Issuer-named bank receipts: {money(r.wallet_route_review.issuer_receipts_minor)}. Owner-confirmed existing book funding: {money(r.wallet_route_review.owner_book_funding_minor)}. {r.wallet_route_review.owner_native_count?<>Owner-confirmed native bank deposits: {money(r.wallet_route_review.owner_native_funding_minor??null)} ({r.wallet_route_review.owner_native_count} source pairs). </>:null}Evidence only; no new bank posting. {authority?'External bank-origin and household capital review remains separate from the reconciled provider account.':'Full financial-account closure held.'}</p></section>}
 {r.wallet_cache_audit&&<section aria-label="Reviewed native wallet cache" className="rounded-lg border border-slate-200 p-3 text-sm"><h3 className="font-semibold">Source-derived wallet cache correction</h3><p>{money(r.wallet_cache_audit.before_cash_minor)} → {money(r.wallet_cache_audit.after_cash_minor)}; {r.wallet_cache_audit.mapped_count}/{r.wallet_cache_audit.source_group_count} reviewed existing contract principals: {money(r.wallet_cache_audit.mapped_principal_minor)}. No new cash, trades, capital or historic payout postings. {authority?'Existing legal records mapped where proven; the provider source ledger covers all source contract identities separately.':'Remaining source groups, bank routes and overall account closure held.'}</p></section>}
 {authority&&<section aria-label="Excluded legacy wallet economics" className="rounded-lg border border-slate-200 p-3 text-sm"><h3 className="font-semibold">{authority.outstanding_contracts} outstanding · {authority.fully_returned_contracts} fully returned · {authority.cancelled_contracts} cancelled</h3><p>{authority.legacy_audited_count} legacy positions, movements, schedules, events and adjustment audit records retained unchanged except the separately reviewed cache principal correction. They are excluded from this account’s source-native economic totals. {authority.mapped_legal_contracts} reviewed legacy contract mappings; {authority.source_contracts_without_legal_mapping} provider-native identities have no verified legacy legal mapping. Legal face, maturity, external origin and overall investment ROI remain held; no legal terms inferred.</p></section>}
 {r.contracts.length>0&&<details aria-label="Source contract groups"><summary>{r.contracts.length} source contract groups (not legal maturity or face)</summary><ul className="space-y-1">{r.contracts.map(c=><li key={c.label} className="break-words">{c.label} · funded {money(c.funded_minor)} · returned principal {money(c.returned_minor)} · principal outstanding {money(c.principal_minor)} · gross profit {money(c.profit_minor)} · fee {money(c.fee_minor)} · VAT {money(c.vat_minor)}</li>)}</ul></details>}
 {r.holdings.length>0&&<details aria-label="Dated source holdings"><summary>{r.holdings.length} owner-source current holdings (historic cost remains held)</summary><ul>{r.holdings.map(h=><li key={h.symbol}>{h.symbol}: {maskBalance(h.quantity)}</li>)}</ul></details>}
 <details aria-label="Native source transactions"><summary>{r.rows.length} immutable source movements</summary><ul className="space-y-1">{r.rows.map(x=><li key={x.ordinal} className="break-words">{x.date} · {x.kind} {x.label??''} · {money(x.amount_minor)} {r.source_type==='wallet'?' · Running cash '+money(x.running_minor):''}{x.quantity?' · Quantity '+maskBalance(x.quantity):''}</li>)}</ul></details>
 </>}
 </section>})}
 </div>;
}
