import {useContext,useEffect,useMemo,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {DataContext} from '../context/DataContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {buildExceptionalCashflowBridge,exceptionalCashKindLabel} from '../services/exceptionalCashflowBridge';
const localDate=(d:Date)=>`${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`;
function windowNow(){const now=new Date();return {from:localDate(new Date(now.getFullYear(),now.getMonth(),1)),to:localDate(now)};}
/** Independent, private, posted-date report. No memo/offset/receivable, no FX conversion and no write. */
export default function ActualDatedExceptionMovementPanel(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),{maskBalance,maskSensitive}=usePrivacyMask(),uid=auth?.user?.id,admin=!!uid&&auth?.userRole?.toLowerCase()==='admin';
 const [{from,to},setWindow]=useState(windowNow);useEffect(()=>setWindow(windowNow()),[uid]);
 const bridge=useMemo(()=>admin&&ctx?.data?buildExceptionalCashflowBridge(ctx.data.transactions??[],ctx.data.accounts??[],uid,from,to,ctx.data.originalRefundAttributions):null,[admin,ctx?.data,uid,from,to]);
 if(!admin)return null;
 const amount=(v:string,c:string)=>maskBalance(`${v} ${c}`);
 return <section className="section-card p-3 space-y-2 min-w-0 break-words" aria-label="Actual posted-date exceptional movements"><h2 className="font-semibold">Actual posted-date exceptional movements</h2><p className="text-sm">Approved owner account postings, by their recorded dates. Bank cash and credit-card liability movements are separate, native currency amounts are not converted or added together. Original purchase-cycle budget attribution, reimbursements due, noncash offsets and source-only receipts remain separate.</p>
 {!maskSensitive&&<div className="grid grid-cols-1 sm:grid-cols-2 gap-2"><label>Posted date from<input className="input-base" type="date" value={from} onChange={e=>setWindow(w=>({...w,from:e.target.value}))}/></label><label>Posted date through<input className="input-base" type="date" value={to} onChange={e=>setWindow(w=>({...w,to:e.target.value}))}/></label></div>}
 {bridge===null?<p role="status">Source ledger unavailable; no totals assumed.</p>:!from||!to||from>to?<p role="alert">Choose a valid posted-date range.</p>:<>{bridge.held>0&&<p role="alert">{bridge.held} unresolved or duplicate book occurrences excluded; known movements below are not a complete consolidated total.</p>}{bridge.complete&&!bridge.lines.length&&<p>No qualifying approved owner account postings in this date window.</p>}{bridge.lines.map(l=><article key={`${l.currency}:${l.effect}:${l.kind}`} className="border rounded p-2 min-w-0 space-y-1"><h3 className="font-medium">{exceptionalCashKindLabel[l.kind]} · {l.currency} · {l.effect==='cash_account'?'Cash account movement':'Credit-card liability movement'}</h3><p>{l.count} approved ledger {l.count===1?'occurrence':'occurrences'} · Debits {amount(l.debits,l.currency)} · Credits {amount(l.credits,l.currency)} · Net signed account effect {amount(l.net,l.currency)}</p>{l.effect==='card_liability'&&<p className="text-xs">Card credit reduces liability; it is not a bank cash receipt.</p>}</article>)}</>}
 <p className="text-xs">Not additional earned income, spend, saved cash, receivable or net worth. Pending, rejected, shared/private other-owner, unsupported currency and unlinked source-only evidence do not become new financial postings.</p></section>;
}
