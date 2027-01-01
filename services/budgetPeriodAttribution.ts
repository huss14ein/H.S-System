import type { FinancialData, Transaction } from '../types';
import { addMonthsToKey, financialMonthRange, financialMonthRangeFromKey, parseCalendarDateLocal, resolveMonthStartDayFromData } from '../utils/financialMonth';
import { bookedMinorUnits, resolveTransactionBudgetAllocationEvidence } from './transactionBudgetAllocations';
import { countsAsExpenseForCashflowKpi } from './transactionFilters';

export type BudgetPeriodLine = { cycle_start: string; amount_minor: string };
export type BudgetPeriodAttribution = {
  transaction_id: string; actual_date: string; account_id: string; source_category: string;
  amount_minor: string; start_day: number; allocations: BudgetPeriodLine[];
  revision: number; state: 'active'|'reversed'; reason: string;
};
export type BudgetPeriodIntent = { allocations: BudgetPeriodLine[]; reason: string };
const dateText=(d:Date)=>`${d.getFullYear().toString().padStart(4,'0')}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`;
const dateValid=(d:string)=>/^\d{4}-\d{2}-\d{2}$/.test(d)&&dateText(parseCalendarDateLocal(d))===d;
const positiveMinor=(n:unknown):number|null=> typeof n==='string'&&/^\d+$/.test(n)&&Number.isSafeInteger(Number(n))&&Number(n)>0?Number(n):null;
export function futureBudgetCycles(actualDate:string,startDay:number,count=24):{start:string;end:string;label:string}[]{
 if(!dateValid(actualDate)||!Number.isInteger(startDay)||startDay<1||startDay>31)return [];
 const key=financialMonthRange(parseCalendarDateLocal(actualDate),startDay).key;
 return Array.from({length:Math.min(24,Math.max(0,count))},(_,i)=>{const {start,end}=financialMonthRangeFromKey(addMonthsToKey(key,i+1),startDay);const a=dateText(start),b=dateText(end);return {start:a,end:b,label:`${a} – ${b}`};});
}
/** Allocations may use part or all of an actual cash expense. Remainder belongs to its original cycle. */
export function validateBudgetPeriodIntent(intent:BudgetPeriodIntent,actualDate:string,amountMinor:number,startDay:number):boolean{
 if(!Number.isSafeInteger(amountMinor)||amountMinor<=0||!Array.isArray(intent.allocations)||intent.allocations.length<1||intent.allocations.length>24||intent.reason.trim().length<5||intent.reason.length>500)return false;
 const allowed=new Set(futureBudgetCycles(actualDate,startDay).map(x=>x.start));let total=0;const seen=new Set<string>();
 for(const line of intent.allocations){const n=positiveMinor(line.amount_minor);if(n==null||!allowed.has(line.cycle_start)||seen.has(line.cycle_start))return false;seen.add(line.cycle_start);total+=n;if(!Number.isSafeInteger(total)||total>amountMinor)return false;}
 return total>0;
}
export type BudgetPeriodProjection = { transactions: Transaction[]; complete: boolean; applied: number; };
/** For budget projections ONLY. Never feed into cash, statement, KPI, or ledger exports. */
export function projectBudgetPeriodTransactions(transactions:Transaction[],data:FinancialData|null|undefined):BudgetPeriodProjection{
 const rows=data?.budgetPeriodAttributions;
 if(rows===undefined)return {transactions,complete:true,applied:0}; // old fixtures or restricted scope; caller must not certify missing owner evidence
 if(rows===null||!Array.isArray(rows))return {transactions:[],complete:false,applied:0};
 const ownMap=new Map((data?.transactions??[]).map(t=>[t.id,t]));
 const scoped=new Map(transactions.map(t=>[t.id,t])); const accounts=new Map((data?.accounts??[]).map(a=>[a.id,a]));
 const changed=new Map<string,Transaction[]>();const seen=new Set<string>();let applied=0;
 try{
 for(const r of rows){
  if(!r||typeof r.transaction_id!=='string'||seen.has(r.transaction_id)||!['active','reversed'].includes(r.state)||!Number.isInteger(r.revision)||r.revision<1)throw Error('Invalid allocation');seen.add(r.transaction_id);if(r.state==='reversed')continue;
  const original=ownMap.get(r.transaction_id);const n=positiveMinor(r.amount_minor),day=resolveMonthStartDayFromData(data),account=original?accounts.get(original.accountId):undefined;
  const evidence=original?resolveTransactionBudgetAllocationEvidence(original,'SAR'):null;
  if(!original||!account||account.currency!=='SAR'||original.user_id!==account.user_id||original.status!=='Approved'||!countsAsExpenseForCashflowKpi(original)||original.type!=='expense'||n==null||bookedMinorUnits(original.amount)!==-n||original.date.slice(0,10)!==r.actual_date||original.accountId!==r.account_id||r.start_day!==day||!evidence?.complete||evidence.allocations.length!==1||evidence.allocations[0].category.trim().toLowerCase()!==r.source_category.trim().toLowerCase()||original.splitLines?.length||!validateBudgetPeriodIntent({allocations:r.allocations,reason:r.reason},r.actual_date,n,day))throw Error('Stale allocation source');
  const t=scoped.get(r.transaction_id);if(!t)continue; // restricted personal scope or outside cohort
  if(bookedMinorUnits(t.amount)!==-n||t.date.slice(0,10)!==r.actual_date)throw Error('Source transformed by another workflow');
  let total=0;const portions:Transaction[]=r.allocations.map((line,i)=>{const minor=positiveMinor(line.amount_minor)!;total+=minor;return {...t,id:`${t.id}:budget-period:${i+1}`,date:line.cycle_start,amount:-minor/100,budgetCategory:r.source_category,splitLines:undefined};});
  if(total<n)portions.push({...t,amount:-(n-total)/100});
  changed.set(t.id,portions);applied++;
 }
 return {transactions:transactions.flatMap(t=>changed.get(t.id)??[t]),complete:true,applied};
 }catch{return {transactions:[],complete:false,applied:0};}
}
