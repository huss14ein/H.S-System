import {useContext,useMemo,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {DataContext} from '../context/DataContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {supabase} from '../services/supabaseClient';
import {resolveMonthStartDayFromData} from '../utils/financialMonth';
import {bookedMinorUnits,resolveTransactionBudgetAllocationEvidence} from '../services/transactionBudgetAllocations';
import {countsAsExpenseForCashflowKpi} from '../services/transactionFilters';
import {projectBudgetPeriodTransactions,type BudgetPeriodIntent} from '../services/budgetPeriodAttribution';
import BudgetPeriodPicker from './BudgetPeriodPicker';
const money=(n:number|string)=>(Number(n)/100).toFixed(2)+' SAR';
export default function BudgetPeriodRegister({reportOnly=false}:{reportOnly?:boolean}){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),data=ctx?.data,{maskSensitive}=usePrivacyMask(),uid=auth?.user?.id,day=resolveMonthStartDayFromData(data);
 const rows=data?.budgetPeriodAttributions;
 const [selectedId,setSelectedId]=useState(''),[intent,setIntent]=useState<BudgetPeriodIntent|null>(null),[reason,setReason]=useState(''),[yes,setYes]=useState(false),[busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState('');
 const expenses=useMemo(()=>{const ids=new Set((data?.accounts??[]).filter(a=>a.user_id===uid&&a.currency==='SAR'&&!a.owner).map(a=>a.id));return (data?.transactions??[]).filter(t=>t.user_id===uid&&ids.has(t.accountId)&&t.type==='expense'&&t.status==='Approved'&&t.amount<0&&countsAsExpenseForCashflowKpi(t)&&!t.splitLines?.length&&resolveTransactionBudgetAllocationEvidence(t,'SAR').complete).sort((a,b)=>b.date.localeCompare(a.date));},[data,uid]);
 const projection=useMemo(()=>projectBudgetPeriodTransactions(data?.transactions??[],data),[data]);
 if(!auth?.isAdmin||!uid||maskSensitive)return null;
 const selected=expenses.find(t=>t.id===selectedId),existing=rows?.find(r=>r.transaction_id===selectedId),reverse=existing?.state==='active',minor=selected?bookedMinorUnits(-selected.amount):null;
 const allowed=!!selected&&minor!==null&&minor>0&&Array.isArray(rows)&&projection.complete&&yes&&!busy&&(reverse?reason.trim().length>=5:!!intent);
 const change=async()=>{if(!allowed||!selected||!supabase||minor===null)return;setBusy(true);setError('');setNotice('');try{
 const result=await supabase.rpc('change_my_budget_period_attribution',{p_transaction:selected.id,p_date:selected.date.slice(0,10),p_minor:minor,p_revision:existing?.revision??0,p_action:reverse?'reverse':'allocate',p_allocations:reverse?[]:intent!.allocations,p_reason:reverse?reason.trim():intent!.reason,p_confirmed:true});
 if(result.error||result.data?.financial_posting!==false||result.data?.transaction_id!==selected.id||result.data?.actual_date!==selected.date.slice(0,10)||result.data?.amount_minor!==String(minor))throw Error(result.error?.message??'Allocation not verified; reload before retry.');
 const check=await supabase.rpc('read_my_budget_period_attributions');
 if(check.error||!Array.isArray(check.data?.allocations)||!check.data.allocations.some((r:any)=>r.transaction_id===selected.id&&r.revision===result.data.revision&&r.state===result.data.state))throw Error('Allocation readback unavailable; refresh before retry.');
 await ctx?.refreshData();setNotice(reverse?'Allocation reversed. Original cash movement is unchanged.':'Budget allocation verified. Original cash movement is unchanged.');setSelectedId('');setIntent(null);setReason('');setYes(false);
 }catch(e){setError(e instanceof Error?e.message:'Allocation not verified');setYes(false)}finally{setBusy(false)}};
 return <section aria-label="Budget period allocation" className="section-card p-3 space-y-3"><h3 className="font-semibold">Budget period allocation</h3><p className="text-sm text-slate-600">Advance payments affect the selected budget cycles, not the bank payment date. An allocation never creates another cash transaction.</p>
 {!Array.isArray(rows)||!projection.complete?<p role="alert" className="text-sm text-amber-700">Budget period evidence unavailable. Do not assume zero adjustments or certify budget totals.</p>:rows.length===0?<p className="text-sm">No recorded advance payments.</p>:<ul className="space-y-2 text-sm">{rows.map(r=><li key={r.transaction_id} className="rounded border p-2"><strong>{r.source_category} · {money(r.amount_minor)} · {r.state}</strong><p>Actual payment {r.actual_date} · Revision {r.revision}</p>{r.allocations.map(x=><p key={x.cycle_start}>{x.cycle_start}: {money(x.amount_minor)}</p>)}<p>{r.reason}</p></li>)}</ul>}
 {!reportOnly&&Array.isArray(rows)&&projection.complete&&<><label className="block">Existing expense<select aria-label="Existing expense to allocate" className="input-base w-full" value={selectedId} onChange={e=>{setSelectedId(e.target.value);setIntent(null);setReason('');setYes(false);setError('')}}><option value="">Choose expense</option>{expenses.map(t=><option key={t.id} value={t.id}>{t.date.slice(0,10)} · {t.description} · {money(-t.amount*100)}</option>)}</select></label>
 {selected&&<>{reverse?<label className="block">Reason for reversal<textarea className="input-base w-full" value={reason} onChange={e=>setReason(e.target.value)}/></label>:<BudgetPeriodPicker key={selected.id} date={selected.date.slice(0,10)} amountText={String(-selected.amount)} day={day} onChange={setIntent}/>}<label className="flex gap-2"><input type="checkbox" checked={yes} onChange={e=>setYes(e.target.checked)}/>I confirm the budget change only; no new financial posting.</label><button type="button" className="btn-primary" disabled={!allowed} onClick={()=>void change()}>{busy?'Verifying…':reverse?'Reverse allocation':'Save budget allocation'}</button></>}
 </>}{notice&&<p role="status">{notice}</p>}{error&&<p role="alert" className="text-red-700">{error}</p>}</section>;
}
