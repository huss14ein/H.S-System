import {useEffect,useState} from 'react';
import {evaluatePurchaseAlternatives,parsePurchaseMoney,type PurchaseOption} from '../services/purchaseDecisionRecommendations';
import type {SalaryPlanActualScope} from '../services/salaryBudgetPlanReport';
import type {SalaryBudgetPlan} from '../services/salaryBudgetPlanReview';
const money=(v:number|null)=>v===null?'N/A':(v/100).toLocaleString('en-US',{minimumFractionDigits:2,maximumFractionDigits:2})+' SAR';
const read=(v:unknown)=>typeof v==='string'&&/^-?\d+$/.test(v)&&Number.isSafeInteger(Number(v))?Number(v):null;
const titles:Record<PurchaseOption['code'],string>={original:'Proposed purchase',alternative:'Cheaper quote',lower_cost:'Maximum affordable price now',defer:'Review next salary cycle'};
const advice:Record<PurchaseOption['verdict'],string>={within_verified_caps:'Fits these evidence-qualified budget limits and entered cash scenario. Not an authorization to spend.',over_budget:'Exceeds at least one approved budget limit; reduce the price or defer.',cash_shortfall:'Cash scenario insufficient, even if budget permits; include refundable deposit.',held:'Current verified budget or unprotected cash is missing; do not treat as affordable.',future_review:'Possible next-cycle alternative only; verify new actuals, cash and annual headroom then.'};
export default function PurchaseDecisionAssistant({plan,scope,asOf,cycleStart,cycleEnd}:{plan:SalaryBudgetPlan;scope:SalaryPlanActualScope|null;asOf:string|null;cycleStart:string;cycleEnd:string}){
 const cats=plan.items.filter(i=>i.kind==='monthly_living'||i.kind==='annual_envelope');
 const [category,setCategory]=useState(''),[price,setPrice]=useState(''),[deposit,setDeposit]=useState('0'),[alternative,setAlternative]=useState(''),[cash,setCash]=useState('');
 useEffect(()=>{setCategory('');setPrice('');setDeposit('0');setAlternative('');setCash('')},[plan.year,cycleStart,cycleEnd]);
 const selected=cats.find(c=>c.key===category),month=selected?.kind==='monthly_living';
 const row=scope?.rows?.filter(r=>r.category===selected?.label),r=row?.length===1?row[0]:null;
 const ok=!!selected&&scope?.status==='verified'&&scope.source_asof===asOf&&r?.period===(month?'monthly':'yearly')&&read(r?.limit_minor)===selected.minor&&r?.period_start===(month?cycleStart:scope.year_start)&&r?.period_end===(month?cycleEnd:scope.year_end);
 const spent=ok?read(r?.spent_minor):null,rem=ok?read(r?.remaining_minor):null,yearSpent=ok?read(r?.year_spent_minor):null;
 const verified=spent!==null&&spent>=0&&rem!==null&&selected!==undefined&&rem===selected.minor-spent;
 const annualCap=selected?selected.minor*(month?12:1):null;
 const annual=verified&&annualCap!==null&&yearSpent!==null&&yearSpent>=spent!&&Number.isSafeInteger(annualCap)?annualCap-yearSpent:null;
 const p=parsePurchaseMoney(price),d=parsePurchaseMoney(deposit),a=parsePurchaseMoney(alternative),c=parsePurchaseMoney(cash);
 let result:ReturnType<typeof evaluatePurchaseAlternatives>|null=null;
 if(selected&&p!==null&&d!==null&&Number.isSafeInteger(p+d))try{result=evaluatePurchaseAlternatives({purchaseMinor:p,refundableMinor:d,alternativeMinor:a,monthlyRemaining:month&&verified?rem:null,annualRemaining:annual,requiresMonthly:month,availableUnprotectedCash:c,futureCycleMinor:month?selected.minor:null})}catch{}
 return <section aria-label="Purchase decision assistant" className="rounded-xl border p-3 space-y-3">
 <h3 className="font-semibold">Can I spend this? · Compare your options</h3><p className="text-sm text-slate-600">Compare the quote, a cheaper alternative, or a later cycle against exact approved caps. Enter only cash remaining after protected savings, bills and obligations. Refundable deposits consume cash but not the expense budget.</p>
 <div className="grid grid-cols-1 sm:grid-cols-2 gap-2"><label className="text-sm">Expense category<select className="input-base w-full" value={category} onChange={e=>setCategory(e.target.value)}><option value="">Choose category</option>{cats.map(c=><option key={c.key} value={c.key}>{c.label}</option>)}</select></label>{([['Purchase price (SAR)',price,setPrice],['Refundable deposit (SAR)',deposit,setDeposit],['Alternative quote (SAR)',alternative,setAlternative],['Confirmed unprotected cash scenario (SAR)',cash,setCash]] as const).map(([label,value,set])=><label className="text-sm" key={label}>{label}<input className="input-base w-full" inputMode="decimal" value={value} onChange={e=>set(e.target.value)}/></label>)}</div>
 {selected&&<p className="text-sm text-slate-700">Approved month headroom: {month?money(verified?rem:null):'Not a monthly envelope'} · FY headroom: {money(annual)} · Source cutoff: {asOf??'N/A'}. Cash is your entered scenario, not a verified account balance.</p>}
 {result&&<div className="grid grid-cols-1 lg:grid-cols-2 gap-2">{result.rows.map(x=><article key={x.code} className="rounded-lg bg-slate-50 border p-3 text-sm space-y-1"><h4 className="font-bold">{titles[x.code]}</h4><p>Expense {money(x.expenseMinor)} · Required cash {money(x.liquidityMinor)}</p><p>After purchase: month {money(x.monthlyAfter)}, year {money(x.annualAfter)}, scenario cash {money(x.cashAfter)}</p><p className={x.verdict==='within_verified_caps'?'text-green-800':'text-amber-800'}>{advice[x.verdict]}</p></article>)}</div>}
 <p className="text-xs text-slate-500">Planning only. No transaction, payment or budget change is made.</p></section>
}
