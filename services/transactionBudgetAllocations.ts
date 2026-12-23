import type { Transaction } from '../types';
export interface TransactionBudgetAllocation { category: string; amount: number; }
export type BudgetAllocationIssue = 'invalid_parent' | 'invalid_line' | 'mixed_currency' | 'missing_category' | 'unallocated' | 'overallocated';
type BudgetAllocationInput = Pick<Transaction, 'type'|'amount'|'budgetCategory'|'category'|'splitLines'> & { currency?: string };

/** Only accept booked minor units; tolerate representation noise, not a fractional cent. */
export function bookedMinorUnits(value: unknown): number | null {
  if ((typeof value!=='number' && typeof value!=='string') || String(value).trim()==='') return null;
  const n=Number(value), scaled=n*100, minor=Math.round(scaled);
  return Number.isFinite(n) && Number.isSafeInteger(minor) && Math.abs(scaled-minor)<1e-7 ? minor : null;
}
export type TransactionBudgetAllocationEvidence = {
  allocations: TransactionBudgetAllocation[]; parentMinor: number|null; allocatedMinor: number;
  /** Positive unallocated; negative overallocated. */
  residualMinor: number|null; issues: BudgetAllocationIssue[]; complete: boolean;
};
/** Preserve recorded lines. Expense sign is a legacy direction/magnitude convention;
 * income/refund rows are not allocated as expenses. Negative split lines are not
 * silently made positive. An explicit empty/malformed split never falls back. */
export function resolveTransactionBudgetAllocationEvidence(tx: BudgetAllocationInput, accountCurrency?:string): TransactionBudgetAllocationEvidence {
  const allocations:TransactionBudgetAllocation[]=[], issues=new Set<BudgetAllocationIssue>();
  const finish=(parentMinor:number|null,allocatedMinor:number)=>{
    const residualMinor=parentMinor==null?null:parentMinor-allocatedMinor;
    if(residualMinor!=null && residualMinor>0)issues.add('unallocated');
    if(residualMinor!=null && residualMinor<0)issues.add('overallocated');
    return {allocations,parentMinor,allocatedMinor,residualMinor,issues:[...issues],complete:issues.size===0};
  };
  if(tx.type!=='expense')return finish(0,0);
  const raw=bookedMinorUnits(tx.amount);
  if(raw==null){issues.add('invalid_parent');return finish(null,0);}
  const parent=Math.abs(raw);
  if(Array.isArray(tx.splitLines)){
    let allocated=0;
    const currency=tx.currency??accountCurrency;
    for(const line of tx.splitLines){
      const c=typeof line?.category==='string'?line.category.trim():'';
      const n=bookedMinorUnits(line?.amount);
      const lineCurrency=(line as {currency?:string}|null)?.currency;
      if(lineCurrency&&(!currency||lineCurrency!==currency)){issues.add('mixed_currency');continue;}
      if(!c){issues.add('missing_category');continue;}
      if(n==null||n<0||!Number.isSafeInteger(allocated+n)){issues.add('invalid_line');continue;}
      if(n===0)continue;
      allocated+=n;allocations.push({category:c,amount:n/100});
    }
    return finish(parent,allocated);
  }
  if(parent===0)return finish(0,0);
  const c=String(tx.budgetCategory??tx.category??'').trim();
  if(!c){issues.add('missing_category');return finish(parent,0);}
  allocations.push({category:c,amount:parent/100});return finish(parent,parent);
}
export function getTransactionBudgetAllocations(tx: BudgetAllocationInput): TransactionBudgetAllocation[] {
  return resolveTransactionBudgetAllocationEvidence(tx).allocations;
}
