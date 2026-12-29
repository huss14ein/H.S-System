import {useContext,useMemo,useState} from 'react';
import {DataContext} from '../context/DataContext';
import {AuthContext} from '../context/AuthContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {buildRecordedExpenseClassificationReview,type ClassificationReviewRow} from '../services/recordedExpenseClassification';
const reasonText:Record<ClassificationReviewRow['reason'],string>={
 financial_lifecycle_review:'Installment, transfer or recovery lifecycle evidence required',
 budget_category_missing:'Budget assignment not confirmed',
 multiple_recorded_categories:'Same label has conflicting recorded categories',
 consistent_history_candidate:'Recorded history candidate, not source-confirmed',
 insufficient_evidence:'Insufficient evidence to classify purpose',
};
const amount=(minor:string)=>{const n=BigInt(minor),a=n<0n?-n:n;return (n<0n?'-':'')+String(a/100n)+'.'+String(a%100n).padStart(2,'0');};
export default function RecordedExpenseClassificationReview(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),{maskSensitive}=usePrivacyMask(),owner=auth?.isAdmin===true?auth.user?.id:null;
 const currentYear=new Date().getFullYear(),[year,setYear]=useState(currentYear),[expanded,setExpanded]=useState(false);
 const ready=!!owner&&!!ctx?.data&&!ctx.loading&&!ctx.isBackgroundSyncing&&!maskSensitive;
 const review=useMemo(()=>ready&&owner&&ctx?.data?buildRecordedExpenseClassificationReview(ctx.data,owner,year):null,[ready,owner,ctx?.data,year]);
 if(!owner)return null;
 return <section className="section-card p-3 min-w-0 space-y-2" aria-label="Recorded expense classification review"><div className="flex flex-wrap items-center gap-2 justify-between"><h2 className="font-semibold">Recorded expense classification review</h2>{!maskSensitive&&<label className="text-sm">Year <select className="input-base" value={year} onChange={e=>setYear(Number(e.target.value))}>{Array.from({length:6},(_,i)=>currentYear-i).map(y=><option key={y}>{y}</option>)}</select></label>}</div>
 <p className="text-sm">Item purpose and budget assignment are distinct. An existing budget stays recorded, even when the purchase purpose needs evidence. Similar merchant history suggests review only; no automatic recategorization, no additional spending.</p>
 {maskSensitive?<p>Classification details hidden in privacy mode.</p>:!review?<p role="status">Recorded review unavailable while financial data loads.</p>:<>
 <div className="grid grid-cols-2 sm:grid-cols-3 gap-2"><div className="rounded-lg bg-amber-50 text-amber-950 border border-amber-200 p-3"><strong className="block text-xl">{review.rows.length}</strong><span className="text-xs">Recorded rows to review</span></div><div className="rounded-lg bg-blue-50 text-blue-950 border border-blue-200 p-3"><strong className="block text-xl">{review.rows.filter(x=>x.budget!==null).length}</strong><span className="text-xs">Already budget mapped</span></div><div className="rounded-lg p-3 bg-slate-100 border border-slate-200 text-slate-950"><strong className="block text-xl">{review.unresolvedScope}</strong><span className="text-xs">Held invalid / duplicate</span></div></div>
 <p className="text-xs">Recorded ledger scope only. This does not certify complete issuer coverage.</p>
 <button type="button" className="btn-outline text-sm" aria-expanded={expanded} onClick={()=>setExpanded(x=>!x)}>{expanded?'Hide review details':'Show review details'}</button>
 {expanded&&<div className="space-y-2">{review.rows.map(r=><article key={r.id} className="border rounded-lg p-3 break-words min-w-0"><div className="flex flex-wrap justify-between gap-2"><h3 className="font-medium">{r.description}</h3><span className="tabular-nums font-semibold">{amount(r.signedMinor)} {r.currency}</span></div><p className="text-xs">{r.date} · Recorded budget: {r.budget??'N/A'} · Recorded purpose: {r.category||'Uncategorized'}</p><p className="text-sm text-amber-700 dark:text-amber-300">{reasonText[r.reason]}</p>{r.candidate&&<p className="text-sm">Possible purpose: {r.candidate} ({r.matches} comparable recorded rows). Review source first.</p>}</article>)}</div>}
 </>}
 </section>;
}
