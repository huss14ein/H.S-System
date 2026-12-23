import type { Account, Transaction } from '../types';
import { resolveSarPerUsd, toSAR } from '../utils/currencyMath';
import { bookedMinorUnits, resolveTransactionBudgetAllocationEvidence } from './transactionBudgetAllocations';
import { bookedAmountToSarMinor } from './budgetSpendMath';
import { countsAsExpenseForCashflowKpi, countsAsIncomeForCashflowKpi } from './transactionFilters';

export function transactionApprovalStatus(t: Pick<Transaction, 'status'>): 'Approved' | 'Pending' | 'Rejected' {
  const s = String(t.status ?? 'Approved').trim().toLowerCase();
  if (s === 'pending') return 'Pending';
  if (s === 'rejected') return 'Rejected';
  return 'Approved';
}

export function expenseGroupLabel(t: Pick<Transaction, 'budgetCategory' | 'category'>): string {
  const raw = String(t.budgetCategory ?? t.category ?? '').trim();
  return raw || 'Uncategorized';
}

export function cashTransactionAmountSar(args: {
  tx: Pick<Transaction, 'amount' | 'accountId'>;
  accountsById: Map<string, Pick<Account, 'currency'>>;
  sarPerUsd: number;
}): number {
  const { tx, accountsById } = args;
  const acc = accountsById.get(String(tx.accountId ?? ''));
  const cur = acc?.currency === 'USD' ? 'USD' : 'SAR';
  return toSAR(Number(tx.amount) || 0, cur, args.sarPerUsd);
}

export function computeMonthlyCashflowKpisSar(args: {
  data: { wealthUltraConfig?: { fxRate?: number | null } | null } | null | undefined;
  uiSarPerUsd?: number;
  accounts: Account[];
  transactions: Transaction[];
}): {
  sarPerUsd: number;
  incomeSar: number;
  expenseSar: number;
  netSar: number;
  expenseBreakdown: Array<{ name: string; value: number }>;
  allocationResidualSar: number;
  allocationIssueCount: number;
} {
  const sarPerUsd = resolveSarPerUsd(args.data, args.uiSarPerUsd);
  const accountsById = new Map<string, Pick<Account, 'currency'>>(args.accounts.map((a) => [a.id, { currency: a.currency }]));
  const approved = (args.transactions ?? []).filter((t) => transactionApprovalStatus(t) === 'Approved');
  const totalBookedSar=(rows:Transaction[])=>rows.reduce((sum,t)=>{
    const n=bookedMinorUnits(t.amount);if(n==null)return sum;
    const currency=accountsById.get(String(t.accountId??''))?.currency??'SAR';
    const amount=bookedAmountToSarMinor(Math.abs(n),currency,sarPerUsd);
    if(amount==null)return sum;
    if(!Number.isSafeInteger(sum+amount))throw new Error('Budget amount exceeds safe minor-unit range.');
    return sum+amount;
  },0)/100;
  const incomeSar=totalBookedSar(approved.filter(countsAsIncomeForCashflowKpi));
  const expenseSar=totalBookedSar(approved.filter(countsAsExpenseForCashflowKpi));

  const spending = new Map<string, number>();
  let booked=0, allocated=0, allocationIssueCount=0;
  approved.filter(countsAsExpenseForCashflowKpi).forEach(t=>{
    const accountCurrency=accountsById.get(String(t.accountId??''))?.currency;
    const currency=accountCurrency??'SAR';
    const evidence=resolveTransactionBudgetAllocationEvidence(t,currency);
    if(evidence.parentMinor==null){allocationIssueCount++;return;}
    const parent=bookedAmountToSarMinor(evidence.parentMinor,currency,sarPerUsd);
    if(parent==null){allocationIssueCount++;return;}
    let lineSum=0;
    for(const line of evidence.allocations){const n=bookedAmountToSarMinor(bookedMinorUnits(line.amount)!,currency,sarPerUsd);if(n==null)continue;lineSum+=n;spending.set(line.category,(spending.get(line.category)??0)+n);}
    if(!Number.isSafeInteger(booked+parent)||!Number.isSafeInteger(allocated+lineSum))throw new Error('Budget amount exceeds safe minor-unit range.');
    booked+=parent;allocated+=lineSum;
    if(!accountCurrency||!evidence.complete||lineSum!==parent)allocationIssueCount++;
  });
  const expenseBreakdown=Array.from(spending,([name,value])=>({name,value:value/100})).sort((a,b)=>b.value-a.value);
  return {sarPerUsd,incomeSar,expenseSar,netSar:((bookedMinorUnits(incomeSar)??0)-(bookedMinorUnits(expenseSar)??0))/100,expenseBreakdown,allocationResidualSar:(booked-allocated)/100,allocationIssueCount};
}
