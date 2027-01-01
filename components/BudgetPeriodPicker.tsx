import {useEffect,useState} from 'react';
import {bookedMinorUnits} from '../services/transactionBudgetAllocations';
import {futureBudgetCycles,validateBudgetPeriodIntent,type BudgetPeriodIntent} from '../services/budgetPeriodAttribution';

type Draft={cycle:string;amount:string};
export default function BudgetPeriodPicker({date,amountText,day,onChange}:{date:string;amountText:string;day:number;onChange:(intent:BudgetPeriodIntent|null)=>void}){
 const cycles=futureBudgetCycles(date,day);const parent=bookedMinorUnits(amountText);const [rows,setRows]=useState<Draft[]>([{cycle:cycles[0]?.start??'',amount:amountText}]);const [reason,setReason]=useState('');
 const draft=rows.map(r=>({cycle_start:r.cycle,amount_minor:String(bookedMinorUnits(r.amount)??'invalid')}));const intent={allocations:draft,reason};const valid=parent!==null&&validateBudgetPeriodIntent(intent,date,parent,day);
 const total=draft.reduce((sum,r)=>sum+(Number(r.amount_minor)||0),0);
 useEffect(()=>{onChange(valid?intent:null);},[JSON.stringify(draft),reason,date,day,parent,valid,onChange]);
 const update=(i:number,p:Partial<Draft>)=>setRows(old=>old.map((r,j)=>j===i?{...r,...p}:r));
 return <fieldset className="rounded-lg border p-3 space-y-2" aria-label="Future budget periods"><legend className="font-semibold">Budget period · separate from payment date</legend>
  <p className="text-xs text-slate-600">Choose a future cycle for part or all of this payment. Actual cash date stays {date}. Unallocated remainder stays in its original cycle. A future budget limit is not assumed approved.</p>
  {rows.map((r,i)=><div key={i} className="grid grid-cols-1 sm:grid-cols-2 gap-2"><label>Budget cycle {i+1}<select className="input-base w-full" value={r.cycle} onChange={e=>update(i,{cycle:e.target.value})}><option value="">Choose cycle</option>{cycles.map(c=><option key={c.start} value={c.start}>{c.label}</option>)}</select></label><label>Amount SAR {i+1}<input className="input-base w-full" inputMode="decimal" value={r.amount} onChange={e=>update(i,{amount:e.target.value})}/></label>{rows.length>1&&<button type="button" className="btn-outline" onClick={()=>setRows(old=>old.filter((_,j)=>j!==i))}>Remove allocation {i+1}</button>}</div>)}
  <button type="button" className="btn-outline" disabled={rows.length>=24} onClick={()=>setRows(old=>[...old,{cycle:cycles.find(c=>!old.some(r=>r.cycle===c.start))?.start??'',amount:''}])}>Split into another cycle</button>
  <label className="block">Reason for advance payment<textarea className="input-base w-full" maxLength={500} value={reason} onChange={e=>setReason(e.target.value)}/></label>
  <p>Future allocation: {(total/100).toFixed(2)} SAR · Original cycle remainder: {parent===null?'N/A':((parent-total)/100).toFixed(2)} SAR</p>
  {!valid&&<p role="status" className="text-amber-700 text-xs">Select distinct future cycles, exact positive amounts within the paid amount, and a reason (5+ characters).</p>}
 </fieldset>;
}
