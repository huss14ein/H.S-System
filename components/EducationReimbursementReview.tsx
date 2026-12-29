import {useContext,useEffect,useMemo,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {supabase} from '../services/supabaseClient';
import {reviewEducationReimbursement,projectEducationServicePeriod,type EducationInvoice,type EducationReceipt} from '../services/educationReimbursementReview';
const fmt=(n:number|null)=>n===null?'N/A':new Intl.NumberFormat('en-US',{minimumFractionDigits:2,maximumFractionDigits:2}).format(n/100)+' SAR';
type Evidence={status:'reviewed_linkage'|'held';new_cash_posting:false;invoices:EducationInvoice[];receipts:EducationReceipt[]};
export default function EducationReimbursementReview(){
 const auth=useContext(AuthContext),uid=auth?.user?.id,owner=!!uid&&auth?.isAdmin===true;
 const {maskSensitive}=usePrivacyMask();
 const [record,setRecord]=useState<{owner:string,evidence:Evidence}|null>(null),[error,setError]=useState(false),[nonce,setNonce]=useState(0);
 useEffect(()=>{
  setRecord(null);setError(false);
  if(!uid||!owner||maskSensitive||!supabase)return;
  let active=true;
  void supabase.rpc('read_my_education_reimbursement_evidence').then(({data,error})=>{
   if(!active)return;
   if(error||!data||data.new_cash_posting!==false||!Array.isArray(data.invoices)||!Array.isArray(data.receipts)){setError(true);return;}
   setRecord({owner:uid,evidence:data as Evidence});
  });
  return()=>{active=false};
 },[owner,uid,maskSensitive,nonce]);
 const evidence=record?.owner===uid?record?.evidence:null;
 const reviewed=useMemo(()=>{try{
  return evidence?.status==='reviewed_linkage'&&(evidence.invoices.length||evidence.receipts.length)?reviewEducationReimbursement(evidence.invoices,evidence.receipts):null;
 }catch{return null}},[evidence]);
 if(!owner)return null;
 const servicePeriods=reviewed?Array.from(new Set(reviewed.rows.flatMap(i=>i.servicePeriodStart&&i.servicePeriodEnd?[i.servicePeriodStart+'|'+i.servicePeriodEnd]:[]))).map(key=>{const [start,end]=key.split('|');return projectEducationServicePeriod(reviewed.rows,start,end)}):[];
 const today=new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Riyadh',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
 return <section aria-label="Education reimbursement review" className="section-card p-4 space-y-3 min-w-0">
  <h2 className="text-lg font-semibold">Education reimbursement</h2>
  <p className="text-sm">Employer reimbursements linked to existing booked school expenses. Receipts reduce the open eligible claim; any confirmed excess allowance is separate from reimbursement. No extra income or payment is posted.</p>
  {maskSensitive?<p>Reimbursement amounts hidden in privacy mode.</p>:<>
  {!reviewed?<p role="status">{error||evidence?.status==='held'?'Source evidence unavailable or changed; claims and recovery totals held.':evidence?'No reviewed education claims available. This does not imply no school spending or reimbursement.':'Waiting for reviewed evidence.'}</p>:<>
   <div className="grid grid-cols-2 sm:grid-cols-3 gap-2">{[['Original paid expenses',reviewed.paidMinor],['Employer cash received',reviewed.receivedMinor],['Matched reimbursement',reviewed.matchedMinor],['Pending eligible claims',reviewed.pendingMinor],['Confirmed additional allowance',reviewed.confirmedExcessAllowanceMinor],['Unallocated receipt — review',reviewed.unallocatedReceiptMinor]].map(([l,n])=><div key={String(l)} className="rounded-xl border bg-slate-50 p-3 text-slate-900 min-w-0"><p className="text-xs">{l}</p><strong className="tabular-nums break-all">{fmt(n===null?null:Number(n))}</strong></div>)}</div>
   <p className="text-xs text-slate-600">Only reviewed linkages shown. Cash actually received and eligible claims remain different; unsettled amounts are not cash or additional wealth.</p>
   {servicePeriods.length>0&&<section aria-label="Education service period allocation" className="rounded-lg border border-blue-200 p-3 space-y-2"><h3 className="font-semibold">Education service-period allocation</h3><p className="text-xs">Service period is a planning attribution, not a new cash outflow. The original paid date and actual reimbursement stay unchanged.</p>{servicePeriods.map(p=><p key={p.periodStart+'|'+p.periodEnd} className="text-sm">{p.periodStart} – {p.periodEnd}: {fmt(p.allocatedServiceMinor)}{p.overlappingUnallocatedMinor>0?' · overlap held '+fmt(p.overlappingUnallocatedMinor):''}</p>)}</section>}
   {reviewed.rows.map(row=><article key={row.id} className="rounded-lg border p-3 text-sm"><p>School expense · {row.postedOn} · {fmt(row.paidMinor)}</p>{row.servicePeriodStart&&row.servicePeriodEnd&&<p className="text-blue-700">Applies to school service period {row.servicePeriodStart} – {row.servicePeriodEnd}. Original cash date stays {row.postedOn}; no duplicate expense.</p>}<p>Eligible {fmt(row.eligibleMinor)} · matched {fmt(row.matchedMinor)} · pending {fmt(row.pendingMinor)}</p>{!!row.reviewOn&&!!row.pendingMinor&&<p className={row.reviewOn<=today?'text-amber-800 font-semibold':'text-slate-600'}>{row.reviewOn<=today?'Follow-up due':'Review on'}: {row.reviewOn}</p>}</article>)}
  </>}
  <button type="button" className="btn-outline" onClick={()=>setNonce(n=>n+1)}>Refresh education evidence</button>
  </>}
 </section>;
}
