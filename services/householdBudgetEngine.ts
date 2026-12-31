import {currentFiscalPlanEndIndex,fiscalPlanCycleKey,fiscalPlanIndexForDate,fiscalPlanYearForDate} from '../utils/fiscalPlanCalendar';
/**
 * Household Budget Engine: baseline budgets and cashflow signals.
 * Minimal implementation for build compatibility.
 */

import type { FinancialData, HouseholdMember, MemberAllocation } from '../types';
import { resolveSarPerUsd, toSAR } from '../utils/currencyMath';
import {
  financialMonthColumnIndexForDate,
  currentFinancialMonthColumnEndIndex,
  resolveMonthStartDayFromData,
  financialMonthRangeFromKey,
  financialMonthKey,
  calendarDayStartMs,
} from '../utils/financialMonth';
import { hydrateSarPerUsdDailySeries, getSarPerUsdForCalendarDay } from './fxDailySeries';
import { countsAsExpenseForCashflowKpi, countsAsIncomeForCashflowKpi } from './transactionFilters';
import { computeGoalResolvedAmountsSar } from './goalResolvedTotals';
import { sumTradableCashSarFromInvestmentAccounts } from './investmentCashLedger';
import type { Account } from '../types';

export interface HouseholdMonthlyOverride {
  monthIndex?: number;
  month?: number;
  incomeAdjustment?: number;
  expenseAdjustment?: number;
  note?: string;
  salary?: number;
  adults?: number;
  kids?: number;
  rideSupportOverride?: number;
  unusualMonthExtra?: number;
}

export interface GoalForRouting {
  id: string;
  name: string;
  targetAmount: number;
  currentAmount: number;
  deadline: string;
  savingsAllocationPercent?: number;
}

export interface HouseholdEngineConfig {
  operatingMode?: string;
  transport?: Record<string, unknown>;
  allowances?: Record<string, unknown>;
  obligations?: Record<string, unknown>;
  requiredExpenses?: Record<string, unknown>;
  bucketRules?: Record<string, unknown>;
  [key: string]: unknown;
}

export interface HouseholdBudgetPlanInput {
  monthlySalaryPlan: number[];
  monthlyActualIncome: number[];
  monthlyActualExpense: number[];
  householdDefaults: { adults: number; kids: number };
  monthlyOverrides: HouseholdMonthlyOverride[];
  liquidBalance: number;
  emergencyBalance: number;
  reserveBalance: number;
  goals: GoalForRouting[];
  config: HouseholdEngineConfig;
  /** 0–11: current financial month in the plan year (projection skips past months). */
  currentMonthIndex?: number;
  /**
   * True only when today’s financial year is after `planYear` (not merely month index 11 /
   * December of the current plan year).
   */
  planYearFullyElapsed?: boolean;
  /**
   * Ledger income−expense after the plan year’s last financial month (SAR).
   * Used to reconstruct historical year-end liquid: currentLiquid − postYearNet.
   */
  postPlanYearCashflowNetSar?: number;
}

export interface HouseholdMonthResult {
  monthIndex: number;
  month?: number;
  incomePlanned: number;
  incomeActual: number;
  expensePlanned: number;
  expenseActual: number;
  surplus: number;
  reservePoolAfterDeductions: number;
  routedGoalName?: string;
  routedAmount?: number;
  validationErrors: string[];
  warnings: string[];
  baselineExpense: number;
  cashflowStress: 'healthy' | 'caution' | 'stress' | 'critical';
  plannedNet?: number;
  totalPlannedOutflow?: number;
  totalActualOutflow?: number;
  routedGoalAmount?: number;
  buckets?: Record<string, number>;
}

export interface HouseholdBudgetPlanResult {
  months: HouseholdMonthResult[];
  plannedVsActual: { plannedNet: number; actualNet: number };
  balanceProjection: {
    projectedYearEndLiquid: number;
    openingLiquid?: number;
    /** True when the plan year has no remaining months (past year or Dec of current). */
    planYearFullyElapsed?: boolean;
  };
  recommendations: string[];
  stressSignals?: unknown;
  dynamicBaseline?: unknown;
  emergencyGap?: number;
  reserveGap?: number;
  /** Present when income history is unstable/stable enough to recommend a profile. */
  suggestedProfile?: HouseholdEngineProfile;
}

/** Lightweight placeholder until idle/deferred household engine compute runs. */
export const EMPTY_HOUSEHOLD_BUDGET_PLAN: HouseholdBudgetPlanResult = {
  months: [],
  plannedVsActual: { plannedNet: 0, actualNet: 0 },
  balanceProjection: { projectedYearEndLiquid: 0 },
  recommendations: [],
};

/** Alias for consumers that expect HouseholdMonthPlan (e.g. analytics). */
export type HouseholdMonthPlan = HouseholdMonthResult;

/** Alias for consumers that expect HouseholdEngineResult (e.g. stress, shock drill). */
export type HouseholdEngineResult = HouseholdBudgetPlanResult;

export type HouseholdEngineProfile = 'Moderate' | 'Conservative' | 'Aggressive' | 'Growth' | string;

/** Profile labels and descriptions for UI (e.g. Budgets household engine selector). */
export const HOUSEHOLD_ENGINE_PROFILES: Record<HouseholdEngineProfile, { label: string; description: string }> = {
  Moderate: { label: 'Moderate', description: 'Balanced savings and spending. Good for stable income and medium-term goals.' },
  Conservative: { label: 'Conservative', description: 'Higher emergency and reserve allocation. Prioritizes safety and liquidity.' },
  Aggressive: { label: 'Aggressive', description: 'Wider spending envelope and higher risk tolerance; still allocates to goals and investing.' },
  Growth: { label: 'Growth', description: 'Tighter discretionary envelope than Aggressive; prioritizes goals, retirement, and investing over day-to-day spend.' },
};

/** Default months of expenses to target for emergency fund (e.g. 6). */
export const DEFAULT_EMERGENCY_TARGET_MONTHS = 6;
/** Default months of expenses for reserve pool target (e.g. 2). */
export const DEFAULT_RESERVE_TARGET_MONTHS = 2;

export const DEFAULT_HOUSEHOLD_ENGINE_CONFIG: HouseholdEngineConfig = {
  operatingMode: 'Balanced',
  emergencyTargetMonths: DEFAULT_EMERGENCY_TARGET_MONTHS,
  reserveTargetMonths: DEFAULT_RESERVE_TARGET_MONTHS,
};

export const HOUSEHOLD_ENGINE_SAMPLE_SCENARIOS: Array<{
  id: string;
  name: string;
  label: string;
  incomePct?: number;
  expensePct?: number;
  durationMonths?: number;
  defaults: { adults: number; kids: number };
  overrides: HouseholdMonthlyOverride[];
  config?: HouseholdEngineConfig;
}> = [
  {
    id: 'default',
    name: 'Default',
    label: 'Default',
    defaults: { adults: 2, kids: 0 },
    overrides: [],
  },
];

/**
 * Risk-profile -> household-engine profile mapping used by Budgets auto-sync.
 * Applies only while user profile is still default "Moderate" (manual override should stick).
 */
export function deriveEngineProfileFromRiskProfile(
  currentEngineProfile: HouseholdEngineProfile,
  riskProfileRaw: string
): HouseholdEngineProfile {
  if (currentEngineProfile !== 'Moderate') return currentEngineProfile;
  const riskProfile = String(riskProfileRaw || '').toLowerCase();
  if (riskProfile.includes('conservative')) return 'Conservative';
  if (riskProfile.includes('aggressive')) return 'Aggressive';
  if (riskProfile.includes('growth')) return 'Growth';
  return currentEngineProfile;
}

/**
 * Suggest a more defensive/growth profile when recorded monthly income is unstable/stable.
 * Returns undefined when there is not enough history for a strong signal.
 */
export function suggestProfileFromIncomeVariance(
  monthlyActualIncome: number[] | null | undefined,
): HouseholdEngineProfile | undefined {
  const vals = (monthlyActualIncome ?? []).map((v) => Number(v) || 0).filter((v) => v > 0);
  if (vals.length < 3) return undefined;
  const mean = vals.reduce((a, b) => a + b, 0) / vals.length;
  if (!(mean > 0)) return undefined;
  const variance = vals.reduce((s, v) => s + (v - mean) ** 2, 0) / vals.length;
  const cv = Math.sqrt(variance) / mean;
  if (cv >= 0.35) return 'Conservative';
  if (cv <= 0.12) return 'Growth';
  return undefined;
}

/**
 * Year-end liquid from balances + remaining months — or full-year reconstruction when elapsed.
 * Past months are already inside opening liquid for the *current* plan year — never re-apply them.
 * The unfinished current month contributes only its unposted remainder (planned − actual).
 * Fully elapsed plan years: peel post-year ledger nets from current liquid to recover that year's
 * ending cash, then peel this year's nets for year-start (opening ≠ year-end when cashflow existed).
 */
export function projectYearEndLiquidFromCurrent(args: {
  openingLiquidSar: number;
  monthlySalaryPlan: number[];
  monthlyActualIncome: number[];
  monthlyActualExpense: number[];
  /** 0–11 financial month index for “now”. */
  currentMonthIndex: number;
  /** Fallback monthly expense when a future month has no ledger spend yet. */
  expectedFutureExpenseSar: number;
  /** When true (past plan year), reconstruct year-end from current − post-year nets. */
  planYearFullyElapsed?: boolean;
  /**
   * Income−expense after the plan year (SAR). Subtracted from current liquid when reconstructing
   * an elapsed year’s ending balance.
   */
  postPlanYearCashflowNetSar?: number;
}): number {
  const opening = Math.max(0, Number(args.openingLiquidSar) || 0);
  const cur = clampHouseholdPlanMonthIndex(args.currentMonthIndex);
  const salary = args.monthlySalaryPlan ?? [];
  const income = args.monthlyActualIncome ?? [];
  const expense = args.monthlyActualExpense ?? [];
  const futureExp = Math.max(0, Number(args.expectedFutureExpenseSar) || 0);
  const postYearNet = Number(args.postPlanYearCashflowNetSar) || 0;

  const monthNet = (i: number, allowFutureExpenseFallback: boolean): number => {
    const inc =
      Number(income[i]) > 0 ? Number(income[i]) : Math.max(0, Number(salary[i]) || 0);
    const exp =
      Number(expense[i]) > 0
        ? Number(expense[i])
        : allowFutureExpenseFallback
          ? futureExp
          : 0;
    return inc - exp;
  };

  // Elapsed = plan year before today’s financial year — never treat December (index 11) alone as done.
  if (args.planYearFullyElapsed) {
    // currentLiquid − cashflow after year-end ≈ liquid at that year's close
    return opening - postYearNet;
  }

  let proj = opening;
  // Unposted remainder of the current financial month (opening already includes posted actuals).
  if (cur >= 0 && cur <= 11) {
    const plannedSalary = Math.max(0, Number(salary[cur]) || 0);
    const actualInc = Math.max(0, Number(income[cur]) || 0);
    const actualExp = Math.max(0, Number(expense[cur]) || 0);
    const remainingInc = Math.max(0, plannedSalary - actualInc);
    const expectedExp = futureExp > 0 ? futureExp : actualExp;
    const remainingExp = Math.max(0, expectedExp - actualExp);
    proj += remainingInc - remainingExp;
  }
  // cur === -1 → project all 12 months (future plan year); otherwise months after current.
  for (let i = cur + 1; i < 12; i++) {
    proj += monthNet(i, true);
  }
  return proj;
}

/** Estimated year-start liquid when the plan year is fully elapsed (ledger nets only). */
export function estimateYearStartLiquidFromOpening(
  openingLiquidSar: number,
  _monthlySalaryPlan: number[],
  monthlyActualIncome: number[],
  monthlyActualExpense: number[],
  postPlanYearCashflowNetSar = 0,
): number {
  const yearEnd = Math.max(0, Number(openingLiquidSar) || 0) - (Number(postPlanYearCashflowNetSar) || 0);
  const income = monthlyActualIncome ?? [];
  const expense = monthlyActualExpense ?? [];
  let yearNet = 0;
  for (let i = 0; i < 12; i++) {
    // Ledger-only — do not fill zero months with salary plan (that is for forward projection).
    yearNet += (Number(income[i]) || 0) - (Number(expense[i]) || 0);
  }
  return yearEnd - yearNet;
}

/**
 * Ledger income−expense (SAR) after the last financial month of `planYear`.
 * Used to back out historical year-end liquid from today’s balances.
 */
export function sumHouseholdCashflowNetAfterPlanYear(
  financialData: FinancialData | null | undefined,
  transactions: Array<{ date: string; type?: string; category?: string; amount?: number; accountId?: string }>,
  accounts: Array<{ id?: string; currency?: string }>,
  planYear: number,
  uiExchangeRate: number,
  monthStartDayOverride?: unknown,
  fiscalEndYear=false,
): number {
  if (!Array.isArray(transactions) || transactions.length === 0) return 0;
  const spot = financialData
    ? resolveSarPerUsd(financialData, uiExchangeRate)
    : Number(uiExchangeRate);
  if (!Number.isFinite(spot) || spot <= 0) return 0;
  const monthStartDay =
    monthStartDayOverride != null
      ? monthStartDayOverride
      : financialData
        ? resolveMonthStartDayFromData(financialData)
        : 1;
  const planYearEndMs = financialMonthRangeFromKey(fiscalEndYear?fiscalPlanCycleKey(planYear,11,monthStartDay):{ year: planYear, month: 12 }, monthStartDay).end.getTime();
  if (financialData) {
    hydrateSarPerUsdDailySeries(financialData, uiExchangeRate);
  }
  const accList =
    Array.isArray(accounts) && accounts.length > 0
      ? accounts
      : financialData
        ? ((((financialData as { personalAccounts?: Array<{ id?: string; currency?: string }> }).personalAccounts ??
            financialData.accounts) ?? []) as Array<{ id?: string; currency?: string }>)
        : [];
  const accById = new Map(accList.map((a) => [String(a.id ?? ''), a]));
  let net = 0;
  for (const t of transactions) {
    if (!t.date) continue;
    const dayMs = calendarDayStartMs(t.date);
    if (!Number.isFinite(dayMs) || dayMs <= planYearEndMs) continue;
    const cur = accById.get(String(t.accountId ?? ''))?.currency === 'USD' ? 'USD' : 'SAR';
    const day = String(t.date).slice(0, 10);
    const r =
      financialData && day.length === 10
        ? getSarPerUsdForCalendarDay(day, financialData, uiExchangeRate)
        : spot;
    const amt = toSAR(Math.abs(Number(t.amount) || 0), cur, r);
    if (countsAsIncomeForCashflowKpi(t)) net += amt;
    else if (countsAsExpenseForCashflowKpi(t)) net -= amt;
  }
  return net;
}

export function mapGoalsForRouting(goals: Array<{ id?: string; name?: string; targetAmount?: number; currentAmount?: number; deadline?: string }>): GoalForRouting[] {
  return (goals || []).map((g) => ({
    id: String(g.id ?? ''),
    name: String(g.name ?? ''),
    targetAmount: Number(g.targetAmount ?? 0),
    currentAmount: Number(g.currentAmount ?? 0),
    deadline: String(g.deadline ?? ''),
  }));
}

/** Merge `currentAmount` with resolved linked-wealth SAR (same basis as Goals page). */
export function mergeGoalRowsWithResolvedCurrentSar<T extends { id?: string; currentAmount?: number }>(
  goals: T[] | null | undefined,
  financialData: FinancialData | null | undefined,
  sarPerUsd: number,
): T[] {
  const resolved = computeGoalResolvedAmountsSar(financialData, sarPerUsd);
  return (goals ?? []).map((g) => {
    const id = String(g.id ?? '');
    const fromResolved = id ? resolved.get(id) : undefined;
    return {
      ...g,
      currentAmount: fromResolved !== undefined ? fromResolved : Number(g.currentAmount ?? 0),
    };
  });
}

/**
 * Sum liquid account balances in **SAR**. Pass `sarPerUsd` so USD checking/savings convert correctly.
 */
export function sumLiquidCash(
  accounts: Array<{ type?: string; balance?: number; currency?: string }>,
  sarPerUsd?: number,
): number {
  if (!Array.isArray(accounts)) return 0;
  const rate = Number(sarPerUsd);
  const useFx = Number.isFinite(rate) && rate > 0;
  /** Bank liquid only — Investment account `balance` is often holdings, not idle cash. */
  return accounts
    .filter((a) => ['Checking', 'Savings'].includes(String(a.type ?? '')))
    .reduce((sum, a) => {
      const bal = Math.max(0, Number(a.balance ?? 0));
      if (!useFx) return sum + bal;
      const ccy = a.currency === 'USD' ? 'USD' : 'SAR';
      return sum + toSAR(bal, ccy, rate);
    }, 0);
}

/**
 * Plan-year monthly income/expense totals from cashflow KPI transactions (12 financial-month columns),
 * each converted to SAR (mixed USD/SAR accounts, dated FX when `financialData` has history).
 * Column index uses {@link financialMonthColumnIndexForDate} and settings `monthStartDay` (same as Plan/Budgets).
 */
/** Plan-year column index (0–11) for “today” — respects fiscal month start day. */
export function resolveHouseholdPlanMonthIndex(
  planYear: number,
  ref: Date = new Date(),
  monthStartDay?: unknown,
): number {
  return currentFinancialMonthColumnEndIndex(planYear, ref, monthStartDay ?? 1);
}

/** True when today’s financial year is strictly after `planYear` (December of the plan year is still open). */
export function isHouseholdPlanYearFullyElapsed(
  planYear: number,
  ref: Date = new Date(),
  monthStartDay: unknown = 1,
): boolean {
  return financialMonthKey(ref, monthStartDay).year > planYear;
}

/**
 * Clamp plan-year month index to -1…11.
 * `-1` = plan year has not started yet (all months are future) — must not become `0`.
 */
export function clampHouseholdPlanMonthIndex(raw: unknown): number {
  const n = Math.round(Number(raw));
  if (!Number.isFinite(n)) return 0;
  return Math.max(-1, Math.min(11, n));
}

/**
 * YTD ledger net through the current financial month (inclusive).
 */
export function sumHouseholdYtdActualNet(
  monthlyActualIncome: number[],
  monthlyActualExpense: number[],
  throughIndex: number,
): number {
  const end = Math.round(Number(throughIndex));
  // Future plan year (index -1) → no elapsed months yet
  if (!Number.isFinite(end) || end < 0) return 0;
  const capped = Math.min(11, end);
  let net = 0;
  for (let i = 0; i <= capped; i++) {
    net += (Number(monthlyActualIncome[i]) || 0) - (Number(monthlyActualExpense[i]) || 0);
  }
  return net;
}

export function accumulateHouseholdYearCashflowSar(
  financialData: FinancialData | null | undefined,
  transactions: Array<{ date: string; type?: string; category?: string; amount?: number; accountId?: string }>,
  accounts: Array<{ id?: string; currency?: string }>,
  planYear: number,
  uiExchangeRate: number,
  monthStartDayOverride?: unknown,
  fiscalEndYear=false,
): { monthlyIncome: number[]; monthlyExpense: number[] } {
  const monthlyIncome: number[] = Array(12).fill(0);
  const monthlyExpense: number[] = Array(12).fill(0);
  if (!Array.isArray(transactions)) {
    return { monthlyIncome, monthlyExpense };
  }
  const spot = financialData
    ? resolveSarPerUsd(financialData, uiExchangeRate)
    : Number(uiExchangeRate);
  if (!Number.isFinite(spot) || spot <= 0) {
    return { monthlyIncome, monthlyExpense };
  }
  const monthStartDay =
    monthStartDayOverride != null
      ? monthStartDayOverride
      : financialData
        ? resolveMonthStartDayFromData(financialData)
        : 1;
  if (financialData) {
    hydrateSarPerUsdDailySeries(financialData, uiExchangeRate);
  }
  const accList =
    Array.isArray(accounts) && accounts.length > 0
      ? accounts
      : financialData
        ? ((((financialData as { personalAccounts?: Array<{ id?: string; currency?: string }> }).personalAccounts ??
            financialData.accounts) ?? []) as Array<{ id?: string; currency?: string }>)
        : [];
  const accById = new Map(accList.map((a) => [String(a.id ?? ''), a]));
  transactions.forEach((t) => {
    if (!t.date) return;
    const col = fiscalEndYear?fiscalPlanIndexForDate(t.date,planYear,monthStartDay):financialMonthColumnIndexForDate(t.date, planYear, monthStartDay);
    if (col == null) return;
    const cur = accById.get(String(t.accountId ?? ''))?.currency === 'USD' ? 'USD' : 'SAR';
    const day = String(t.date).slice(0, 10);
    const r =
      financialData && day.length === 10
        ? getSarPerUsdForCalendarDay(day, financialData, uiExchangeRate)
        : spot;
    const amt = toSAR(Math.abs(Number(t.amount) || 0), cur, r);
    if (countsAsIncomeForCashflowKpi(t)) monthlyIncome[col] += amt;
    else if (countsAsExpenseForCashflowKpi(t)) monthlyExpense[col] += amt;
  });
  return { monthlyIncome, monthlyExpense };
}

/** Suggested budget entry from the household engine (unified bulk-add categories). */
export interface HouseholdBudgetCategorySuggestion {
  category: string;
  limit: number;
  period: 'monthly' | 'yearly' | 'weekly' | 'daily';
  tier: 'Core' | 'Supporting' | 'Optional';
  /** Optional short description for UI. */
  hint?: string;
}

/** @deprecated Use HouseholdBudgetCategorySuggestion. */
export type SaudiBudgetCategorySuggestion = HouseholdBudgetCategorySuggestion;

/** KSA expense category descriptions for UI help text and dropdowns. */
export const KSA_EXPENSE_CATEGORY_HINTS: Record<string, string> = {
  'Housing Rent': 'Total rent or mortgage for the year (one yearly budget).',
  'Groceries & Supermarket': 'Food, toiletries, and cleaning supplies.',
  'Utilities': 'Electricity (SEC), Water (NWC). Note: Electricity spikes in summer.',
  'Telecommunications': 'Home Fiber/5G internet and mobile data plans.',
  'Transportation': 'Petrol/Fuel, Riyadh Metro pass, or Uber/Careem budget.',
  'Domestic Help': 'Salary for live-in housemaids or drivers.',
  'Dining & Entertainment': 'Restaurants, cafes, and streaming (Netflix/Shahid).',
  'Insurance Co-pay': 'Small fees paid at clinics during doctor visits.',
  'Debt/Loans': 'Personal loan installments or credit card minimums.',
  'Remittances': 'Funds sent to family outside KSA (for expats).',
  'Pocket Money': 'Cash for small daily needs (tea, snacks, parking).',
  'School Tuition (Semester)': 'Private/international school fees per semester.',
  'Bulk Household Maintenance': 'AC cleaning/servicing before and after summer.',
  'Iqama Renewal': 'Government fee for residency (expats).',
  'Dependent Fees': 'Total annual cost for family members (e.g. SAR 4,800 per person).',
  'Exit/Re-entry Visa': 'For vacations outside the Kingdom.',
  'Vehicle Insurance': 'Mandatory TPL or comprehensive insurance.',
  'Istimara (Registration)': 'Car registration renewal (every 3 years, often budgeted yearly).',
  'Fahas (MVPI)': 'Annual periodic vehicle inspection fee.',
  'School Uniforms & Books': 'Typically one-time in August/September.',
  'Zakat': 'Religious almsgiving (usually 2.5% of eligible wealth).',
  'Annual Vacation': 'Flights and travel for home leave or holidays.',
  'Fresh Produce (Weekly)': 'Fruit, vegetables, bread from local markets (Souqs).',
  'Household Help (Hourly)': 'Hourly cleaning (e.g. Mudarri or Java).',
  'Leisure (Weekly)': 'Weekend outings, cinema, or family gatherings.',
};

/**
 * How much extra room groceries get vs the neutral profile (after the global +10% bump).
 * Conservative = higher essential-food envelope; Aggressive = leaner; Growth = slightly more room than Aggressive while prioritizing investments elsewhere.
 */
function groceryProfileSpendingMultiplier(profile: HouseholdEngineProfile): number {
  if (profile === 'Conservative') return 1.06;
  if (profile === 'Aggressive') return 0.94;
  if (profile === 'Growth') return 0.96;
  return 1.0;
}

/**
 * Groceries & Supermarket as a share of monthly expense base (`baseExpense`).
 * Base formula scales with adults/kids; then +10% vs legacy; then profile multiplier; clamped.
 */
export function groceryShareOfBaseExpense(
  adults: number,
  kids: number,
  profile: HouseholdEngineProfile
): number {
  const extraAdults = Math.max(adults - 1, 0);
  const raw = 0.06 + extraAdults * 0.015 + kids * 0.012;
  const bumped = raw * 1.1;
  const merged = bumped * groceryProfileSpendingMultiplier(profile);
  return Math.max(0.07, Math.min(merged, 0.22));
}

/** Uplift for Core tier suggested limits (explicit +5% vs prior engine). */
export const CORE_CATEGORY_LIMIT_MULTIPLIER = 1.05;

/** +5% on bulk envelope bases (user request), before household scaling. */
const ENVELOPE_BASE_BUMP = 1.05;

/**
 * Larger households need a larger spending envelope relative to the same income (realistic KSA cost pressure).
 * Reference: 2 adults, 0 kids ≈ 1.0.
 */
export function householdConsumptionScale(adults: number, kids: number): number {
  const a = Math.max(1, Math.floor(adults));
  const k = Math.max(0, Math.floor(kids));
  let m = 1;
  if (a > 2) m += 0.048 * (a - 2);
  if (a < 2) m -= 0.035 * (2 - a);
  m += 0.042 * k;
  return Math.max(0.94, Math.min(1.34, m));
}

/**
 * Monthly expense pool used for category templates and engine buckets when actual spend is unknown.
 * Scales with profile selection indirectly via category tilts; scales with headcount here.
 */
export function effectiveTemplateBaseExpense(monthlySalary: number, adults: number, kids: number): number {
  const scale = householdConsumptionScale(adults, kids);
  const heads = Math.max(1, adults + kids);
  if (monthlySalary > 0) {
    const incomeExpenseShare = Math.min(0.7, 0.6 + 0.012 * Math.max(0, heads - 2) + 0.008 * kids);
    return Math.round(monthlySalary * incomeExpenseShare * scale);
  }
  const floor = Math.max(8200, 5400 + heads * 1850);
  return Math.round(floor * scale);
}

function tierProfileTilt(profile: HouseholdEngineProfile, tier: 'Core' | 'Supporting' | 'Optional'): number {
  if (profile === 'Conservative') {
    if (tier === 'Core') return 1.035;
    if (tier === 'Supporting') return 1.025;
    return 0.965;
  }
  if (profile === 'Aggressive') {
    if (tier === 'Core') return 0.985;
    if (tier === 'Supporting') return 1.045;
    return 1.065;
  }
  if (profile === 'Growth') {
    if (tier === 'Core') return 0.992;
    if (tier === 'Supporting') return 1.03;
    return 1.04;
  }
  return 1;
}

/** Same factors as applyTierUplift but without rounding (for monthly bucket sums). */
export function tierAdjustedAmount(
  raw: number,
  tier: 'Core' | 'Supporting' | 'Optional',
  profile: HouseholdEngineProfile
): number {
  let v = raw * tierProfileTilt(profile, tier);
  if (tier === 'Core') v *= CORE_CATEGORY_LIMIT_MULTIPLIER;
  return Math.max(0, v);
}

function applyTierUplift(
  raw: number,
  tier: 'Core' | 'Supporting' | 'Optional',
  profile: HouseholdEngineProfile
): number {
  return Math.round(tierAdjustedAmount(raw, tier, profile));
}

/** Household-engine budget categories with suggested limits from household size and salary.
 * Single source for bulk-add; covers monthly, yearly, weekly. */
export function generateHouseholdBudgetCategories(
  adults: number,
  kids: number,
  monthlySalary: number,
  profile: HouseholdEngineProfile
): HouseholdBudgetCategorySuggestion[] {
  const baseExpense = effectiveTemplateBaseExpense(monthlySalary, adults, kids);
  const incomeAnnual =
    monthlySalary > 0 ? monthlySalary * 12 : Math.max(72000, Math.round(effectiveTemplateBaseExpense(12000, adults, kids) * 12));
  const income = incomeAnnual;
  const savingsMultiplier =
    profile === 'Conservative' ? 1.2 : profile === 'Growth' ? 0.92 : profile === 'Aggressive' ? 0.85 : 1;
  const result: HouseholdBudgetCategorySuggestion[] = [];

  const pct = (share: number, tier: 'Core' | 'Supporting' | 'Optional') =>
    applyTierUplift(baseExpense * share, tier, profile);

  // ——— Monthly (recurring, every 30 days) ———
  const groceriesPct = groceryShareOfBaseExpense(adults, kids, profile);
  result.push({
    category: 'Groceries & Supermarket',
    limit: applyTierUplift(baseExpense * groceriesPct, 'Core', profile),
    period: 'monthly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Groceries & Supermarket'],
  });
  result.push({ category: 'Utilities', limit: pct(0.08, 'Core'), period: 'monthly', tier: 'Core', hint: KSA_EXPENSE_CATEGORY_HINTS['Utilities'] });
  result.push({
    category: 'Telecommunications',
    limit: pct(0.04, 'Core'),
    period: 'monthly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Telecommunications'],
  });
  result.push({
    category: 'Transportation',
    limit: pct(0.1, 'Core'),
    period: 'monthly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Transportation'],
  });
  result.push({
    category: 'Domestic Help',
    limit: pct(0.08, 'Supporting'),
    period: 'monthly',
    tier: 'Supporting',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Domestic Help'],
  });
  result.push({
    category: 'Dining & Entertainment',
    limit: pct(0.06, 'Optional'),
    period: 'monthly',
    tier: 'Optional',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Dining & Entertainment'],
  });
  result.push({
    category: 'Insurance Co-pay',
    limit: pct(0.02, 'Core'),
    period: 'monthly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Insurance Co-pay'],
  });
  result.push({ category: 'Debt/Loans', limit: pct(0.05, 'Core'), period: 'monthly', tier: 'Core', hint: KSA_EXPENSE_CATEGORY_HINTS['Debt/Loans'] });
  result.push({
    category: 'Remittances',
    limit: pct(0.08, 'Supporting'),
    period: 'monthly',
    tier: 'Supporting',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Remittances'],
  });
  result.push({
    category: 'Pocket Money',
    limit: pct(0.02, 'Optional'),
    period: 'monthly',
    tier: 'Optional',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Pocket Money'],
  });
  result.push({
    category: 'Savings & Investments',
    limit: Math.round(applyTierUplift(baseExpense * 0.15, 'Core', profile) * savingsMultiplier),
    period: 'monthly',
    tier: 'Core',
  });
  result.push({ category: 'Health', limit: pct(0.02, 'Core'), period: 'monthly', tier: 'Core' });
  result.push({
    category: 'Personal Care',
    limit: pct(0.03, 'Supporting'),
    period: 'monthly',
    tier: 'Supporting',
  });
  result.push({ category: 'Shopping', limit: pct(0.03, 'Optional'), period: 'monthly', tier: 'Optional' });
  result.push({
    category: 'Miscellaneous',
    limit: pct(0.02, 'Optional'),
    period: 'monthly',
    tier: 'Optional',
  });
  if (kids > 0) {
    result.push({
      category: 'School & Children',
      limit: applyTierUplift(baseExpense * 0.1 + kids * 525, 'Core', profile),
      period: 'monthly',
      tier: 'Core',
    });
  }

  // ——— Yearly / semester-style (limits as stored period) ———
  const semiCore = (share: number) => applyTierUplift(baseExpense * share * 2, 'Core', profile);
  const semiSup = (share: number) => applyTierUplift(baseExpense * share * 2, 'Supporting', profile);
  result.push({
    category: 'Housing Rent',
    limit: applyTierUplift(baseExpense * 0.3 * 12, 'Core', profile),
    period: 'yearly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Housing Rent'],
  });
  result.push({
    category: 'School Tuition (Semester)',
    limit: semiCore(0.1),
    period: 'yearly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['School Tuition (Semester)'],
  });
  result.push({
    category: 'Bulk Household Maintenance',
    limit: semiSup(0.03),
    period: 'yearly',
    tier: 'Supporting',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Bulk Household Maintenance'],
  });

  // ——— Yearly (sinking fund: save a bit each month) ———
  result.push({
    category: 'Iqama Renewal',
    limit: applyTierUplift(income * 0.02, 'Core', profile),
    period: 'yearly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Iqama Renewal'],
  });
  result.push({
    category: 'Dependent Fees',
    limit: applyTierUplift((adults + kids) * 4800, 'Core', profile),
    period: 'yearly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Dependent Fees'],
  });
  result.push({
    category: 'Exit/Re-entry Visa',
    limit: applyTierUplift(income * 0.01, 'Supporting', profile),
    period: 'yearly',
    tier: 'Supporting',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Exit/Re-entry Visa'],
  });
  result.push({
    category: 'Vehicle Insurance',
    limit: applyTierUplift(income * 0.03, 'Core', profile),
    period: 'yearly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Vehicle Insurance'],
  });
  result.push({
    category: 'Istimara (Registration)',
    limit: applyTierUplift(income * 0.01, 'Core', profile),
    period: 'yearly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Istimara (Registration)'],
  });
  result.push({
    category: 'Fahas (MVPI)',
    limit: applyTierUplift(income * 0.005, 'Core', profile),
    period: 'yearly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Fahas (MVPI)'],
  });
  if (kids > 0) {
    result.push({
      category: 'School Uniforms & Books',
      limit: applyTierUplift(kids * 2100, 'Core', profile),
      period: 'yearly',
      tier: 'Core',
      hint: KSA_EXPENSE_CATEGORY_HINTS['School Uniforms & Books'],
    });
  }
  result.push({
    category: 'Zakat',
    limit: applyTierUplift(income * 0.025, 'Core', profile),
    period: 'yearly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Zakat'],
  });
  result.push({
    category: 'Annual Vacation',
    limit: applyTierUplift(income * 0.08, 'Optional', profile),
    period: 'yearly',
    tier: 'Optional',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Annual Vacation'],
  });

  // ——— Weekly ——— (aligned with grocery bump + profile)
  result.push({
    category: 'Fresh Produce (Weekly)',
    limit: Math.round(
      tierAdjustedAmount(baseExpense * 0.03 * 1.1 * groceryProfileSpendingMultiplier(profile), 'Core', profile) / 4.33
    ),
    period: 'weekly',
    tier: 'Core',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Fresh Produce (Weekly)'],
  });
  result.push({
    category: 'Household Help (Hourly)',
    limit: Math.round(tierAdjustedAmount(baseExpense * 0.02, 'Supporting', profile) / 4.33),
    period: 'weekly',
    tier: 'Supporting',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Household Help (Hourly)'],
  });
  result.push({
    category: 'Leisure (Weekly)',
    limit: Math.round(tierAdjustedAmount(baseExpense * 0.02, 'Optional', profile) / 4.33),
    period: 'weekly',
    tier: 'Optional',
    hint: KSA_EXPENSE_CATEGORY_HINTS['Leisure (Weekly)'],
  });

  return result;
}

/** Monthly SAR equivalent for comparing weekly/yearly budget limits. */
export function monthlyEquivalentFromBudgetLimit(
  limit: number,
  period: HouseholdBudgetCategorySuggestion['period']
): number {
  const n = Number(limit) || 0;
  const p = period ?? 'monthly';
  if (p === 'monthly') return n;
  if (p === 'yearly') return n / 12;
  if (p === 'weekly') return n * (52 / 12);
  if (p === 'daily') return n * (365 / 12);
  return n;
}

/** Inverse of monthlyEquivalentFromBudgetLimit (rounded). */
export function budgetLimitFromMonthlyEquivalent(
  monthly: number,
  period: HouseholdBudgetCategorySuggestion['period']
): number {
  const m = Math.max(0, Number(monthly) || 0);
  const p = period ?? 'monthly';
  if (p === 'monthly') return Math.round(m);
  if (p === 'yearly') return Math.round(m * 12);
  if (p === 'weekly') return Math.round(m / (52 / 12));
  if (p === 'daily') return Math.round(m / (365 / 12));
  return Math.round(m);
}

/**
 * Share of monthly salary used as the “spending envelope” when splitting across a subset of categories.
 * Conservative = tighter envelope (more implied savings); Aggressive = wider envelope.
 * Values include +5% uplift (ENVELOPE_BASE_BUMP) vs the legacy engine.
 */
const PROFILE_BULK_ENVELOPE_PCT: Partial<Record<string, number>> = {
  Conservative: 0.52 * ENVELOPE_BASE_BUMP,
  Moderate: 0.58 * ENVELOPE_BASE_BUMP,
  Aggressive: 0.64 * ENVELOPE_BASE_BUMP,
  /** Tighter discretionary envelope than Aggressive; pairs with higher goal/investing weights in the engine. */
  Growth: 0.58 * ENVELOPE_BASE_BUMP,
};

/** Integer halalas (2 dp) proportional split so row sums match the envelope exactly. */
function distributeMonthlyHalalasByLargestRemainder(weights: number[], targetHalalas: number): number[] {
  const n = weights.length;
  if (n === 0) return [];
  const sumW = weights.reduce((a, b) => a + b, 0);
  if (sumW <= 0 || targetHalalas <= 0) {
    return weights.map(() => 0);
  }
  const raw = weights.map((w) => (targetHalalas * w) / sumW);
  const floors = raw.map((r) => Math.floor(r));
  let rem = targetHalalas - floors.reduce((a, b) => a + b, 0);
  const order = raw
    .map((r, i) => ({ i, frac: r - Math.floor(r) }))
    .sort((a, b) => b.frac - a.frac);
  const out = [...floors];
  for (let k = 0; k < rem; k++) {
    const idx = order[k % order.length]?.i ?? 0;
    out[idx] = (out[idx] ?? 0) + 1;
  }
  return out;
}

/**
 * When **all** categories are selected, returns the base suggestions unchanged (engine-merged template).
 * When **fewer** are selected, reallocates `salary × envelope(profile)` across **selected** rows only; **unselected**
 * rows get `limit: 0` so bulk-add UI never shows full template amounts next to unchecked boxes.
 * When **no** categories are selected, every row has `limit: 0` (nothing will be created until user selects rows).
 */
export function computeBulkAddLimitsForSelection(
  baseSuggestions: HouseholdBudgetCategorySuggestion[],
  selectedCategoryNames: string[],
  monthlySalary: number,
  profile: HouseholdEngineProfile,
  adults: number = 2,
  kids: number = 0
): HouseholdBudgetCategorySuggestion[] {
  if (!baseSuggestions.length) return [];
  const salary = Number(monthlySalary) || 0;
  if (salary <= 0) return baseSuggestions.map((c) => ({ ...c }));

  const templateCategorySet = new Set(baseSuggestions.map((c) => c.category));
  /** Ignore stale names so “all current categories selected” still counts as full template (no bogus subset reallocation). */
  const selected = new Set(selectedCategoryNames.filter((n) => n && templateCategorySet.has(n)));
  const allSelected =
    baseSuggestions.length > 0 && baseSuggestions.every((c) => selected.has(c.category));
  if (allSelected) return baseSuggestions.map((c) => ({ ...c }));

  if (selected.size === 0) {
    return baseSuggestions.map((c) => ({ ...c, limit: 0 }));
  }

  const selectedRows = baseSuggestions.filter((c) => selected.has(c.category));

  const basePct = PROFILE_BULK_ENVELOPE_PCT[String(profile)] ?? PROFILE_BULK_ENVELOPE_PCT.Moderate ?? 0.58 * ENVELOPE_BASE_BUMP;
  const headScale = householdConsumptionScale(adults, kids);
  const envelopePct = Math.min(0.74, basePct * Math.min(1.14, headScale / 1.02));
  const envelope = salary * envelopePct;
  const targetHalalas = Math.max(0, Math.round(envelope * 100));

  const weights = selectedRows.map((c) => monthlyEquivalentFromBudgetLimit(c.limit, c.period));
  const sumW = weights.reduce((a, b) => a + b, 0);

  const allocatedHalalas: number[] =
    sumW > 0
      ? distributeMonthlyHalalasByLargestRemainder(weights, targetHalalas)
      : distributeMonthlyHalalasByLargestRemainder(
          selectedRows.map(() => 1),
          targetHalalas,
        );

  const limitByCategory = new Map<string, number>();
  selectedRows.forEach((c, i) => {
    const monthlySar = (allocatedHalalas[i] ?? 0) / 100;
    limitByCategory.set(c.category, budgetLimitFromMonthlyEquivalent(monthlySar, c.period));
  });

  return baseSuggestions.map((c) => {
    if (!selected.has(c.category)) return { ...c, limit: 0 };
    const next = limitByCategory.get(c.category);
    return next != null ? { ...c, limit: next } : { ...c };
  });
}

/** @deprecated Use generateHouseholdBudgetCategories. */
export const generateSaudiBudgetCategories = generateHouseholdBudgetCategories;

/** Build household engine input from plan-style arrays (e.g. Plan page). */
export function buildHouseholdEngineInputFromPlanData(
  monthlyIncomePlanned: number[],
  monthlyIncomeActual: number[],
  monthlyExpenseActual: number[],
  accounts: Array<{ type?: string; balance?: number }>,
  goals: Array<{ id?: string; name?: string; targetAmount?: number; currentAmount?: number; deadline?: string }>,
  options: {
    expectedMonthlySalary?: number;
    adults?: number;
    kids?: number;
    profile?: HouseholdEngineProfile;
    monthlyOverrides?: HouseholdMonthlyOverride[];
    config?: HouseholdEngineConfig;
    /** When set with `sarPerUsd`, goal `currentAmount` is replaced with resolved linked-wealth totals. */
    financialData?: FinancialData | null;
    sarPerUsd?: number;
    currentMonthIndex?: number;
    /** Plan year for post-year cashflow peel (defaults to calendar year). */
    year?: number;
    uiExchangeRate?: number;
    monthStartDay?: unknown;
    fiscalEndYear?:boolean;
    /** Precomputed post-year net; otherwise derived from `financialData` transactions when year elapsed. */
    postPlanYearCashflowNetSar?: number;
  }
): HouseholdBudgetPlanInput {
  const salary = options?.expectedMonthlySalary ?? (monthlyIncomePlanned?.length ? monthlyIncomePlanned.reduce((a, b) => a + b, 0) / monthlyIncomePlanned.length : 0);
  const monthlySalaryPlan = Array.isArray(monthlyIncomePlanned) && monthlyIncomePlanned.length >= 12
    ? monthlyIncomePlanned.slice(0, 12)
    : Array(12).fill(salary);
  const monthlyActualIncome = Array.isArray(monthlyIncomeActual) && monthlyIncomeActual.length >= 12
    ? monthlyIncomeActual.slice(0, 12)
    : Array(12).fill(0);
  const monthlyActualExpense = Array.isArray(monthlyExpenseActual) && monthlyExpenseActual.length >= 12
    ? monthlyExpenseActual.slice(0, 12)
    : Array(12).fill(0);
  const ratePlan = Number(options?.sarPerUsd);
  let liquidBalance = sumLiquidCash(accounts, Number.isFinite(ratePlan) && ratePlan > 0 ? ratePlan : undefined);
  const rate = Number(options?.sarPerUsd);
  if (options?.financialData != null && Number.isFinite(rate) && rate > 0) {
    try {
      const scope = (accounts ?? []) as Account[];
      const all = ((options.financialData.accounts ?? accounts) ?? []) as Account[];
      liquidBalance += sumTradableCashSarFromInvestmentAccounts(scope, all, rate);
    } catch {
      /* keep bank liquid */
    }
  }
  const goalsForEngine =
    options?.financialData != null && Number.isFinite(rate) && rate > 0
      ? mergeGoalRowsWithResolvedCurrentSar(goals, options.financialData, rate)
      : goals;
  const goalsMapped = mapGoalsForRouting(goalsForEngine);
  const planYear = options?.year ?? new Date().getFullYear();
  const monthStartDay =
    options?.monthStartDay ??
    (options?.financialData != null ? resolveMonthStartDayFromData(options.financialData) : 1);
  const currentMonthIndex =
    options?.currentMonthIndex != null
      ? clampHouseholdPlanMonthIndex(options.currentMonthIndex)
      : options?.fiscalEndYear?currentFiscalPlanEndIndex(planYear,new Date(),monthStartDay):resolveHouseholdPlanMonthIndex(planYear,new Date(),monthStartDay);
  const planYearFullyElapsed = options?.fiscalEndYear?fiscalPlanYearForDate(new Date(),monthStartDay)>planYear:isHouseholdPlanYearFullyElapsed(planYear,new Date(),monthStartDay);
  let postPlanYearCashflowNetSar = Number(options?.postPlanYearCashflowNetSar) || 0;
  if (
    options?.postPlanYearCashflowNetSar == null &&
    planYearFullyElapsed &&
    options?.financialData != null
  ) {
    const uiEx = Number(options?.uiExchangeRate ?? options?.sarPerUsd);
    if (Number.isFinite(uiEx) && uiEx > 0) {
      const fd = options.financialData;
      const txs = (
        ((fd as { personalTransactions?: Array<{ date: string; type?: string; category?: string; amount?: number; accountId?: string }> }).personalTransactions ??
          fd.transactions) ??
        []
      ) as Array<{ date: string; type?: string; category?: string; amount?: number; accountId?: string }>;
      const accs = (
        ((fd as { personalAccounts?: Array<{ id?: string; currency?: string }> }).personalAccounts ??
          fd.accounts ??
          accounts) ??
        []
      ) as Array<{ id?: string; currency?: string }>;
      postPlanYearCashflowNetSar = sumHouseholdCashflowNetAfterPlanYear(
        fd,
        txs,
        accs,
        planYear,
        uiEx,
        monthStartDay,
        options?.fiscalEndYear===true,
      );
    }
  }
  return {
    monthlySalaryPlan,
    monthlyActualIncome,
    monthlyActualExpense,
    householdDefaults: { adults: options?.adults ?? 2, kids: options?.kids ?? 0 },
    monthlyOverrides: options?.monthlyOverrides ?? [],
    liquidBalance,
    emergencyBalance: liquidBalance,
    reserveBalance: 0,
    goals: goalsMapped,
    config: { ...DEFAULT_HOUSEHOLD_ENGINE_CONFIG, profile: options?.profile, ...options?.config },
    currentMonthIndex,
    planYearFullyElapsed,
    postPlanYearCashflowNetSar,
  };
}

export function buildHouseholdEngineInputFromData(
  transactions: Array<{ date: string; type?: string; amount?: number; accountId?: string }>,
  accounts: Array<{ type?: string; balance?: number; id?: string; currency?: string }>,
  goals: Array<{ id?: string; name?: string; targetAmount?: number; currentAmount?: number; deadline?: string }>,
  options: {
    year?: number;
    /** Explicit as-of date for consistent historical cutoff and current month calculation. */
    ref?: Date;
    expectedMonthlySalary?: number;
    adults?: number;
    kids?: number;
    profile?: HouseholdEngineProfile;
    monthlyOverrides?: HouseholdMonthlyOverride[];
    config?: HouseholdEngineConfig;
    /** When set with `sarPerUsd`, goal `currentAmount` uses resolved linked-wealth totals (Goals page parity). */
    financialData?: FinancialData | null;
    sarPerUsd?: number;
    /** CurrencyContext rate — required with `financialData` for dated SAR conversion (same as Plan/Budgets). */
    uiExchangeRate?: number;
    /** Financial month start day (1–31); defaults from `financialData.settings` when omitted. */
    monthStartDay?: unknown;
    fiscalEndYear?:boolean;
    /** 0–11 current financial month index in `year` (for year-end liquid projection). */
    currentMonthIndex?: number;
  }
): HouseholdBudgetPlanInput {
  const ref = options?.ref ?? new Date();
  const year = options?.year ?? ref.getFullYear();
  const monthStartDay =
    options?.monthStartDay ??
    (options?.financialData != null
      ? resolveMonthStartDayFromData(options.financialData)
      : 1);
  const salary = options?.expectedMonthlySalary ?? 0;
  const monthlySalaryPlan = Array(12).fill(salary);
  let monthlyActualIncome = Array(12).fill(0);
  let monthlyActualExpense = Array(12).fill(0);
  const rate = Number(options?.sarPerUsd);
  const uiEx = Number(options?.uiExchangeRate ?? options?.sarPerUsd);
  if (Number.isFinite(uiEx) && uiEx > 0) {
    const acc = accumulateHouseholdYearCashflowSar(
      options?.financialData ?? null,
      transactions,
      accounts,
      year,
      uiEx,
      monthStartDay,
      options?.fiscalEndYear===true,
    );
    monthlyActualIncome = acc.monthlyIncome;
    monthlyActualExpense = acc.monthlyExpense;
  } else if (Array.isArray(transactions)) {
    const useFx = Number.isFinite(rate) && rate > 0;
    const spot = useFx ? rate : 1;
    const accById = new Map((accounts ?? []).map((a) => [String(a.id ?? ''), a]));
    transactions.forEach((t) => {
      if (!t.date) return;
      const col=options?.fiscalEndYear?fiscalPlanIndexForDate(t.date,year,monthStartDay):financialMonthColumnIndexForDate(t.date,year,monthStartDay);
      if (col == null) return;
      const raw = Math.max(0, Number(t.amount) ?? 0);
      const cur = useFx && accById.get(String(t.accountId ?? ''))?.currency === 'USD' ? 'USD' : 'SAR';
      const amountSar = useFx ? toSAR(raw, cur, spot) : raw;
      if (countsAsIncomeForCashflowKpi(t)) monthlyActualIncome[col] += amountSar;
      else if (countsAsExpenseForCashflowKpi(t)) monthlyActualExpense[col] += amountSar;
    });
  }
  // Do NOT fill zero-income months with expected salary into monthlyActualIncome —
  // that polluted Trends (identical “actuals” on future months). Salary stays on monthlySalaryPlan.
  const liquidBank = sumLiquidCash(accounts, Number.isFinite(rate) && rate > 0 ? rate : undefined);
  let liquidBalance = liquidBank;
  if (options?.financialData != null && Number.isFinite(rate) && rate > 0) {
    try {
      const scope = (accounts ?? []) as Account[];
      const all = ((options.financialData.accounts ?? accounts) ?? []) as Account[];
      liquidBalance += sumTradableCashSarFromInvestmentAccounts(scope, all, rate);
    } catch {
      /* keep bank liquid if investment cash helper fails */
    }
  }
  const goalsForEngine =
    options?.financialData != null && Number.isFinite(rate) && rate > 0
      ? mergeGoalRowsWithResolvedCurrentSar(goals, options.financialData, rate)
      : goals;
  const goalsMapped = mapGoalsForRouting(goalsForEngine);
  let postPlanYearCashflowNetSar = 0;
  const resolvedMonthIndex =
    options?.currentMonthIndex != null
      ? clampHouseholdPlanMonthIndex(options.currentMonthIndex)
      : options?.fiscalEndYear?currentFiscalPlanEndIndex(year,ref,monthStartDay):resolveHouseholdPlanMonthIndex(year,ref,monthStartDay);
  const planYearFullyElapsed=options?.fiscalEndYear?fiscalPlanYearForDate(ref,monthStartDay)>year:isHouseholdPlanYearFullyElapsed(year,ref,monthStartDay);
  if (planYearFullyElapsed && Number.isFinite(uiEx) && uiEx > 0) {
    postPlanYearCashflowNetSar = sumHouseholdCashflowNetAfterPlanYear(
      options?.financialData ?? null,
      transactions,
      accounts,
      year,
      uiEx,
      monthStartDay,
      options?.fiscalEndYear===true,
    );
  }
  return {
    monthlySalaryPlan,
    monthlyActualIncome,
    monthlyActualExpense,
    householdDefaults: { adults: options?.adults ?? 2, kids: options?.kids ?? 0 },
    monthlyOverrides: options?.monthlyOverrides ?? [],
    liquidBalance,
    emergencyBalance: liquidBalance,
    reserveBalance: 0,
    goals: goalsMapped,
    config: { ...DEFAULT_HOUSEHOLD_ENGINE_CONFIG, profile: options?.profile, ...options?.config },
    currentMonthIndex: resolvedMonthIndex,
    planYearFullyElapsed,
    postPlanYearCashflowNetSar,
  };
}

/** One resolved monthly envelope row for a household member allocation. */
export interface MemberAllocationRow {
  memberId: string;
  memberName: string;
  memberRole: string;
  allocationId: string;
  kind: MemberAllocation['kind'];
  label: string;
  /** Monthly envelope for the requested month (0 when not scheduled that month). */
  monthlyAmount: number;
  categoryId: string;
}

/**
 * Resolve per-member monthly allowance / education envelopes for a given calendar month (1–12).
 * Allocations with an explicit `scheduleMonths` only apply in those months; empty = every month.
 * Disabled allocations (`enabled === false`) and unknown members are dropped.
 */
export function buildMemberAllocationRows(
  members: HouseholdMember[] | null | undefined,
  allocations: MemberAllocation[] | null | undefined,
  month: number,
): MemberAllocationRow[] {
  const m = Math.min(12, Math.max(1, Math.floor(Number(month) || 1)));
  const byId = new Map((members ?? []).map((x) => [x.id, x]));
  const rows: MemberAllocationRow[] = [];
  for (const a of allocations ?? []) {
    if (a.enabled === false) continue;
    const member = byId.get(a.memberId);
    if (!member) continue;
    const schedule = a.scheduleMonths ?? [];
    const appliesThisMonth = schedule.length === 0 || schedule.includes(m);
    rows.push({
      memberId: a.memberId,
      memberName: member.name,
      memberRole: String(member.role),
      allocationId: a.id,
      kind: a.kind,
      label: a.label,
      monthlyAmount: appliesThisMonth ? Math.max(0, Number(a.monthlyAmount) || 0) : 0,
      categoryId: a.categoryId,
    });
  }
  return rows;
}

/** Sum of all member allocation monthly envelopes for a month (convenience for budgets rollup). */
export function sumMemberAllocationsMonthly(
  members: HouseholdMember[] | null | undefined,
  allocations: MemberAllocation[] | null | undefined,
  month: number,
): number {
  return buildMemberAllocationRows(members, allocations, month).reduce((s, r) => s + r.monthlyAmount, 0);
}

export function buildHouseholdBudgetPlan(input: HouseholdBudgetPlanInput): HouseholdBudgetPlanResult {
  const { monthlySalaryPlan, monthlyActualIncome, monthlyActualExpense, liquidBalance, emergencyBalance, reserveBalance, goals, householdDefaults, monthlyOverrides, config } = input;
  const currentMonthIndex = clampHouseholdPlanMonthIndex(
    input.currentMonthIndex ?? resolveHouseholdPlanMonthIndex(new Date().getFullYear()),
  );
  const planYearFullyElapsed = input.planYearFullyElapsed === true;
  const postPlanYearCashflowNetSar = Number(input.postPlanYearCashflowNetSar) || 0;

  const emergencyTargetMonths = Number((config as { emergencyTargetMonths?: number })?.emergencyTargetMonths) || DEFAULT_EMERGENCY_TARGET_MONTHS;
  const reserveTargetMonths = Number((config as { reserveTargetMonths?: number })?.reserveTargetMonths) || DEFAULT_RESERVE_TARGET_MONTHS;
  const operatingMode = String((config as { operatingMode?: string })?.operatingMode || 'Balanced');
  
  // Average only months that have real spend — do not dilute with 12 zero months.
  const expenseValues = (monthlyActualExpense ?? []).map((e) => Number(e) || 0);
  const positiveExpenses = expenseValues.filter((e) => e > 0);
  const elapsedExpenses = expenseValues
    .slice(0, currentMonthIndex + 1)
    .filter((e) => e > 0);
  const avgMonthlyExpense = elapsedExpenses.length > 0
    ? elapsedExpenses.reduce((a, b) => a + b, 0) / elapsedExpenses.length
    : positiveExpenses.length > 0
      ? positiveExpenses.reduce((a, b) => a + b, 0) / positiveExpenses.length
      : 0;
  const avgMonthlySalary = (monthlySalaryPlan ?? []).length > 0
    ? (monthlySalaryPlan ?? []).reduce((a, b) => a + (Number(b) || 0), 0) / (monthlySalaryPlan ?? []).length
    : 0;
  const monthlyExpenseForTargets = avgMonthlyExpense > 0 ? avgMonthlyExpense : (Number(avgMonthlySalary) || 0);
  const initialEmergencyGap = Math.max(0, monthlyExpenseForTargets * emergencyTargetMonths - Number(emergencyBalance ?? 0));
  const initialReserveGap = Math.max(0, monthlyExpenseForTargets * reserveTargetMonths - Number(reserveBalance ?? 0));

  // Calculate profile-based percentages
  const profile = String((config as { profile?: string })?.profile || 'Moderate');
  const suggestedProfile = suggestProfileFromIncomeVariance(monthlyActualIncome);
  const getProfilePercentages = () => {
    if (profile === 'Conservative') {
      return {
        emergencySavings: 0.10, // 10% of income
        reserveSavings: 0.08,   // 8% of income
        goalSavings: 0.05,      // 5% of income
        retirementSavings: 0.15, // 15% of income
        investing: 0.05,         // 5% of income
        kidsFutureSavings: 0.03, // 3% of income
      };
    } else if (profile === 'Aggressive') {
      return {
        emergencySavings: 0.05,
        reserveSavings: 0.03,
        goalSavings: 0.08,
        retirementSavings: 0.18,
        investing: 0.12,
        kidsFutureSavings: 0.05,
      };
    } else if (profile === 'Growth') {
      return {
        emergencySavings: 0.06,
        reserveSavings: 0.04,
        goalSavings: 0.12,
        retirementSavings: 0.22,
        investing: 0.18,
        kidsFutureSavings: 0.05,
      };
    } else { // Moderate
      return {
        emergencySavings: 0.07, // 7% of income
        reserveSavings: 0.05,   // 5% of income
        goalSavings: 0.08,      // 8% of income
        retirementSavings: 0.12, // 12% of income
        investing: 0.10,         // 10% of income
        kidsFutureSavings: 0.04, // 4% of income
      };
    }
  };

  const profilePcts = getProfilePercentages();
  const adults = householdDefaults?.adults ?? 2;
  const kids = householdDefaults?.kids ?? 0;

  // Calculate expense category allocations based on household size and income (KSA-specific)
  const getExpenseAllocations = (income: number, expense: number, monthIndex: number) => {
    const override = monthlyOverrides.find(o => (o.monthIndex === monthIndex || o.month === monthIndex + 1));
    const engineProfile = profile as HouseholdEngineProfile;
    const modeledBase = effectiveTemplateBaseExpense(income, adults, kids);
    const baseExpense = expense > 0 ? expense : modeledBase;

    const groceryShare = groceryShareOfBaseExpense(adults, kids, engineProfile);
    const allocations: Record<string, number> = {
      housing: tierAdjustedAmount(baseExpense * 0.3, 'Core', engineProfile),
      groceries: tierAdjustedAmount(baseExpense * groceryShare, 'Core', engineProfile),
      utilities: tierAdjustedAmount(baseExpense * 0.08, 'Core', engineProfile),
      telecommunications: tierAdjustedAmount(baseExpense * 0.04, 'Core', engineProfile),
      transportation: tierAdjustedAmount(baseExpense * 0.1, 'Core', engineProfile),
      domesticHelp: tierAdjustedAmount(baseExpense * 0.08, 'Supporting', engineProfile),
      diningEntertainment: tierAdjustedAmount(baseExpense * 0.06, 'Optional', engineProfile),
      insuranceCoPay: tierAdjustedAmount(baseExpense * 0.02, 'Core', engineProfile),
      debtLoans: tierAdjustedAmount(baseExpense * 0.05, 'Core', engineProfile),
      remittances: tierAdjustedAmount(baseExpense * 0.08, 'Supporting', engineProfile),
      pocketMoney: tierAdjustedAmount(baseExpense * 0.02, 'Optional', engineProfile),
      food: tierAdjustedAmount(baseExpense * groceryShare, 'Core', engineProfile),
      health: tierAdjustedAmount(baseExpense * 0.02, 'Core', engineProfile),
      personalCare: tierAdjustedAmount(baseExpense * 0.03, 'Supporting', engineProfile),
      entertainment: tierAdjustedAmount(baseExpense * 0.06, 'Optional', engineProfile),
      shopping: tierAdjustedAmount(baseExpense * 0.03, 'Optional', engineProfile),
      miscellaneous: tierAdjustedAmount(baseExpense * 0.02, 'Optional', engineProfile),
    };

    const semiAnnualExpenses = {
      schoolTuition: tierAdjustedAmount(baseExpense * 0.1, 'Core', engineProfile) / 6,
      householdMaintenance: tierAdjustedAmount(baseExpense * 0.03, 'Supporting', engineProfile) / 6,
    };
    Object.assign(allocations, semiAnnualExpenses);

    const heads = Math.max(1, adults + kids);
    const annualExpenses = {
      iqamaRenewal: tierAdjustedAmount(income * 0.02, 'Core', engineProfile) / 12,
      dependentFees: tierAdjustedAmount(heads * 4800, 'Core', engineProfile) / 12,
      exitReentryVisa: tierAdjustedAmount(income * 0.01, 'Supporting', engineProfile) / 12,
      vehicleInsurance: tierAdjustedAmount(income * 0.03, 'Core', engineProfile) / 12,
      istimara: tierAdjustedAmount(income * 0.01, 'Core', engineProfile) / 12,
      fahas: tierAdjustedAmount(income * 0.005, 'Core', engineProfile) / 12,
      schoolUniformsBooks: (kids > 0 ? tierAdjustedAmount(kids * 2100, 'Core', engineProfile) : 0) / 12,
      zakat: tierAdjustedAmount(income * 0.025, 'Core', engineProfile) / 12,
      annualVacation: tierAdjustedAmount(income * 0.08, 'Optional', engineProfile) / 12,
    };
    Object.assign(allocations, annualExpenses);

    const weeklyExpenses = {
      freshProduce:
        tierAdjustedAmount(baseExpense * 0.03 * 1.1 * groceryProfileSpendingMultiplier(engineProfile), 'Core', engineProfile) *
        4.33,
      householdHelpHourly: tierAdjustedAmount(baseExpense * 0.02, 'Supporting', engineProfile) * 4.33,
      leisureWeekly: tierAdjustedAmount(baseExpense * 0.02, 'Optional', engineProfile) * 4.33,
    };
    Object.assign(allocations, weeklyExpenses);

    // Apply overrides if present
    if (override?.expenseAdjustment) {
      const adjustment = override.expenseAdjustment;
      Object.keys(allocations).forEach(key => {
        allocations[key] = allocations[key] * (1 + adjustment / 100);
      });
    }

    // Apply summer utility spike (June, July, August in KSA - months 6, 7, 8)
    if (monthIndex >= 5 && monthIndex <= 7) {
      allocations.utilities = allocations.utilities * 1.5; // 50% increase in summer
    }

    return allocations;
  };

  let remainingEmergencyGap = initialEmergencyGap;
  let remainingReserveGap = initialReserveGap;
  let cumulativeLiquid = liquidBalance;
  let activeGoal: GoalForRouting | null = null;
  const goalsWithRemaining = goals.filter(g => (g.targetAmount - g.currentAmount) > 0);
  if (goalsWithRemaining.length > 0) {
    // Prioritize goal with closest deadline
    activeGoal = goalsWithRemaining.reduce((closest, g) => {
      if (!closest) return g;
      const closestDeadline = new Date(closest.deadline);
      const gDeadline = new Date(g.deadline);
      return gDeadline < closestDeadline ? g : closest;
    });
  }

  const months: HouseholdMonthResult[] = (monthlySalaryPlan.length ? monthlySalaryPlan : Array(12).fill(0)).map((_, i) => {
    const override = monthlyOverrides.find(o => (o.monthIndex === i || o.month === i + 1));
    const inc = override?.salary ?? Number(monthlySalaryPlan[i] ?? 0);
    const exp = Number(monthlyActualExpense[i] ?? 0);
    const actualInc = Number(monthlyActualIncome[i] ?? 0);
    /** Planning cashflow: real txs first; fall back to salary plan (not written into incomeActual). */
    const incomeForCashflow = actualInc > 0 ? actualInc : inc;
    const plannedNetMonth = inc - exp;
    const surplus = incomeForCashflow - exp;
    
    // Calculate buckets
    const buckets: Record<string, number> = {};
    
    // 1. Expense buckets (from actual/planned expenses)
    const expenseAllocations = getExpenseAllocations(inc, exp, i);
    Object.assign(buckets, expenseAllocations);
    
    // 2. Calculate available for savings (income - expenses)
    const availableForSavings = Math.max(0, inc - exp);
    
    // 3. Emergency savings (priority 1) - Fixed division by zero and overflow
    const monthsRemaining = Math.max(1, 12 - i);
    const emergencyGapPerMonth = remainingEmergencyGap > 0 ? remainingEmergencyGap / monthsRemaining : 0;
    const emergencyFromProfile = availableForSavings * profilePcts.emergencySavings;
    const emergencyTarget = remainingEmergencyGap > 0 
      ? Math.min(emergencyFromProfile, emergencyGapPerMonth, availableForSavings) // Ensure we don't exceed available
      : availableForSavings * profilePcts.emergencySavings * 0.5; // Maintain 50% of allocation even when funded
    buckets.emergencySavings = Math.max(0, Math.min(Math.round(emergencyTarget), availableForSavings));
    remainingEmergencyGap = Math.max(0, remainingEmergencyGap - buckets.emergencySavings);
    
    // 4. Reserve savings (priority 2) - Fixed division by zero
    const remainingAfterEmergency = Math.max(0, availableForSavings - buckets.emergencySavings);
    const reserveGapPerMonth = remainingReserveGap > 0 ? remainingReserveGap / monthsRemaining : 0;
    const reserveFromProfile = remainingAfterEmergency * profilePcts.reserveSavings;
    const reserveTarget = remainingReserveGap > 0
      ? Math.min(reserveFromProfile, reserveGapPerMonth, remainingAfterEmergency)
      : reserveFromProfile;
    buckets.reserveSavings = Math.max(0, Math.min(Math.round(reserveTarget), remainingAfterEmergency));
    remainingReserveGap = Math.max(0, remainingReserveGap - buckets.reserveSavings);
    
    // 5. Goal savings (priority 3) - Fixed division by zero
    const remainingAfterReserve = Math.max(0, remainingAfterEmergency - buckets.reserveSavings);
    if (activeGoal && operatingMode !== 'Protection First') {
      const goalRemaining = Math.max(0, activeGoal.targetAmount - activeGoal.currentAmount);
      const goalGapPerMonth = goalRemaining / monthsRemaining;
      const goalFromProfile = remainingAfterReserve * profilePcts.goalSavings;
      const goalAllocation = Math.min(goalFromProfile, goalGapPerMonth, remainingAfterReserve);
      buckets.goalSavings = Math.max(0, Math.min(Math.round(goalAllocation), remainingAfterReserve));
    } else {
      buckets.goalSavings = Math.max(0, Math.min(Math.round(remainingAfterReserve * profilePcts.goalSavings), remainingAfterReserve));
    }
    
    // 6. Retirement savings
    const remainingAfterGoal = remainingAfterReserve - buckets.goalSavings;
    buckets.retirementSavings = Math.max(0, Math.round(remainingAfterGoal * profilePcts.retirementSavings));
    
    // 7. Investing
    const remainingAfterRetirement = remainingAfterGoal - buckets.retirementSavings;
    buckets.investing = Math.max(0, Math.round(remainingAfterRetirement * profilePcts.investing));
    
    // 8. Kids future savings (if applicable)
    if (kids > 0) {
      const remainingAfterInvesting = remainingAfterRetirement - buckets.investing;
      buckets.kidsFutureSavings = Math.max(0, Math.round(remainingAfterInvesting * profilePcts.kidsFutureSavings));
    } else {
      buckets.kidsFutureSavings = 0;
    }
    
    // Update cumulative liquid balance - account for bucket allocations reducing available cash
    const totalBucketAllocations = Object.values(buckets).reduce((sum, val) => sum + (val as number), 0);
    const netCashFlow = surplus - (totalBucketAllocations - expenseAllocations.housing - expenseAllocations.groceries - expenseAllocations.utilities - expenseAllocations.transportation - expenseAllocations.health - expenseAllocations.personalCare - expenseAllocations.entertainment - expenseAllocations.shopping - expenseAllocations.miscellaneous);
    cumulativeLiquid = Math.max(0, cumulativeLiquid + netCashFlow);
    
    // Calculate cashflow stress
    let cashflowStress: 'healthy' | 'caution' | 'stress' | 'critical' = 'healthy';
    if (surplus < 0) {
      const denom = Math.max(1, incomeForCashflow || inc);
      const deficitPct = Math.abs(surplus) / denom;
      if (deficitPct > 0.3) cashflowStress = 'critical';
      else if (deficitPct > 0.15) cashflowStress = 'stress';
      else cashflowStress = 'caution';
    } else if (surplus < (incomeForCashflow || inc) * 0.1) {
      cashflowStress = 'caution';
    }
    
    // Validation and warnings — only flag elapsed months (future deficits are projections, not “issues”)
    const validationErrors: string[] = [];
    const warnings: string[] = [];
    
    if (i <= currentMonthIndex && surplus < 0) {
      validationErrors.push(`Negative cashflow: ${Math.round(Math.abs(surplus)).toLocaleString()}`);
    }
    if (cumulativeLiquid < 0) {
      validationErrors.push(`Liquid balance negative: ${Math.round(Math.abs(cumulativeLiquid)).toLocaleString()}`);
    }
    if (remainingEmergencyGap > 0 && i === 11) {
      warnings.push(`Emergency fund still ${Math.round(remainingEmergencyGap).toLocaleString()} short of target`);
    }
    if (remainingReserveGap > 0 && i === 11) {
      warnings.push(`Reserve pool still ${Math.round(remainingReserveGap).toLocaleString()} short of target`);
    }

    const savingsBucketKeys = new Set([
      'emergencySavings',
      'reserveSavings',
      'goalSavings',
      'retirementSavings',
      'investing',
      'kidsFutureSavings',
    ]);
    /** Duplicate representations of canonical spend buckets — do not double-count in planned totals. */
    const consumptionAliasKeys = new Set(['food', 'entertainment']);
    const savingsTotal = Array.from(savingsBucketKeys).reduce((s, k) => s + (Number((buckets as Record<string, number>)[k]) || 0), 0);
    const consumptionFromBuckets = Object.entries(buckets).reduce((sum, [k, v]) => {
      if (savingsBucketKeys.has(k) || consumptionAliasKeys.has(k)) return sum;
      return sum + (Number(v) || 0);
    }, 0);
    const txExpense = Math.max(0, Number(monthlyActualExpense[i] ?? 0));
    /** Modeled spend plan from buckets; ledger actuals stay on expenseActual / totalActualOutflow. */

    return {
      monthIndex: i,
      month: i + 1,
      incomePlanned: inc,
      incomeActual: actualInc,
      expensePlanned: consumptionFromBuckets,
      expenseActual: txExpense,
      surplus,
      reservePoolAfterDeductions: Math.max(0, cumulativeLiquid),
      routedGoalName: activeGoal?.name,
      routedAmount: buckets.goalSavings,
      routedGoalAmount: buckets.goalSavings,
      validationErrors,
      warnings,
      baselineExpense: exp,
      cashflowStress,
      plannedNet: plannedNetMonth,
      totalPlannedOutflow: consumptionFromBuckets + savingsTotal,
      totalActualOutflow: txExpense,
      buckets,
    };
  });
  
  const plannedNet = months.reduce(
    (s, m) => s + (Number(m.incomePlanned) || 0) - (Number(m.expensePlanned) || 0),
    0,
  );
  const actualNet = sumHouseholdYtdActualNet(
    monthlyActualIncome,
    monthlyActualExpense,
    currentMonthIndex,
  );
  const futureExpenseFallback =
    avgMonthlyExpense > 0
      ? avgMonthlyExpense
      : Math.round(effectiveTemplateBaseExpense(avgMonthlySalary, adults, kids));
  const openingLiquidDisplay = planYearFullyElapsed
    ? estimateYearStartLiquidFromOpening(
        liquidBalance,
        monthlySalaryPlan,
        monthlyActualIncome,
        monthlyActualExpense,
        postPlanYearCashflowNetSar,
      )
    : liquidBalance;
  const projectedYearEndLiquid = projectYearEndLiquidFromCurrent({
    openingLiquidSar: liquidBalance,
    monthlySalaryPlan,
    monthlyActualIncome,
    monthlyActualExpense,
    currentMonthIndex,
    expectedFutureExpenseSar: futureExpenseFallback,
    planYearFullyElapsed,
    postPlanYearCashflowNetSar,
  });

  const recommendations: string[] = [];
  if (initialEmergencyGap > 0) {
    recommendations.push(`Build emergency fund: ~${Math.round(initialEmergencyGap).toLocaleString()} short of ${emergencyTargetMonths} months of expenses.`);
  }
  if (initialReserveGap > 0) {
    recommendations.push(`Top up reserve pool: ~${Math.round(initialReserveGap).toLocaleString()} short of ${reserveTargetMonths} months target.`);
  }
  if (goalsWithRemaining.length > 0 && operatingMode !== 'Protection First') {
    recommendations.push(`Active goal: ${activeGoal?.name || 'Multiple goals'} - allocate savings toward goal achievement.`);
  }
  if (operatingMode === 'Aggressive Goal' && goalsWithRemaining.length === 0) {
    recommendations.push('No active goals. Consider setting new financial goals to maximize growth.');
  }
  if (suggestedProfile && suggestedProfile !== profile) {
    recommendations.push(`Income variance suggests switching profile to ${suggestedProfile}.`);
  }

  return {
    months,
    plannedVsActual: { plannedNet, actualNet },
    balanceProjection: {
      projectedYearEndLiquid,
      openingLiquid: openingLiquidDisplay,
      planYearFullyElapsed,
    },
    recommendations,
    emergencyGap: initialEmergencyGap,
    reserveGap: initialReserveGap,
    suggestedProfile,
  };
}
