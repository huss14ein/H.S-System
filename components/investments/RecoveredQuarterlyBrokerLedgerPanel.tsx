import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
type Row=Record<string,unknown>;
const list=(v:unknown):Row[]=>Array.isArray(v)?v as Row[]:[];
const exactMinor=(v:unknown)=>{const s=String(v);if(!/^-?\d+$/.test(s))return 'N/A';const n=BigInt(s),a=n<0n?-n:n;return `${n<0n?'-':''}SAR ${(a/100n).toLocaleString('en-US')}.${(a%100n).toString().padStart(2,'0')}`;};
export default function RecoveredQuarterlyBrokerLedgerPanel(){const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();return auth?.user?.id&&auth.isAdmin===true&&auth.isApproved===true&&!maskSensitive?<OwnerRecoveredQuarterlyBrokerLedgerPanel key={auth.user.id}/>:null;}
function OwnerRecoveredQuarterlyBrokerLedgerPanel(){
 const auth=useContext(AuthContext),uid=auth?.user?.id;const {maskBalance,maskSensitive}=usePrivacyMask();const [rows,setRows]=useState<Row[]>([]);
 useEffect(()=>{let active=true;setRows([]);if(uid&&supabase)void supabase.rpc('read_my_recovered_quarterly_broker_ledgers').then(({data,error})=>{if(active&&!error&&Array.isArray(data))setRows(data as Row[]);});return()=>{active=false;};},[uid]);
 if(!rows.length)return null;
 const money=(v:unknown)=>maskBalance(exactMinor(v));
 return <section aria-label="Quarterly broker economic source ledger" className="rounded-xl border border-indigo-200 bg-white p-3 space-y-3 text-sm min-w-0 break-words"><h3 className="font-semibold">Quarterly broker · reconciled source cash and positions</h3>{rows.map((r,i)=><article key={String(r.account_id??i)} className="space-y-2">{r.status==='stale'?<p role="alert">Source ledger changed; reconciliation requires new review.</p>:<>
 <p>{String(r.issued_rows)} issuer occurrences + {String(r.app_rows)} owner app cash movements through {String(r.cash_history_through)}. No Q4 statement asserted.</p>
 <p>Issuer posted {money(r.posted_minor)} · unsettled at cutoff {money(r.pending_at_cutoff_minor)} · current source cash {money(r.cash_minor)}</p>
 <p>Cash correction {money(r.prior_book_cash_minor)} → {money(r.cash_minor)}; source trade settlement corrections {money(r.settlement_correction_minor)} and separately retained issuer funding {money(r.unlinked_source_funding_minor)}. No balancing transaction or assumed funding origin.</p>
 <p>Owner dated market {money(r.mark_minor)} · net assets {money(r.nav_minor)} · source position cost {money(r.cost_minor)} · purchasing power {money(r.buying_power_minor)}.</p>
 <p>Individual marks captured separately {money(r.component_mark_minor)} · aggregate snapshot difference {money(r.component_mark_difference_minor)}. No invented per-position allocation.</p>
 {!!list(r.owner_confirmed_source_routes).length&&<div className="rounded-lg border border-slate-200 p-2"><p className="font-semibold">Owner-confirmed native funding origin</p>{list(r.owner_confirmed_source_routes).map(x=><p key={String(x.broker_transaction_id)}>{maskSensitive?'••••':String(x.bank_name)} · {maskSensitive?'••••':String(x.source_date)} · {money(x.amount_minor)}. Existing source deposit, no added cash or capital.</p>)}<p>Remaining unlinked source funding {money(r.unlinked_funding_minor)}. Original raw bank relationship preserved for audit.</p></div>}
 <p>Current quantities and cash verified; source funding origins, pre-statement acquisition history, lifetime realized/ROI and later individual fill/fee breakdown remain separate and held. Existing book trade quantities for later cash rows are not source execution quotes.</p>
 <details><summary>Current source positions ({list(r.positions).length})</summary>{list(r.positions).map(p=><p key={String(p.symbol)}>{maskSensitive?'••••':String(p.symbol)} · {maskBalance(String(p.quantity))} units · source cost {money(p.cost_minor)} · individual mark {money(p.mark_minor)} · reported average {maskBalance(String(p.displayed_average))}</p>)}</details>
 <details><summary>Issued source movements ({list(r.rows).length})</summary>{list(r.rows).map(p=><p key={String(p.ordinal)}>{String(p.date)} · {String(p.kind)} · {maskSensitive?'••••':String(p.symbol)} · {money(p.amount_minor)}{p.quantity?<span> · {maskBalance(String(p.quantity))} units</span>:null} · settlement {String(p.settle)}</p>)}</details>
 <details><summary>Later app cash movements ({list(r.app_cash_rows).length})</summary>{list(r.app_cash_rows).map(p=><p key={String(p.book_id)}>{String(p.date)} {String(p.time)} · {maskSensitive?'••••':String(p.symbol)} · {money(p.amount_minor)} · balance {money(p.running_minor)}</p>)}</details>
 </>}</article>)}</section>;
}
