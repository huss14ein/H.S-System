import { exactMinorUnits } from '../utils/exactBookedCash';
import type { Account, FinancialData, Transaction } from '../types';
import { countsAsExpenseForCashflowKpi, countsAsIncomeForCashflowKpi } from './transactionFilters';
import { toSAR } from '../utils/currencyMath';
import {
  dateInRange,
  financialMonthIsoKey,
  financialMonthKeyFromTransactionDate,
  financialMonthLookbackRange,
  financialMonthRange,
  resolveMonthStartDayFromData,
} from '../utils/financialMonth';

type TxIntelLookbackOpts = {
  months?: number;
  monthsLookback?: number;
  data?: FinancialData | null;
};

function resolveLookbackWindow(opts: TxIntelLookbackOpts | undefined, ref = new Date()) {
  const span = opts?.months ?? opts?.monthsLookback ?? 6;
  if (opts?.data) {
    const monthStartDay = resolveMonthStartDayFromData(opts.data);
    const { start, end } = financialMonthLookbackRange(ref, span, monthStartDay);
    return { start, end, monthStartDay, financial: true as const };
  }
  const start = new Date(ref);
  start.setMonth(start.getMonth() - span);
  return { start, end: ref, monthStartDay: 1, financial: false as const };
}

function txInLookbackWindow(date: string, window: ReturnType<typeof resolveLookbackWindow>): boolean {
  return dateInRange(date, window.start, window.end);
}

function txMonthBucketKey(date: string, window: ReturnType<typeof resolveLookbackWindow>): string {
  if (window.financial) {
    return financialMonthIsoKey(financialMonthKeyFromTransactionDate(date, window.monthStartDay));
  }
  const d = new Date(date);
  return `${d.getFullYear()}-${d.getMonth()}`;
}

/** Normalize merchant from bank-style descriptions. */
export function normalizeMerchant(description: string): string {
  const d = (description || '').trim();
  if (!d) return 'Unknown';
  let s = d.replace(/\s+/g, ' ');
  s = s.replace(/^(POS|PURCHASE|DEBIT|CARD\*?|VISA|MC)\s*/i, '');
  s = s.replace(/\s*#\d+.*$/i, '');
  s = s.replace(/\d{2}\/\d{2}\s*$/, '').trim();
  const words = s.split(/\s+/).slice(0, 4);
  return words.join(' ') || 'Unknown';
}

export function spendByMerchant(
  transactions: Transaction[],
  opts?: TxIntelLookbackOpts,
): { merchant: string; total: number }[] {
  const window = resolveLookbackWindow(opts);
  const map = new Map<string, number>();
  transactions.forEach((t) => {
    if (!countsAsExpenseForCashflowKpi(t)) return;
    if (!txInLookbackWindow(t.date, window)) return;
    const m = normalizeMerchant(t.description);
    map.set(m, (map.get(m) || 0) + Math.abs(Number(t.amount) || 0));
  });
  return [...map.entries()]
    .map(([merchant, total]) => ({ merchant, total }))
    .sort((a, b) => b.total - a.total);
}

export interface SalaryDetection {
  detected: boolean;
  estimatedMonthly: number;
  label: string;
  confidence: 'low' | 'medium' | 'high';
}

export function detectSalaryIncome(
  transactions: Transaction[],
  monthsLookback = 6,
  data?: FinancialData | null,
): SalaryDetection {
  const window = resolveLookbackWindow({ monthsLookback, data });
  const income = transactions.filter(
    (t) => countsAsIncomeForCashflowKpi(t) && txInLookbackWindow(t.date, window),
  );
  const byMonth = new Map<string, number[]>();
  income.forEach((t) => {
    const k = txMonthBucketKey(t.date, window);
    const arr = byMonth.get(k) || [];
    arr.push(Math.abs(Number(t.amount) || 0));
    byMonth.set(k, arr);
  });
  const salaries: number[] = [];
  byMonth.forEach((amounts) => {
    const sorted = [...amounts].sort((a, b) => b - a);
    if (sorted[0] >= 2000) salaries.push(sorted[0]);
  });
  if (salaries.length < 2) {
    return { detected: false, estimatedMonthly: 0, label: 'Not enough recurring large credits', confidence: 'low' };
  }
  const avg = salaries.reduce((a, b) => a + b, 0) / salaries.length;
  const variance = salaries.reduce((s, x) => s + (x - avg) ** 2, 0) / salaries.length;
  const cv = avg > 0 ? Math.sqrt(variance) / avg : 1;
  const confidence = cv < 0.15 ? 'high' : cv < 0.35 ? 'medium' : 'low';
  return {
    detected: true,
    estimatedMonthly: Math.round(avg),
    label: `~${Math.round(avg).toLocaleString()}/mo from largest monthly credits`,
    confidence,
  };
}

/**
 * Like {@link detectSalaryIncome} but credits are converted to **SAR** using each transaction account's currency.
 */
export function detectSalaryIncomeSar(
  transactions: Transaction[],
  accounts: Account[],
  sarPerUsd: number,
  monthsLookback = 6,
  data?: FinancialData | null,
): SalaryDetection {
  const accById = new Map(accounts.map((a) => [a.id, a]));
  const window = resolveLookbackWindow({ monthsLookback, data });
  const income = transactions.filter(
    (t) => countsAsIncomeForCashflowKpi(t) && txInLookbackWindow(t.date, window),
  );
  const byMonth = new Map<string, number[]>();
  income.forEach((t) => {
    const k = txMonthBucketKey(t.date, window);
    const cur = accById.get(t.accountId)?.currency === 'USD' ? 'USD' : 'SAR';
    const amtSar = toSAR(Math.abs(Number(t.amount) || 0), cur, sarPerUsd);
    const arr = byMonth.get(k) || [];
    arr.push(amtSar);
    byMonth.set(k, arr);
  });
  const salaries: number[] = [];
  byMonth.forEach((amounts) => {
    const sorted = [...amounts].sort((a, b) => b - a);
    if (sorted[0] >= 2000) salaries.push(sorted[0]);
  });
  if (salaries.length < 2) {
    return { detected: false, estimatedMonthly: 0, label: 'Not enough recurring large credits (SAR)', confidence: 'low' };
  }
  const avg = salaries.reduce((a, b) => a + b, 0) / salaries.length;
  const variance = salaries.reduce((s, x) => s + (x - avg) ** 2, 0) / salaries.length;
  const cv = avg > 0 ? Math.sqrt(variance) / avg : 1;
  const confidence = cv < 0.15 ? 'high' : cv < 0.35 ? 'medium' : 'low';
  return {
    detected: true,
    estimatedMonthly: Math.round(avg),
    label: `~${Math.round(avg).toLocaleString()} SAR/mo from largest monthly credits`,
    confidence,
  };
}

const SUBSCRIPTION_KEYWORDS = /netflix|spotify|apple\.com|google|youtube|prime|disney|hulu|adobe|microsoft|dropbox|icloud|gym|fitness|subscription|saas|hosting|vpn/i;

export function tagSubscriptionLikeExpenses(transactions: Transaction[]): Transaction[] {
  return transactions.filter(
    (t) => countsAsExpenseForCashflowKpi(t) && SUBSCRIPTION_KEYWORDS.test(t.description || '')
  );
}

export function subscriptionSpendMonthly(
  transactions: Transaction[],
  months = 3,
  data?: FinancialData | null,
): { monthlyEstimate: number; count: number } {
  const subs = tagSubscriptionLikeExpenses(transactions);
  const window = resolveLookbackWindow({ months, data });
  const recent = subs.filter((t) => txInLookbackWindow(t.date, window));
  const total = recent.reduce((s, t) => s + Math.abs(Number(t.amount) || 0), 0);
  return { monthlyEstimate: months > 0 ? total / months : 0, count: recent.length };
}

export interface RefundPair {
  expenseId: string;
  incomeId: string;
  amount: number;
  daysApart: number;
}

export function findRefundPairs(transactions: Transaction[], windowDays = 14): RefundPair[] {
  const expenses = transactions.filter((t) => countsAsExpenseForCashflowKpi(t));
  const incomes = transactions.filter((t) => countsAsIncomeForCashflowKpi(t));
  const pairs: RefundPair[] = [];
  const used = new Set<string>();
  for (const e of expenses) {
    if (used.has(e.id)) continue;
    const ea = Math.abs(Number(e.amount) || 0);
    if (ea < 1) continue;
    for (const i of incomes) {
      if (used.has(i.id)) continue;
      const ia = Math.abs(Number(i.amount) || 0);
      if (Math.abs(ea - ia) > 0.5) continue;
      const de = new Date(e.date).getTime();
      const di = new Date(i.date).getTime();
      const days = Math.abs(di - de) / 86400000;
      if (days > windowDays) continue;
      const ed = (e.description || '').slice(0, 20).toLowerCase();
      const id = (i.description || '').slice(0, 20).toLowerCase();
      if (ed && id && !ed.includes('refund') && !id.includes('refund') && ed !== id) continue;
      pairs.push({ expenseId: e.id, incomeId: i.id, amount: ea, daysApart: days });
      used.add(i.id);
      used.add(e.id);
      break;
    }
  }
  return pairs.slice(0, 50);
}

/** BNPL: suggest marking liability when description matches. */
export function detectBnplMentions(transactions: Transaction[]): { description: string; date: string; amount: number }[] {
  const re = /bnpl|installment|instalment|pay[-\s]?later|split\s+payment/i;
  return transactions
    .filter((t) => countsAsExpenseForCashflowKpi(t) && re.test(t.description || ''))
    .slice(0, 20)
    .map((t) => ({
      description: t.description,
      date: t.date,
      amount: Math.abs(Number(t.amount) || 0),
    }));
}

/** Like {@link spendByMerchant} but totals are **SAR** using each expense account currency. */
/** Categorized expense totals in SAR (full ledger, cashflow KPI rules). */
export function expenseTotalsByBudgetCategorySar(
  transactions: Transaction[],
  accounts: Account[],
  sarPerUsd: number,
  opts?: { data?: FinancialData | null; scope?: 'all' | 'current_financial_month' },
): { name: string; value: number }[] {
  const accById = new Map(accounts.map((a) => [a.id, a]));
  const spending = new Map<string, number>();
  let range: { start: Date; end: Date } | null = null;
  if (opts?.data && opts.scope !== 'all') {
    const monthStartDay = resolveMonthStartDayFromData(opts.data);
    const { start, end } = financialMonthRange(new Date(), monthStartDay);
    range = { start, end };
  }
  transactions
    .filter((t) => countsAsExpenseForCashflowKpi(t))
    .forEach((t) => {
      if (range && !dateInRange(t.date, range.start, range.end)) return;
      const rawCategory = (t.budgetCategory || t.category || 'Uncategorized').trim();
      const category = rawCategory.length > 0 ? rawCategory : 'Uncategorized';
      const cur = accById.get(t.accountId)?.currency === 'USD' ? 'USD' : 'SAR';
      const sar = toSAR(Math.abs(Number(t.amount) || 0), cur, sarPerUsd);
      spending.set(category, (spending.get(category) || 0) + sar);
    });
  return Array.from(spending, ([name, value]) => ({ name, value }))
    .filter((x) => Number.isFinite(x.value) && x.value > 0)
    .sort((a, b) => b.value - a.value);
}

export function spendByMerchantSar(
  transactions: Transaction[],
  accounts: Account[],
  sarPerUsd: number,
  opts?: TxIntelLookbackOpts,
): { merchant: string; total: number }[] {
  const window = resolveLookbackWindow(opts);
  const accById = new Map(accounts.map((a) => [a.id, a]));
  const map = new Map<string, number>();
  transactions.forEach((t) => {
    if (!countsAsExpenseForCashflowKpi(t)) return;
    if (!txInLookbackWindow(t.date, window)) return;
    const cur = accById.get(t.accountId)?.currency === 'USD' ? 'USD' : 'SAR';
    const sar = toSAR(Math.abs(Number(t.amount) || 0), cur, sarPerUsd);
    const m = normalizeMerchant(t.description);
    map.set(m, (map.get(m) || 0) + sar);
  });
  return [...map.entries()]
    .map(([merchant, total]) => ({ merchant, total }))
    .sort((a, b) => b.total - a.total);
}

/** Subscription-like keyword spend, average monthly over `months`, amounts in SAR. */
export function subscriptionSpendMonthlySar(
  transactions: Transaction[],
  accounts: Account[],
  sarPerUsd: number,
  months = 3,
  data?: FinancialData | null,
): { monthlyEstimate: number; count: number } {
  const subs = tagSubscriptionLikeExpenses(transactions);
  const window = resolveLookbackWindow({ months, data });
  const accById = new Map(accounts.map((a) => [a.id, a]));
  const recent = subs.filter((t) => txInLookbackWindow(t.date, window));
  let total = 0;
  recent.forEach((t) => {
    const cur = accById.get(t.accountId)?.currency === 'USD' ? 'USD' : 'SAR';
    total += toSAR(Math.abs(Number(t.amount) || 0), cur, sarPerUsd);
  });
  return { monthlyEstimate: months > 0 ? total / months : 0, count: recent.length };
}

/** BNPL mentions with amounts converted to SAR for display and ranking. */
export function detectBnplMentionsSar(
  transactions: Transaction[],
  accounts: Account[],
  sarPerUsd: number
): { description: string; date: string; amount: number }[] {
  const accById = new Map(accounts.map((a) => [a.id, a]));
  const re = /bnpl|installment|instalment|pay[-\s]?later|split\s+payment/i;
  return transactions
    .filter((t) => countsAsExpenseForCashflowKpi(t) && re.test(t.description || ''))
    .slice(0, 20)
    .map((t) => {
      const cur = accById.get(t.accountId)?.currency === 'USD' ? 'USD' : 'SAR';
      return {
        description: t.description,
        date: t.date,
        amount: toSAR(Math.abs(Number(t.amount) || 0), cur, sarPerUsd),
      };
    });
}

/**
 * Refund pairs matched on **SAR-equivalent** amounts (mixed-currency safe).
 */
export function findRefundPairsSar(
  transactions: Transaction[],
  accounts: Account[],
  sarPerUsd: number,
  windowDays = 14,
  toleranceSar = 5
): RefundPair[] {
  const accById = new Map(accounts.map((a) => [a.id, a]));
  const expenses = transactions.filter((t) => countsAsExpenseForCashflowKpi(t));
  const incomes = transactions.filter((t) => countsAsIncomeForCashflowKpi(t));
  const pairs: RefundPair[] = [];
  const used = new Set<string>();
  for (const e of expenses) {
    if (used.has(e.id)) continue;
    const curE = accById.get(e.accountId)?.currency === 'USD' ? 'USD' : 'SAR';
    const ea = toSAR(Math.abs(Number(e.amount) || 0), curE, sarPerUsd);
    if (ea < 1) continue;
    for (const i of incomes) {
      if (used.has(i.id)) continue;
      const curI = accById.get(i.accountId)?.currency === 'USD' ? 'USD' : 'SAR';
      const ia = toSAR(Math.abs(Number(i.amount) || 0), curI, sarPerUsd);
      if (Math.abs(ea - ia) > toleranceSar) continue;
      const de = new Date(e.date).getTime();
      const di = new Date(i.date).getTime();
      const days = Math.abs(di - de) / 86400000;
      if (days > windowDays) continue;
      const ed = (e.description || '').slice(0, 20).toLowerCase();
      const id = (i.description || '').slice(0, 20).toLowerCase();
      if (ed && id && !ed.includes('refund') && !id.includes('refund') && ed !== id) continue;
      pairs.push({ expenseId: e.id, incomeId: i.id, amount: ea, daysApart: days });
      used.add(i.id);
      used.add(e.id);
      break;
    }
  }
  return pairs.slice(0, 50);
}

export interface SplitLine {
  category: string;
  amount: number;
}

/** Validate split lines sum to parent expense amount. */
export function validateSplitTotal(parentAmount: number, lines: SplitLine[]): { ok: boolean; message: string } {
  const parent=exactMinorUnits(parentAmount);
  const amounts=lines.map(l=>exactMinorUnits(l.amount));
  if(parent===null||amounts.some(n=>n===null||n<0n))return {ok:false,message:'Split amounts must be exact nonnegative booked cents.'};
  const expected=parent<0n?-parent:parent;
  const sum=amounts.reduce<bigint>((a,n)=>a+(n??0n),0n);
  return sum===expected?{ok:true,message:''}:{ok:false,message:'Split amounts must exactly equal the transaction booked amount.'};
}
