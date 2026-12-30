import {fiscalYearForFinancialKey} from '../utils/financialMonth';
import type { Budget } from '../types';
import { evaluateStrictBudgetDecision } from './strictBudgetEvidenceDecision';
import { bookedMinorUnits } from './transactionBudgetAllocations';
import type { FinancialMonthKey } from '../utils/financialMonth';
import { annualEnvelopeEvidenceForCategory, annualEnvelopeLimitForCategory, monthlyEquivalentStoredLimit } from './budgetEnvelopeMath';
import type { BudgetViewMode } from './budgetViewSpendWindows';
import { isYearlyPeriodBudget, normalizeBudgetPeriod } from './budgetPeriod';

const WEEKS_PER_MONTH = 52 / 12;
const DAYS_PER_MONTH = 365 / 12;

/**
 * Spend cap for the active Budgets view (weekly spend vs weekly cap, not monthly cap).
 */
export function spendingCapForBudgetView(
  budgetView: BudgetViewMode,
  period: Budget['period'] | string | undefined,
  storedLimit: number,
): number {
  const p = normalizeBudgetPeriod(period);
  const limit = Number(storedLimit) || 0;
  const monthly = monthlyEquivalentStoredLimit({ limit, period: p });

  switch (budgetView) {
    case 'Weekly':
      if (p === 'weekly') return limit;
      if (p === 'daily') return limit * 7;
      if (p === 'yearly') return limit / 52;
      return monthly / WEEKS_PER_MONTH;
    case 'Daily':
      if (p === 'daily') return limit;
      if (p === 'weekly') return limit / 7;
      if (p === 'yearly') return limit / 365;
      return monthly / DAYS_PER_MONTH;
    case 'Yearly':
      if (p === 'yearly') return limit;
      return 0; // a monthly equivalent is not an approved annual cap
    case 'Monthly':
    default:
      if (p === 'yearly') return limit;
      return monthly;
  }
}

export type BudgetUtilizationLabel = 'Healthy' | 'Watch' | 'Critical';

export type BudgetCardVisualMetrics = {
    spent: number;
    spentYtd: number;
    annualEnvelopeLimit: number;
    primaryBarValue: number;
    primaryBarMax: number;
    secondaryBarValue?: number;
    secondaryBarMax?: number;
    /** Headline dial, health badge, and trend context — monthly in dual-envelope mode. */
    percentage: number;
    /** Annual envelope bar when `showDualEnvelope`. */
    annualPercentage?: number;
    utilizationLabel: BudgetUtilizationLabel;
    annualUtilizationLabel?: BudgetUtilizationLabel;
    colorClass: string;
    monthlyLimit: number;
    /** Cap for the active view window (matches dial % and single-period bars). */
    periodSpendCap: number;
    showDualEnvelope: boolean;
    annualCapUnverified?: boolean;
    /**
     * Soft info: this period is hot vs monthly pace / monthly-eq, but YTD is still within
     * the yearly plan (any yearly-period category — not rent-only).
     */
    lumpyMonthWithinAnnual?: boolean;
};

export function utilizationLabelFromPercentage(percentage: number): BudgetUtilizationLabel {
    const pct = Number.isFinite(percentage) ? percentage : 0;
    if (pct > 100) return 'Critical';
    if (pct > 90) return 'Watch';
    return 'Healthy';
}

export function colorClassFromUtilization(label: BudgetUtilizationLabel): string {
    if (label === 'Critical') return 'bg-danger';
    if (label === 'Watch') return 'bg-warning';
    return 'bg-primary';
}

function safePct(numerator: number, denominator: number): number {
    if (!Number.isFinite(numerator) || !Number.isFinite(denominator) || denominator <= 0) return 0;
    return (numerator / denominator) * 100;
}

/**
 * Card dial + bars for Budgets (own, shared, admin overview).
 * In Monthly view with a monthly-period row and annual envelope: headline % is **this month**,
 * not YTD vs annual cap.
 */
export function buildBudgetCardVisualMetrics(args: {
    budgetView: BudgetViewMode;
    period: Budget['period'] | string | undefined;
    limit: number;
    spentPeriod: number;
    spentYtd: number;
    annualEnvelopeLimit: number;
}): BudgetCardVisualMetrics {
    const { budgetView, period, limit, spentPeriod, spentYtd, annualEnvelopeLimit } = args;
    const p = normalizeBudgetPeriod(period);
    const monthlyLimit = monthlyEquivalentStoredLimit({ limit, period: p });
    const periodSpendCap = spendingCapForBudgetView(budgetView, p, limit);
    const showDualEnvelope =
        budgetView === 'Monthly' && p === 'monthly' && annualEnvelopeLimit > 0;

    // Any yearly-period row: Critical/Watch always use YTD vs annual cap (not week/day ÷52/÷365),
    // so lumpy yearly spend does not false-Critical in Weekly/Daily views.
    if (p === 'yearly' && budgetView !== 'Yearly') {
        const percentage = safePct(spentYtd, limit);
        const utilizationLabel = utilizationLabelFromPercentage(percentage);
        const monthEq = limit > 0 ? limit / 12 : 0;
        const lumpyMonthWithinAnnual =
            monthEq > 0 && spentPeriod > monthEq * 1.05 && percentage <= 100;
        return {
            spent: spentPeriod,
            spentYtd,
            annualEnvelopeLimit: 0,
            primaryBarValue: spentYtd,
            primaryBarMax: limit > 0 ? limit : 1,
            percentage,
            utilizationLabel,
            colorClass: colorClassFromUtilization(utilizationLabel),
            monthlyLimit,
            periodSpendCap: limit > 0 ? limit : 1,
            showDualEnvelope: false,
            lumpyMonthWithinAnnual,
        };
    }

    if (showDualEnvelope) {
        const monthCap = spendingCapForBudgetView('Monthly', p, limit);
        const percentage = safePct(spentPeriod, monthCap);
        const annualPercentage = safePct(spentYtd, annualEnvelopeLimit);
        const utilizationLabel = utilizationLabelFromPercentage(percentage);
        const annualUtilizationLabel = utilizationLabelFromPercentage(annualPercentage);
        const lumpyMonthWithinAnnual = percentage > 105 && annualPercentage <= 100;
        return {
            spent: spentPeriod,
            spentYtd,
            annualEnvelopeLimit,
            primaryBarValue: spentYtd,
            primaryBarMax: annualEnvelopeLimit,
            secondaryBarValue: spentPeriod,
            secondaryBarMax: monthCap > 0 ? monthCap : 1,
            percentage,
            annualPercentage,
            utilizationLabel,
            annualUtilizationLabel,
            colorClass: colorClassFromUtilization(utilizationLabel),
            monthlyLimit,
            periodSpendCap: monthCap > 0 ? monthCap : 1,
            showDualEnvelope: true,
            lumpyMonthWithinAnnual,
        };
    }

    if (budgetView === 'Yearly') {
        const approvedAnnual = p==='yearly' ? limit : annualEnvelopeLimit>0 ? annualEnvelopeLimit : null;
        const yearCap = approvedAnnual ?? 0;
        const percentage = safePct(spentPeriod, yearCap);
        const utilizationLabel = utilizationLabelFromPercentage(percentage);
        return {
            spent: spentPeriod,
            spentYtd,
            annualEnvelopeLimit: 0,
            primaryBarValue: spentPeriod,
            primaryBarMax: yearCap > 0 ? yearCap : 1,
            percentage,
            utilizationLabel,
            colorClass: colorClassFromUtilization(utilizationLabel),
            monthlyLimit,
            periodSpendCap: yearCap > 0 ? yearCap : 1,
            showDualEnvelope: false,
            annualCapUnverified: approvedAnnual==null,
            lumpyMonthWithinAnnual: false,
        };
    }

    const percentage = safePct(spentPeriod, periodSpendCap);
    const utilizationLabel = utilizationLabelFromPercentage(percentage);
    return {
        spent: spentPeriod,
        spentYtd,
        annualEnvelopeLimit: annualEnvelopeLimit > 0 ? annualEnvelopeLimit : 0,
        primaryBarValue: spentPeriod,
        primaryBarMax: periodSpendCap > 0 ? periodSpendCap : 1,
        percentage,
        utilizationLabel,
        colorClass: colorClassFromUtilization(utilizationLabel),
        monthlyLimit,
        periodSpendCap: periodSpendCap > 0 ? periodSpendCap : 1,
        showDualEnvelope: false,
        lumpyMonthWithinAnnual: false,
    };
}

export function annualEnvelopeForBudgetRow(
  category: string,
  year: number,
  budgets: Budget[],
  period: Budget['period'] | string | undefined,
  monthStartDay: unknown = 1,
): number {
  if (isYearlyPeriodBudget({ period })) return 0;
  return annualEnvelopeLimitForCategory(category, year, budgets, monthStartDay);
}

/** Yearly view must disclose source evidence, including a partial or projected plan. */
export type YearlyBudgetDisplayEvidence = {
  annualApprovedSar:number|null; annualRecordedSar:number; annualProjectionSar:number|null;
  annualEvidenceLabel:string; annualCapUnverified:boolean; annualZeroCap:boolean;
};
export function yearlyBudgetDisplayEvidence(category:string,year:number,ownerScopedRows:Budget[],monthStartDay:unknown=1):YearlyBudgetDisplayEvidence{
 const e=annualEnvelopeEvidenceForCategory(category,year,ownerScopedRows,monthStartDay);
 const labels={approved_yearly:'Approved annual cap',complete_monthly_plan:'Complete recorded monthly plan (12 months)',partial_plan:'Partial recorded plan — annual cap not verified',projected_monthly:'Projected only — annual cap not verified',missing:'No approved annual cap',conflict:'Conflicting budget rows — annual cap not verified'} as const;
 return {annualApprovedSar:e.approvedCapSar,annualRecordedSar:e.recordedTotalSar,annualProjectionSar:e.projectionSar,annualEvidenceLabel:labels[e.kind],annualCapUnverified:e.approvedCapSar==null,annualZeroCap:e.approvedCapSar===0};
}

/** Independent display evidence; selected card row never substitutes for another ceiling. */
export type MonthlyAnnualBudgetDisplayEvidence = {
  monthlyCapSar:number|null; annualCapSar:number|null; monthRecordedSar:number|null; yearRecordedSar:number|null;
  monthlyRemainingSar:number|null; annualRemainingSar:number|null; decision:'within'|'over'|'unverified';
  reason:string; evidenceComplete:boolean; annualProjectionSar:number|null; annualEvidenceLabel:string;
};
export function monthlyAnnualBudgetDisplayEvidence(args:{category:string;finKey:FinancialMonthKey;monthStartDay:unknown;budgets:Budget[];monthRecordedSar:number|null;yearRecordedSar:number|null;evidenceComplete:boolean}):MonthlyAnnualBudgetDisplayEvidence {
 const m=bookedMinorUnits(args.monthRecordedSar),y=bookedMinorUnits(args.yearRecordedSar);
 const exact=args.evidenceComplete&&m!=null&&m>=0&&y!=null&&y>=0;
 const d=evaluateStrictBudgetDecision({...args,monthSpentSar:m==null?NaN:m/100,ytdSpentSar:y==null?NaN:y/100,evidenceComplete:exact});
 const annual=yearlyBudgetDisplayEvidence(args.category,fiscalYearForFinancialKey(args.finKey,args.monthStartDay),args.budgets,args.monthStartDay);
 const remaining=(cap:number|null,spent:number|null)=>{const c=bookedMinorUnits(cap);return exact&&c!=null&&spent!=null?(c-spent)/100:null;};
 return {monthlyCapSar:d.monthlyCapSar,annualCapSar:d.annualCapSar,monthRecordedSar:m==null?null:m/100,yearRecordedSar:y==null?null:y/100,monthlyRemainingSar:remaining(d.monthlyCapSar,m),annualRemainingSar:remaining(d.annualCapSar,y),decision:d.status,reason:d.reason,evidenceComplete:exact,annualProjectionSar:annual.annualProjectionSar,annualEvidenceLabel:annual.annualEvidenceLabel};
}
