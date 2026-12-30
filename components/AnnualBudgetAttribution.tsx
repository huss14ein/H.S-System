import {useContext,useEffect,useMemo,useRef,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {DataContext} from '../context/DataContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {salaryFiscalYearOfDate} from '../services/salaryFiscalYear';
import {resolveMonthStartDayFromData} from '../utils/financialMonth';
import {bookedMinorUnits} from '../services/transactionBudgetAllocations';
import {supabase} from '../services/supabaseClient';
import {projectAnnualBudgetAttributions,type AnnualAllocation as Allocation,type AnnualAllocationProjection} from '../services/annualBudgetAttributionProjection';
import AnnualAttributionBudgetSummary from './AnnualAttributionBudgetSummary';
const money=(v:number|string)=>new Intl.NumberFormat('en-US',{minimumFractionDigits:2,maximumFractionDigits:2}).format(Number(v)/100)+' SAR';
export default function AnnualBudgetAttribution({reportOnly=false,onProjection}:{reportOnly?:boolean;onProjection?:(projection:AnnualAllocationProjection)=>void}){
 const auth=useContext(AuthContext),data=useContext(DataContext)?.data,{maskSensitive}=usePrivacyMask(),uid=auth?.user?.id,owner=!!uid&&auth?.isAdmin===true,day=resolveMonthStartDayFromData(data);
 const generation=useRef(0);
 const [scope,setScope]=useState<{uid:string;rows:Allocation[]}|null>(null),[tx,setTx]=useState(''),[budget,setBudget]=useState(''),[reason,setReason]=useState(''),[yes,setYes]=useState(false),[busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState(''),[nonce,setNonce]=useState(0);
 useEffect(()=>{let live=true;generation.current++;setScope(null);setError('');setTx('');setBudget('');setYes(false);setReason('');setBusy(false);if(uid&&owner&&!maskSensitive&&supabase)void supabase.rpc('read_my_annual_budget_attributions').then(r=>{if(!live)return;if(r.error||!Array.isArray(r.data?.allocations)){setError('Annual allocation register unavailable.');return}setScope({uid,rows:r.data.allocations})});return()=>{live=false;generation.current++}},[uid,owner,maskSensitive,nonce]);
 const rows=owner&&!maskSensitive&&scope?.uid===uid?scope.rows:null;
 const projection=useMemo(()=>projectAnnualBudgetAttributions(rows,data,uid,day),[rows,data,uid,day]);
 useEffect(()=>{onProjection?.(projection)},[onProjection,projection]);
 if(!owner||!uid||maskSensitive)return null;
 const previousYears=new Set((data?.budgets??[]).filter(b=>b.user_id===uid&&b.period==='yearly').map(b=>b.year));
 const fiscalYear=(date:string)=>{try{return salaryFiscalYearOfDate(date,day)}catch{return null}};
 const expenses=(data?.transactions??[]).filter(t=>t.user_id===uid&&t.type==='expense'&&t.status==='Approved'&&t.amount<0&&!t.splitLines?.length&&fiscalYear(t.date)!==null&&previousYears.has(fiscalYear(t.date)!-1)).sort((a,b)=>b.date.localeCompare(a.date));
 const selected=expenses.find(t=>t.id===tx),existing=rows?.find(r=>r.transaction_id===tx),targetYear=selected&&fiscalYear(selected.date)!==null?fiscalYear(selected.date)!-1:null,targets=(data?.budgets??[]).filter(b=>b.user_id===uid&&b.year===targetYear&&b.period==='yearly');
 const target=targets.find(b=>b.id===budget),minor=selected?bookedMinorUnits(-selected.amount):null,action=existing?.state==='active'?'reverse':'allocate';
 const allowed=!reportOnly&&!!rows&&!!selected&&minor!=null&&minor>0&&yes&&reason.trim().length>=5&&!busy&&(action==='reverse'||!!target);
 const change=async()=>{if(!allowed||!selected||minor===null||!supabase)return;const gen=generation.current;setBusy(true);setError('');setNotice('');try{
 const r=await supabase.rpc('change_my_annual_budget_attribution',{p_transaction:selected.id,p_budget:action==='reverse'?existing?.target_budget_id:target?.id,p_date:selected.date.slice(0,10),p_minor:minor,p_revision:existing?.revision??0,p_action:action,p_reason:reason.trim(),p_confirmed:true});
 if(generation.current!==gen)return;if(r.error||r.data?.financial_posting!==false||r.data?.transaction_id!==selected.id||r.data?.actual_date!==selected.date.slice(0,10)||r.data?.amount_minor!==String(minor))throw Error(r.error?.message??'Allocation not verified; refresh register.');
 const rb=await supabase.rpc('read_my_annual_budget_attributions');
 if(generation.current!==gen)return;if(rb.error||!Array.isArray(rb.data?.allocations)||!rb.data.allocations.some((x:Allocation)=>x.transaction_id===selected.id&&x.revision===r.data.revision&&x.state===r.data.state))throw Error('Allocation not read back; refresh before retry.');
 setScope({uid,rows:rb.data.allocations});setNotice(action==='reverse'?'Allocation reversed; original transaction unchanged.':'Prior-year annual allocation recorded; actual transaction date and cash unchanged.');setYes(false);setReason('');
 }catch(e){if(generation.current===gen){setError(e instanceof Error?e.message:'Allocation not verified');setScope(null);setYes(false)}}finally{if(generation.current===gen)setBusy(false)}};
 return <section aria-label="Annual budget attribution" className="rounded-xl border p-3 space-y-2">
 <h3 className="font-semibold">Annual budget attribution</h3><p className="text-sm text-slate-600">Record an explicitly approved prior-year annual envelope allocation without changing the original bank date, cash or expense. These entries are shown separately from default chronological financial reports.</p>
 {projection.status==='recorded'&&projection.summaries.length>0&&<div className="grid grid-cols-1 md:grid-cols-2 gap-3">{projection.summaries.map(summary=><AnnualAttributionBudgetSummary key={summary.year+':'+summary.category} summary={summary}/>)}</div>}
 {projection.status==='held'&&<p role="status" className="text-sm text-amber-700">Allocation-adjusted budget unavailable: recorded source or target evidence does not match. Do not infer zero adjustments.</p>}
 {rows&&rows.length>0&&<ul className="space-y-2 text-sm">{rows.map(r=><li className="rounded border p-2" key={r.transaction_id}><strong>{r.target_category} · FY {r.target_fiscal_year} · {money(r.amount_minor)}</strong><p>Original date {r.actual_date} · FY {r.actual_fiscal_year} · {r.state} · r{r.revision}</p><p className="break-words text-slate-600">{r.reason}</p></li>)}</ul>}
 {rows?.length===0&&<p className="text-sm">No recorded prior-year allocations.</p>}
 {!reportOnly&&rows&&<>
 <label className="block text-sm">Approved source expense<select className="input-base w-full" disabled={busy} value={tx} onChange={e=>{setTx(e.target.value);setBudget('');setYes(false);setReason('')}}><option value="">Choose expense</option>{expenses.map(t=><option key={t.id} value={t.id}>{t.date.slice(0,10)} · {t.description} · {money(-t.amount*100)}</option>)}</select></label>
 {selected&&<>{action==='allocate'&&<label className="block text-sm">Prior-year annual envelope (FY {targetYear})<select className="input-base w-full" disabled={busy} value={budget} onChange={e=>{setBudget(e.target.value);setYes(false)}}><option value="">Choose approved envelope</option>{targets.map(b=><option key={b.id} value={b.id}>{b.category}</option>)}</select></label>}<label className="block text-sm">Documented reason<textarea className="input-base w-full" disabled={busy} maxLength={500} value={reason} onChange={e=>setReason(e.target.value)}/></label><label className="flex gap-2 text-sm"><input type="checkbox" disabled={busy} checked={yes} onChange={e=>setYes(e.target.checked)}/>I authorize this annual allocation change, not a new financial transaction.</label><button type="button" className="btn-primary" disabled={!allowed} onClick={()=>void change()}>{action==='reverse'?'Reverse allocation':'Record annual allocation'}</button></>}
 </>}
 {error&&<p role="alert" className="text-sm text-red-700">{error}</p>}{notice&&<p role="status" className="text-sm text-green-700">{notice}</p>}
 <button type="button" className="btn-outline" disabled={busy} onClick={()=>setNonce(n=>n+1)}>Refresh allocation register</button>
 </section>
}
