import type { Account, FinancialData, Transaction } from '../types';
import { getPersonalAccounts, getPersonalTransactions } from '../utils/wealthScope';
import { countsAsExpenseForCashflowKpi, countsAsIncomeForCashflowKpi } from './transactionFilters';
import { savingsRateSarFinancialMonth } from './financeMetrics';
import { resolveMonthStartDayFromData } from '../utils/financialMonth';
import { toSAR, totalLiquidCashSARFromAccounts } from '../utils/currencyMath';
import { hydrateSarPerUsdDailySeries, fxMapForKpiCompute, getSarPerUsdForCalendarDay } from './fxDailySeries';
import { computePersonalHeadlineNetWorthSar } from './personalNetWorth';
import { computeAvailableLiquiditySar, computeEmergencyFundFloorSar, sumGoalReservesSar } from './availableLiquidity';
import {
  computeHeadlinePersonalInvestmentRoiDecimal,
  type HeadlinePersonalInvestmentRoi,
  type InvestmentCapitalSource,
} from './investmentKpiCore';
import type { SimulatedPriceMap } from './investmentPlatformCardMetrics';
import {
  addMonthsToKey,
  budgetsForFinancialMonthView,
  dateInRange,
  effectiveMonthStartDate,
  financialMonthRange,
  financialMonthRangeFromKey,
  type FinancialMonthKey,
} from '../utils/financialMonth';
import { aggregatePersonalBudgetCategorySpendSar } from './budgetSpendMath';
import {
  adjustMonthExpensesForYearlyPlanHeadroom,
  isYearlyPeriodBudget,
  ytdRangeForFinancialMonth,
} from './budgetOverspendGate';

/**
 * Net worth trend on Dashboard / Summary cards: this month's P&L vs implied net worth at financial month start.
 * Shared so both surfaces show the same percent (not portfolio TWR).
 */
export function computeImpliedFinancialMonthNetWorthTrendPct(
  netWorthSar: number,
  monthlyPnLSar: number,
): number {
  const impliedMonthStart = netWorthSar - monthlyPnLSar;
  if (!Number.isFinite(impliedMonthStart) || Math.abs(impliedMonthStart) < 1e-9) return 0;
  return (monthlyPnLSar / Math.abs(impliedMonthStart)) * 100;
}

export type FinancialMonthCashflowSar = {
  monthlyIncomeSar: number;
  monthlyExpensesSar: number;
  monthlyPnLSar: number;
  currentRange: ReturnType<typeof financialMonthRange>;
};

/**
 * Current financial month income, expenses, and P&amp;L in SAR (transaction-dated FX for USD lines).
 * Single path shared with `computeWealthSummaryReportModel` so Summary matches Dashboard KPIs.
 */
export function financialMonthNetCashflowSar(
  data: FinancialData,
  uiExchangeRate: number,
  fxMap?: Record<string, number>,
): FinancialMonthCashflowSar {
  const map = fxMap ?? fxMapForKpiCompute(data, uiExchangeRate);
  const now = new Date();
  const monthStartDay = resolveMonthStartDayFromData(data);
  const currentRange = financialMonthRange(now, monthStartDay);
  const transactions = getPersonalTransactions(data);
  const accounts = getPersonalAccounts(data) as Account[];
  const accountsById = new Map(accounts.map((a) => [a.id, a]));

  const txCashflowSar = (t: { accountId?: string; amount?: number; date: string }) => {
    const acc = accountsById.get((t as Transaction).accountId ?? '') as Account | undefined;
    const c = acc?.currency === 'USD' ? 'USD' : 'SAR';
    const raw = Math.abs(Number(t.amount) || 0);
    if (c === 'SAR') return raw;
    const day = t.date.slice(0, 10);
    const r = getSarPerUsdForCalendarDay(day, data, uiExchangeRate, map);
    return toSAR(raw, 'USD', r);
  };

  const monthlyTransactions = transactions.filter((t) =>
    dateInRange(t.date, currentRange.start, currentRange.end),
  );
  const monthlyIncomeSar = monthlyTransactions
    .filter((t) => countsAsIncomeForCashflowKpi(t))
    .reduce((sum, t) => sum + txCashflowSar(t), 0);
  const monthlyExpensesSar = monthlyTransactions
    .filter((t) => countsAsExpenseForCashflowKpi(t))
    .reduce((sum, t) => sum + txCashflowSar(t), 0);

  return {
    monthlyIncomeSar,
    monthlyExpensesSar,
    monthlyPnLSar: monthlyIncomeSar - monthlyExpensesSar,
    currentRange,
  };
}

/** KPI figures shared by Dashboard and System Health diagnostics (keep in sync with dashboard aggregation). */
export type DashboardKpiSnapshot = {
  netWorth: number;
  monthlyPnL: number;
  budgetVariance: number;
  roi: number;
  netWorthTrend: number;
  pnlTrend: number;
  /** Checking + Savings, non-negative, converted to SAR (matches KPI cashflow conventions). */
  liquidCashSar: number;
  /** Free-to-deploy liquidity after goal escrow reserves (see `services/availableLiquidity`). */
  availableLiquiditySar: number;
  /** Sum of income (SAR) over the last ~6 months ÷ 6; 0 if no income in window. */
  avgMonthlyIncomeSar6Mo: number;
  /** How ROI net-capital denominator was chosen (`investmentKpiCore`). */
  investmentCapitalSource: InvestmentCapitalSource;
  /** Full headline investment rollup (same path as Investments hub KPI cards). */
  headlineInvestmentExposure: HeadlinePersonalInvestmentRoi;
};

export function computeDashboardKpiSnapshot(
  data: FinancialData | null | undefined,
  exchangeRate: number,
  getAvailableCashForAccount: (accountId: string) => { SAR?: number; USD?: number } | null | undefined,
  simulatedPrices: SimulatedPriceMap = {},
): DashboardKpiSnapshot | null {
  try {
    if (!data) return null;
    const fxMap = fxMapForKpiCompute(data, exchangeRate);
    const headline = computePersonalHeadlineNetWorthSar(data, exchangeRate, {
      getAvailableCashForAccount: getAvailableCashForAccount as (id: string) => { SAR: number; USD: number },
      simulatedPrices,
    });
    const sarPerUsd = headline.sarPerUsd;

    const cf = financialMonthNetCashflowSar(data, exchangeRate, fxMap);
    const { monthlyExpensesSar: monthlyExpenses, monthlyPnLSar: monthlyPnL, currentRange } = cf;
    const monthStartDay = resolveMonthStartDayFromData(data);
    const prevKey: FinancialMonthKey = addMonthsToKey(currentRange.key, -1);
    /** Use `financialMonthRangeFromKey` — do not derive the period via `financialMonthRange(midCalendarDay)`; when `monthStartDay > 15`, a mid-month reference falls before the period start and maps to the wrong financial month. */
    const prevRange = financialMonthRangeFromKey(prevKey, monthStartDay);

    const transactions = getPersonalTransactions(data);
    const accounts = getPersonalAccounts(data) as Account[];
    const accountsById = new Map(accounts.map((a) => [a.id, a]));

    const txCashflowSar = (t: { accountId?: string; amount?: number; date: string }) => {
      const acc = accountsById.get((t as Transaction).accountId ?? '') as Account | undefined;
      const c = acc?.currency === 'USD' ? 'USD' : 'SAR';
      const raw = Math.abs(Number(t.amount) || 0);
      if (c === 'SAR') return raw;
      const day = t.date.slice(0, 10);
      const r = getSarPerUsdForCalendarDay(day, data, exchangeRate, fxMap);
      return toSAR(raw, 'USD', r);
    };

    const budgetToMonthly = (b: { limit: number; period?: string }) =>
      b.period === 'yearly' ? b.limit / 12 : b.period === 'weekly' ? b.limit * (52 / 12) : b.period === 'daily' ? b.limit * (365 / 12) : b.limit;
    const currentMonthBudgets = budgetsForFinancialMonthView(
      data.budgets ?? [],
      currentRange.key,
      monthStartDay,
    );
    // Include yearly-period rows for the plan year even when stored as month=1 only.
    // Do not double-count when a monthly row for the same category already won the view.
    const year = currentRange.key.year;
    const yearlyPlanRows = (data.budgets ?? []).filter(
      (b) => isYearlyPeriodBudget(b) && Number(b.year) === year,
    );
    const budgetsForVariance = [...currentMonthBudgets];
    for (const yb of yearlyPlanRows) {
      const cat = String(yb.category || '').trim().toLowerCase();
      if (budgetsForVariance.some((b) => String(b.category || '').trim().toLowerCase() === cat)) {
        continue;
      }
      budgetsForVariance.push(yb);
    }
    const totalBudget = budgetsForVariance.reduce((sum, b) => sum + budgetToMonthly(b), 0);
    const accountCurrencyById = new Map(
      accounts.map((a) => [String(a.id), (a.currency === 'USD' ? 'USD' : 'SAR') as 'SAR' | 'USD']),
    );
    const monthSpentByCat = aggregatePersonalBudgetCategorySpendSar(
      transactions,
      currentRange.start,
      currentRange.end,
      accountCurrencyById,
      data,
      exchangeRate,
    );
    const { start: ytdStart, end: ytdEnd } = ytdRangeForFinancialMonth(currentRange.key, monthStartDay);
    const ytdSpentByCat = aggregatePersonalBudgetCategorySpendSar(
      transactions,
      ytdStart,
      ytdEnd,
      accountCurrencyById,
      data,
      exchangeRate,
    );
    const adjustedExpenses = adjustMonthExpensesForYearlyPlanHeadroom(monthlyExpenses, {
      budgets: data.budgets ?? [],
      finKey: currentRange.key,
      monthStartDay,
      monthSpentByCat,
      ytdSpentByCat,
    });
    const budgetVariance = totalBudget - adjustedExpenses;

    const lastMonthTransactions = transactions.filter((t) =>
      dateInRange(t.date, prevRange.start, prevRange.end),
    );
    const lastMonthIncome = lastMonthTransactions
      .filter((t) => countsAsIncomeForCashflowKpi(t))
      .reduce((sum, t) => sum + txCashflowSar(t), 0);
    const lastMonthExpenses = lastMonthTransactions
      .filter((t) => countsAsExpenseForCashflowKpi(t))
      .reduce((sum, t) => sum + txCashflowSar(t), 0);
    const lastMonthPnL = lastMonthIncome - lastMonthExpenses;

    const netWorth = headline.netWorth;
    const netWorthTrend = computeImpliedFinancialMonthNetWorthTrendPct(netWorth, monthlyPnL);

    const headlineInv = computeHeadlinePersonalInvestmentRoiDecimal(
      data,
      sarPerUsd,
      getAvailableCashForAccount as (id: string) => { SAR: number; USD: number },
      simulatedPrices,
    );
    const { roi, capitalSource: investmentCapitalSource } = headlineInv;

    const pnlTrend =
      lastMonthPnL !== 0 ? ((monthlyPnL - lastMonthPnL) / Math.abs(lastMonthPnL)) * 100 : monthlyPnL > 0 ? 100 : 0;

    const startKey = addMonthsToKey(currentRange.key, -6);
    const sixMoStart = effectiveMonthStartDate(startKey.year, startKey.month, monthStartDay);
    const incomeLast6Mo = transactions.filter(
      (t) => countsAsIncomeForCashflowKpi(t) && dateInRange(t.date, sixMoStart, currentRange.end),
    );
    const incomeSumSar6Mo = incomeLast6Mo.reduce((s, t) => s + txCashflowSar(t), 0);
    const avgMonthlyIncomeSar6Mo = incomeLast6Mo.length > 0 ? incomeSumSar6Mo / 6 : 0;

    const liquidCashSar = totalLiquidCashSARFromAccounts(
      accounts as Account[],
      getAvailableCashForAccount as (id: string) => { SAR: number; USD: number },
      sarPerUsd,
    );
    const monthsTarget = Math.max(
      1,
      Math.min(24, Number(data.settings?.emergencyFundMonthsTarget) || 6),
    );
    // Approximate essential spend from this month's expenses for the KPI snapshot floor
    // (canonical metrics use the richer useEmergencyFund path; keep this cheap and pure).
    const emergencyFundFloorSar = computeEmergencyFundFloorSar(
      liquidCashSar,
      Math.max(0, monthlyExpenses),
      monthsTarget,
    );
    const availableLiquiditySar = computeAvailableLiquiditySar({
      liquidCashSar,
      reservedSar: sumGoalReservesSar(data),
      emergencyFundFloorSar,
    });

    return {
      netWorth,
      monthlyPnL,
      budgetVariance,
      roi,
      netWorthTrend,
      pnlTrend,
      liquidCashSar,
      availableLiquiditySar,
      avgMonthlyIncomeSar6Mo,
      investmentCapitalSource,
      headlineInvestmentExposure: headlineInv,
    };
  } catch (e) {
    console.error('computeDashboardKpiSnapshot:', e);
    return null;
  }
}

/** Average SAR-based savings rate over the last `months` financial months (including current). */
export function averageSavingsRateSarRolling(
  transactions: Transaction[],
  accounts: Account[],
  data: FinancialData | null | undefined,
  uiExchangeRate: number,
  months: number = 3,
): number {
  if (!transactions.length || months < 1 || !data) return 0;
  hydrateSarPerUsdDailySeries(data, uiExchangeRate);
  const monthStartDay = resolveMonthStartDayFromData(data);
  const now = new Date();
  const { key: currentKey } = financialMonthRange(now, monthStartDay);
  let sum = 0;
  let n = 0;
  for (let i = 0; i < months; i++) {
    const k = addMonthsToKey(currentKey, -i);
    const { start, end } = financialMonthRangeFromKey(k, monthStartDay);
    const mid = new Date((start.getTime() + end.getTime()) / 2);
    sum += savingsRateSarFinancialMonth(transactions, accounts, mid, data, uiExchangeRate);
    n++;
  }
  return n > 0 ? sum / n : 0;
}

/** Data-quality warnings for dashboard / system health (same rules as legacy Dashboard). */
export function computeDashboardValidationWarnings(
  data: FinancialData | null | undefined,
  kpi: DashboardKpiSnapshot | null,
): string[] {
  const warnings: string[] = [];
  if (!data) return warnings;
  const txs = getPersonalTransactions(data);
  const budgets = data.budgets ?? [];
  const accounts = getPersonalAccounts(data) as Account[];
  const now = new Date();
  const monthStartDay = resolveMonthStartDayFromData(data);
  const { key } = financialMonthRange(now, monthStartDay);

  if (!kpi || !Number.isFinite(kpi.netWorth)) warnings.push('Net worth calculation returned an invalid number.');
  if (!kpi || !Number.isFinite(kpi.monthlyPnL)) warnings.push("This month's P&L is invalid.");
  if (!kpi || !Number.isFinite(kpi.budgetVariance)) warnings.push('Budget variance is invalid.');
  if (!kpi || kpi.headlineInvestmentExposure?.roiDecimal == null) warnings.push('Investment ROI is unavailable (nonpositive capital or incomplete history).');
  else if (kpi.headlineInvestmentExposure.roiQuality === 'estimated') warnings.push('Investment ROI is estimated, not verified.');

  const uncategorizedExpenseCount = txs.filter(
    (t) => countsAsExpenseForCashflowKpi(t) && !String((t as Transaction & { budgetCategory?: string }).budgetCategory ?? '').trim(),
  ).length;
  if (uncategorizedExpenseCount > 0) warnings.push(`${uncategorizedExpenseCount} expense transaction(s) are uncategorized.`);

  const currentMonthBudgetCount = budgetsForFinancialMonthView(budgets, key, monthStartDay).length;
  if (currentMonthBudgetCount === 0 && txs.length > 0) warnings.push('No budgets found for the current month.');

  const negativeCashAccounts = accounts.filter((a) => (a.type === 'Checking' || a.type === 'Savings') && (Number(a.balance) || 0) < 0).length;
  if (negativeCashAccounts > 0) warnings.push(`${negativeCashAccounts} cash account(s) have negative balances.`);

  return warnings;
}
