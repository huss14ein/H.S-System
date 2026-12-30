import PurchaseDecisionAssistant from './PurchaseDecisionAssistant';
import {useContext,useEffect,useMemo,useRef,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {DataContext} from '../context/DataContext';
import {resolveMonthStartDayFromData} from '../utils/financialMonth';
import {salaryFiscalYearOfDate} from '../services/salaryFiscalYear';
import {projectSalaryBudgetPlan,type SalaryBudgetPlan} from '../services/salaryBudgetPlanReview';
import {detailedBudgetCategoryGuide} from '../services/budgetCategoryGuide';
import {buildSalaryBudgetPlanReport,salaryBudgetPlanReportHtml,type SalaryPlanActualScope} from '../services/salaryBudgetPlanReport';
import {reviewEducationReimbursement,type EducationInvoice,type EducationReceipt} from '../services/educationReimbursementReview';
import {openHtmlForPrint} from '../services/reportingEngine';
import {supabase} from '../services/supabaseClient';
import InfoHint from './InfoHint';
import EarmarkedCommitmentReview from './EarmarkedCommitmentReview';
import EarmarkedFundingIntents from './EarmarkedFundingIntents';
import {activeSalaryPlanChanged,riyadhToday} from '../hooks/useCurrentActiveSalaryPlan';
const money=(v:number)=>new Intl.NumberFormat('en-US',{minimumFractionDigits:2,maximumFractionDigits:2}).format(v/100)+' SAR';
const usd=(v:number)=>new Intl.NumberFormat('en-US',{minimumFractionDigits:2,maximumFractionDigits:2}).format(v/100)+' USD';
type Response={status:'reviewed_not_applied'|'active_policy'|'held_revision_conflict'|'not_available';plan?:SalaryBudgetPlan;plan_digest?:string};
type Scope=SalaryPlanActualScope;
const strictMoney=(value:string|null|undefined)=>typeof value==='string'&&/^-?\d+$/.test(value)&&Number.isSafeInteger(Number(value))?money(Number(value)):'N/A';
export default function SalaryBudgetPlanReview({reportOnly=false}:{reportOnly?:boolean}={}){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),{maskSensitive}=usePrivacyMask();
 const uid=auth?.user?.id,owner=!!uid&&auth?.isAdmin===true,day=resolveMonthStartDayFromData(ctx?.data);
 const [educationSource,setEducationSource]=useState<{uid:string;invoices:EducationInvoice[]}|null>(null);
 const [year,setYear]=useState(()=>salaryFiscalYearOfDate(new Date(),day)),[source,setSource]=useState<{uid:string;year:number;response:Response}|null>(null),[error,setError]=useState(false),[month,setMonth]=useState(0),[nonce,setNonce]=useState(0),[confirmation,setConfirmation]=useState(false),[busy,setBusy]=useState(false),[actionMessage,setActionMessage]=useState(''),[actual,setActual]=useState<{uid:string;year:number;date:string;scope:Scope}|null>(null);
 useEffect(()=>{setYear(salaryFiscalYearOfDate(new Date(),day));setMonth(0);},[uid,day]);
 useEffect(()=>{
  setSource(null);setError(false);setMonth(0);setActual(null);setConfirmation(false);
  if(!owner||!uid||maskSensitive||!supabase)return;
  let cancelled=false;
  void supabase.rpc('read_my_salary_budget_plan_review',{p_year:year}).then(({data,error})=>{
   if(cancelled)return;
   if(error){setError(true);return;}
   setSource({uid,year,response:data as Response});
  });
  return ()=>{cancelled=true;};
 },[owner,uid,year,maskSensitive,nonce]);
 useEffect(()=>{setEducationSource(null);if(!owner||!uid||maskSensitive||!supabase)return;let live=true;void supabase.rpc('read_my_education_reimbursement_evidence').then(({data,error})=>{if(!live||error||data?.status!=='reviewed_linkage'||data?.new_cash_posting!==false||!Array.isArray(data.invoices)||!Array.isArray(data.receipts))return;try{reviewEducationReimbursement(data.invoices as EducationInvoice[],data.receipts as EducationReceipt[]);setEducationSource({uid,invoices:data.invoices});}catch{}});return()=>{live=false;};},[owner,uid,maskSensitive]);
 const [draft,setDraft]=useState<SalaryBudgetPlan|null>(null),[draftError,setDraftError]=useState(''),[draftConfirm,setDraftConfirm]=useState(false),[draftBusy,setDraftBusy]=useState(false);
 const draftReadGeneration=useRef(0);
 useEffect(()=>{draftReadGeneration.current++;setDraft(null);setDraftError('');setDraftConfirm(false);},[uid,year,day,maskSensitive]);
 const draftProjection=useMemo(()=>{try{return draft?projectSalaryBudgetPlan(draft):null;}catch{return null;}},[draft]);
 const loadPrivatePlan=async(file:File|undefined)=>{
   const generation=++draftReadGeneration.current;setDraft(null);setDraftError('');setDraftConfirm(false);
   if(!file)return;
   if(file.size>65536){setDraftError('The plan file exceeds 64 KB.');return;}
   try{
     const parsed=JSON.parse(await file.text()) as SalaryBudgetPlan;
     if(parsed.year!==year||parsed.monthStartDay!==day)throw Error('Plan year and cycle must match the selected financial calendar.');
     projectSalaryBudgetPlan(parsed);if(generation===draftReadGeneration.current)setDraft(parsed);
   }catch(e){if(generation===draftReadGeneration.current)setDraftError(e instanceof Error?e.message:'Invalid plan.');}
 };
 const stageDraft=async()=>{
   if(!uid||!owner||maskSensitive||!draft||draft.year!==year||draft.monthStartDay!==day||!draftConfirm||!draftProjection||!supabase||draftBusy)return;
   setDraftBusy(true);setDraftError('');
   try{
     const r=await supabase.rpc('stage_my_salary_budget_plan_review',{p_plan:draft,p_confirmed:true});
     if(r.error||r.data?.ok!==true||r.data?.new_cash_posting!==false||r.data?.effective_from!==draftProjection.start||r.data?.effective_through!==draftProjection.end)throw Error(r.error?.message??'Plan staging not verified.');
     setDraft(null);setDraftConfirm(false);setNonce(n=>n+1);setActionMessage('Exact private fiscal plan saved for review; activation remains separate.');
   }catch(e){setDraftError(e instanceof Error?e.message:'Plan staging not confirmed.');}finally{setDraftBusy(false);}
 };
 const review=source?.uid===uid&&source?.year===year?source.response:null;
 const active=review?.status==='active_policy';
 const plan=review&&['reviewed_not_applied','active_policy'].includes(review.status)?review.plan:null;
 const projection=useMemo(()=>{try{return plan?projectSalaryBudgetPlan(plan):null;}catch{return null;}},[plan]);
 const cycle=projection?.months[month],asOf=cycle?(cycle.start>riyadhToday()?cycle.start:cycle.end<riyadhToday()?cycle.end:riyadhToday()):null;
 useEffect(()=>{
  setActual(null);if(!active||!uid||!owner||maskSensitive||!supabase||!asOf)return;
  let cancelled=false;void supabase.rpc('read_my_active_salary_budget_scope',{p_date:asOf}).then(({data,error})=>{
   if(!cancelled&&!error&&data)setActual({uid,year,date:asOf,scope:data as Scope});
  });return()=>{cancelled=true};
 },[active,uid,owner,maskSensitive,asOf,year]);
 const scope=actual&&actual.uid===uid&&actual.year===year&&actual.date===asOf?actual.scope:null;
 const activate=async()=>{
  if(!supabase||!owner||!confirmation||busy||review?.status!=='reviewed_not_applied'||!review.plan_digest)return;
  setBusy(true);setActionMessage('');
  try{
   const r=await supabase.rpc('activate_my_salary_budget_plan_review',{p_year:year,p_digest:review.plan_digest,p_confirmed:true});
   if(r.error||r.data?.ok!==true||r.data?.new_cash_posting!==false)throw Error();
   setActionMessage('Exact approved policy activated; no money moved.');setNonce(n=>n+1);window.dispatchEvent(new Event(activeSalaryPlanChanged));
  }catch{setActionMessage('Activation not confirmed. Refresh the exact reviewed plan before retrying.');}finally{setBusy(false);setConfirmation(false);}
 };
 if(!owner)return null;
 const exportReport=(mode:'json'|'print')=>{if(maskSensitive||!plan||!review||!projection)return;const report=buildSalaryBudgetPlanReport(plan,month,active?'active_policy':'reviewed_not_applied',scope,asOf,educationSource?.uid===uid?educationSource.invoices:null);if(mode==='print'){if(!openHtmlForPrint(salaryBudgetPlanReportHtml(report)))setActionMessage('Print unavailable. Allow pop-ups and retry.');return;}const url=URL.createObjectURL(new Blob([JSON.stringify(report,null,2)],{type:'application/json'})),a=document.createElement('a');a.href=url;a.download=`finova-budget-FY${year}-${report.cycleStart}.json`;a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);};
 return <section className="section-card p-4 space-y-4 min-w-0" aria-label="Salary-cycle plan review">
  <header><p className="text-xs uppercase font-semibold tracking-widest text-blue-600">Finova · Cash flow planning</p><h2 className="text-xl font-bold">Financial-year plan review</h2><p className="text-sm text-slate-600">Prospective planned amounts, not booked expenses, verified cash, or investment instructions. A reviewed plan does not change budget enforcement until explicitly activated; an active policy governs its exact fiscal year.</p></header>
  {maskSensitive?<p>Plan amounts hidden in privacy mode.</p>:<>
   <label className="block text-sm font-medium">Financial year<select aria-label="Financial year" value={year} onChange={e=>setYear(Number(e.target.value))} className="input-base ml-2">{[salaryFiscalYearOfDate(new Date(),day)-1,salaryFiscalYearOfDate(new Date(),day),salaryFiscalYearOfDate(new Date(),day)+1].map(y=><option key={y}>{y}</option>)}</select></label>
   {!projection||!plan?<><p role="status">{error?'Plan evidence unavailable.':source?'No valid owner-reviewed plan for this year, or activation revision held.':'Waiting for plan evidence.'}</p>
   {!reportOnly&&review?.status==='not_available'&&<section aria-label="Review a private fiscal plan" className="rounded-xl border p-3 space-y-2">
     <h3 className="font-semibold">Import and review a private fiscal plan</h3>
     <p className="text-xs text-slate-600">Select the approved JSON file. Nothing leaves the browser before you explicitly save the preview. This creates a prospective review only; it does not activate budgets or post money.</p>
     <label className="block text-sm">Private budget plan JSON<input type="file" accept="application/json,.json" disabled={draftBusy} onChange={e=>void loadPrivatePlan(e.target.files?.[0])} className="block w-full text-sm"/></label>
     {draftError&&<p role="alert">{draftError}</p>}
     {draftProjection&&draft&&<div className="space-y-2">
       <p className="font-semibold">FY {draftProjection.year}: {draftProjection.start} – {draftProjection.end}</p>
       <p>{draft.salaryProvisional?'Provisional salary':'Reviewed salary reference'}: {money(draft.salaryMinor)}; annual planned total {money(draftProjection.annualTotalMinor)}. No booked cash.</p>
       <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">{draftProjection.allocations.map(a=><article key={a.key} className="rounded border p-2"><p>{a.label}</p><strong className="tabular-nums">{money(a.minor)}</strong> · {a.kind==='annual_envelope'?'annual':'per cycle'}{a.provisional?' · provisional':''}</article>)}</div>
       <section aria-label="Imported investment targets"><h4 className="font-semibold">Investment contributions per cycle</h4>{draft.investments.map(i=><p key={i.key}>{i.label}: {usd(i.minorUsd)}</p>)}<p>Planning FX: {(draft.planningSarPerUsdHundredths/100).toFixed(2)} SAR/USD · estimated allocation {money(draftProjection.investSarMinor)} per cycle.</p></section>
       <section aria-label="Imported funding commitments"><h4 className="font-semibold">Dated commitments</h4>{draftProjection.commitments.map(c=><p key={c.key}>{c.label} · {c.dueDate} · {money(c.plannedDueMinor)} ({c.basis}){c.flexibilityNote?' · '+c.flexibilityNote:''}</p>)}</section>
       {draft.referenceCash&&<p className="text-amber-800">Planning reference only: {money(draft.referenceCash.minor)} at {draft.referenceCash.asOf}; not verified cash or spendable balance.</p>}
       <label className="flex gap-2"><input type="checkbox" checked={draftConfirm} disabled={draftBusy} onChange={e=>setDraftConfirm(e.target.checked)}/>I reviewed these exact amounts and fiscal dates; save this prospective plan only.</label>
       <button type="button" className="btn-primary" disabled={!draftConfirm||draftBusy} onClick={()=>void stageDraft()}>Save reviewed fiscal plan</button>
     </div>}
   </section>}
   {actionMessage&&<p role="status">{actionMessage}</p>}</>:<>
    <p className="rounded-lg bg-blue-50 text-blue-950 p-3 font-medium">FY {projection.year}: {projection.start} – {projection.end} · {active?'Active fiscal policy':'Reviewed, not applied'}</p>
    <p className="text-sm">Provisional salary: {money(plan.salaryMinor)} per cycle. USD contributions use the planning rate only; actual conversion and fees are not assumed.</p>
    <label className="block text-sm">Financial cycle<select aria-label="Financial cycle" className="input-base w-full" value={month} onChange={e=>setMonth(Number(e.target.value))}>{projection.months.map((m,i)=><option value={i} key={m.start}>{m.start} – {m.end}</option>)}</select></label>
    <div className="grid grid-cols-2 sm:grid-cols-3 gap-2">
     {[['Living',projection.months[month].livingMinor],['Annual envelope funding',projection.months[month].annualFundingMinor],['Savings and reserve funding',projection.months[month].savingsMinor],['Investment plan',projection.investSarMinor],['Conditional remainder',projection.months[month].conditionalRemainderMinor],['Annual envelope total',projection.annualEnvelopeMinor]].map(([label,amount])=><div className="rounded-xl border bg-slate-50 p-3 text-slate-900 min-w-0" key={String(label)}><p className="text-xs">{label}</p><p className="font-semibold tabular-nums break-words">{money(Number(amount))}</p></div>)}
    </div>
    {!reportOnly&&!active&&review?.plan_digest&&<div className="rounded-xl border p-3 space-y-2"><label className="flex gap-2 items-start"><input type="checkbox" checked={confirmation} disabled={busy} onChange={e=>setConfirmation(e.target.checked)}/>I confirm this exact reviewed fiscal plan, not a transfer or an investment order.</label><button className="btn-primary" disabled={!confirmation||busy} onClick={()=>void activate()}>Activate reviewed budget policy</button></div>}
    {actionMessage&&<p role="status">{actionMessage}</p>}
    {active&&<section aria-label="Active salary budget evidence" className="rounded-xl border p-3 space-y-2"><h3 className="font-semibold">Approved cap vs actual recorded source</h3><p className="text-xs">As-of {asOf}. Monthly caps use their cycle; annual caps use the complete salary fiscal-year window through the source cutoff.</p><p role="status">{scope?.status==='verified'?'Verified native-source expense coverage.':scope?.reason?'Actual amounts held: '+scope.reason.replace(/_/g,' '):'Actual source unavailable; no headroom assumed.'}</p>{!!scope?.unmapped_expense_categories?.length&&<p role="alert" className="text-amber-700">Review these recorded expense categories before calculating budget availability: {scope.unmapped_expense_categories.join(', ')}. No automatic relabeling.</p>}{scope?.status==='verified'&&<p className="text-xs">Education gross recorded separately: {strictMoney(scope.education_gross_month_minor)} this cycle · {strictMoney(scope.education_gross_year_minor)} financial year. Employer reimbursements remain separately reviewed.</p>}{(scope?.rows??[]).map(r=><article key={r.category} className="rounded-lg border p-2 text-sm"><strong>{r.category} · {r.period}</strong><p>{r.period_start} – {r.period_end}</p><p>Approved {strictMoney(r.limit_minor)} · actual {strictMoney(r.spent_minor)} · remaining {strictMoney(r.remaining_minor)}</p></article>)}</section>}
    {active&&scope?.status==='verified'&&scope.prior_year_budget_allocations_minor&&Object.keys(scope.prior_year_budget_allocations_minor).length>0&&<section aria-label="Prior fiscal-year budget allocations" className="rounded-xl border p-3 text-sm"><h3 className="font-semibold">Owner-approved prior-year allocations</h3><p>Excluded from this fiscal budget; original bank dates remain unchanged.</p>{Object.entries(scope.prior_year_budget_allocations_minor).map(([category,amount])=><p key={category}>{category}: {strictMoney(amount)}</p>)}</section>}
    {!reportOnly&&active&&cycle&&asOf===riyadhToday()&&<PurchaseDecisionAssistant plan={plan} scope={scope} asOf={asOf} cycleStart={cycle.start} cycleEnd={cycle.end}/>}
    {projection.referenceCash&&<section className="rounded-xl border border-amber-200 bg-amber-50 p-3 text-sm text-amber-950" aria-label="Provisional recorded balance reference"><strong>Recorded cash reference · {projection.referenceCash.asOf}</strong><p>{money(projection.referenceCash.minor)} · Owner accepted this historical recorded balance for planning; unposted transactions exist.</p><p>Planned opening/other funding requirements: {money(projection.referenceCash.requiredOpeningOrOtherFundingMinor)}. Conditional reference after these, before other liabilities and unposted movements: {money(projection.referenceCash.conditionalReferenceAfterOpeningFundingMinor)}.</p><p>Not verified available cash; no balance update or funding action.</p></section>}
    <p role="status" className="text-sm bg-amber-50 p-3 rounded-lg text-amber-950">Free cash: N/A. Confirm opening reserves, liabilities, actual income, FX and upcoming bills before funding. Conditional remainder is not spendable cash.</p>
    <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">{projection.allocations.map(a=><article key={a.key} className="rounded-xl border p-3" aria-label={a.label+' reviewed allocation'}><h3 className="font-semibold flex gap-2 items-center">{a.label}<InfoHint text={detailedBudgetCategoryGuide(a.label)??'Planning allocation only. Actual cash and transaction classification require evidence.'}/></h3><p className="text-sm">{a.kind==='annual_envelope'?'Annual cap / cycle contribution':'Monthly target'}: {money(a.kind==='annual_envelope'?a.minor:a.monthlyMinor[month])}{a.kind==='annual_envelope'&&' / '+money(a.monthlyMinor[month])}{a.provisional?' · provisional amount':''}</p></article>)}</div>
    <section aria-label="Commitment funding checkpoints"><h3 className="font-semibold">Commitments · liquidity checkpoints</h3><div className="grid gap-2 mt-2">{projection.commitments.map(c=><article className="rounded-xl border p-3" key={c.key}><p className="font-semibold">{c.label} · {c.dueDate} ({c.basis==='planning_checkpoint'?'planning checkpoint':c.basis==='owner_readiness'?'funds ready by':'confirmed due'})</p><p className="text-sm">Installment {money(c.plannedDueMinor)} · cumulative commitments {money(c.cumulativeDueMinor)} · scheduled plan funding {money(c.scheduledFundingThroughDateMinor)} · cumulative opening or other funding needed {money(c.requiredOpeningOrOtherFundingMinor)}.</p><p className="text-xs">Actual allocated cash: N/A. {c.flexibilityNote??'Funds required by checkpoint; no assumed extension.'} Gaps are cumulative for this envelope, not additive. {c.provisional?'Amount provisional.':''}</p></article>)}</div></section>
    <section aria-label="Investment contribution plan"><h3 className="font-semibold">Investment targets · {usd(projection.investUsdMinor)} per cycle</h3>{plan.investments.map(i=><p className="text-sm" key={i.key}>{i.label}: {usd(i.minorUsd)}</p>)}</section>
    <div className="flex flex-wrap gap-2"><button type="button" className="btn-outline" onClick={()=>exportReport('json')}>Export fiscal budget JSON</button><button type="button" className="btn-primary" onClick={()=>exportReport('print')}>Print fiscal budget / PDF</button></div>{!reportOnly&&<><EarmarkedFundingIntents year={year}/><EarmarkedCommitmentReview year={year}/></>}<p className="text-sm">Education reimbursement and earmarked investment transactions remain separate from the proposed budget allocation. No automatic payments or postings.</p>
   </>}
  </>}
 </section>;
}
