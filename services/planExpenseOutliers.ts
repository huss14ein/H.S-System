import {fiscalPlanIndexForDate,fiscalPlanCycleLabel,fiscalPlanCycleKey} from '../utils/fiscalPlanCalendar';
/**
 * Detect expense transactions that dominate Plan YTD (including possible entry errors).
 * Used for validation warnings and drill-down to Transactions.
 */

import { countsAsExpenseForCashflowKpi } from './transactionFilters';
import { getTransactionBudgetAllocations } from './transactionBudgetAllocations';
import {
  resolveMonthStartDayFromData,
} from '../utils/financialMonth';
import { toSAR } from '../utils/currencyMath';
import { getPersonalAccounts, getPersonalTransactions } from '../utils/wealthScope';
import type { Account, FinancialData } from '../types';

export type PlanExpenseOutlier = {
  transactionId: string;
  date: string;
  category: string;
  amountSar: number;
  monthIndex: number;
  monthLabel: string;
  description: string;
  /** Share of absolute YTD expense actuals (0–1). */
  shareOfYtdExpenses: number;
};

const DEFAULT_MIN_SAR = 50_000;
const DOMINANCE_SHARE = 0.35;

function monthLabelForIndex(year: number, monthIndex: number, monthStartDay: number): string {
  if (monthStartDay === 1) {
    return new Date(year, monthIndex, 1).toLocaleString('default', { month: 'short' });
  }
  return fiscalPlanCycleLabel(year,monthIndex,monthStartDay);
}

/**
 * Flag large or dominant expense lines in the selected plan year.
 */
export function detectPlanExpenseOutliers(args: {
  data: FinancialData | null | undefined;
  year: number;
  monthStartDay?: number;
  sarPerUsd?: number;
  exchangeRate?: number;
  minAmountSar?: number;
}): PlanExpenseOutlier[] {
  const { data, year } = args;
  const monthStartDay = args.monthStartDay ?? resolveMonthStartDayFromData(data);
  const rate = Number(args.sarPerUsd ?? args.exchangeRate);
  const sarPerUsd = Number.isFinite(rate) && rate > 0 ? rate : 3.75;
  const minAmountSar = args.minAmountSar ?? DEFAULT_MIN_SAR;

  const accounts =
    getPersonalAccounts(data) as Account[];
  const accountsById = new Map(accounts.map((a) => [String(a.id ?? ''), a]));
  const txAmountSar = (t: { amount?: number; accountId?: string; account_id?: string }) => {
    const acc = accountsById.get(String(t.accountId ?? t.account_id ?? ''));
    const cur = acc?.currency === 'USD' ? 'USD' : 'SAR';
    return toSAR(Math.abs(Number(t.amount) || 0), cur, sarPerUsd);
  };

  const txs = getPersonalTransactions(data) as Array<{
      id?: string;
      date: string;
      type?: string;
      status?: string;
      amount?: number;
      category?: string;
      budgetCategory?: string;
      description?: string;
      accountId?: string;
      account_id?: string;
    }>;

  type Row = PlanExpenseOutlier & { absSar: number };
  const rows: Row[] = [];
  let ytdExpenseAbs = 0;

  txs.forEach((t) => {
    if (!countsAsExpenseForCashflowKpi(t)) return;
    if ((t.status ?? 'Approved') !== 'Approved') return;
    if (fiscalPlanIndexForDate(t.date,year,monthStartDay)===null) return;

    const allocations = getTransactionBudgetAllocations(t as never);
    allocations.forEach((allocation) => {
      const amountSar = txAmountSar({ ...t, amount: allocation.amount });
      if (!(amountSar > 0)) return;
      ytdExpenseAbs += amountSar;
      const monthIndex = fiscalPlanIndexForDate(t.date, year, monthStartDay);
      if (monthIndex == null || monthIndex < 0 || monthIndex > 11) return;
      rows.push({
        transactionId: String(t.id ?? `${t.date}-${allocation.category}-${amountSar}`),
        date: t.date,
        category: allocation.category,
        amountSar,
        absSar: amountSar,
        monthIndex,
        monthLabel: monthLabelForIndex(year, monthIndex, monthStartDay),
        description: String(t.description ?? '').trim() || allocation.category,
        shareOfYtdExpenses: 0,
      });
    });
  });

  if (ytdExpenseAbs <= 0) return [];

  // Any yearly-period plan category: suppress "large expense" warnings while
  // category YTD is still within that yearly envelope (rent, tuition, iqama, …).
  const ytdByCategory = new Map<string, number>();
  for (const r of rows) {
    ytdByCategory.set(r.category, (ytdByCategory.get(r.category) ?? 0) + r.absSar);
  }
  const yearlyLimitByCategory = new Map<string, number>();
  for (const b of data?.budgets ?? []) {
    if (String(b.period ?? '').toLowerCase() !== 'yearly') continue;
    if (Number(b.year) !== year) continue;
    const cat = String(b.category || '').trim();
    if (!cat) continue;
    yearlyLimitByCategory.set(cat, Math.max(yearlyLimitByCategory.get(cat) ?? 0, Number(b.limit) || 0));
  }
  const withinYearlyPlan = (category: string) => {
    const lim = yearlyLimitByCategory.get(category);
    if (!(lim != null && lim > 0)) return false;
    return (ytdByCategory.get(category) ?? 0) <= lim + 0.0001;
  };

  const withShare = rows.map((r) => ({
    ...r,
    shareOfYtdExpenses: r.absSar / ytdExpenseAbs,
  }));

  return withShare
    .filter((r) => !withinYearlyPlan(r.category))
    .filter((r) => r.absSar >= minAmountSar || r.shareOfYtdExpenses >= DOMINANCE_SHARE)
    .sort((a, b) => b.absSar - a.absSar)
    .slice(0, 12)
    .map(({ absSar: _a, ...rest }) => rest);
}

export function planExpenseOutlierPageAction(
  year: number,
  monthIndex: number,
  category: string,
  monthStartDay=1,
): string {
  const key=fiscalPlanCycleKey(year,monthIndex,monthStartDay);
  return `filter-plan-expense:${key.year}:${key.month}:${encodeURIComponent(category)}`;
}
