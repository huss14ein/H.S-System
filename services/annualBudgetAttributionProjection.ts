import type { FinancialData } from '../types';
import { getOriginalPurchaseBudgetTransactions, getPersonalAccounts } from '../utils/wealthScope';
import { annualEnvelopeEvidenceForCategory } from './budgetEnvelopeMath';
import { aggregatePersonalBudgetSpendEvidenceSar } from './budgetSpendMath';
import { salaryFiscalYearOfDate, salaryFiscalYearRange } from './salaryFiscalYear';
import { countsAsExpenseForCashflowKpi } from './transactionFilters';
import { bookedMinorUnits, resolveTransactionBudgetAllocationEvidence } from './transactionBudgetAllocations';

export type AnnualAllocation = {
  transaction_id:string; target_budget_id:string; actual_date:string; actual_fiscal_year:number;
  target_fiscal_year:number; source_category:string; target_category:string; amount_minor:number|string;
  state:'active'|'reversed'; revision:number; reason:string;
};
export type AnnualAllocationSummary = {
  year:number; category:string; capMinor:number|null; chronologicalMinor:number; incomingMinor:number;
  outgoingMinor:number; adjustedMinor:number; recordedRemainderMinor:number|null;
};
export type AnnualAllocationProjection =
  | {status:'unavailable'|'held'; summaries:[]}
  | {status:'recorded'; summaries:AnnualAllocationSummary[]};

const key=(s:string)=>s.trim().toLowerCase();
const nativeMinor=(v:unknown):number|null=>{
  if(typeof v!=='number'&&(typeof v!=='string'||!/^\d+$/.test(v)))return null;
  const n=Number(v);
  return Number.isSafeInteger(n)&&n>0?n:null;
};
const safeAdd=(a:number,b:number)=>{const n=a+b;if(!Number.isSafeInteger(n))throw Error('Unsafe exact amount');return n;};

/** Annual budget attribution is a view of existing recorded expenses, not a ledger
 * rewrite. Even a valid register is NOT independent statement coverage. */
export function projectAnnualBudgetAttributions(rows:AnnualAllocation[]|null,data:FinancialData|null|undefined,uid:string|undefined,day:unknown):AnnualAllocationProjection {
  if(!rows||!data||!uid)return {status:'unavailable',summaries:[]};
  try{
    const accounts=new Map(getPersonalAccounts(data).map(a=>[a.id,a]));
    const txs=getOriginalPurchaseBudgetTransactions(data).filter(t=>t.user_id===uid);
    const txMap=new Map(txs.map(t=>[t.id,t]));
    const budgets=(data.budgets??[]).filter(b=>b.user_id===uid);
    const changes=new Map<string,{year:number;category:string;incomingMinor:number;outgoingMinor:number}>();
    const seen=new Set<string>();
    const add=(year:number,category:string,kind:'incomingMinor'|'outgoingMinor',n:number)=>{
      const k=year+':'+key(category);
      const d=changes.get(k)??{year,category,incomingMinor:0,outgoingMinor:0};
      d[kind]=safeAdd(d[kind],n);changes.set(k,d);
    };
    for(const r of rows){
      if(!r||typeof r.transaction_id!=='string'||seen.has(r.transaction_id)||!['active','reversed'].includes(r.state))throw Error('Invalid attribution register');
      seen.add(r.transaction_id);
      if(r.state==='reversed')continue;
      const t=txMap.get(r.transaction_id),b=budgets.find(b=>b.id===r.target_budget_id),n=nativeMinor(r.amount_minor);
      const evidence=t?resolveTransactionBudgetAllocationEvidence(t,'SAR'):null;
      if(!t||!b||n==null||t.status!=='Approved'||!countsAsExpenseForCashflowKpi(t)||t.type!=='expense'||bookedMinorUnits(t.amount)!==-n||
          !evidence?.complete||evidence.allocations.length!==1||key(evidence.allocations[0].category)!==key(r.source_category)||
          (t.splitLines&&t.splitLines.length>0)||accounts.get(t.accountId)?.currency!=='SAR'||
          t.date.slice(0,10)!==r.actual_date||salaryFiscalYearOfDate(t.date,day)!==r.actual_fiscal_year||
          r.target_fiscal_year!==r.actual_fiscal_year-1||b.period!=='yearly'||b.year!==r.target_fiscal_year||
          key(b.category)!==key(r.target_category)||bookedMinorUnits(b.limit)==null||b.limit<0)
        throw Error('Allocation source or target changed');
      add(r.actual_fiscal_year,r.source_category,'outgoingMinor',n);
      add(r.target_fiscal_year,r.target_category,'incomingMinor',n);
    }
    const currencies=new Map([...accounts.values()].filter(a=>a.currency==='SAR'||a.currency==='USD').map(a=>[a.id,a.currency as 'SAR'|'USD']));
    const annual=new Map<number,Map<string,number>>();
    const summaries:AnnualAllocationSummary[]=[];
    for(const delta of changes.values()){
      if(!annual.has(delta.year)){
        const {start,end}=salaryFiscalYearRange(delta.year,day);
        const e=aggregatePersonalBudgetSpendEvidenceSar(txs,start,end,currencies,data,1);
        // e.complete may be false: retain only the recorded subtotal and explicitly
        // mark arithmetic provisional. Never promote it to verified headroom.
        annual.set(delta.year,e.spending);
      }
      const entries=[...annual.get(delta.year)!].filter(([c])=>key(c)===key(delta.category));
      let chronologicalMinor=0;
      for(const [,v] of entries){const n=bookedMinorUnits(v);if(n==null)throw Error('Invalid subtotal');chronologicalMinor=safeAdd(chronologicalMinor,n);}
      if(chronologicalMinor<delta.outgoingMinor)throw Error('Outgoing allocation absent from recorded subtotal');
      const adjustedMinor=safeAdd(safeAdd(chronologicalMinor,delta.incomingMinor),-delta.outgoingMinor);
      const cap=annualEnvelopeEvidenceForCategory(delta.category,delta.year,budgets,day);
      const capMinor=cap.approvedCapSar==null?null:bookedMinorUnits(cap.approvedCapSar);
      const recordedRemainderMinor=capMinor==null?null:safeAdd(capMinor,-adjustedMinor);
      summaries.push({...delta,capMinor,chronologicalMinor,adjustedMinor,recordedRemainderMinor});
    }
    return {status:'recorded',summaries:summaries.sort((a,b)=>a.year-b.year||a.category.localeCompare(b.category))};
  }catch{return {status:'held',summaries:[]};}
}
