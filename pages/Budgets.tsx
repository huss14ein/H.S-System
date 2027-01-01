import BudgetPeriodRegister from '../components/BudgetPeriodRegister';
import {projectBudgetPeriodTransactions} from '../services/budgetPeriodAttribution';
import {currentFiscalPlanEndIndex} from '../utils/fiscalPlanCalendar';
import {fiscalYearForFinancialKey,financialMonthLabel} from '../utils/financialMonth';
import AnnualBudgetAttribution from '../components/AnnualBudgetAttribution';
import type {AnnualAllocationProjection,AnnualAllocationSummary} from '../services/annualBudgetAttributionProjection';
import {usePrivacyMask} from '../context/PrivacyContext';
import FiscalPeriodClosing from '../components/FiscalPeriodClosing';
import {useCurrentActiveSalaryPlan} from '../hooks/useCurrentActiveSalaryPlan';
import EducationReimbursementReview from '../components/EducationReimbursementReview';
import SalaryBudgetPlanReview from '../components/SalaryBudgetPlanReview';
import { detailedBudgetCategoryGuide } from '../services/budgetCategoryGuide';
import {useSourceNativeRecovery,sourceRecoveryHeld} from '../hooks/useSourceNativeRecovery';
import {useConsolidatedSourceHold,hasUnverifiedInvestmentScope} from '../components/SourceInvestmentAuthorityPanel';
import SmartBudgetAllocation from '../components/SmartBudgetAllocation';
import CrossScopeRefundAuthorityPanel from '../components/CrossScopeRefundAuthorityPanel';
import MixedRetirementBudgetSummary from '../components/MixedRetirementBudgetSummary';
import {projectRetirementMixedBudget,hasRetirementMixedAccounting} from '../services/retirementMixedBudget';
import BudgetReallocationPanel, {type BudgetReallocationScope} from '../components/BudgetReallocationPanel';
import {bookedMinorUnits} from '../services/transactionBudgetAllocations';
import RefundAttributionSummary from '../components/RefundAttributionSummary';
import OriginalRefundRegister from '../components/OriginalRefundRegister';
import {projectOriginalRefundBudgets,hasOriginalRefundAccounting} from '../services/originalRefundAttribution';
import React, { useMemo, useState, useContext, useEffect, useRef, useCallback, startTransition } from 'react';
import BudgetCardShell from '../components/BudgetCardShell';
import BudgetCardMetricsBlocks from '../components/BudgetCardMetricsBlocks';
import HouseholdEngineSkeleton from '../components/HouseholdEngineSkeleton';
import BudgetOwnPortfolioCard from '../components/BudgetOwnPortfolioCard';
import BudgetUsageDial from '../components/BudgetUsageDial';
import { DataContext } from '../context/DataContext';
import Modal from '../components/Modal';
import { Budget, Goal, type Page } from '../types';
import { PencilIcon } from '../components/icons/PencilIcon';
import { TrashIcon } from '../components/icons/TrashIcon';
import { useFormatCurrency } from '../hooks/useFormatCurrency';
import { useCurrency } from '../context/CurrencyContext';
import { ChevronLeftIcon } from '../components/icons/ChevronLeftIcon';
import { ChevronRightIcon } from '../components/icons/ChevronRightIcon';
import { CreditCardIcon } from '../components/icons/CreditCardIcon';
import { SparklesIcon } from '../components/icons/SparklesIcon';
import { ExclamationTriangleIcon } from '../components/icons/ExclamationTriangleIcon';
import { CheckCircleIcon } from '../components/icons/CheckCircleIcon';
import { LinkIcon } from '../components/icons/LinkIcon';
import Combobox from '../components/Combobox';
import { supabase } from '../services/supabaseClient';
import { resolveRecipientUserByEmail } from '../utils/shareRecipientLookup';
import { useConfirmAction } from '../hooks/useConfirmAction';
import { summarizeBudgetForConfirm } from '../utils/recordConfirmMessages';
import { AuthContext } from '../context/AuthContext';
import InfoHint from '../components/InfoHint';
import PageLayout from '../components/PageLayout';
import PageActionsDropdown from '../components/PageActionsDropdown';
import SectionCard from '../components/SectionCard';
import CollapsibleSection from '../components/CollapsibleSection';
import { countsAsExpenseForCashflowKpi } from '../services/transactionFilters';
import { buildBudgetDrillDownAction, triggerSpendingDrillDown } from '../services/spendingDrillDown';
import { buildBudgetSpendFingerprint } from '../services/budgetSpendFingerprint';
import { scheduleClearPageAction } from '../utils/scheduleClearPageAction';
import { fetchSharedConsumedMap } from '../services/sharedBudgetConsumedRpc';
import BudgetSharedRpcStatusLine from '../components/budgets/BudgetSharedRpcStatusLine';
import BudgetSharedRpcBanner from '../components/budgets/BudgetSharedRpcBanner';
import BudgetRecurringBillsPanel from '../components/budgets/BudgetRecurringBillsPanel';
import {
    accumulateHouseholdYearCashflowSar,
    buildHouseholdBudgetPlan,
    EMPTY_HOUSEHOLD_BUDGET_PLAN,
    buildHouseholdEngineInputFromData,
    computeBulkAddLimitsForSelection,
    HOUSEHOLD_ENGINE_PROFILES,
    HOUSEHOLD_ENGINE_SAMPLE_SCENARIOS,
    generateHouseholdBudgetCategories,
    KSA_EXPENSE_CATEGORY_HINTS,
    monthlyEquivalentFromBudgetLimit,
    type HouseholdEngineProfile,
    type HouseholdMonthlyOverride,
} from '../services/householdBudgetEngine';
import { resolveHouseholdAutoSetup } from '../services/householdAutoSetup';
import { useHouseholdProfileDraft } from '../hooks/useHouseholdProfileDraft';
import { toast } from '../context/ToastContext';
/** Explanations for each budget category (KSA + generic). Used for InfoHint next to category names. */
const BUDGET_CATEGORY_HINTS: Record<string, string> = {
    ...KSA_EXPENSE_CATEGORY_HINTS,
    Food: 'Groceries, dining out, and household food spending. Track all food-related expenses here.',
    Transportation: 'Fuel, public transport, ride-share, and vehicle costs. Petrol, metro, Uber/Careem, or car maintenance.',
    Housing: 'Rent, mortgage, or housing-related payments. Prefer a single yearly Housing Rent budget from the household engine.',
    Utilities: 'Electricity, water, gas, and similar bills. Note: electricity often spikes in summer.',
    Shopping: 'General retail and non-essential purchases. Clothing, household items, or discretionary shopping.',
    Entertainment: 'Subscriptions, dining out, and leisure. Restaurants, streaming (Netflix/Shahid), cinema, and hobbies.',
    Health: 'Medical, pharmacy, and wellness. Doctor visits, prescriptions, and health-related expenses.',
    Education: 'Tuition, books, and training. School fees, courses, and learning materials.',
    'Savings & Investments': 'Optional lifestyle tracking only. Use if you want a soft spending bucket, but salary-to-investment KPIs and broker funding targets come from Settings + investment deposits, not from this budget row.',
    'Personal Care': 'Toiletries, grooming, and self-care. Haircuts, skincare, and personal hygiene products.',
    Miscellaneous: 'Other or uncategorized expenses. Use when a transaction does not fit other categories.',
    'School & Children': 'School fees, uniforms, books, and child-related education or activities.',
    Rent: 'Rent payments. Use Housing if you prefer a single housing category.',
};

function getCategoryHint(category: string): string {
    return detailedBudgetCategoryGuide(category) ?? BUDGET_CATEGORY_HINTS[category] ?? `Track spending in "${category}". Assign transactions to this category to compare against the limit.`;
}
import {
    predictFutureMonths,
    generateCommonScenarios,
    detectSpendingAnomaliesFromTransactions,
    detectSeasonality,
    effectiveMonthExpense,
    effectiveMonthIncome,
    selectHouseholdTrendMonths,
    resolveHouseholdTrendsThroughMonth,
    type PredictiveForecast,
    type ScenarioAnalysis,
    type BudgetAnomaly,
    type SeasonalityPattern,
} from '../services/householdBudgetAnalytics';
import { detectRecurringBillPatterns, addBenchmarkComparison } from '../services/hybridBudgetCategorization';
import { useFinancialEnginesIntegration } from '../hooks/useFinancialEnginesIntegration';
import EnhancementInsightStrip from '../components/EnhancementInsightStrip';
import { useFinancialEnhancementInsights } from '../hooks/useFinancialEnhancementInsights';
import { useEmergencyFund } from '../hooks/useEmergencyFund';
import { learnAndAutoAdjust } from '../services/aiBudgetAutomation';
import { getPersonalAccounts, getOriginalPurchaseBudgetTransactions } from '../utils/wealthScope';
import { useSelfLearning } from '../context/SelfLearningContext';
import { useCanonicalSpotFx } from '../hooks/useCanonicalFinancialMetrics';
import { usePageDeferredData } from '../context/PageDeferredDataContext';
import { useDeferredIdleCompute } from '../hooks/useDeferredIdleCompute';
import { scheduleIdleWorkAsync } from '../utils/runWhenIdle';
import { yieldToMain } from '../utils/yieldToMain';
import { useSpendingCommandCenterModel } from '../hooks/useSpendingCommandCenterModel';
import SpendingCommandCenter from '../components/spending/SpendingCommandCenter';
import {
    budgetAppliesToFinancialView,
    canonicalBudgetStorageMonth,
    dedupeBudgetRowsForFinancialView,
    addMonthsToKey,
    calendarMonthRangeFromIsoKey,
    currentCalendarMonthIso,
    dateInRange,
    financialMonthKey,
    financialMonthRangeFromKey,
    resolveMonthStartDayFromData,
    type FinancialMonthKey,
} from '../utils/financialMonth';
import { formatLedgerDateYmd } from '../utils/transactionLedgerFilters';
import AIAdvisor from '../components/AIAdvisor';
import {
    dedupeSharedBudgetRows,
    dedupeSharedBudgetRowsForFinancialView,
    normalizeSharedBudgetRowFromRpc,
    sharedBudgetRowInPlanYear,
    makeSharedOwnerCategoryKey,
    normalizeSharedCategoryKey,
    normalizeSharedOwnerKey,
} from '../services/sharedBudgetKeys';
import { aggregatePersonalBudgetSpendEvidenceSar, expenseAmountSarForBudget, transactionDateInSpendWindow } from '../services/budgetSpendMath';
import { getTransactionBudgetAllocations, resolveTransactionBudgetAllocationEvidence } from '../services/transactionBudgetAllocations';
import {
    aggregateSmartFillSpendByCategorySar,
    buildSmartFillThreeFinancialMonthSegments,
    monthlySuggestionsFromCategoryTotals,
} from '../services/smartFillBudgetHistory';
import {
    clampDateToFinancialMonthBounds,
    computeBudgetSpendWindows,
    computeMonthlySpendWindowsForFinancialKey,
    formatBudgetSpendWindowLabel,
} from '../services/budgetViewSpendWindows';
import {
    annualEnvelopeForBudgetRow,
    yearlyBudgetDisplayEvidence,
    monthlyAnnualBudgetDisplayEvidence,
    type MonthlyAnnualBudgetDisplayEvidence,
    buildBudgetCardVisualMetrics,
} from '../services/budgetCardMetrics';
import { isYearlyPeriodBudget } from '../utils/budgetPeriod';
import {
    buildAdvanceFromNextMonthNoteTag,
    effectiveMonthlyLimitSar,
    nextFinancialMonthKey,
    parseAdvanceFromNextMonthNote,
    summarizeFinalizedAdvanceTransfers,
} from '../services/budgetAdvanceFromNextMonth';
import { buildBudgetMonthOpenHints } from '../services/budgetMonthOpenAssistant';
import BudgetMonthOpenBanner from '../components/BudgetMonthOpenBanner';

/** Compare current view spend vs prior period (same calendar length as main range) for card trends. */
function budgetTrendFromPeriods(previousPeriodSpent: number, currentPeriodSpent: number): {
    previousPeriodSpent: number;
    trendDelta: number;
    trendDirection: 'up' | 'down' | 'flat';
} {
    const prev = Number.isFinite(previousPeriodSpent) ? Math.max(0, previousPeriodSpent) : 0;
    const cur = Number.isFinite(currentPeriodSpent) ? Math.max(0, currentPeriodSpent) : 0;
    const delta = cur - prev;
    if (Math.abs(delta) < 0.005) return { previousPeriodSpent: prev, trendDelta: 0, trendDirection: 'flat' };
    return { previousPeriodSpent: prev, trendDelta: delta, trendDirection: delta > 0 ? 'up' : 'down' };
}

/** Args for `get_shared_budget_consumed_for_me`: window must match the owner's Budgets cards for the selected view. */
function sharedBudgetConsumedRpcArgs(
    budgetView: 'Monthly' | 'Weekly' | 'Daily' | 'Yearly',
    ref: Date,
    currentYear: number,
    currentMonth: number,
    monthStartDay: number,
): { p_year: number | null; p_month: number | null; p_range_start: string | null; p_range_end: string | null } {
    const iso = (d: Date) => {
        const y = d.getFullYear();
        const m = String(d.getMonth() + 1).padStart(2, '0');
        const day = String(d.getDate()).padStart(2, '0');
        return `${y}-${m}-${day}`;
    };
    const startOfDay = (d: Date) => {
        const x = new Date(d);
        x.setHours(0, 0, 0, 0);
        return x;
    };
    const endOfDay = (d: Date) => {
        const x = new Date(d);
        x.setHours(23, 59, 59, 999);
        return x;
    };

    if (budgetView === 'Monthly') {
        if (Number(monthStartDay) === 1) {
        return { p_year: currentYear, p_month: currentMonth, p_range_start: null, p_range_end: null };
        }
        const { start, end } = financialMonthRangeFromKey({ year: currentYear, month: currentMonth }, monthStartDay);
        return { p_year: null, p_month: null, p_range_start: iso(startOfDay(start)), p_range_end: iso(endOfDay(end)) };
    }
    if (budgetView === 'Yearly') {
        const {rangeStart:rs,rangeEnd:re}=computeBudgetSpendWindows({budgetView:'Yearly',currentYear,currentMonth,monthStartDay,anchorDate:ref});
        return { p_year: null, p_month: null, p_range_start: iso(startOfDay(rs)), p_range_end: iso(endOfDay(re)) };
    }
    if (budgetView === 'Weekly') {
        const refClamped = clampDateToFinancialMonthBounds(ref, { year: currentYear, month: currentMonth }, monthStartDay);
        const day = refClamped.getDay();
        const diffToMonday = (day + 6) % 7;
        const rangeStart = startOfDay(refClamped);
        rangeStart.setDate(rangeStart.getDate() - diffToMonday);
        const rangeEndDate = new Date(rangeStart);
        rangeEndDate.setDate(rangeStart.getDate() + 6);
        const rangeEnd = endOfDay(rangeEndDate);
        return { p_year: null, p_month: null, p_range_start: iso(rangeStart), p_range_end: iso(rangeEnd) };
    }
    // Daily
    const refClamped = clampDateToFinancialMonthBounds(ref, { year: currentYear, month: currentMonth }, monthStartDay);
    const rs = startOfDay(refClamped);
    const re = endOfDay(refClamped);
    return { p_year: null, p_month: null, p_range_start: iso(rs), p_range_end: iso(re) };
}

function sharedBudgetConsumedRpcArgsForRange(rangeStart: Date, rangeEnd: Date): {
    p_year: number | null;
    p_month: number | null;
    p_range_start: string;
    p_range_end: string;
} {
    const iso = (d: Date) => {
        const y = d.getFullYear();
        const m = String(d.getMonth() + 1).padStart(2, '0');
        const day = String(d.getDate()).padStart(2, '0');
        return `${y}-${m}-${day}`;
    };
    const startOfDay = (d: Date) => {
        const x = new Date(d);
        x.setHours(0, 0, 0, 0);
        return x;
    };
    const endOfDay = (d: Date) => {
        const x = new Date(d);
        x.setHours(23, 59, 59, 999);
        return x;
    };
    return {
        p_year: null,
        p_month: null,
        p_range_start: iso(startOfDay(rangeStart)),
        p_range_end: iso(endOfDay(rangeEnd)),
    };
}

interface BudgetModalProps {
    isOpen: boolean;
    onClose: () => void;
    onSave: (budget: Omit<Budget, 'id' | 'user_id'>, isEditing: boolean) => void | Promise<void>;
    budgetToEdit: Budget | null;
    currentMonth: number;
    currentYear: number;
}

const BUDGET_MODAL_MONTHS = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
] as const;

const BudgetModal: React.FC<BudgetModalProps> = ({ isOpen, onClose, onSave, budgetToEdit, currentMonth, currentYear }) => {
    const { data } = useContext(DataContext)!;
    const monthStartDay = resolveMonthStartDayFromData(data);
    const viewKey: FinancialMonthKey = { year: currentYear, month: currentMonth };
    const { getLearnedDefault, trackFormDefault } = useSelfLearning();
    const confirmAction = useConfirmAction();
    const [category, setCategory] = useState('');
    const [limit, setLimit] = useState('');
    const [limitPeriod, setLimitPeriod] = useState<'Monthly' | 'Weekly' | 'Daily' | 'Yearly'>('Monthly');
    const [tier, setTier] = useState<'Core' | 'Supporting' | 'Optional'>('Optional');
    const [goalId, setGoalId] = useState<string>('');
    /** Anchor month for yearly budgets (when the yearly cost is typically used). */
    const [storageMonth, setStorageMonth] = useState(currentMonth);

    const existingCategories = useMemo(
        () =>
            new Set(
                (data?.budgets ?? [])
                    .filter((b) => budgetAppliesToFinancialView(b, viewKey, monthStartDay, 'Monthly'))
                    .map((b) => b.category),
            ),
        [data?.budgets, viewKey, monthStartDay],
    );
    
    const availableCategories = useMemo(() => {
        const allPossible = ['Food', 'Transportation', 'Housing', 'Utilities', 'Shopping', 'Entertainment', 'Health', 'Education', 'Savings & Investments', 'Personal Care', 'Miscellaneous'];
        if (budgetToEdit) return allPossible;
        return allPossible.filter(c => !existingCategories.has(c));
    }, [existingCategories, budgetToEdit]);


    React.useEffect(() => {
        if (budgetToEdit) {
            setCategory(budgetToEdit.category);
            setLimit(String(budgetToEdit.limit));
            setLimitPeriod(budgetToEdit.period === 'yearly' ? 'Yearly' : budgetToEdit.period === 'weekly' ? 'Weekly' : budgetToEdit.period === 'daily' ? 'Daily' : 'Monthly');
            setTier((budgetToEdit as { tier?: 'Core' | 'Supporting' | 'Optional' }).tier ?? 'Optional');
            setGoalId((budgetToEdit as Budget).goalId ?? '');
            setStorageMonth(
                canonicalBudgetStorageMonth(budgetToEdit.period, Number(budgetToEdit.month) || currentMonth),
            );
        } else {
            const learnedPeriod = getLearnedDefault('budget-add', 'limitPeriod') as string | undefined;
            const learnedTier = getLearnedDefault('budget-add', 'tier') as string | undefined;
            const validPeriods: ('Monthly' | 'Weekly' | 'Daily' | 'Yearly')[] = ['Monthly', 'Weekly', 'Daily', 'Yearly'];
            const validTiers: ('Core' | 'Supporting' | 'Optional')[] = ['Core', 'Supporting', 'Optional'];
            setCategory('');
            setLimit('');
            setLimitPeriod(learnedPeriod && validPeriods.includes(learnedPeriod as any) ? (learnedPeriod as any) : 'Monthly');
            setTier(learnedTier && validTiers.includes(learnedTier as any) ? (learnedTier as any) : 'Optional');
            setGoalId('');
            setStorageMonth(currentMonth);
        }
    }, [budgetToEdit, isOpen, getLearnedDefault, currentMonth]);

    const handleSubmit = async (e: React.FormEvent) => {
        e.preventDefault();
        const rawLimit = parseFloat(limit) || 0;
        const isYearly = limitPeriod === 'Yearly';
        const period = isYearly ? 'yearly' : limitPeriod === 'Weekly' ? 'weekly' : limitPeriod === 'Daily' ? 'daily' : 'monthly';
        const year = budgetToEdit&&isYearlyPeriodBudget(budgetToEdit)===isYearly ? budgetToEdit.year : isYearly ? fiscalYearForFinancialKey(viewKey,monthStartDay) : currentYear;
        const month = canonicalBudgetStorageMonth(
            period,
            isYearly || !budgetToEdit ? storageMonth : Number(budgetToEdit.month) || currentMonth,
        );

        const ok = await confirmAction(
            summarizeBudgetForConfirm({
                category,
                limit: rawLimit,
                month,
                year,
                isEdit: !!budgetToEdit,
            }),
        );
        if (!ok) return;

        try {
            await onSave({
                category,
                limit: rawLimit,
                month,
                year,
                period,
                tier,
                goalId: goalId.trim() ? goalId.trim() : undefined,
            }, !!budgetToEdit);
        } catch {
            return;
        }
        if (!budgetToEdit) {
            trackFormDefault('budget-add', 'limitPeriod', limitPeriod);
            trackFormDefault('budget-add', 'tier', tier);
        }
        onClose();
    };
    


    return (
        <Modal isOpen={isOpen} onClose={onClose} title={budgetToEdit ? 'Edit Budget' : 'Add Budget'}>
            <form onSubmit={handleSubmit} className="space-y-4">
                 <div>
                    <label htmlFor="category" className="block text-sm font-medium text-gray-700 flex items-center">Category <InfoHint text={category ? getCategoryHint(category) : 'Budget category (e.g. Food, Housing). One budget per category per month; spending is tracked against this.'} /></label>
                    {budgetToEdit ? (
                        <input type="text" id="category" value={category} disabled className="mt-1 w-full p-2 border border-gray-300 rounded-md bg-gray-100" />
                    ) : (
                        <div className="mt-1">
                            <Combobox 
                                items={availableCategories}
                                selectedItem={category}
                                onSelectItem={setCategory}
                                placeholder="Select or create a category..."
                            />
                        </div>
                    )}
                </div>
                <div>
                    <label htmlFor="budget-tier" className="block text-sm font-medium text-gray-700 flex items-center">Budget Type <InfoHint text="Core: essential spending (e.g. rent, food). Supporting: important but flexible. Optional: discretionary." /></label>
                    <select id="budget-tier" value={tier} onChange={(e) => setTier(e.target.value as 'Core' | 'Supporting' | 'Optional')} className="select-base">
                        <option value="Core">Core (essential)</option>
                        <option value="Supporting">Supporting</option>
                        <option value="Optional">Optional</option>
                    </select>
                </div>
                 <div>
                    <label htmlFor="limit" className="block text-sm font-medium text-gray-700 flex items-center">Budget Amount <InfoHint text="Whole amount for the period you pick below. Yearly = one full-year cap; on the Budgets page (Monthly view) progress compares year-to-date spend to that cap." /></label>
                    <input type="number" id="limit" value={limit} onChange={e => setLimit(e.target.value)} required className="input-base" />
                </div>
                <div>
                    <label htmlFor="limitPeriod" className="block text-sm font-medium text-gray-700 flex items-center">Amount Period <InfoHint text="Monthly: limit per month (annual envelope = sum of months or ×12). Yearly: single annual envelope, not a monthly spending limit; review the reported date range and remaining headroom." /></label>
                    <select id="limitPeriod" value={limitPeriod} onChange={(e) => setLimitPeriod(e.target.value as any)} className="select-base">
                        <option value="Monthly">Monthly</option>
                        <option value="Weekly">Weekly</option>
                        <option value="Daily">Daily</option>
                        <option value="Yearly">Yearly (all months)</option>
                    </select>
                    {limitPeriod === 'Yearly' && (
                        <p className="text-xs text-slate-600 mt-2 leading-relaxed">
                            One annual cap for the selected plan year. On Budgets with Monthly view, progress is <strong>year-to-date</strong> vs this amount (not divided by month).
                        </p>
                    )}
                </div>
                {limitPeriod === 'Yearly' && (
                    <div>
                        <label htmlFor="yearly-anchor-month" className="block text-sm font-medium text-gray-700 flex items-center">
                            Month this yearly budget is used{' '}
                            <InfoHint text="Pick the month when this yearly cost typically hits (e.g. Iqama in March). The envelope still covers the full year in every Budgets month view." />
                        </label>
                        <select
                            id="yearly-anchor-month"
                            value={storageMonth}
                            onChange={(e) => setStorageMonth(Number(e.target.value))}
                            className="select-base mt-1"
                        >
                            {BUDGET_MODAL_MONTHS.map((label, idx) => (
                                <option key={label} value={idx + 1}>
                                    {label}
                                </option>
                            ))}
                        </select>
                    </div>
                )}
                <div>
                    <label htmlFor="budget-goal-link" className="block text-sm font-medium text-gray-700 flex items-center">
                        Fund a goal (optional){' '}
                        <InfoHint text="Link this envelope to a life goal. Goal projections use linked budget amounts first, then your savings % of remaining surplus." />
                    </label>
                    <select
                        id="budget-goal-link"
                        value={goalId}
                        onChange={(e) => setGoalId(e.target.value)}
                        className="select-base mt-1"
                    >
                        <option value="">None</option>
                        {(data?.goals ?? []).map((g: Goal) => (
                            <option key={g.id} value={g.id}>
                                {g.name}
                            </option>
                        ))}
                    </select>
                </div>
                <button type="submit" className="w-full btn-primary">Save Budget</button>
            </form>
        </Modal>
    );
}

interface BudgetsProps {
    triggerPageAction?: (page: Page, action: string) => void;
    setActivePage?: (page: Page) => void;
    pageAction?: string | null;
    clearPageAction?: () => void;
}

const Budgets: React.FC<BudgetsProps> = ({ triggerPageAction, setActivePage, pageAction, clearPageAction }) => {
    const { data, loading, isBackgroundSyncing, dataResetKey, addBudget, updateBudget, deleteBudget, copyBudgetsFromPreviousMonth, refreshData } = useContext(DataContext)!;
    const { computeData } = usePageDeferredData();
    const engineData = computeData ?? data;
    const auth = useContext(AuthContext);
    const {maskSensitive}=usePrivacyMask();
    const [annualAllocationScope,setAnnualAllocationScope]=useState<{uid:string;projection:AnnualAllocationProjection}|null>(null);
    const onAnnualProjection=useCallback((projection:AnnualAllocationProjection)=>{const uid=auth?.user?.id;if(uid&&!maskSensitive)setAnnualAllocationScope({uid,projection});else setAnnualAllocationScope(null)},[auth?.user?.id,maskSensitive]);
    const annualAllocationProjection=auth?.isAdmin&&!maskSensitive&&annualAllocationScope?.uid===auth?.user?.id?annualAllocationScope?.projection:null;
    const activeSalaryPolicy = useCurrentActiveSalaryPlan();
    const sourceRecovery = useSourceNativeRecovery(auth?.user?.id);
    const { trackSuggestionFeedback } = useSelfLearning();
    const { formatCurrencyString, formatSecondaryEquivalent } = useFormatCurrency();
    const { exchangeRate, currency: displayCurrency } = useCurrency();
    const emergencyFund = useEmergencyFund(data);
    const { model: spendingExecModel, ready: spendingExecReady } = useSpendingCommandCenterModel(engineData, exchangeRate, 'personal');
    const financialEnhancementInsights = useFinancialEnhancementInsights(emergencyFund.monthsCovered);
    const [isAdmin, setIsAdmin] = useState(false);
    const [permittedCategories, setPermittedCategories] = useState<string[]>([]);
    const [newCategoryName, setNewCategoryName] = useState('');
    const [requestAmount, setRequestAmount] = useState('');
    const [requestAmountPeriod, setRequestAmountPeriod] = useState<'Monthly' | 'Weekly' | 'Daily' | 'Yearly'>('Monthly');
    const [requestNote, setRequestNote] = useState('');
    const [requestType, setRequestType] = useState<'NewCategory' | 'IncreaseLimit' | 'AdvanceFromNextMonth'>('NewCategory');
    const [requestCategoryId, setRequestCategoryId] = useState('');
    const [governanceCategories, setGovernanceCategories] = useState<Array<{ id: string; name: string; monthly_limit?: number }>>([]);
    const [budgetRequests, setBudgetRequests] = useState<any[]>([]);
    const [requestSearch, setRequestSearch] = useState('');
    const [requestSort, setRequestSort] = useState<'Newest' | 'Oldest' | 'AmountHigh' | 'AmountLow'>('Newest');
    const [requestStatusFilter, setRequestStatusFilter] = useState<'All' | 'Pending' | 'Finalized' | 'Rejected'>('All');
    const [requestMonthFilter, setRequestMonthFilter] = useState<string>('');
    const [historyItemsToShow, setHistoryItemsToShow] = useState(10);
    const [historyCollapsed, setHistoryCollapsed] = useState(false);
    const HISTORY_PAGE_SIZE = 15;

    const monthStartDay = useMemo(() => resolveMonthStartDayFromData(data), [data?.settings]);

    const [currentDate, setCurrentDate] = useState(new Date());
    const { year: currentYear, month: currentMonth } = useMemo(
        () => financialMonthKey(currentDate, monthStartDay),
        [currentDate, monthStartDay]
    );
    const currentViewKey = useMemo<FinancialMonthKey>(
        () => ({ year: currentYear, month: currentMonth }),
        [currentYear, currentMonth],
    );
    const [isModalOpen, setIsModalOpen] = useState(false);
    const [budgetView, setBudgetView] = useState<'Monthly' | 'Weekly' | 'Daily' | 'Yearly'>('Monthly');
    const monthOpenHints = useMemo(
        () =>
            data && budgetView === 'Monthly'
                ? buildBudgetMonthOpenHints({
                      data,
                      currentViewKey,
                      budgetDrift: financialEnhancementInsights.budgetDrift,
                      budgets: (data.budgets ?? []) as Array<{ category: string; year: number; month: number }>,
                  })
                : [],
        [data, budgetView, currentViewKey, financialEnhancementInsights.budgetDrift],
    );
    const budgetSpendWindows = useMemo(
        () =>
            computeBudgetSpendWindows({
                budgetView,
                currentYear,
                currentMonth,
                monthStartDay,
                anchorDate: currentDate,
            }),
        [budgetView, currentYear, currentMonth, monthStartDay, currentDate],
    );
    const periodWindowLabel = useMemo(
        () => formatBudgetSpendWindowLabel(budgetView, budgetSpendWindows.rangeStart, budgetSpendWindows.rangeEnd),
        [budgetView, budgetSpendWindows],
    );
    const [budgetSubPage, setBudgetSubPage] = useState<'overview' | 'household'>('overview');
    const [budgetToEdit, setBudgetToEdit] = useState<Budget | null>(null);
    const [cardOrder, setCardOrder] = useState<string[]>([]);
    const [expandedCards, setExpandedCards] = useState<Record<string, boolean>>({});
    const [sharedBudgets, setSharedBudgets] = useState<Array<Budget & { ownerEmail?: string }>>([]);
    const [shareTargetEmail, setShareTargetEmail] = useState('');
    const [shareableUsers, setShareableUsers] = useState<Array<{ id: string; email: string }>>([]);
    const [shareCategory, setShareCategory] = useState('ALL');
    const [ownerSharedTransactions, setOwnerSharedTransactions] = useState<any[]>([]);
    const [mySharedBudgetTransactions, setMySharedBudgetTransactions] = useState<any[]>([]);
    const [sharedConsumedByOwnerCategory, setSharedConsumedByOwnerCategory] = useState<Map<string, number>>(new Map());
    const [sharedConsumedYtdByOwnerCategory, setSharedConsumedYtdByOwnerCategory] = useState<Map<string, number>>(new Map());
    const [sharedConsumedPreviousByOwnerCategory, setSharedConsumedPreviousByOwnerCategory] = useState<Map<string, number>>(
        new Map(),
    );
    const [sharedConsumedSyncedAt, setSharedConsumedSyncedAt] = useState<number | null>(null);
    /** False while permissions + shared-budget RPCs run (avoids empty/wrong cards for non-admin). */
    const [governanceReady, setGovernanceReady] = useState(() => !auth?.user?.id);
    const [sharedTotalsSyncing, setSharedTotalsSyncing] = useState(false);
    const [sharedBudgetRpcUnavailable, setSharedBudgetRpcUnavailable] = useState(false);
    const [advancedHouseholdOpen, setAdvancedHouseholdOpen] = useState(false);
    /** True once Autopilot or Advanced is opened (or Auto-setup runs) — keeps engine compute alive for KPI cards. */
    const [householdEngineRequested, setHouseholdEngineRequested] = useState(false);
    const [householdEngineReady, setHouseholdEngineReady] = useState(false);
    const [recurringBillsOpen, setRecurringBillsOpen] = useState(false);
    const governanceSessionRef = React.useRef<string | null>(null);
    const [sharedTxMonthFilter, setSharedTxMonthFilter] = useState<string>(() => currentCalendarMonthIso());
    const [sharedTxStatusFilter, setSharedTxStatusFilter] = useState<'All' | 'Approved' | 'Pending' | 'Rejected'>('All');
    const [sharedTxCategoryFilter, setSharedTxCategoryFilter] = useState<string>('All');
    const [showKsaExpenseRef, setShowKsaExpenseRef] = useState(false);
    const [suggestedAdjustments, setSuggestedAdjustments] = useState<Array<{ orig: Budget; proposed: Budget }> | null>(null);
    const [verifiedBudgetScope,setVerifiedBudgetScope]=useState<BudgetReallocationScope|null>(null);
    const [installmentProjectionAvailable,setInstallmentProjectionAvailable] = useState(false);
    const [installmentBudgetRows, setInstallmentBudgetRows] = useState<Array<{ dueDate: string; amountMinor: string; currency: 'SAR' | 'USD'; budgetCategory: string }>>([]);
    const sarPerUsd = useCanonicalSpotFx();
    const accountCurrencyById = useMemo(() => {
        const map = new Map<string, 'SAR' | 'USD'>();
        getPersonalAccounts(data).forEach((a) => {
            if(a.currency==='SAR'||a.currency==='USD')map.set(a.id,a.currency);
        });
        return map;
    }, [data]);
    const txAmountSar = React.useCallback(
        (tx: any): number => expenseAmountSarForBudget(tx, accountCurrencyById, data, sarPerUsd),
        [accountCurrencyById, data, sarPerUsd],
    );

    React.useEffect(() => {
        let cancelled=false;
        const loadInstallmentRowsForBudgetWindow = async () => {
            setInstallmentProjectionAvailable(false);
            if (!supabase || !auth?.user) return;
            // Pull installments due around the current view window; budget calculation will filter into exact range.
            const viewKey = { year: currentYear, month: currentMonth };
            const { start } = financialMonthRangeFromKey(addMonthsToKey(viewKey, -1), monthStartDay);
            const { end } = financialMonthRangeFromKey(addMonthsToKey(viewKey, 1), monthStartDay);
            const startDay = formatLedgerDateYmd(start);
            const endDay = formatLedgerDateYmd(end);

            const { data: rows, error } = await supabase
                .from('installments')
                .select('due_date,amount_minor,status,metadata,installment_plans!inner(currency,metadata,user_id)')
                .gte('due_date', startDay)
                .lte('due_date', endDay)
                .eq('installment_plans.user_id', auth.user.id);

            if(cancelled)return;
            if (error) {
                console.warn('Installment projection unavailable:', error.message);
                setInstallmentBudgetRows([]);
                return;
            }

            if((rows??[]).some((r:any)=>!['SAR','USD'].includes(r.installment_plans?.currency)||!/^\d+$/.test(String(r.metadata?.bnpl_remaining_minor??r.amount_minor??'')))){setInstallmentBudgetRows([]);return;}
            const mapped = (rows ?? [])
                .filter((r: any) => {
                    const st = String(r.status ?? '').toUpperCase();
                    // Only project unpaid installments into budgets (prevents double count once a payment is recorded).
                    return st !== 'PAID' && st !== 'REFUNDED' && st !== 'CANCELLED' && st !== 'WAIVED';
                })
                .map((r: any) => {
                    const plan = r.installment_plans as any;
                    const meta = (plan?.metadata && typeof plan.metadata === 'object') ? plan.metadata : {};
                    const budgetCategory = String(meta?.budgetCategory ?? meta?.budget_category ?? 'Unassigned (held)').trim() || 'Unassigned (held)';
                    const currency: 'SAR' | 'USD' = plan?.currency === 'USD' ? 'USD' : 'SAR';
                    return {
                        dueDate: String(r.due_date ?? ''),
                        amountMinor: String(r.metadata?.bnpl_remaining_minor ?? r.amount_minor ?? '0'),
                        currency,
                        budgetCategory,
                    };
                })
                .filter((x: any) => x.dueDate && Number(x.amountMinor) > 0);

            setInstallmentBudgetRows(mapped);
            setInstallmentProjectionAvailable(true);
        };
        loadInstallmentRowsForBudgetWindow();
        return ()=>{cancelled=true;};
    }, [auth?.user?.id, currentYear, currentMonth, monthStartDay, budgetView, dataResetKey, (data?.transactions ?? []).length]);

    // Update shared transaction month filter when current month changes
    useEffect(() => {
        setSharedTxMonthFilter(`${currentYear}-${String(currentMonth).padStart(2, '0')}`);
    }, [currentYear, currentMonth]);
    useEffect(() => {
        if (!pageAction) return;
        const scrollTo = (id: string) => {
            window.setTimeout(() => {
                const el = document.getElementById(id);
                if (el) el.scrollIntoView({ behavior: 'smooth', block: 'center' });
            }, 60);
        };
        if (pageAction === 'budgets-focus-requests') {
            scrollTo('budget-requests-center');
            return scheduleClearPageAction(clearPageAction);
        } else if (pageAction === 'budgets-focus-my-pending') {
            scrollTo('budget-my-pending-requests');
            return scheduleClearPageAction(clearPageAction);
        } else if (pageAction === 'budgets-open-request-form' || pageAction === 'budgets-advance-from-next-month' || pageAction?.startsWith('budgets-advance-from-next-month:')) {
            if (pageAction === 'budgets-advance-from-next-month' || pageAction?.startsWith('budgets-advance-from-next-month:')) {
                scrollTo('budget-reallocation-policy');
            } else scrollTo('budget-request-form');
            return scheduleClearPageAction(clearPageAction);
        } else if (pageAction === 'budgets-focus-admin-pending') {
            setRequestStatusFilter('Pending');
            scrollTo('budget-requests-center');
            return scheduleClearPageAction(clearPageAction);
        }
    }, [pageAction, clearPageAction]);
    const householdDraft = useHouseholdProfileDraft(auth?.user?.id);
    const { householdAdults, setHouseholdAdults, householdKids, setHouseholdKids, householdOverrides,
        setHouseholdOverrides, engineProfile, setEngineProfile, expectedMonthlySalary, setExpectedMonthlySalary } = householdDraft;
    const [selectedScenario, setSelectedScenario] = useState('custom');
    const [cashflowFocusTab, setCashflowFocusTab] = useState<'trends' | 'forecast' | 'scenarios' | 'seasonality'>('trends');
    const [selectedTrendMonthIdx, setSelectedTrendMonthIdx] = useState<number | null>(null);
    /** Cap Trends to today's financial month so navigating ahead cannot show future salary-plan bars. */
    const trendsThroughMonth = useMemo(
        () => resolveHouseholdTrendsThroughMonth(currentYear, currentMonth, new Date(), monthStartDay),
        [currentYear, currentMonth, monthStartDay],
    );
    React.useEffect(() => {
        setSelectedTrendMonthIdx(null);
    }, [currentYear, currentMonth, trendsThroughMonth]);
    const [predictiveForecasts, setPredictiveForecasts] = useState<PredictiveForecast[]>([]);
    const [scenarios, setScenarios] = useState<ScenarioAnalysis[]>([]);
    const [anomalies, setAnomalies] = useState<BudgetAnomaly[]>([]);
    const [seasonalityPatterns, setSeasonalityPatterns] = useState<SeasonalityPattern[]>([]);
    const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

    /** Map household engine bucket keys to budget category names (for merging engine projection with template). */
    const ENGINE_BUCKET_TO_CATEGORY: Record<string, string> = useMemo(() => ({
        housing: 'Housing Rent',
        groceries: 'Groceries & Supermarket',
        utilities: 'Utilities',
        telecommunications: 'Telecommunications',
        transportation: 'Transportation',
        domesticHelp: 'Domestic Help',
        diningEntertainment: 'Dining & Entertainment',
        insuranceCoPay: 'Insurance Co-pay',
        health: 'Health',
        debtLoans: 'Debt/Loans',
        remittances: 'Remittances',
        pocketMoney: 'Pocket Money',
        personalCare: 'Personal Care',
        shopping: 'Shopping',
        miscellaneous: 'Miscellaneous',
        schoolTuition: 'School Tuition (Semester)',
        householdMaintenance: 'Bulk Household Maintenance',
        iqamaRenewal: 'Iqama Renewal',
        dependentFees: 'Dependent Fees',
        exitReentryVisa: 'Exit/Re-entry Visa',
        vehicleInsurance: 'Vehicle Insurance',
        istimara: 'Istimara (Registration)',
        fahas: 'Fahas (MVPI)',
        schoolUniformsBooks: 'School Uniforms & Books',
        zakat: 'Zakat',
        annualVacation: 'Annual Vacation',
        freshProduce: 'Fresh Produce (Weekly)',
        householdHelpHourly: 'Household Help (Hourly)',
        leisureWeekly: 'Leisure (Weekly)',
        emergencySavings: 'Savings & Investments',
        reserveSavings: 'Savings & Investments',
        goalSavings: 'Savings & Investments',
        retirementSavings: 'Savings & Investments',
        investing: 'Savings & Investments',
        kidsFutureSavings: 'School & Children',
    }), []);

    /** Engine buckets are stored as monthly (or monthly-equivalent sinking). Multiplier converts to stored limit for that category's period. */
    const ENGINE_BUCKET_TO_STORED_MULTIPLIER: Record<string, number> = useMemo(() => ({
        /** Engine bucket is monthly rent; template stores yearly total. */
        housing: 12,
        groceries: 1,
        utilities: 1,
        telecommunications: 1,
        transportation: 1,
        domesticHelp: 1,
        diningEntertainment: 1,
        entertainment: 1,
        insuranceCoPay: 1,
        health: 1,
        debtLoans: 1,
        remittances: 1,
        pocketMoney: 1,
        personalCare: 1,
        shopping: 1,
        miscellaneous: 1,
        schoolTuition: 6,
        householdMaintenance: 6,
        iqamaRenewal: 12,
        dependentFees: 12,
        exitReentryVisa: 12,
        vehicleInsurance: 12,
        istimara: 12,
        fahas: 12,
        schoolUniformsBooks: 12,
        zakat: 12,
        annualVacation: 12,
        freshProduce: 1 / 4.33,
        householdHelpHourly: 1 / 4.33,
        leisureWeekly: 1 / 4.33,
        emergencySavings: 1,
        reserveSavings: 1,
        goalSavings: 1,
        retirementSavings: 1,
        investing: 1,
        kidsFutureSavings: 1,
    }), []);

    // Approved Budgets Overview (admin) filters and scope
    const [approvedOverviewMonth, setApprovedOverviewMonth] = useState(currentMonth);
    const [approvedOverviewYear, setApprovedOverviewYear] = useState(currentYear);
    const [approvedOverviewPeriodFilter, setApprovedOverviewPeriodFilter] = useState<'all' | 'monthly' | 'weekly' | 'yearly' | 'daily'>('all');
    const [approvedOverviewTierFilter, setApprovedOverviewTierFilter] = useState<'all' | 'Core' | 'Supporting' | 'Optional'>('all');
    const [approvedOverviewSearch, setApprovedOverviewSearch] = useState('');

    /** Household engine: bulk add — target month/year (single unified mode). */
    const [bulkAddTargetMonth, setBulkAddTargetMonth] = useState(currentMonth);
    const [bulkAddTargetYear, setBulkAddTargetYear] = useState(currentYear);
    const [bulkAddSalary, setBulkAddSalary] = useState<number | ''>('');
    /** Scales suggested limits (%) before bulk create — applied after engine/template merge. */
    const [bulkLimitScalePercent, setBulkLimitScalePercent] = useState(100);
    const [bulkAddSelectedCategories, setBulkAddSelectedCategories] = useState<string[]>([]);
    /** Previous bulk-add template category order; used to merge user checkbox state when salary/family/profile/month updates. */
    const bulkAddPrevSuggestionNamesRef = useRef<string[]>([]);

    type BudgetTier = 'Core' | 'Supporting' | 'Optional';

    type BudgetRow = Budget & {
        spent: number;
        percentage: number;
        colorClass: string;
        displayLimit: number;
        monthlyLimit: number;
        previousPeriodSpent?: number;
        trendDelta?: number;
        trendDirection?: 'up' | 'down' | 'flat';
        budgetTier?: BudgetTier;
        utilizationLabel?: 'Healthy' | 'Watch' | 'Critical';
        /** Calendar YTD through end of selected financial month (Monthly view envelope). */
        spentYtd?: number;
        /** Implied annual cap for monthly-period rows (sum of month limits or ×12). */
        annualEnvelopeLimit?: number;
        monthlyAnnualEvidence?: MonthlyAnnualBudgetDisplayEvidence;
        annualAttributionSummary?: AnnualAllocationSummary;
        annualApprovedSar?: number|null;
        annualRecordedSar?: number;
        annualProjectionSar?: number|null;
        annualEvidenceLabel?: string;
        annualCapUnverified?: boolean;
        annualZeroCap?: boolean;
        budgetEvidenceUnverified?: boolean;
        allocationResidualSar?: number;
        primaryBarValue?: number;
        primaryBarMax?: number;
        secondaryBarValue?: number;
        secondaryBarMax?: number;
        annualPercentage?: number;
        annualUtilizationLabel?: 'Healthy' | 'Watch' | 'Critical';
        showDualEnvelope?: boolean;
        lumpyMonthWithinAnnual?: boolean;
        periodWindowLabel?: string;
        periodSpendCap?: number;
        /** Limit − spend in next financial month (same category). */
        nextMonthAvailableSar?: number;
        /** Finalized advance into this month (informational; limit row already updated). */
        borrowedInSar?: number;
        /** Finalized advance out of this month to a prior month. */
        lentOutSar?: number;
        effectiveMonthlyLimitSar?: number;
    };

    const householdProfileCloudEnabled = Boolean(supabase && auth?.user?.id);
    const householdCloudProfileReady = householdDraft.ready;

    React.useEffect(() => {
        if (!householdEngineRequested) {
            setHouseholdEngineReady(false);
            return;
        }
        let aborted = false;
        const cancel = scheduleIdleWorkAsync(async () => {
            await yieldToMain(0);
            if (!aborted) startTransition(() => setHouseholdEngineReady(true));
        }, 400);
        return () => {
            aborted = true;
            cancel();
        };
    }, [householdEngineRequested]);

    const {
        value: householdBudgetEngine,
        ready: householdEngineComputeReady,
        error: householdEngineComputeError,
    } = useDeferredIdleCompute({
        enabled: householdEngineReady && householdCloudProfileReady,
        empty: EMPTY_HOUSEHOLD_BUDGET_PLAN,
        compute: () => {
        const transactions = getOriginalPurchaseBudgetTransactions(engineData);
        const accounts = getPersonalAccounts(engineData);
        const { monthlyIncome } = accumulateHouseholdYearCashflowSar(
            engineData ?? null,
            transactions,
            accounts,
            fiscalYearForFinancialKey(currentViewKey,monthStartDay),
            sarPerUsd,
            monthStartDay,
            true,
        );
        const incomeWithData = monthlyIncome.filter((v: number) => v > 0);
        const suggested =
            incomeWithData.length > 0 ? Math.round(incomeWithData.reduce((a: number, b: number) => a + b, 0) / incomeWithData.length) : 0;

        const input = buildHouseholdEngineInputFromData(
            transactions as Array<{ date: string; type?: string; amount?: number; accountId?: string; category?: string }>,
            accounts as Array<{ type?: string; balance?: number; id?: string; currency?: string }>,
            (engineData?.goals ?? []) as any[],
            {
                year: fiscalYearForFinancialKey(currentViewKey,monthStartDay),
                expectedMonthlySalary: typeof expectedMonthlySalary === 'number' ? expectedMonthlySalary : (suggested > 0 ? suggested : undefined),
                adults: householdAdults,
                kids: householdKids,
                profile: engineProfile,
                monthlyOverrides: householdOverrides,
                financialData: engineData ?? null,
                sarPerUsd,
                uiExchangeRate: exchangeRate,
                monthStartDay,
                fiscalEndYear:true,
                currentMonthIndex:currentFiscalPlanEndIndex(fiscalYearForFinancialKey(currentViewKey,monthStartDay),new Date(),monthStartDay),
            }
        );
        return buildHouseholdBudgetPlan(input);
        },
        deps: [
        engineData?.transactions,
        engineData?.accounts,
        engineData?.goals,
        engineData,
        sarPerUsd,
        exchangeRate,
        currentYear,
        currentMonth,
        householdAdults,
        householdKids,
        householdOverrides,
        engineProfile,
        expectedMonthlySalary,
        monthStartDay,
        householdEngineReady,
        householdCloudProfileReady,
        ],
        idleMs: 300,
    });

    React.useEffect(() => {
        if (!advancedHouseholdOpen) {
            setPredictiveForecasts([]);
            setScenarios([]);
            setSeasonalityPatterns([]);
            setAnomalies([]);
            return;
        }
        const result = householdBudgetEngine;
        try {
            if (result.months.length >= 3) {
                setPredictiveForecasts(predictFutureMonths(result.months, 3));
                const goalLens = (data?.goals ?? []).map((g: Goal) => ({
                    name: g.name,
                    remaining: Math.max(0, (g.targetAmount ?? 0) - Number(g.currentAmount ?? 0)),
                }));
                setScenarios(generateCommonScenarios(result, goalLens));
                setSeasonalityPatterns(detectSeasonality(result.months));
            } else {
                setPredictiveForecasts([]);
                setScenarios([]);
                setSeasonalityPatterns([]);
            }
            const txRows = getOriginalPurchaseBudgetTransactions(data);
            const accRows = getPersonalAccounts(data);
            setAnomalies(
                detectSpendingAnomaliesFromTransactions({
                    year:fiscalYearForFinancialKey(currentViewKey,monthStartDay),
                    fiscalEndYear:true,
                    transactions: txRows,
                    accounts: accRows,
                    sarPerUsd,
                    monthStartDay,
                    budgets: data?.budgets ?? [],
                }),
            );
        } catch (error) {
            console.warn('Failed to calculate household budget analytics:', error);
            setPredictiveForecasts([]);
            setScenarios([]);
            setAnomalies([]);
            setSeasonalityPatterns([]);
        }
    }, [advancedHouseholdOpen, householdBudgetEngine, data?.goals, data, currentYear, sarPerUsd, monthStartDay]);

    const suggestedMonthlySalary = useMemo(() => {
        if (!data) return 0;
        const transactions = getOriginalPurchaseBudgetTransactions(data);
        const accounts = getPersonalAccounts(data);
        const { monthlyIncome } = accumulateHouseholdYearCashflowSar(
            data,
            transactions,
            accounts,
            fiscalYearForFinancialKey(currentViewKey,monthStartDay),
            sarPerUsd,
            monthStartDay,
            true,
        );
        const withData = monthlyIncome.filter((v: number) => v > 0);
        return withData.length > 0 ? Math.round(withData.reduce((a: number, b: number) => a + b, 0) / withData.length) : 0;
    }, [data, currentYear,currentMonth,sarPerUsd,monthStartDay]);

    const householdEngineValidationWarnings = useMemo(() => {
        const w: string[] = [];
        if (!Number.isFinite(sarPerUsd) || sarPerUsd <= 0) w.push('Exchange rate is invalid — USD account balances and income may be mis-stated.');
        const hasUsd = getPersonalAccounts(data).some((a) => a.currency === 'USD');
        if (hasUsd && (!Number.isFinite(sarPerUsd) || sarPerUsd <= 0)) {
            w.push('USD accounts detected — set SAR per USD in the header or Wealth Ultra.');
        }
        if (!getOriginalPurchaseBudgetTransactions(data).length) {
            w.push('No transactions yet — engine uses salary override and modeled spending until you add history.');
        }
        return w;
    }, [data, sarPerUsd]);

    const recurringBillsWithBenchmarks = useMemo(() => {
        if (!advancedHouseholdOpen && !recurringBillsOpen) return [];
        const txs = getOriginalPurchaseBudgetTransactions(data) as Array<{ date: string; type?: string; amount?: number; description?: string }>;
        const patterns = detectRecurringBillPatterns(txs as any, 2);
        return patterns.map((p) => addBenchmarkComparison(p));
    }, [advancedHouseholdOpen, recurringBillsOpen, data]);

    const budgetSpendFingerprint = useMemo(() => {
        const txs = getOriginalPurchaseBudgetTransactions(data) as Array<{
            date?: string;
            amount?: number;
            type?: string;
            status?: string;
        }>;
        const budgets = data?.budgets ?? [];
        const limitSum = budgets.reduce((s, b) => s + (Number(b.limit) || 0), 0);
        const pendingReq = (data?.budgetRequests ?? []).filter((r: { status?: string }) => r.status === 'Pending').length;
        return buildBudgetSpendFingerprint(txs, budgetSpendWindows, {
            budgetCount: budgets.length,
            budgetLimitSum: limitSum,
            requestPendingCount: pendingReq,
            installmentCount: installmentBudgetRows.length,
            sharedTxCount: ownerSharedTransactions.length,
        });
    }, [
        budgetSpendWindows,
        installmentBudgetRows.length,
        ownerSharedTransactions.length,
        data?.budgets,
        data?.budgetRequests,
        data,
    ]);

    const { household: householdConstraints } = useFinancialEnginesIntegration();

    const categoryNameById = useMemo(() => new Map(governanceCategories.map((c) => [c.id, c.name])), [governanceCategories]);
    const resolveRequestCategory = (request: any) => request.category_name || categoryNameById.get(request.category_id) || request.category_id || 'N/A';
    const requestStatusClasses: Record<string, string> = {
        Pending: 'bg-amber-100 text-amber-800',
        Finalized: 'bg-green-100 text-green-800',
        Rejected: 'bg-rose-100 text-rose-800',
    };

    const parseRequestedAmountMeta = (request: any): { rawAmount?: number; rawPeriod?: 'Monthly' | 'Weekly' | 'Daily' | 'Yearly' } => {
        const note = String(request?.request_note || request?.note || '');
        const m = note.match(/\[Requested period:\s*(Monthly|Weekly|Daily|Yearly);\s*Raw:\s*([0-9]+(?:\.[0-9]+)?)\]/i);
        if (!m) return {};
        const rawAmount = Number(m[2]);
        if (!Number.isFinite(rawAmount) || rawAmount <= 0) return {};
        return { rawAmount, rawPeriod: m[1] as any };
    };

    const parseAdvanceMeta = (request: any): { fromYear: number; fromMonth: number; toYear: number; toMonth: number } | null => {
        const parsed = parseAdvanceFromNextMonthNote(String(request?.request_note || request?.note || ''));
        if (!parsed) return null;
        return {
            fromYear: parsed.from.year,
            fromMonth: parsed.from.month,
            toYear: parsed.to.year,
            toMonth: parsed.to.month,
        };
    };
    const requestMode = (request: any): 'Standard' | 'AdvanceFromNextMonth' => {
        const note = String(request?.request_note || request?.note || '');
        return /\[Request mode:\s*AdvanceFromNextMonth\]/i.test(note) ? 'AdvanceFromNextMonth' : 'Standard';
    };
    const displayRequestType = (request: any): string =>
        requestMode(request) === 'AdvanceFromNextMonth'
            ? 'Advance from next month'
            : (request?.request_type ?? 'Request');

    /** Permissions, shared budget rows, and ledger txs — not re-blocked when spend window changes. */
    React.useEffect(() => {
        if (!supabase || !auth?.user) {
            setGovernanceReady(true);
            return;
        }

        const sb = supabase;
        const user = auth.user;
        let cancelled = false;
        const sessionKey = `${user.id}:${dataResetKey}`;
        const isNewSession = governanceSessionRef.current !== sessionKey;
        if (isNewSession) {
            governanceSessionRef.current = sessionKey;
            setGovernanceReady(false);
        }

        const safety = window.setTimeout(() => {
            if (!cancelled) setGovernanceReady(true);
        }, 8000);

        const loadGovernanceCore = async () => {
            try {
                const admin = Boolean(auth.isAdmin);
                if (cancelled) return;
                setIsAdmin(admin);

                const { data: categories } = await sb
                    .from('categories')
                    .select('id, name, monthly_limit')
                    .order('name', { ascending: true });
                if (cancelled) return;
                setGovernanceCategories(categories || []);

                if (!admin) {
                    const { data: permissions } = await sb
                        .from('permissions')
                        .select('categories(name)')
                        .eq('user_id', user.id);
                    if (cancelled) return;
                    setPermittedCategories((permissions || []).map((p: any) => p.categories?.name).filter(Boolean));

                    const { data: ownRequests } = await sb
                        .from('budget_requests')
                        .select('*')
                        .eq('user_id', user.id)
                        .order('created_at', { ascending: false });
                    if (cancelled) return;
                    setBudgetRequests(ownRequests || []);
                } else {
                    const { data: requests } = await sb
                        .from('budget_requests')
                        .select('*')
                        .eq('user_id', user.id)
                        .order('created_at', { ascending: false });
                    if (cancelled) return;
                    setBudgetRequests(requests || []);
                }

                const { data: sharedRows, error: sharedRowsError } = await sb
                    .rpc('get_shared_budgets_for_me')
                    .then((r) => r, () => ({ data: [] as any[], error: null } as any));

                const { data: shareableUsersRows, error: shareableUsersError } = await sb.rpc('list_shareable_users');
                if (shareableUsersError) {
                    if (process.env.NODE_ENV === 'development') {
                        console.warn('list_shareable_users failed:', shareableUsersError.message);
                    }
                    if (!cancelled) setShareableUsers([]);
                } else if (!cancelled) {
                    setShareableUsers(
                        ((shareableUsersRows || []) as Array<{ id?: string; email?: string }>)
                            .filter((u) => u?.id && u?.email)
                            .map((u) => ({ id: String(u.id), email: String(u.email).toLowerCase() })),
                    );
                }

                if (cancelled) return;

                if (sharedRowsError) {
                    const message = (sharedRowsError.message || '').trim();
                    const normalized = /get_shared_budgets_for_me|function\s+public\.get_shared_budgets_for_me/i.test(message)
                        ? 'Shared budgets are unavailable until the latest migration is applied. Run docs/budget_sharing_ready.sql.'
                        : message || 'Could not load shared budgets right now.';
                    console.warn(normalized);
                    setSharedBudgets([]);
                } else {
                    const filtered = ((sharedRows || []) as any[]).map((b) =>
                        normalizeSharedBudgetRowFromRpc(b),
                    );
                    setSharedBudgets(dedupeSharedBudgetRows(filtered));
                }

                const { data: ownerTxRows } = await sb
                    .from('budget_shared_transactions')
                    .select('*')
                    .eq('owner_user_id', user.id)
                    .order('transaction_date', { ascending: false })
                    .then((r) => r, () => ({ data: [] as any[] } as any));
                if (cancelled) return;
                setOwnerSharedTransactions((ownerTxRows || []) as any[]);

                const { data: myTxRows } = await sb
                    .from('budget_shared_transactions')
                    .select('*')
                    .eq('contributor_user_id', user.id)
                    .order('transaction_date', { ascending: false })
                    .then((r) => r, () => ({ data: [] as any[] } as any));
                if (cancelled) return;
                setMySharedBudgetTransactions((myTxRows || []) as any[]);
            } finally {
                window.clearTimeout(safety);
                if (!cancelled) setGovernanceReady(true);
            }
        };

        void loadGovernanceCore();
        return () => {
            cancelled = true;
            window.clearTimeout(safety);
        };
    }, [auth?.user?.id, auth?.isAdmin, dataResetKey]);

    const sharedRpcBackoffUntilRef = React.useRef(0);
    const [sharedRpcRefreshNonce, setSharedRpcRefreshNonce] = useState(0);

    const retrySharedBudgetRpc = useCallback(() => {
        sharedRpcBackoffUntilRef.current = 0;
        setSharedBudgetRpcUnavailable(false);
        setSharedRpcRefreshNonce((n) => n + 1);
    }, []);

    /** Shared consumed RPCs — refresh in background when the spend window changes; never hide own budget cards. */
    React.useEffect(() => {
        if (!supabase || !auth?.user || !governanceReady) return;
        if (Date.now() < sharedRpcBackoffUntilRef.current) return;

        const sb = supabase;
        let cancelled = false;
        setSharedTotalsSyncing(true);

        const refreshSharedConsumed = async () => {
            try {
                const rpcWindow = sharedBudgetConsumedRpcArgs(budgetView, currentDate, currentYear, currentMonth, monthStartDay);
                const consumedRes = await fetchSharedConsumedMap(sb, rpcWindow as Record<string, unknown>);
                if (cancelled) return;
                setSharedConsumedByOwnerCategory(consumedRes.map);
                let rpcFailed = consumedRes.rpcFailed;

                if (!rpcFailed) {
                    const prevRpc = sharedBudgetConsumedRpcArgsForRange(
                        budgetSpendWindows.previousRangeStart,
                        budgetSpendWindows.previousRangeEnd,
                    );
                    const prevRes = await fetchSharedConsumedMap(sb, prevRpc as Record<string, unknown>);
                    if (cancelled) return;
                    setSharedConsumedPreviousByOwnerCategory(prevRes.map);
                    rpcFailed = prevRes.rpcFailed;
                }

                let ytdMap = new Map<string, number>();
                if (
                    !rpcFailed &&
                    budgetView === 'Monthly' &&
                    budgetSpendWindows.ytdStart &&
                    budgetSpendWindows.ytdEnd
                ) {
                    const ytdRpc = sharedBudgetConsumedRpcArgsForRange(budgetSpendWindows.ytdStart, budgetSpendWindows.ytdEnd);
                    const ytdRes = await fetchSharedConsumedMap(sb, ytdRpc as Record<string, unknown>);
                    ytdMap = ytdRes.map;
                    rpcFailed = ytdRes.rpcFailed;
                }
                if (cancelled) return;
                setSharedConsumedYtdByOwnerCategory(ytdMap);
                setSharedBudgetRpcUnavailable(rpcFailed);
                if (rpcFailed) {
                    sharedRpcBackoffUntilRef.current = Date.now() + 30_000;
                } else {
                    sharedRpcBackoffUntilRef.current = 0;
                }
                setSharedConsumedSyncedAt(Date.now());
            } finally {
                if (!cancelled) setSharedTotalsSyncing(false);
            }
        };

        void refreshSharedConsumed();
        return () => {
            cancelled = true;
            setSharedTotalsSyncing(false);
        };
    }, [
        auth?.user?.id,
        governanceReady,
        budgetSpendWindows,
        budgetView,
        currentDate,
        currentYear,
        currentMonth,
        monthStartDay,
        sharedRpcRefreshNonce,
    ]);


    const budgetData = useMemo<BudgetRow[]>(() => {
        const { rangeStart, rangeEnd, previousRangeStart, previousRangeEnd, ytdStart, ytdEnd } = budgetSpendWindows;
        const ownTx=getOriginalPurchaseBudgetTransactions(data);
        const currentEvidence=aggregatePersonalBudgetSpendEvidenceSar(ownTx,rangeStart,rangeEnd,accountCurrencyById,data,sarPerUsd);
        const previousEvidence=aggregatePersonalBudgetSpendEvidenceSar(ownTx,previousRangeStart,previousRangeEnd,accountCurrencyById,data,sarPerUsd);
        const yearEvidence=ytdStart&&ytdEnd?aggregatePersonalBudgetSpendEvidenceSar(ownTx,ytdStart,ytdEnd,accountCurrencyById,data,sarPerUsd):currentEvidence;
        const spending=currentEvidence.spending,previousSpending=previousEvidence.spending,ytdSpending=yearEvidence.spending;
        const budgetEvidenceUnverified=loading||isBackgroundSyncing||!currentEvidence.complete||!yearEvidence.complete;
        const matchingVerifiedScope=(budget:Budget,m:number,y:number)=>budgetView==='Monthly'&&!budgetEvidenceUnverified&&verifiedBudgetScope?.year===currentViewKey.year&&verifiedBudgetScope.month===currentViewKey.month&&['verified','actual_verified_commitments_held'].includes(verifiedBudgetScope.status)&&verifiedBudgetScope.rows.some(r=>r.id===budget.id&&r.monthly_cap_minor===String(bookedMinorUnits(budget.limit))&&r.month_actual_minor===String(bookedMinorUnits(m))&&r.annual_actual_minor===String(bookedMinorUnits(y)));
        const allocationResidualSar=yearEvidence.residualSar;
        const selectedFiscalYear=fiscalYearForFinancialKey(currentViewKey,monthStartDay);
        const annualSummaryFor=(category:string)=>annualAllocationProjection?.status==='recorded'?annualAllocationProjection.summaries.find(x=>x.year===selectedFiscalYear&&x.category.trim().toLowerCase()===category.trim().toLowerCase()):undefined;
        // Reflect collaborator spending into owner budget totals for shared categories.
        ownerSharedTransactions.forEach((tx) => {
            if ((tx.status ?? 'Approved') !== 'Approved') return;
            const cat = String(tx.budget_category || '').trim();
            if (!cat) return;
            const amount = txAmountSar(tx);
            const txDate = tx.transaction_date || tx.date;
            if (transactionDateInSpendWindow(txDate, rangeStart, rangeEnd)) {
                spending.set(cat, (spending.get(cat) || 0) + amount);
            }
            if (ytdStart && ytdEnd && transactionDateInSpendWindow(txDate, ytdStart, ytdEnd)) {
                ytdSpending.set(cat, (ytdSpending.get(cat) || 0) + amount);
            }
            if (transactionDateInSpendWindow(txDate, previousRangeStart, previousRangeEnd)) {
                previousSpending.set(cat, (previousSpending.get(cat) || 0) + amount);
            }
        });

        // Outstanding schedule is planned, never part of posted spending or prior-period actuals.
        const ownScopedBudgets = dedupeBudgetRowsForFinancialView(
            data?.budgets ?? [],
            currentViewKey,
            monthStartDay,
            budgetView,
        ).filter(
            (b) =>
                isAdmin ||
                permittedCategories.length === 0 ||
                permittedCategories.includes(b.category),
        );

        const syntheticRestrictedBudgets: Budget[] = !isAdmin
            ? permittedCategories
                .filter((cat) => !ownScopedBudgets.some((b) => b.category === cat))
                .map((cat) => {
                    const meta = governanceCategories.find((g) => g.name === cat);
                    const fallbackLimit = Number(meta?.monthly_limit) || 0;
                    return {
                        id: `synthetic-${cat}-${currentYear}-${currentMonth}`,
                        user_id: auth?.user?.id,
                        category: cat,
                        limit: fallbackLimit,
                        month: currentMonth,
                        year: currentYear,
                        period: 'monthly',
                        tier: 'Optional' as const,
                    } as Budget;
                })
            : [];

        // Approved (Finalized) NewCategory requests: show as budget cards so they display like normal budgets
        const finalizedNewCategory = (data?.budgetRequests ?? []).filter(
            (r: any) => r.status === 'Finalized' && (r.requestType ?? r.request_type) === 'NewCategory'
        );
        const approvedRequestBudgets: Budget[] = finalizedNewCategory
            .filter((r: any) => {
                const cat = (r.category_name ?? r.categoryName ?? '').trim();
                return cat && !ownScopedBudgets.some((b) => b.category === cat);
            })
            .map((r: any) => ({
                id: `approved-request-${r.id}`,
                user_id: auth?.user?.id,
                category: (r.category_name ?? r.categoryName ?? '').trim(),
                limit: Number(r.amount ?? 0) || 0,
                month: currentMonth,
                year: currentYear,
                period: 'monthly' as const,
                tier: (r.tier ?? 'Core') as 'Core' | 'Supporting' | 'Optional',
            })) as Budget[];

        const scopedBudgets = [...ownScopedBudgets, ...syntheticRestrictedBudgets, ...approvedRequestBudgets];

        if (budgetView === 'Yearly') {
            return Array.from(new Map(scopedBudgets.map(b=>[String(b.category).trim().toLowerCase(),b])).values())
                .map((budget) => {
                    // Derive yearly cap only from the owner's approved rows, never monthly×12.
                    const annualEvidence=yearlyBudgetDisplayEvidence(budget.category,fiscalYearForFinancialKey(currentViewKey,monthStartDay),data?.budgets??[],monthStartDay);
                    const yearlyLimit=annualEvidence.annualApprovedSar??0;
                    const annualAttributionSummary=annualSummaryFor(budget.category);
                    const spent = annualAttributionSummary?annualAttributionSummary.adjustedMinor/100:spending.get(budget.category)||0;
                    const prevYear = previousSpending.get(budget.category) || 0;
                    const trend = budgetTrendFromPeriods(prevYear, spent);
                    const visual = buildBudgetCardVisualMetrics({
                        budgetView: 'Yearly',
                        period: 'yearly',
                        limit: yearlyLimit,
                        spentPeriod: spent,
                        spentYtd: spent,
                        annualEnvelopeLimit: 0,
                    });
                    return {
                        ...budget,
                        ...annualEvidence,
                        budgetEvidenceUnverified:true,allocationResidualSar,annualAttributionSummary,
                        // Keep real id / month / period so Edit updates the stored row (not a synthetic Yearly rollup).
                        spent: visual.spent,
                        displayLimit: yearlyLimit,
                        monthlyLimit: visual.monthlyLimit,
                        percentage: visual.percentage,
                        colorClass: visual.colorClass,
                        previousPeriodSpent: trend.previousPeriodSpent,
                        trendDelta: trend.trendDelta,
                        trendDirection: trend.trendDirection,
                        utilizationLabel: visual.utilizationLabel,
                        primaryBarValue: visual.primaryBarValue,
                        primaryBarMax: visual.primaryBarMax,
                        budgetTier: (budget.tier ?? 'Optional') as BudgetTier,
                    };
                })
                .sort((a, b) => b.spent - a.spent);
        }

        const allBudgetRows = data?.budgets ?? [];

        return scopedBudgets
            .map((budget) => {
                const period = budget.period ?? 'monthly';
                const spentPeriod = spending.get(budget.category) || 0;
                const annualAttributionSummary=annualSummaryFor(budget.category);
                const spentYtd =
                    budgetView === 'Monthly' ? annualAttributionSummary?annualAttributionSummary.adjustedMinor/100:ytdSpending.get(budget.category) || 0 : spentPeriod;
                const annualEnvelopeLimit = annualEnvelopeForBudgetRow(
                    budget.category,
                    fiscalYearForFinancialKey(currentViewKey,monthStartDay),
                    allBudgetRows,
                    period,
                    monthStartDay,
                );
                const visual = buildBudgetCardVisualMetrics({
                    budgetView,
                    period,
                    limit: budget.limit,
                    spentPeriod,
                    spentYtd,
                    annualEnvelopeLimit,
                });
                const prevSpent = previousSpending.get(budget.category) ?? 0;
                const trend = budgetTrendFromPeriods(prevSpent, spentPeriod);
                const advanceXfer =
                    budgetView === 'Monthly'
                        ? summarizeFinalizedAdvanceTransfers({
                              requests: data?.budgetRequests,
                              category: budget.category,
                              month: currentViewKey,
                          })
                        : { borrowedInSar: 0, lentOutSar: 0 };
                const effectiveLimit = effectiveMonthlyLimitSar(visual.monthlyLimit);

                const sourceComplete=(!auth?.isAdmin||annualAllocationProjection?.status==='recorded')&&!annualAttributionSummary&&matchingVerifiedScope(budget,spentPeriod,spentYtd);
                return {
                    ...budget,
                    budgetEvidenceUnverified:!sourceComplete,allocationResidualSar,annualAttributionSummary,
                    monthlyAnnualEvidence: budgetView==='Monthly'?monthlyAnnualBudgetDisplayEvidence({category:budget.category,finKey:currentViewKey,monthStartDay,budgets:allBudgetRows,monthRecordedSar:loading||isBackgroundSyncing?null:spentPeriod,yearRecordedSar:loading||isBackgroundSyncing?null:spentYtd,evidenceComplete:sourceComplete}):undefined,
                    spent: visual.spent,
                    spentYtd: visual.spentYtd,
                    annualEnvelopeLimit: visual.annualEnvelopeLimit || undefined,
                    primaryBarValue: visual.primaryBarValue,
                    primaryBarMax: visual.primaryBarMax,
                    secondaryBarValue: visual.secondaryBarValue,
                    secondaryBarMax: visual.secondaryBarMax,
                    displayLimit: budget.limit,
                    monthlyLimit: effectiveLimit,
                    effectiveMonthlyLimitSar: effectiveLimit,
                    borrowedInSar: advanceXfer.borrowedInSar > 0 ? advanceXfer.borrowedInSar : undefined,
                    lentOutSar: advanceXfer.lentOutSar > 0 ? advanceXfer.lentOutSar : undefined,
                    percentage: visual.percentage,
                    annualPercentage: visual.annualPercentage,
                    annualUtilizationLabel: visual.annualUtilizationLabel,
                    showDualEnvelope: visual.showDualEnvelope,
                    lumpyMonthWithinAnnual: visual.lumpyMonthWithinAnnual,
                    colorClass: visual.colorClass,
                    previousPeriodSpent: trend.previousPeriodSpent,
                    trendDelta: trend.trendDelta,
                    trendDirection: trend.trendDirection,
                    budgetTier: (budget.tier ?? 'Optional') as BudgetTier,
                    utilizationLabel: visual.utilizationLabel,
                    periodSpendCap: visual.periodSpendCap,
                    nextMonthAvailableSar: undefined,
                };
            })
            .sort((a, b) => b.spent - a.spent);
    }, [budgetSpendFingerprint, data?.budgets, data?.budgetRequests, currentViewKey, monthStartDay, isAdmin, permittedCategories, budgetView, governanceCategories, auth?.user?.id, sarPerUsd, accountCurrencyById, installmentBudgetRows, ownerSharedTransactions, txAmountSar, verifiedBudgetScope, loading, isBackgroundSyncing, annualAllocationProjection, auth?.isAdmin]);

    // Admin Approved Budgets Overview: same SAR splits, YTD envelope, and prior-month trend as main Budgets cards.
    const adminApprovedOverviewRaw = useMemo<BudgetRow[]>(() => {
        const mo = approvedOverviewMonth;
        const yr = approvedOverviewYear;
        const overviewKey: FinancialMonthKey = { year: yr, month: mo };
        const {
            rangeStart,
            rangeEnd,
            previousRangeStart: pStart,
            previousRangeEnd: pEnd,
            ytdStart,
            ytdEnd,
        } = computeMonthlySpendWindowsForFinancialKey(overviewKey, monthStartDay);
        const spending = new Map<string, number>();
        const ytdSpending = new Map<string, number>();
        const previousSpending = new Map<string, number>();

        const bumpCategory = (category: string, rawAmount: number, tx: any, dateStr: string) => {
            const cat = String(category ?? '').trim();
            if (!cat) return;
            const amt = txAmountSar({ ...tx, amount: rawAmount });
            if (transactionDateInSpendWindow(dateStr, rangeStart, rangeEnd)) {
                spending.set(cat, (spending.get(cat) || 0) + amt);
            }
            if (ytdStart && ytdEnd && transactionDateInSpendWindow(dateStr, ytdStart, ytdEnd)) {
                ytdSpending.set(cat, (ytdSpending.get(cat) || 0) + amt);
            }
            if (transactionDateInSpendWindow(dateStr, pStart, pEnd)) {
                previousSpending.set(cat, (previousSpending.get(cat) || 0) + amt);
            }
        };

        getOriginalPurchaseBudgetTransactions(data).forEach(
            (tx: {
                date: string;
                amount?: number;
                budgetCategory?: string;
                type?: string;
                category?: string;
                splitLines?: { category: string; amount: number }[];
                status?: string;
            }) => {
                if (!countsAsExpenseForCashflowKpi(tx)) return;
                if ((tx.status ?? 'Approved') !== 'Approved') return;
                const allocations = getTransactionBudgetAllocations(tx as any);
                allocations.forEach((allocation) => bumpCategory(allocation.category, allocation.amount, tx, tx.date));
            },
        );

        ownerSharedTransactions
            .filter((tx) => (tx.status ?? 'Approved') === 'Approved')
            .forEach((tx) => {
                const cat = String(tx.budget_category || '').trim();
                if (!cat) return;
                bumpCategory(cat, Math.abs(Number(tx.amount) || 0), tx, String(tx.transaction_date || (tx as any).date));
            });

        // Unpaid installments remain separate from actual expense totals.
        const allBudgetRows = data?.budgets ?? [];
        const budgetsForMonth = dedupeBudgetRowsForFinancialView(
            data?.budgets ?? [],
            overviewKey,
            monthStartDay,
            'Monthly',
        );

        const rows: BudgetRow[] = budgetsForMonth.map((budget) => {
            const period = budget.period ?? 'monthly';
            const spentPeriod = spending.get(budget.category) || 0;
            const spentYtd = ytdSpending.get(budget.category) || 0;
            const annualEnvelopeLimit = annualEnvelopeForBudgetRow(
                budget.category,
                fiscalYearForFinancialKey(overviewKey,monthStartDay),
                allBudgetRows,
                period,
                monthStartDay,
            );
            const visual = buildBudgetCardVisualMetrics({
                budgetView: 'Monthly',
                period,
                limit: budget.limit,
                spentPeriod,
                spentYtd,
                annualEnvelopeLimit,
            });
            const prevSpent = previousSpending.get(budget.category) ?? 0;
            const trend = budgetTrendFromPeriods(prevSpent, spentPeriod);

            return {
                ...budget,
                budgetEvidenceUnverified:true,
                spent: visual.spent,
                spentYtd: visual.spentYtd,
                annualEnvelopeLimit: visual.annualEnvelopeLimit || undefined,
                primaryBarValue: visual.primaryBarValue,
                primaryBarMax: visual.primaryBarMax,
                secondaryBarValue: visual.secondaryBarValue,
                secondaryBarMax: visual.secondaryBarMax,
                displayLimit: budget.limit,
                monthlyLimit: visual.monthlyLimit,
                percentage: visual.percentage,
                annualPercentage: visual.annualPercentage,
                annualUtilizationLabel: visual.annualUtilizationLabel,
                showDualEnvelope: visual.showDualEnvelope,
                lumpyMonthWithinAnnual: visual.lumpyMonthWithinAnnual,
                colorClass: visual.colorClass,
                previousPeriodSpent: trend.previousPeriodSpent,
                trendDelta: trend.trendDelta,
                trendDirection: trend.trendDirection,
                budgetTier: (budget.tier ?? 'Optional') as BudgetTier,
                utilizationLabel: visual.utilizationLabel,
            };
        });
        return rows.sort((a, b) => b.spent - a.spent);
    }, [
        data?.budgets,
        data?.transactions,
        approvedOverviewMonth,
        approvedOverviewYear,
        monthStartDay,
        ownerSharedTransactions,
        sarPerUsd,
        accountCurrencyById,
        installmentBudgetRows,
    ]);

    const adminApprovedOverviewFiltered = useMemo(() => {
        let list = adminApprovedOverviewRaw;
        if (approvedOverviewPeriodFilter !== 'all') {
            list = list.filter((b) => (b.period ?? 'monthly') === approvedOverviewPeriodFilter);
        }
        if (approvedOverviewTierFilter !== 'all') {
            list = list.filter((b) => (b.budgetTier ?? 'Optional') === approvedOverviewTierFilter);
        }
        if (approvedOverviewSearch.trim()) {
            const q = approvedOverviewSearch.trim().toLowerCase();
            list = list.filter((b) => b.category.toLowerCase().includes(q));
        }
        return list;
    }, [adminApprovedOverviewRaw, approvedOverviewPeriodFilter, approvedOverviewTierFilter, approvedOverviewSearch]);

    // Household engine: merged suggested categories (template + engine projection). Template uses family size (adults, kids) and profile for amounts; when engine has run for target month, engine bucket values override for accuracy.
    const bulkAddSuggestedCategories = useMemo(() => {
        const salary = Number(bulkAddSalary);
        const fallback = (typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0)
            ? expectedMonthlySalary
            : (suggestedMonthlySalary && suggestedMonthlySalary > 0 ? suggestedMonthlySalary : 0);
        const s = Number.isFinite(salary) && salary > 0 ? salary : fallback;
        if (!s || s <= 0) return [];
        const templateList = generateHouseholdBudgetCategories(householdAdults, householdKids, s, engineProfile);
        const monthPlan = householdBudgetEngine.months?.find((m) => m.month === bulkAddTargetMonth);
        const buckets = monthPlan?.buckets ?? {};
        if (Object.keys(buckets).length === 0) return templateList;
        return templateList.map((cat) => {
            const contributingBuckets = Object.entries(ENGINE_BUCKET_TO_CATEGORY).filter(([, v]) => v === cat.category);
            let engineTotal = 0;
            for (const [key] of contributingBuckets) {
                const val = buckets[key];
                const mult = ENGINE_BUCKET_TO_STORED_MULTIPLIER[key] ?? 1;
                if (typeof val === 'number' && val > 0) engineTotal += val * mult;
            }
            let limit = engineTotal > 0 ? Math.round(engineTotal) : cat.limit;
            // Guardrail: for Groceries, do not let engine override exceed the conservative template limit.
            if (cat.category === 'Groceries & Supermarket' && limit > cat.limit) {
                limit = cat.limit;
            }
            return { ...cat, limit };
        });
    }, [bulkAddSalary, expectedMonthlySalary, suggestedMonthlySalary, householdAdults, householdKids, engineProfile, householdBudgetEngine.months, bulkAddTargetMonth]);

    // Limits auto-update based on profile, salary, and number of categories selected (envelope reallocation)
    const bulkAddDisplayCategories = useMemo(() => {
        const salary = Number(bulkAddSalary);
        const fallback = (typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0)
            ? expectedMonthlySalary
            : (suggestedMonthlySalary && suggestedMonthlySalary > 0 ? suggestedMonthlySalary : 0);
        const monthlySalary = Number.isFinite(salary) && salary > 0 ? salary : fallback;
        if (!monthlySalary || monthlySalary <= 0 || bulkAddSuggestedCategories.length === 0) return bulkAddSuggestedCategories;
        return computeBulkAddLimitsForSelection(
            bulkAddSuggestedCategories,
            bulkAddSelectedCategories,
            monthlySalary,
            engineProfile,
            householdAdults,
            householdKids
        );
    }, [bulkAddSuggestedCategories, bulkAddSelectedCategories, bulkAddSalary, expectedMonthlySalary, suggestedMonthlySalary, engineProfile, householdAdults, householdKids]);

    const bulkAddScaledCategories = useMemo(() => {
        const p = Number(bulkLimitScalePercent);
        const factor = Number.isFinite(p) ? Math.max(0.25, Math.min(2, p / 100)) : 1;
        return bulkAddDisplayCategories.map((c) => ({
            ...c,
            limit: Math.max(0, Math.round(Number(c.limit) * factor)),
        }));
    }, [bulkAddDisplayCategories, bulkLimitScalePercent]);

    const bulkAddDisplayCategorySet = useMemo(
        () => new Set(bulkAddScaledCategories.map((c) => c.category)),
        [bulkAddScaledCategories]
    );
    const bulkAddSelectedCategoriesNormalized = useMemo(
        () => Array.from(new Set(bulkAddSelectedCategories)).filter((n) => bulkAddDisplayCategorySet.has(n)),
        [bulkAddSelectedCategories, bulkAddDisplayCategorySet]
    );
    const bulkAddSelectedMonthlyEquivalent = useMemo(() => {
        if (bulkAddSelectedCategoriesNormalized.length === 0) return 0;
        const selectedSet = new Set(bulkAddSelectedCategoriesNormalized);
        return Math.round(
            bulkAddScaledCategories.reduce((sum, c) => {
                if (!selectedSet.has(c.category)) return sum;
                return sum + monthlyEquivalentFromBudgetLimit(c.limit, c.period as 'monthly' | 'weekly' | 'yearly' | 'daily');
            }, 0)
        );
    }, [bulkAddScaledCategories, bulkAddSelectedCategoriesNormalized]);

    // Keep checkbox selection stable when only limits change; add new template rows as selected; drop removed rows.
    // (Old logic reset to “all selected” whenever length differed — that wiped unchecks on adults/kids/profile/salary/month changes.)
    React.useEffect(() => {
        const names = bulkAddSuggestedCategories.map((c) => c.category);
        if (names.length === 0) {
            bulkAddPrevSuggestionNamesRef.current = [];
            setBulkAddSelectedCategories([]);
            return;
        }

        const prevNames = bulkAddPrevSuggestionNamesRef.current;
        const prevSet = new Set(prevNames);
        const currSet = new Set(names);

        const sameCategorySet =
            prevNames.length > 0 &&
            prevNames.length === names.length &&
            names.every((n) => prevSet.has(n));

        if (prevNames.length === 0) {
            setBulkAddSelectedCategories(names);
            bulkAddPrevSuggestionNamesRef.current = names;
            return;
        }

        if (sameCategorySet) {
            setBulkAddSelectedCategories((sel) => {
                const selSet = new Set(sel);
                return names.filter((n) => selSet.has(n));
            });
            bulkAddPrevSuggestionNamesRef.current = names;
            return;
        }

        const added = names.filter((n) => !prevSet.has(n));
        setBulkAddSelectedCategories((sel) => {
            const kept = sel.filter((n) => currSet.has(n));
            const keptSet = new Set(kept);
            const withNew = [...kept];
            for (const n of added) {
                if (!keptSet.has(n)) {
                    withNew.push(n);
                    keptSet.add(n);
                }
            }
            return names.filter((n) => keptSet.has(n));
        });
        bulkAddPrevSuggestionNamesRef.current = names;
    }, [bulkAddSuggestedCategories]);

    React.useEffect(() => {
        setCardOrder((prev) => {
            const ids = budgetData.map((b) => b.id);
            const retained = prev.filter((id) => ids.includes(id));
            const appended = ids.filter((id) => !retained.includes(id));
            return [...retained, ...appended];
        });
    }, [budgetData]);

    const orderedBudgetData = useMemo(() => {
        const map = new Map(budgetData.map((b) => [b.id, b]));
        return cardOrder.map((id) => map.get(id)).filter((b): b is BudgetRow => !!b);
    }, [budgetData, cardOrder]);

    const BUDGET_CARDS_PAGE_SIZE = 24;
    const [budgetCardsVisibleCount, setBudgetCardsVisibleCount] = useState(BUDGET_CARDS_PAGE_SIZE);
    useEffect(() => {
        setBudgetCardsVisibleCount(BUDGET_CARDS_PAGE_SIZE);
    }, [currentViewKey.year, currentViewKey.month, budgetView, budgetData.length]);
    const visibleBudgetCards = useMemo(
        () => orderedBudgetData.slice(0, budgetCardsVisibleCount),
        [orderedBudgetData, budgetCardsVisibleCount],
    );
    const hasMoreBudgetCards = orderedBudgetData.length > budgetCardsVisibleCount;

    const scrollToBudgetCategory = useCallback(
        (category: string) => {
            const idx = orderedBudgetData.findIndex((b) => b.category === category);
            if (idx >= 0 && idx >= budgetCardsVisibleCount) {
                setBudgetCardsVisibleCount(Math.min(orderedBudgetData.length, idx + BUDGET_CARDS_PAGE_SIZE));
            }
            window.requestAnimationFrame(() => {
                const el = document.querySelector(`[data-budget-category="${CSS.escape(category)}"]`);
                el?.scrollIntoView({ behavior: 'smooth', block: 'center' });
                el?.classList.add('ring-2', 'ring-primary', 'ring-offset-2');
                window.setTimeout(() => el?.classList.remove('ring-2', 'ring-primary', 'ring-offset-2'), 2400);
            });
        },
        [orderedBudgetData, budgetCardsVisibleCount],
    );

    const sharedBudgetCards = useMemo<BudgetRow[]>(() => {
        const spendingByOwnerCategory = new Map<string, number>();
        const ytdSpendingByOwnerCategory = new Map<string, number>();
        const { rangeStart, rangeEnd, previousRangeStart, previousRangeEnd, ytdStart, ytdEnd } = budgetSpendWindows;

        const previousSpendingByOwnerCategory = new Map<string, number>();

        const prevYearStart = budgetView === 'Yearly' ? budgetSpendWindows.previousRangeStart : null;
        const prevYearEnd = budgetView === 'Yearly' ? budgetSpendWindows.previousRangeEnd : null;
        const prevYearSpendingByOwnerCategory = new Map<string, number>();

        const bumpYtd = (key: string, amount: number) => {
            ytdSpendingByOwnerCategory.set(key, (ytdSpendingByOwnerCategory.get(key) || 0) + amount);
        };

        mySharedBudgetTransactions
            .filter((tx) => (tx.status ?? 'Approved') === 'Approved')
            .forEach((tx) => {
                const category = normalizeSharedCategoryKey(tx.budget_category || '');
                if (!category) return;
                const amount = txAmountSar(tx);
                const ownerKey = normalizeSharedOwnerKey(tx.owner_user_id || tx.owner_id || tx.user_id || 'owner');
                const key = makeSharedOwnerCategoryKey(ownerKey, category);
                const txDate = String(tx.transaction_date || tx.date);
                if (transactionDateInSpendWindow(txDate, rangeStart, rangeEnd)) {
                    spendingByOwnerCategory.set(key, (spendingByOwnerCategory.get(key) || 0) + amount);
                }
                if (ytdStart && ytdEnd && transactionDateInSpendWindow(txDate, ytdStart, ytdEnd)) {
                    bumpYtd(key, amount);
                }
                if (transactionDateInSpendWindow(txDate, previousRangeStart, previousRangeEnd)) {
                    previousSpendingByOwnerCategory.set(key, (previousSpendingByOwnerCategory.get(key) || 0) + amount);
                }
                if (prevYearStart && prevYearEnd && transactionDateInSpendWindow(txDate, prevYearStart, prevYearEnd)) {
                    prevYearSpendingByOwnerCategory.set(key, (prevYearSpendingByOwnerCategory.get(key) || 0) + amount);
                }
            });

        ownerSharedTransactions
            .filter((tx) => (tx.status ?? 'Approved') === 'Approved')
            .forEach((tx) => {
                const category = normalizeSharedCategoryKey(tx.budget_category || '');
                if (!category) return;
                const amount = txAmountSar(tx);
                const ownerKey = normalizeSharedOwnerKey(tx.owner_user_id || tx.owner_id || tx.user_id || auth?.user?.id || 'owner');
                const key = makeSharedOwnerCategoryKey(ownerKey, category);
                const txDate = String(tx.transaction_date || tx.date);
                if (transactionDateInSpendWindow(txDate, rangeStart, rangeEnd)) {
                    spendingByOwnerCategory.set(key, (spendingByOwnerCategory.get(key) || 0) + amount);
                }
                if (ytdStart && ytdEnd && transactionDateInSpendWindow(txDate, ytdStart, ytdEnd)) {
                    bumpYtd(key, amount);
                }
                if (transactionDateInSpendWindow(txDate, previousRangeStart, previousRangeEnd)) {
                    previousSpendingByOwnerCategory.set(key, (previousSpendingByOwnerCategory.get(key) || 0) + amount);
                }
                if (prevYearStart && prevYearEnd && transactionDateInSpendWindow(txDate, prevYearStart, prevYearEnd)) {
                    prevYearSpendingByOwnerCategory.set(key, (prevYearSpendingByOwnerCategory.get(key) || 0) + amount);
                }
            });

        const rowsForYear = (sharedBudgets ?? []).filter((b) =>
            sharedBudgetRowInPlanYear(b, fiscalYearForFinancialKey(currentViewKey,monthStartDay),monthStartDay),
        );
        const rowsForView =
            budgetView === 'Yearly'
                ? dedupeSharedBudgetRows(rowsForYear)
                : dedupeSharedBudgetRowsForFinancialView(rowsForYear, currentViewKey, monthStartDay, budgetView);

        if (budgetView === 'Yearly') {
            const yearlyByOwnerCategory = new Map<string, Budget & { ownerEmail?: string; ownerKey: string }>();
            rowsForView.forEach((b) => {
                const ownerKey = normalizeSharedOwnerKey((b as any).owner_user_id || b.user_id || b.ownerEmail || 'owner');
                const key = makeSharedOwnerCategoryKey(ownerKey, b.category);
                const existing = yearlyByOwnerCategory.get(key);
                yearlyByOwnerCategory.set(key, {
                    ...(existing || b),
                    category: b.category,
                    ownerEmail: (b as any).ownerEmail || existing?.ownerEmail,
                    ownerKey,
                });
            });

            return Array.from(yearlyByOwnerCategory.values())
                .map((entry) => {
                    const ownerCategoryKey = makeSharedOwnerCategoryKey(entry.ownerKey, entry.category);
                    const ownerRows=rowsForYear.filter(row=>normalizeSharedOwnerKey((row as any).owner_user_id||row.user_id||(row as any).ownerEmail||'owner')===entry.ownerKey);
                    const annualEvidence=yearlyBudgetDisplayEvidence(entry.category,fiscalYearForFinancialKey(currentViewKey,monthStartDay),ownerRows as Budget[],monthStartDay);
                    const yearlyLimit=annualEvidence.annualApprovedSar??0;
                    const spent =
                        sharedConsumedByOwnerCategory.get(ownerCategoryKey) ||
                        spendingByOwnerCategory.get(ownerCategoryKey) ||
                        0;
                    const prevY =
                        sharedConsumedPreviousByOwnerCategory.get(ownerCategoryKey) ??
                        prevYearSpendingByOwnerCategory.get(ownerCategoryKey) ??
                        0;
                    const trend = budgetTrendFromPeriods(prevY, spent);
                    const visual = buildBudgetCardVisualMetrics({
                        budgetView: 'Yearly',
                        period: 'yearly',
                        limit: yearlyLimit,
                        spentPeriod: spent,
                        spentYtd: spent,
                        annualEnvelopeLimit: 0,
                    });
                    return {
                        ...entry,
                        ...annualEvidence,
                        id: `shared-${entry.ownerKey}-${entry.category}-${currentYear}`,
                        month: currentMonth,
                        year: currentYear,
                        displayLimit: yearlyLimit,
                        monthlyLimit: visual.monthlyLimit,
                        spent: visual.spent,
                        percentage: visual.percentage,
                        colorClass: visual.colorClass,
                        primaryBarValue: visual.primaryBarValue,
                        primaryBarMax: visual.primaryBarMax,
                        previousPeriodSpent: trend.previousPeriodSpent,
                        trendDelta: trend.trendDelta,
                        trendDirection: trend.trendDirection,
                        budgetTier: (entry.tier ?? 'Optional') as BudgetTier,
                        utilizationLabel: visual.utilizationLabel,
                    };
                })
                .sort((a, b) => b.spent - a.spent);
        }

        return rowsForView.map((b) => {
                const period = b.period ?? 'monthly';
                const ownerKey = normalizeSharedOwnerKey((b as any).owner_user_id || b.user_id || b.ownerEmail || 'owner');
                const ownerCategoryKey = makeSharedOwnerCategoryKey(ownerKey, b.category);
                const spentPeriod =
                    sharedConsumedByOwnerCategory.get(ownerCategoryKey) ??
                    spendingByOwnerCategory.get(ownerCategoryKey) ??
                    0;
                const spentYtd =
                    budgetView === 'Monthly'
                        ? sharedConsumedYtdByOwnerCategory.get(ownerCategoryKey) ??
                          ytdSpendingByOwnerCategory.get(ownerCategoryKey) ??
                          0
                        : spentPeriod;

                const annualEnvelopeLimit = annualEnvelopeForBudgetRow(
                    b.category,
                    fiscalYearForFinancialKey(currentViewKey,monthStartDay),
                    rowsForYear.filter((row) => {
                        const ok =
                            normalizeSharedOwnerKey(
                                (row as any).owner_user_id || row.user_id || (row as any).ownerEmail || 'owner',
                            ) === ownerKey;
                        return ok && row.category === b.category;
                    }) as Budget[],
                    period,
                    monthStartDay,
                );
                const visual = buildBudgetCardVisualMetrics({
                    budgetView,
                    period,
                    limit: b.limit,
                    spentPeriod,
                    spentYtd,
                    annualEnvelopeLimit,
                });
                const prevShared =
                    sharedConsumedPreviousByOwnerCategory.get(ownerCategoryKey) ??
                    previousSpendingByOwnerCategory.get(ownerCategoryKey) ??
                    0;
                const trend = budgetTrendFromPeriods(prevShared, spentPeriod);

                return {
                    ...b,
                    id: `shared-${ownerKey}-${b.id}`,
                    budgetEvidenceUnverified:true,
                    monthlyAnnualEvidence: budgetView==='Monthly'?monthlyAnnualBudgetDisplayEvidence({category:b.category,finKey:currentViewKey,monthStartDay,budgets:rowsForYear.filter(row=>normalizeSharedOwnerKey((row as any).owner_user_id||row.user_id||(row as any).ownerEmail||'owner')===ownerKey) as Budget[],monthRecordedSar:sharedConsumedByOwnerCategory.get(ownerCategoryKey)??null,yearRecordedSar:sharedConsumedYtdByOwnerCategory.get(ownerCategoryKey)??null,evidenceComplete:false}):undefined,
                    spent: visual.spent,
                    spentYtd: visual.spentYtd,
                    annualEnvelopeLimit: visual.annualEnvelopeLimit || undefined,
                    primaryBarValue: visual.primaryBarValue,
                    primaryBarMax: visual.primaryBarMax,
                    secondaryBarValue: visual.secondaryBarValue,
                    secondaryBarMax: visual.secondaryBarMax,
                    percentage: visual.percentage,
                    annualPercentage: visual.annualPercentage,
                    annualUtilizationLabel: visual.annualUtilizationLabel,
                    showDualEnvelope: visual.showDualEnvelope,
                    lumpyMonthWithinAnnual: visual.lumpyMonthWithinAnnual,
                    colorClass: visual.colorClass,
                    displayLimit: b.limit,
                    monthlyLimit: visual.monthlyLimit,
                    previousPeriodSpent: trend.previousPeriodSpent,
                    trendDelta: trend.trendDelta,
                    trendDirection: trend.trendDirection,
                    budgetTier: (b.tier ?? 'Optional') as BudgetTier,
                    utilizationLabel: visual.utilizationLabel,
                    periodSpendCap: visual.periodSpendCap,
                };
            })
            .sort((a, b) => b.spent - a.spent);
    }, [
        sharedBudgets,
        mySharedBudgetTransactions,
        ownerSharedTransactions,
        txAmountSar,
        sharedConsumedByOwnerCategory,
        sharedConsumedYtdByOwnerCategory,
        sharedConsumedPreviousByOwnerCategory,
        budgetView,
        currentViewKey,
        monthStartDay,
        auth?.user?.id,
        sarPerUsd,
        accountCurrencyById,
        budgetSpendWindows,
    ]);

    const sharedBudgetOwnerByCardId = useMemo(() => {
        return new Map(
            sharedBudgetCards.map((b) => [
                b.id,
                (b as Budget & { ownerEmail?: string }).ownerEmail || b.user_id || 'Owner',
            ]),
        );
    }, [sharedBudgetCards]);

    const availableIncreaseCategories = useMemo(() => {
        const ownCategories = budgetData.map((b) => ({ value: `OWN::${b.category}`, label: b.category, category: b.category, source: 'own' as const }));
        const sharedCategories = (governanceReady ? sharedBudgetCards : []).map((b) => ({
            value: `SHARED::${(b as any).owner_user_id || b.user_id || (b as any).ownerEmail || 'owner'}::${b.category}`,
            label: `${b.category} (shared from ${sharedBudgetOwnerByCardId.get(b.id) || 'Owner'})`,
            category: b.category,
            source: 'shared' as const,
        }));
        const merged = [...ownCategories, ...sharedCategories];
        const dedup = new Map<string, typeof merged[number]>();
        merged.forEach((item) => dedup.set(item.value, item));
        return Array.from(dedup.values()).sort((a, b) => a.label.localeCompare(b.label));
    }, [budgetData, sharedBudgetCards, sharedBudgetOwnerByCardId, governanceReady]);

    const toggleBudgetCardSize = useCallback((id: string) => {
        setExpandedCards((prev) => ({ ...prev, [id]: !prev[id] }));
    }, []);

    const handleOwnPortfolioNavigate = useCallback(
        (budget: BudgetRow) => {
            const periodRaw = String(budget.period ?? 'monthly').toLowerCase();
            const periodTag =
                periodRaw === 'weekly' || periodRaw === 'daily' || periodRaw === 'yearly'
                    ? periodRaw
                    : 'monthly';
            triggerSpendingDrillDown(
                triggerPageAction,
                setActivePage,
                buildBudgetDrillDownAction({
                    budgetCategory: budget.category,
                    data,
                    period: periodTag,
                    year: budget.year || currentYear,
                    month: budget.month || currentMonth,
                    anchorDate: currentDate.toISOString().slice(0, 10),
                }),
            );
        },
        [triggerPageAction, setActivePage, data, currentYear, currentMonth, currentDate],
    );

    const handleOwnPortfolioDelete = useCallback(
        (budget: BudgetRow) => {
            deleteBudget(budget.category, budget.month, budget.year);
        },
        [deleteBudget],
    );

    const budgetInsightsRows = useMemo<BudgetRow[]>(() => [...budgetData, ...sharedBudgetCards], [budgetData, sharedBudgetCards]);

    /** Rollups match cards: wait for permissions + shared consumed RPCs before trusting combined rows. */
    const portfolioInsightsReady = !auth?.user?.id || governanceReady;

    const budgetInsights = useMemo(() => {
        const rows = portfolioInsightsReady ? budgetInsightsRows : [];
        const annualEvidenceMissing=budgetView!=='Monthly'||sharedBudgetCards.length>0||rows.length===0||rows.some(b=>b.budgetEvidenceUnverified||!b.monthlyAnnualEvidence?.evidenceComplete||b.monthlyAnnualEvidence?.annualCapSar==null||b.monthlyAnnualEvidence?.monthlyCapSar==null);
        const totalLimit = rows.reduce((sum,b)=>sum+(budgetView==='Yearly'?(b.annualApprovedSar??0):b.monthlyLimit),0);
        const totalSpent = rows.reduce((sum, b) => sum + b.spent, 0);
        const netEnvelopeVariance=totalLimit-totalSpent;
        const totalDeficit=rows.reduce((sum,b)=>sum+Math.max(0,b.spent-b.monthlyLimit),0);
        const unusedEnvelope=rows.reduce((sum,b)=>sum+Math.max(0,b.monthlyLimit-b.spent),0);
        const healthyCount = rows.filter(b=>!b.budgetEvidenceUnverified&&!b.annualCapUnverified&&!b.annualZeroCap&&b.utilizationLabel==='Healthy').length;
        const watchCount = rows.filter(b=>b.budgetEvidenceUnverified||b.monthlyAnnualEvidence?.decision==='unverified'||b.utilizationLabel==='Watch').length;
        const criticalCount = rows.filter(b=>!b.budgetEvidenceUnverified&&b.monthlyAnnualEvidence?.decision==='over').length;
        const topChange = [...rows].sort((a, b) => Math.abs(b.trendDelta ?? 0) - Math.abs(a.trendDelta ?? 0))[0];

        return { totalLimit, totalSpent, netEnvelopeVariance,totalDeficit,unusedEnvelope, healthyCount, watchCount, criticalCount, topChange, annualEvidenceMissing };
    }, [portfolioInsightsReady, budgetInsightsRows,budgetView,sharedBudgetCards.length]);

    const {held:combinedAdviceHeld}=useConsolidatedSourceHold();
    const cashForecastHeld = combinedAdviceHeld || sourceRecoveryHeld(sourceRecovery) || hasUnverifiedInvestmentScope(data) || budgetInsights.annualEvidenceMissing;

    const budgetValidationWarnings = useMemo(() => {
        const warnings: string[] = [];
        if (auth?.user?.id && !governanceReady) return warnings;
        if (!Number.isFinite(budgetInsights.totalLimit) || !Number.isFinite(budgetInsights.totalSpent)) {
            warnings.push('Budget totals contain invalid values.');
        }
        if (budgetInsightsRows.length > 0 && budgetInsightsRows.every((b) => (b.monthlyLimit ?? 0) <= 0)) {
            warnings.push('All visible budgets have zero limits.');
        }
        const uncategorizedExpenses = getOriginalPurchaseBudgetTransactions(data)
            .filter((t: any) => countsAsExpenseForCashflowKpi(t) && (t.status ?? 'Approved') === 'Approved' && !resolveTransactionBudgetAllocationEvidence(t).complete).length;
        if (uncategorizedExpenses > 0) {
            warnings.push(`${uncategorizedExpenses} approved expense transaction(s) have unresolved allocation evidence; category totals are provisional.`);
        }
        if (isAdmin && governanceReady && budgetRequests.some((r) => r.status === 'Pending') && budgetData.length === 0) {
            warnings.push('Pending requests exist while no budget cards are visible for this filter/month.');
        }
        const [fy, fm] = String(sharedTxMonthFilter || '').split('-').map(Number);
        if (!(Number.isFinite(fy) && Number.isFinite(fm) && fm >= 1 && fm <= 12)) {
            warnings.push('Shared transaction month filter is invalid; defaulting to all months.');
        }
        return warnings;
    }, [governanceReady, auth?.user?.id, budgetInsights, budgetData, budgetInsightsRows, data?.transactions, budgetRequests, isAdmin, sharedTxMonthFilter]);

    const updateMonthlyOverride = (month: number, patch: Partial<HouseholdMonthlyOverride>) => {
        setHouseholdOverrides((prev) => {
            const existing = prev.find((o) => o.month === month) || { month };
            const next = { ...existing, ...patch };
            const merged = [...prev.filter((o) => o.month !== month), next].sort((a, b) => (a.month ?? 0) - (b.month ?? 0));
            return merged;
        });
    };

    const criticalValidationCount = useMemo(() => householdBudgetEngine.months.reduce((sum, m) => sum + ((m.validationErrors?.length || 0) > 0 ? 1 : 0), 0), [householdBudgetEngine]);
    const householdEngineLoaded =
        householdEngineComputeReady &&
        !householdEngineComputeError &&
        (householdBudgetEngine.months?.length ?? 0) >= 12;

    /** Household owner can manage budgets; collaborators with category permissions use requests only. */
    const isCollaborator = governanceReady && !isAdmin && permittedCategories.length > 0;
    const canManageBudgets = Boolean(auth?.user?.id) && (isAdmin || !isCollaborator);

    const handleOpenModal = useCallback((budget: Budget | null = null) => {
        if (!canManageBudgets) {
            if (isCollaborator) {
                alert('You cannot edit budgets directly. Submit a budget request for your admin to approve.');
            }
            return;
        }
        if (
            budget &&
            (String(budget.id).startsWith('synthetic-') || String(budget.id).startsWith('approved-request-'))
        ) {
            alert(
                'This row is not a stored monthly budget yet. Use Add budget to create a limit for this category, or finalize the approved request into a real budget row.',
            );
            return;
        }
        if (budget?.id) {
            const stored = (data?.budgets ?? []).find((b) => b.id === budget.id);
            if (stored) {
                setBudgetToEdit(stored);
                setIsModalOpen(true);
                return;
            }
        }
        setBudgetToEdit(budget);
        setIsModalOpen(true);
    }, [canManageBudgets, isCollaborator, data?.budgets]);

    const handleOwnPortfolioEdit = useCallback(
        (budget: BudgetRow) => {
            // Always resolve the persisted row (real limit/month) — Yearly view displayLimit is annualized.
            handleOpenModal(budget);
        },
        [handleOpenModal],
    );

    const handleSaveBudget = async (budget: Omit<Budget, 'id' | 'user_id'>, isEditing: boolean) => {
        try {
            const ok = isEditing && budgetToEdit
                ? await updateBudget({
                      ...budgetToEdit,
                      ...budget,
                      // Prefer DB id; preserve original month key for match when id missing.
                      id: budgetToEdit.id,
                      month: budget.month,
                      year: budget.year ?? budgetToEdit.year,
                  })
                : await addBudget(budget, { confirmed: true });
            if (!ok) {
                // Validation / guard / auth failure already toasted — keep modal open for retry
                throw new Error('Budget save did not complete');
            }
        } catch (err) {
            console.error('Save budget failed:', err);
            throw err;
        }
    };

    const handleShareBudget = async () => {
        if (!supabase || !auth?.user) return;
        if (!isAdmin) {
            alert('Only Admin can share budgets.');
            return;
        }
        const email = shareTargetEmail.trim().toLowerCase();
        if (!email) {
            alert('Enter recipient email first.');
            return;
        }
        const { data: targetUser, error: userError } = await resolveRecipientUserByEmail(email);
        if (userError || !targetUser?.id) {
            const detail = (userError?.message || '').trim();
            const helperHint = detail.includes('find_user_by_email')
                ? ' Run docs/budget_sharing_ready.sql to install helper function.'
                : '';
            const alreadyPrefixed = /^Recipient user not found\.?/i.test(detail);
            const message = alreadyPrefixed
                ? `${detail}${helperHint}`.trim()
                : `Recipient user not found.${detail ? ` ${detail}` : ''}${helperHint}`.trim();
            alert(message);
            return;
        }
        const payload = {
            owner_user_id: auth.user.id,
            shared_with_user_id: targetUser.id,
            category: shareCategory === 'ALL' ? null : shareCategory,
        };
        const { error } = await supabase.from('budget_shares').upsert(payload).then((r) => r, () => ({ error: { message: 'budget_shares table is missing. Run the SQL migration first.' } } as any));
        if (error) {
            alert(`Could not share budget: ${error.message}`);
            return;
        }
        alert(`Budget access shared with ${targetUser.email}${shareCategory === 'ALL' ? ' (all categories)' : ` for ${shareCategory}`}.`);
        setShareTargetEmail('');
    };
    
    const changeMonth = (offset: number) => {
        setCurrentDate(prev => {
            const key=financialMonthKey(prev,monthStartDay);
            const next=addMonthsToKey(key,offset*(budgetView==='Yearly'?12:1));
            const {start,end}=financialMonthRangeFromKey(next,monthStartDay);
            if(budgetView==='Yearly'||budgetView==='Monthly')return start;
            const old=financialMonthRangeFromKey(key,monthStartDay).start;
            return new Date(Math.min(end.getTime(),start.getTime()+Math.max(0,prev.getTime()-old.getTime())));
        });
    }


    const normalizeToMonthly = (amount: number, period: 'Monthly' | 'Weekly' | 'Daily' | 'Yearly') => {
        if (period === 'Weekly') return amount * (52 / 12);
        if (period === 'Daily') return amount * (365 / 12);
        if (period === 'Yearly') return amount / 12;
        return amount;
    };

    const handleCopyBudgets = () => {
        if (!canManageBudgets) return;

        if (window.confirm("This will copy budgets from the previous month for any categories that don't already have one this month. Continue?")) {
            copyBudgetsFromPreviousMonth(currentYear, currentMonth);
        }
    };

    const handleSmartFillBudgets = async () => {
        if (!canManageBudgets) return;
        const segments = buildSmartFillThreeFinancialMonthSegments(currentYear, currentMonth, monthStartDay);
        if (segments.length === 0) {
            alert('No valid date window for smart-fill for this month. Pick a month that overlaps today or past spending.');
            return;
        }
        const allTx = getOriginalPurchaseBudgetTransactions(data);
        const totals = aggregateSmartFillSpendByCategorySar(segments, allTx as unknown as Array<Record<string, unknown>>, ownerSharedTransactions, sarPerUsd, accountCurrencyById);
        const suggestions = monthlySuggestionsFromCategoryTotals(totals, segments.length);

        if (suggestions.length === 0) {
            alert('Not enough approved expense history in the last 3 financial months (with budget categories) to suggest budgets.');
            return;
        }

        const existingForMonth = new Set(
            (data?.budgets ?? [])
                .filter((b) => budgetAppliesToFinancialView(b, currentViewKey, monthStartDay, 'Monthly'))
                .map((b) => b.category),
        );

        const toCreate = suggestions.filter((s) => !existingForMonth.has(s.category));
        if (toCreate.length === 0) {
            alert('All categories already have budgets this month. Nothing to smart-fill.');
            return;
        }

        if (
            !window.confirm(
                `Smart-fill will create ${toCreate.length} budgets for this month using average approved spending over the last ${segments.length} financial month(s), in SAR (same rules as budget cards). Continue?`
            )
        ) {
            return;
        }

        const CORE_CATEGORIES = ['Housing', 'Rent', 'Food', 'Transportation', 'Utilities', 'Health', 'Education'];

        let created = 0;
        let failed = 0;
        for (const s of toCreate) {
            const tier: BudgetTier =
                CORE_CATEGORIES.some((name) => s.category.toLowerCase().includes(name.toLowerCase())) ? 'Core' : 'Optional';
            try {
                const ok = await addBudget(
                    {
                        category: s.category,
                        limit: s.monthly,
                        month: currentMonth,
                        year: currentYear,
                        period: 'monthly',
                        tier,
                    } as any,
                    { confirmed: true },
                );
                if (ok) created += 1;
                else failed += 1;
            } catch {
                failed += 1;
            }
        }
        if (failed > 0) {
            toast(
                `Smart-fill created ${created} budget${created === 1 ? '' : 's'}; ${failed} failed (see earlier errors).`,
                created > 0 ? 'warning' : 'error',
            );
        } else if (created > 0) {
            toast(`Smart-fill created ${created} budget${created === 1 ? '' : 's'}.`, 'success');
        }
    };

    const handleSuggestBudgetAdjustments = async () => {
        if (!canManageBudgets) return;
        const txs = getOriginalPurchaseBudgetTransactions(data) as import('../types').Transaction[];
        const budgets = (data?.budgets ?? []) as Budget[];
        const adjusted = await learnAndAutoAdjust(txs, budgets, currentMonth, currentYear, {
            monthStartDay,
            sarPerUsd,
            accountCurrencyById,
            ownerSharedTransactions,
        });
        const currentForMonth = budgets.filter((b) =>
            budgetAppliesToFinancialView(b, currentViewKey, monthStartDay, 'Monthly'),
        );
        const proposals: Array<{ orig: Budget; proposed: Budget }> = [];
        currentForMonth.forEach(orig => {
            const prop = adjusted.find(b => b.id === orig.id || (b.category === orig.category && b.month === orig.month && b.year === orig.year));
            if (prop && prop.limit !== orig.limit) {
                proposals.push({ orig, proposed: prop });
            }
        });
        if (proposals.length === 0) {
            alert(
                'No budget adjustments suggested. Each category needs at least 2 financial months of approved spending (through this month), in SAR, matching your budget cards — or thresholds (±20% / decrease only after 3 months) were not met.',
            );
            return;
        }
        setSuggestedAdjustments(proposals);
    };

    const submitBudgetRequest = async () => {
        if (!supabase || !auth?.user) return;

        if(String(requestType) === 'AdvanceFromNextMonth'){alert('Future-period advance held until exact approved plan and commitments are verified.');return;}
        const enteredAmount = Number(requestAmount || 0);
        if (!Number.isFinite(enteredAmount) || enteredAmount <= 0) {
            alert('Please enter a valid proposed amount greater than 0.');
            return;
        }

        if (requestType === 'NewCategory' && !newCategoryName.trim()) {
            alert('Please provide a category name for a new category request.');
            return;
        }

        if ((requestType === 'IncreaseLimit' || requestType === 'AdvanceFromNextMonth') && !requestCategoryId) {
            alert(requestType === 'AdvanceFromNextMonth' ? 'Please select a category to borrow from next month.' : 'Please select a category for an increase request.');
            return;
        }

        const selectedCategoryName =
            (requestType === 'IncreaseLimit' || requestType === 'AdvanceFromNextMonth') && requestCategoryId
                ? (availableIncreaseCategories.find((opt) => opt.value === requestCategoryId)?.category ??
                   (requestCategoryId.startsWith('OWN::') ? requestCategoryId.replace('OWN::', '') : ''))
                : '';

        const duplicateMatch = budgetRequests.some((r) => {
            const storedMode = requestMode(r);
            const wantedMode = requestType === 'AdvanceFromNextMonth' ? 'AdvanceFromNextMonth' : 'Standard';
            if (r.status !== 'Pending') return false;
            if (requestType === 'NewCategory' && r.request_type !== 'NewCategory') return false;
            if (requestType !== 'NewCategory' && r.request_type !== 'IncreaseLimit') return false;
            if (storedMode !== wantedMode) return false;
            if (requestType === 'NewCategory') {
                return String(r.category_name || '').trim().toLowerCase() === newCategoryName.trim().toLowerCase();
            }
            // IncreaseLimit / Advance: match by category_id when present, otherwise by category_name for shared-category requests
            if (requestCategoryId && !requestCategoryId.startsWith('SHARED::')) {
                const normalizedCategoryId = requestCategoryId.replace('OWN::', '');
                return r.category_id === normalizedCategoryId;
            }
            if (!selectedCategoryName) return false;
            return !r.category_id &&
                String(r.category_name || '').trim().toLowerCase() === selectedCategoryName.trim().toLowerCase();
        });

        if (duplicateMatch) {
            alert('A similar pending request already exists. Please wait for admin review.');
            return;
        }

        const monthlyAmount = normalizeToMonthly(enteredAmount, requestAmountPeriod);

        const periodTag = requestAmountPeriod === 'Monthly' ? '' : `[Requested period: ${requestAmountPeriod}; Raw: ${enteredAmount}]`;
        const modeTag = requestType === 'AdvanceFromNextMonth' ? '[Request mode: AdvanceFromNextMonth]' : '';
        const advanceWindowTag = (() => {
            if (requestType !== 'AdvanceFromNextMonth') return '';
            const to: FinancialMonthKey = { year: currentYear, month: currentMonth };
            const from = nextFinancialMonthKey(to, monthStartDay);
            return buildAdvanceFromNextMonthNoteTag(from, to);
        })();
        const mergedNote = [modeTag, advanceWindowTag, periodTag, requestNote.trim()].filter(Boolean).join(' ').trim() || null;

        const isSharedSelection = (requestType === 'IncreaseLimit' || requestType === 'AdvanceFromNextMonth') && requestCategoryId.startsWith('SHARED::');
        const requestTypeForStorage: 'NewCategory' | 'IncreaseLimit' = requestType === 'NewCategory' ? 'NewCategory' : 'IncreaseLimit';

        const payloadBase = {
            user_id: auth.user.id,
            request_type: requestTypeForStorage,
            category_id: requestType !== 'NewCategory' && !isSharedSelection ? (requestCategoryId.replace('OWN::', '') || null) : null,
            category_name: requestType === 'NewCategory'
                ? newCategoryName.trim()
                : (isSharedSelection ? selectedCategoryName || null : null),
            amount: monthlyAmount,
            status: 'Pending'
        };

        const payloadVariants = [
            { ...payloadBase, note: mergedNote },
            { ...payloadBase, request_note: mergedNote },
            payloadBase,
        ];

        let createdRequest: any = null;
        let error: any = null;
        for (const payload of payloadVariants) {
            const result = await supabase.from('budget_requests').insert(payload).select().single();
            createdRequest = result.data;
            error = result.error;
            if (!error) break;
            const msg = `${error?.message || ''} ${error?.details || ''}`.toLowerCase();
            const isMissingColumn = error?.code === '42703' || error?.code === 'PGRST204' || msg.includes('column') || msg.includes('schema cache');
            if (!isMissingColumn) break;
        }

        if (error) {
            alert(`Failed to submit request: ${error.message}`);
            return;
        }
        setNewCategoryName('');
        setRequestAmount('');
        setRequestCategoryId('');
        setRequestNote('');
        if (createdRequest) setBudgetRequests(prev => [createdRequest, ...prev]);
        alert('Request submitted for admin approval.');
    };

    const finalizeBudgetRequest = async (request: any, approvedAmount?: number) => {
        if (!supabase) return;
        const amount = Number(approvedAmount ?? request.amount ?? 0);
        if (!Number.isFinite(amount) || amount <= 0) {
            alert('Request amount is invalid; please reject or correct the request.');
            return;
        }
        const mode = requestMode(request);
        if(String(mode)==='AdvanceFromNextMonth'){alert('Future-period advance is held; the prior request remains unchanged.');return;}

        const categoryLabel = resolveRequestCategory(request);
        const requestLabel = mode === 'AdvanceFromNextMonth' ? 'Advance from next month' : request.request_type;
        if (!window.confirm(`Finalize ${requestLabel} for ${categoryLabel} with ${formatCurrencyString(amount, { digits: 0 })}?`)) {
            return;
        }

        if (request.request_type === 'NewCategory') {
            const { data: createdCategory, error: insertError } = await supabase
                .from('categories')
                .insert({ name: request.category_name, monthly_limit: amount, total_spent: 0 })
                .select()
                .single();
            if (insertError || !createdCategory) {
                alert(`Failed to create category: ${insertError?.message || 'Unknown error'}`);
                return;
            }

            // Grant requester permission so they see this category in their Budgets page and request forms
            try {
                await supabase
                    .from('permissions')
                    .insert({ user_id: request.user_id, category_id: createdCategory.id })
                    .then(
                        (r) => r,
                        () => ({ error: null } as any)
                    );
            } catch {
                // Non-critical; ignore RLS / unique violations
            }

            // Auto-create a starting budget row for admin (approver) and requester so category appears in Budgets cards
            const adminId = auth?.user?.id;
            const baseBudgetRow = {
                category: request.category_name,
                limit: amount,
                month: currentMonth,
                year: currentYear,
                period: 'monthly' as const,
                tier: (request as any).tier ?? 'Core',
            };
            const budgetInserts: any[] = [];
            if (adminId) {
                budgetInserts.push({ ...baseBudgetRow, user_id: adminId });
            }
            budgetInserts.push({ ...baseBudgetRow, user_id: request.user_id });
            try {
                await supabase
                    .from('budgets')
                    .insert(budgetInserts)
                    .then(
                        (r) => r,
                        () => ({ error: null } as any)
                    );
            } catch {
                // Optional; ignore failures (RLS / duplicates)
            }
        }
        let finalizedByAtomicAdvance = false;
        if (mode === 'AdvanceFromNextMonth') {
            const targetCategory = resolveRequestCategory(request);
            const parsedTag = parseAdvanceFromNextMonthNote(String(request.note ?? ''));
            const advanceMeta = parseAdvanceMeta(request) ??
                (parsedTag
                    ? {
                          fromYear: parsedTag.from.year,
                          fromMonth: parsedTag.from.month,
                          toYear: parsedTag.to.year,
                          toMonth: parsedTag.to.month,
                      }
                    : (() => {
                          const to: FinancialMonthKey = { year: currentYear, month: currentMonth };
                          const from = nextFinancialMonthKey(to, monthStartDay);
                          return { fromYear: from.year, fromMonth: from.month, toYear: to.year, toMonth: to.month };
                      })());

            const { data: requesterBudgets, error: requesterBudgetError } = await supabase
                .from('budgets')
                .select('*')
                .eq('user_id', request.user_id)
                .eq('category', targetCategory);
            if (requesterBudgetError) {
                alert(`Failed to load requester budgets: ${requesterBudgetError.message}`);
                return;
            }
            const rows = (requesterBudgets || []) as any[];
            const src = rows.find((b) => Number(b.year) === advanceMeta.fromYear && Number(b.month) === advanceMeta.fromMonth);
            if (!src) {
                alert(`Next month budget row was not found for ${targetCategory}. Ask user to create next month budget first.`);
                return;
            }
            const srcLimit = Number(src.limit ?? 0);
            if (!Number.isFinite(srcLimit) || srcLimit < amount) {
                alert(`Next month available limit is ${formatCurrencyString(Math.max(0, srcLimit), { digits: 0 })}. Cannot approve ${formatCurrencyString(amount, { digits: 0 })}.`);
                return;
            }
            const rpcRes = await supabase.rpc('finalize_advance_budget_request', {
                p_request_id: request.id,
                p_category: targetCategory,
                p_amount: amount,
                p_from_year: advanceMeta.fromYear,
                p_from_month: advanceMeta.fromMonth,
                p_to_year: advanceMeta.toYear,
                p_to_month: advanceMeta.toMonth,
            } as any);
            if (rpcRes.error) {
                const msg = String(rpcRes.error.message || '');
                const missingRpc = rpcRes.error.code === 'PGRST202' || (msg.toLowerCase().includes('function') && msg.toLowerCase().includes('does not exist'));
                if (missingRpc) {
                    alert('Atomic budget-advance RPC is not deployed yet. Run migration `supabase/migrations/20260328112000_add_finalize_advance_budget_request_rpc.sql` and retry.');
                } else {
                    alert(`Failed to finalize advance request atomically: ${rpcRes.error.message}`);
                }
                return;
            }
            finalizedByAtomicAdvance = true;
        } else if (request.request_type === 'IncreaseLimit') {
            if (request.category_id) {
                const { error: updateError } = await supabase
                    .from('categories')
                    .update({ monthly_limit: amount })
                    .eq('id', request.category_id);
                if (updateError) {
                    alert(`Failed to update category limit: ${updateError.message}`);
                    return;
                }
            }

            const targetCategory = resolveRequestCategory(request);
            const matchingBudgets = (data?.budgets ?? []).filter(
                (b) =>
                    b.category === targetCategory &&
                    budgetAppliesToFinancialView(b, currentViewKey, monthStartDay, budgetView),
            );
            if (matchingBudgets.length > 0) {
                try {
                    for (const b of matchingBudgets) {
                        const ok = await updateBudget({ ...b, limit: amount });
                        if (!ok) {
                            alert('Failed to update budget limit. Request was not finalized.');
                            return;
                        }
                    }
                } catch (err) {
                    console.error('Finalize IncreaseLimit updateBudget failed:', err);
                    alert('Failed to update budget limit. Request was not finalized.');
                    return;
                }
            } else if (targetCategory && auth?.user?.id) {
                try {
                    const ok = await addBudget(
                        {
                            category: targetCategory,
                            limit: amount,
                            month: currentMonth,
                            year: currentYear,
                            period: 'monthly',
                            tier: 'Optional',
                        },
                        { confirmed: true },
                    );
                    if (!ok) {
                        alert('Failed to create budget for this request. Request was not finalized.');
                        return;
                    }
                } catch (err) {
                    console.error('Finalize IncreaseLimit addBudget failed:', err);
                    alert('Failed to create budget for this request. Request was not finalized.');
                    return;
                }
            }
        }

        if (!finalizedByAtomicAdvance) {
            const { error: requestUpdateError } = await supabase
                .from('budget_requests')
                .update({ status: 'Finalized', amount })
                .eq('id', request.id);
            if (requestUpdateError) {
                alert(`Failed to finalize request: ${requestUpdateError.message}`);
                return;
            }
        }

        setBudgetRequests(prev => prev.map((r) => r.id === request.id ? { ...r, status: 'Finalized', amount } : r));
        
        // Refresh data context to show newly created budgets
        // Note: DataContext automatically refreshes when dataResetKey changes
    };

    const rejectBudgetRequest = async (requestId: string) => {
        if (!supabase) return;
        if (!window.confirm('Reject this budget request?')) return;
        const { error } = await supabase
            .from('budget_requests')
            .update({ status: 'Rejected' })
            .eq('id', requestId);
        if (error) {
            alert(`Failed to reject request: ${error.message}`);
            return;
        }
        setBudgetRequests(prev => prev.map((r) => r.id === requestId ? { ...r, status: 'Rejected' } : r));
    };


    const sortedFilteredRequests = useMemo(() => {
        const normalizedQuery = requestSearch.trim().toLowerCase();
        const filtered = budgetRequests.filter((r) => {
            const matchesStatus = requestStatusFilter === 'All' || r.status === requestStatusFilter;
            if (!matchesStatus) return false;
            
            // Month filter (calendar month — matches HTML type=month picker)
            if (requestMonthFilter) {
                const monthRange = calendarMonthRangeFromIsoKey(requestMonthFilter);
                const requestDate = String(r.created_at || '').slice(0, 10);
                if (!requestDate || !monthRange || !dateInRange(requestDate, monthRange.start, monthRange.end)) return false;
            }
            
            if (!normalizedQuery) return true;
            const combinedText = `${displayRequestType(r)} ${resolveRequestCategory(r)} ${r.note || ''} ${r.request_note || ''}`.toLowerCase();
            return combinedText.includes(normalizedQuery);
        });

        const sorted = [...filtered].sort((a, b) => {
            if (requestSort === 'Oldest') return new Date(a.created_at || 0).getTime() - new Date(b.created_at || 0).getTime();
            if (requestSort === 'AmountHigh') return Number(b.amount || 0) - Number(a.amount || 0);
            if (requestSort === 'AmountLow') return Number(a.amount || 0) - Number(b.amount || 0);
            return new Date(b.created_at || 0).getTime() - new Date(a.created_at || 0).getTime();
        });

        return sorted;
    }, [budgetRequests, requestSearch, requestSort, requestStatusFilter, requestMonthFilter, governanceCategories, monthStartDay]);

    const pendingRequests = useMemo(() => sortedFilteredRequests.filter((r) => r.status === 'Pending'), [sortedFilteredRequests]);
    const allRespondedRequests = useMemo(() => budgetRequests.filter((r) => r.status !== 'Pending').sort((a, b) => new Date(b.created_at || 0).getTime() - new Date(a.created_at || 0).getTime()), [budgetRequests]);
    const visibleHistoryRequests = useMemo(() => allRespondedRequests.slice(0, historyItemsToShow), [allRespondedRequests, historyItemsToShow]);
    const hasMoreHistory = historyItemsToShow < allRespondedRequests.length;

    if(!projectBudgetPeriodTransactions(data?.transactions??[],data).complete)return <PageLayout title="Budgets" description="Budget totals held until the advance-payment register is verified. Original bank movements are unaffected."><BudgetPeriodRegister reportOnly/><FiscalPeriodClosing/></PageLayout>;
    if(activeSalaryPolicy)return <PageLayout title="Active financial-year budget" description="The approved salary-cycle policy governs this period; legacy calendar-key budget controls are held."><SalaryBudgetPlanReview/><EducationReimbursementReview/><FiscalPeriodClosing/><BudgetPeriodRegister reportOnly/><AnnualBudgetAttribution/></PageLayout>;
    if(hasRetirementMixedAccounting(data)&&!projectRetirementMixedBudget(data?.transactions??[],data).complete)return <div className="page-container space-y-4"><header className="rounded-xl border border-blue-200 bg-gradient-to-br from-blue-50 via-white to-slate-50 p-4 sm:p-6 text-slate-900"><p className="text-xs font-semibold tracking-widest uppercase text-blue-700">Finova · Plan your budget</p><h1 className="text-2xl font-bold">Budgets</h1></header><p role="alert" className="rounded-xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-950">Mixed retirement provider expense allocation unavailable. Affected budget totals are held, not zero or full principal.</p><SalaryBudgetPlanReview/><EducationReimbursementReview/><FiscalPeriodClosing/><BudgetPeriodRegister reportOnly/><AnnualBudgetAttribution/><SmartBudgetAllocation allowActual={false}/></div>;
    if(data?.crossScopeRefundAuthorityHold?.held)return <div className="page-container space-y-4"><header className="rounded-xl border border-blue-200 bg-gradient-to-br from-blue-50 via-white to-slate-50 p-4 sm:p-6 text-slate-900"><p className="text-xs font-semibold tracking-widest uppercase text-blue-700">Finova · Plan your budget</p><h1 className="text-2xl font-bold">Budgets</h1></header><p role="alert" className="rounded-xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-950">{data.crossScopeRefundAuthorityHold.unavailable?'Shared or settled FX authority read unavailable; combined budget cannot be certified.':'Shared or settled FX allocation is still under review or scoped only, so affected category and combined budget totals are held, not zero.'} Other account and transaction source records are unaffected.</p><CrossScopeRefundAuthorityPanel/><SalaryBudgetPlanReview/><EducationReimbursementReview/><FiscalPeriodClosing/><BudgetPeriodRegister reportOnly/><AnnualBudgetAttribution/><SmartBudgetAllocation allowActual={false}/></div>;
    if(hasOriginalRefundAccounting(data)&&!projectOriginalRefundBudgets(data?.transactions??[],data).complete)return <div className="page-container space-y-4"><header className="rounded-xl border border-blue-200 bg-gradient-to-br from-blue-50 via-white to-slate-50 p-4 sm:p-6 text-slate-900"><p className="text-xs font-semibold tracking-widest uppercase text-blue-700">Finova · Plan your budget</p><h1 className="text-2xl font-bold">Budgets</h1></header><p role="alert" className="rounded-xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-950">Original purchase refund source or allocation is incomplete. Affected budget totals are unavailable, not zero.</p><OriginalRefundRegister initialOpen/><SalaryBudgetPlanReview/><EducationReimbursementReview/><FiscalPeriodClosing/><BudgetPeriodRegister reportOnly/><AnnualBudgetAttribution/><SmartBudgetAllocation allowActual={false}/></div>;
    return (
        <PageLayout
            title={`Budgets (${budgetView})`}
            description="Monthly envelopes roll up to an annual cap—overspend earlier in the year reduces what’s left for later months. Yearly budgets use one total for the whole year (compared to year-to-date spend in Monthly view)."
            action={
                <div className="w-full flex flex-col sm:flex-row sm:flex-wrap sm:items-center sm:justify-end gap-2 sm:gap-3">
                    <div className="inline-flex items-center p-1 rounded-lg border border-slate-200 bg-white">
                        <button type="button" onClick={() => setBudgetSubPage('overview')} className={`px-3 py-1.5 text-xs rounded-md ${budgetSubPage === 'overview' ? 'bg-primary text-white' : 'text-slate-600'}`}>Budget Overview</button>
                        <button type="button" onClick={() => setBudgetSubPage('household')} className={`px-3 py-1.5 text-xs rounded-md ${budgetSubPage === 'household' ? 'bg-primary text-white' : 'text-slate-600'}`}>Household Engine</button>
                    </div>
                    <div className="flex flex-wrap items-center gap-2">
                        <span className="text-sm text-slate-500">View:</span>
                        <select value={budgetView} onChange={(e) => setBudgetView(e.target.value as 'Monthly' | 'Weekly' | 'Daily' | 'Yearly')} className="select-base w-auto min-w-[120px]">
                            <option value="Monthly">Monthly</option>
                            <option value="Weekly">Weekly</option>
                            <option value="Daily">Daily</option>
                            <option value="Yearly">Yearly</option>
                        </select>
                    </div>
                    <div className="flex flex-wrap items-center gap-2">
                        <button type="button" onClick={() => changeMonth(-1)} className="p-2 rounded-full hover:bg-slate-200" aria-label={budgetView==='Yearly'?'Previous financial year':'Previous month'}><ChevronLeftIcon className="h-5 w-5"/></button>
                        <span className="font-semibold text-sm sm:text-base min-w-[140px] text-center">{budgetView==='Yearly'?`FY ${fiscalYearForFinancialKey(currentViewKey,monthStartDay)}`:<><span className="block">FY {fiscalYearForFinancialKey(currentViewKey,monthStartDay)}</span><span className="block text-xs text-slate-600">{financialMonthLabel(currentViewKey,monthStartDay)}</span></>}</span>
                        <button type="button" onClick={() => changeMonth(1)} className="p-2 rounded-full hover:bg-slate-200" aria-label={budgetView==='Yearly'?'Next financial year':'Next month'}><ChevronRightIcon className="h-5 w-5"/></button>
                    </div>
                    <PageActionsDropdown
                        ariaLabel="Budget actions"
                        actions={[
                            { value: 'suggest-adjustments', label: 'Suggest budget adjustments', disabled: !canManageBudgets, onClick: handleSuggestBudgetAdjustments },
                            { value: 'smart-fill', label: 'Smart-fill from history', disabled: !canManageBudgets, onClick: handleSmartFillBudgets },
                            { value: 'copy-month', label: 'Copy last month', disabled: !canManageBudgets, onClick: handleCopyBudgets },
                            { value: 'add-budget', label: 'Add budget', disabled: !canManageBudgets, onClick: () => handleOpenModal() },
                        ]}
                    />
                </div>
            }
        >
            <p className="text-xs text-slate-600">Approved SAR budget decisions hold foreign-currency or missing-currency movements until an exact issuer settlement is available. Reference-value drilldowns and forecasts are provisional, not separate financial postings. Native recorded evidence is available from Period Financial Report.</p>
            <RefundAttributionSummary/>
            <SalaryBudgetPlanReview/><EducationReimbursementReview/><FiscalPeriodClosing/><BudgetPeriodRegister reportOnly/><AnnualBudgetAttribution onProjection={onAnnualProjection}/>
            <SmartBudgetAllocation/>
            {isAdmin&&auth?.user?.id&&<BudgetReallocationPanel key={auth.user.id} ownerId={auth.user.id} onApplied={()=>refreshData()} onScope={setVerifiedBudgetScope} revision={String(budgetSpendFingerprint)+":"+dataResetKey+JSON.stringify((data?.budgets??[]).map(b=>[b.id,b.limit,b.month,b.year,b.period,b.goalId,b.tier,b.destinationAccountId]))}/>}
            {budgetView==='Monthly'&&<section className='rounded-xl border bg-white p-4' aria-label='Planned installments not actual expenses'><h2 className='font-semibold'>Upcoming / unpaid installments · planned only</h2><p className='text-xs text-slate-600'>Unpaid obligations are not recorded spending. Currency and assigned category are shown separately.</p>{!installmentProjectionAvailable?<p>Schedule unavailable.</p>:installmentBudgetRows.filter(r=>transactionDateInSpendWindow(r.dueDate,budgetSpendWindows.rangeStart,budgetSpendWindows.rangeEnd)).map((r,i)=><p key={i}>{r.dueDate.slice(0,10)} · {r.budgetCategory} · {(/^[0-9]+$/.test(r.amountMinor)?(BigInt(r.amountMinor)/100n).toLocaleString("en-US")+"."+String(BigInt(r.amountMinor)%100n).padStart(2,"0"):"Unavailable")} {r.currency}</p>)}</section>}
            <div className={budgetSubPage === 'household' ? 'hidden' : 'space-y-6'}>
            <BudgetSharedRpcBanner
                visible={sharedBudgetRpcUnavailable}
                syncing={sharedTotalsSyncing}
                onRetry={retrySharedBudgetRpc}
            />
            <SpendingCommandCenter
                model={spendingExecModel}
                ready={spendingExecReady}
                sourceCoverageHeld={budgetInsights.annualEvidenceMissing}
                compact
                setActivePage={setActivePage}
                triggerPageAction={triggerPageAction}
            />
            <BudgetMonthOpenBanner
                hints={monthOpenHints}
                monthKey={currentViewKey}
                onCopyLastMonth={canManageBudgets ? handleCopyBudgets : undefined}
                onReviewDrift={() => {
                    const el = document.getElementById('budget-category-cards');
                    el?.scrollIntoView({ behavior: 'smooth', block: 'start' });
                }}
            />
            <EnhancementInsightStrip
                budgetDrift={financialEnhancementInsights.budgetDrift}
                lifestyleHits={financialEnhancementInsights.lifestyleHits}
                goalConflicts={financialEnhancementInsights.goalConflicts.slice(0, 1)}
                onBudgetDriftCategoryClick={scrollToBudgetCategory}
                compact
            />
            <div id="budget-requests-center">
            <SectionCard title="Budget requests" collapsible collapsibleSummary="Search & filters" defaultExpanded>
                <div className="flex flex-wrap gap-3 items-center">
                    <input
                        value={requestSearch}
                        onChange={(e) => setRequestSearch(e.target.value)}
                        placeholder="Search requests by type, category, or note..."
                        className="flex-1 min-w-[220px] p-2 border rounded"
                    />
                    <select value={requestStatusFilter} onChange={(e) => setRequestStatusFilter(e.target.value as any)} className="p-2 border rounded">
                        <option value="All">All statuses</option>
                        <option value="Pending">Pending</option>
                        <option value="Finalized">Finalized</option>
                        <option value="Rejected">Rejected</option>
                    </select>
                    <input
                        type="month"
                        value={requestMonthFilter}
                        onChange={(e) => setRequestMonthFilter(e.target.value)}
                        placeholder="Filter by month"
                        className="p-2 border rounded text-sm"
                    />
                    {requestMonthFilter && (
                        <button
                            type="button"
                            onClick={() => setRequestMonthFilter('')}
                            className="text-xs px-2 py-1 bg-slate-100 hover:bg-slate-200 rounded text-slate-600"
                        >
                            Clear month
                        </button>
                    )}
                    <select value={requestSort} onChange={(e) => setRequestSort(e.target.value as any)} className="p-2 border rounded">
                        <option value="Newest">Newest first</option>
                        <option value="Oldest">Oldest first</option>
                        <option value="AmountHigh">Highest amount</option>
                        <option value="AmountLow">Lowest amount</option>
                    </select>
                </div>
                <div className="mt-3 grid grid-cols-2 md:grid-cols-4 gap-2 text-xs min-w-0">
                    <div className="rounded border p-2 bg-amber-50 min-w-0 overflow-hidden"><span className="metric-label">Pending:</span> <span className="metric-value font-semibold">{budgetRequests.filter((r) => r.status === 'Pending').length}</span></div>
                    <div className="rounded border p-2 bg-green-50 min-w-0 overflow-hidden"><span className="metric-label">Finalized:</span> <span className="metric-value font-semibold">{budgetRequests.filter((r) => r.status === 'Finalized').length}</span></div>
                    <div className="rounded border p-2 bg-rose-50 min-w-0 overflow-hidden"><span className="metric-label">Rejected:</span> <span className="metric-value font-semibold">{budgetRequests.filter((r) => r.status === 'Rejected').length}</span></div>
                    <div className="rounded border p-2 bg-slate-50 min-w-0 overflow-hidden"><span className="metric-label">Shown:</span> <span className="metric-value font-semibold">{sortedFilteredRequests.length}</span></div>
                </div>
            </SectionCard>
            </div>

            {budgetValidationWarnings.length > 0 && (
                <SectionCard title="Budget validation checks" collapsible collapsibleSummary="Data quality checks" defaultExpanded>
                    <ul className="space-y-1 text-sm text-amber-800">
                        {budgetValidationWarnings.slice(0, 6).map((w, i) => (
                            <li key={`bw-${i}`}>- {w}</li>
                        ))}
                    </ul>
                </SectionCard>
            )}

            <MixedRetirementBudgetSummary/>
            <SectionCard title="Budget Intelligence" collapsible collapsibleSummary="Portfolio, spend, attention" defaultExpanded>
                <p className="text-xs text-slate-500 mb-2">
                    <BudgetSharedRpcStatusLine
                        rpcUnavailable={sharedBudgetRpcUnavailable}
                        syncing={sharedTotalsSyncing}
                        sharedCardCount={sharedBudgetCards.length}
                        hasUser={Boolean(auth?.user?.id)}
                    />
                </p>
                {auth?.user?.id && !portfolioInsightsReady ? (
                    <div className="grid grid-cols-1 md:grid-cols-4 gap-3 text-sm min-w-0" aria-busy="true">
                        {Array.from({ length: 4 }).map((_, i) => (
                            <div key={`insight-sk-${i}`} className="rounded-lg border border-slate-200 bg-slate-100/60 p-3 min-h-[4.5rem] animate-pulse" />
                        ))}
                    </div>
                ) : (
                <div className="grid grid-cols-1 md:grid-cols-4 gap-3 text-sm min-w-0">
                    <div className="rounded-lg border bg-slate-50 p-3 min-w-0 overflow-hidden flex flex-col">
                        <p className="metric-label text-gray-500 w-full">Portfolio Budget</p>
                        <p className="metric-value text-lg font-semibold w-full">{budgetInsights.annualEvidenceMissing?'Not verified':formatCurrencyString(budgetInsights.totalLimit, { digits: 0 })}</p>
                    </div>
                    <div className="rounded-lg border bg-indigo-50 p-3 min-w-0 overflow-hidden flex flex-col">
                        <p className="metric-label text-gray-500 w-full">{budgetInsights.annualEvidenceMissing?"Recorded spend (provisional)":"Actual recorded spend"}</p>
                        <p className="metric-value text-lg font-semibold w-full">{loading||isBackgroundSyncing?'Unavailable':formatCurrencyString(budgetInsights.totalSpent, { digits: 2 })}</p>
                    </div>
                    <div className="rounded-lg border bg-amber-50 p-3 min-w-0 overflow-hidden flex flex-col">
                        <p className="metric-label text-gray-500 w-full">Needs Attention</p>
                        <p className="metric-value text-lg font-semibold w-full">{budgetInsights.watchCount + budgetInsights.criticalCount}</p>
                    </div>
                    <div className="rounded-lg border bg-emerald-50 p-3 min-w-0 overflow-hidden flex flex-col">
                        <p className="metric-label text-gray-500 w-full">Healthy Budgets</p>
                        <p className="metric-value text-lg font-semibold w-full">{budgetInsights.healthyCount}</p>
                    </div>
                </div>
                )}
                {portfolioInsightsReady && budgetInsights.topChange && (
                    <p className="mt-3 text-xs text-gray-600">
                        Largest movement: <span className="font-semibold">{budgetInsights.topChange.category}</span> ({budgetInsights.topChange.trendDirection === 'up' ? '+' : ''}{formatCurrencyString(budgetInsights.topChange.trendDelta ?? 0, { digits: 0 })} vs previous period).
                    </p>
                )}
            </SectionCard>

            <BudgetRecurringBillsPanel
                bills={recurringBillsWithBenchmarks}
                isOpen={recurringBillsOpen}
                onOpen={() => setRecurringBillsOpen(true)}
                formatCurrencyString={formatCurrencyString}
            />

            {cashForecastHeld ? <SectionCard title="Cashflow signals (household & budget engines)" collapsible collapsibleSummary="Source review required"><p role="status" className="text-sm text-amber-900">Cashflow stress decisions are unavailable until verified cash and budget source coverage is complete. Recorded expenses are not spendable cash.</p></SectionCard> : householdConstraints?.cashflowStressSignals && householdConstraints.cashflowStressSignals.length > 0 && (
                <SectionCard title="Cashflow signals (household & budget engines)" collapsible collapsibleSummary="Stress alerts">
                    <ul className="space-y-1 text-sm text-amber-900">
                        {householdConstraints.cashflowStressSignals.slice(0, 3).map((s, i) => (
                            <li key={i}>{s.message}{s.recommendedAction ? ` — ${s.recommendedAction}` : ''}</li>
                        ))}
                    </ul>
                </SectionCard>
            )}

            <AIAdvisor
                pageContext="cashflow"
                contextData={{ transactions: getOriginalPurchaseBudgetTransactions(data), budgets: data?.budgets ?? [] }}
                title="Budget AI Advisor"
                subtitle="Budget drift, category pressure, and optimization insights."
                buttonLabel="Get AI Budget Insights"
            />

            {!isAdmin && (() => {
                const selectedCategoryName = (() => {
                    if ((requestType !== 'IncreaseLimit' && requestType !== 'AdvanceFromNextMonth') || !requestCategoryId) return '';
                    const fromOptions = availableIncreaseCategories.find((opt) => opt.value === requestCategoryId);
                    if (fromOptions) return fromOptions.category;
                    return requestCategoryId.startsWith('OWN::') ? requestCategoryId.replace('OWN::', '') : '';
                })();
                const currentBudgetRow = (requestType === 'IncreaseLimit' || requestType === 'AdvanceFromNextMonth') && selectedCategoryName ? budgetData.find(b => b.category === selectedCategoryName) : null;
                const currentLimit = currentBudgetRow?.monthlyLimit ?? 0;
                const currentSpent = currentBudgetRow?.spent ?? 0;
                const nextMonthCtx = nextFinancialMonthKey(
                    { year: currentYear, month: currentMonth },
                    monthStartDay,
                );
                return (
                    <div id="budget-request-form" className="bg-gradient-to-br from-white via-primary/5 to-indigo-50 rounded-lg shadow p-5 border border-primary/20">
                        <h2 className="text-lg font-semibold mb-3 flex items-center">Request Budget Change <InfoHint text="Submit requests that always require admin approval: new category, increase limit, or pull budget from next month." /></h2>
                        <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
                            <div>
                                <label className="block text-sm font-medium text-gray-700 mb-1">Request type</label>
                                <select value={requestType} onChange={(e) => setRequestType(e.target.value as any)} className="w-full p-2 border rounded">
                                    <option value="NewCategory">New Category</option>
                                    <option value="IncreaseLimit">Increase Limit</option>
                                    <option value="AdvanceFromNextMonth" disabled>Advance from next month (held)</option>
                                </select>
                            </div>
                            {requestType === 'NewCategory' ? (
                                <div>
                                    <label className="block text-sm font-medium text-gray-700 mb-1">Category name</label>
                                    <input value={newCategoryName} onChange={(e) => setNewCategoryName(e.target.value)} placeholder="e.g. Travel, Education" className="w-full p-2 border rounded" />
                                </div>
                            ) : (
                                <div>
                                    <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">{requestType === 'AdvanceFromNextMonth' ? 'Category to advance' : 'Category to increase'} <InfoHint text={selectedCategoryName ? getCategoryHint(selectedCategoryName) : requestType === 'AdvanceFromNextMonth' ? 'Choose which category should borrow limit from next month (requires admin approval).' : 'Choose which budget category you want to request a higher limit for.'} /></label>
                                    <select value={requestCategoryId} onChange={(e) => setRequestCategoryId(e.target.value)} className="w-full p-2 border rounded">
                                        <option value="">Select category</option>
                                        {availableIncreaseCategories.map((opt) => (
                                            <option key={opt.value} value={opt.value}>{opt.label}</option>
                                        ))}
                                    </select>
                                    {currentBudgetRow && (
                                        <p className="mt-1 text-xs text-gray-600">Current limit: {formatCurrencyString(currentLimit, { digits: 0 })} · Spent this period: {formatCurrencyString(currentSpent, { digits: 0 })}</p>
                                    )}
                                    {requestType === 'AdvanceFromNextMonth' && (
                                        <p className="mt-1 text-xs text-indigo-700">If approved, {formatCurrencyString(Number(requestAmount || 0) || 0, { digits: 0 })} moves from {MONTHS[nextMonthCtx.month - 1]} {nextMonthCtx.year} to {MONTHS[currentMonth - 1]} {currentYear} for this category.</p>
                                    )}
                                </div>
                            )}
                            <div>
                                <label className="block text-sm font-medium text-gray-700 mb-1">Proposed amount ({requestAmountPeriod})</label>
                                <div className="flex gap-2">
                                    <input type="number" min="0" step="1" value={requestAmount} onChange={(e) => setRequestAmount(e.target.value)} placeholder="Amount" className="flex-1 p-2 border rounded" />
                                    <select value={requestAmountPeriod} onChange={(e) => setRequestAmountPeriod(e.target.value as 'Monthly' | 'Weekly' | 'Daily' | 'Yearly')} className="p-2 border rounded w-28">
                                        <option value="Monthly">Monthly</option>
                                        <option value="Weekly">Weekly</option>
                                        <option value="Daily">Daily</option>
                                        <option value="Yearly">Yearly</option>
                                    </select>
                                </div>
                                {requestType === 'IncreaseLimit' && currentSpent > 0 && (
                                    <button type="button" onClick={() => setRequestAmount(String(Math.ceil(currentSpent)))} className="mt-1 text-xs text-primary hover:underline">Suggest: use current spend ({formatCurrencyString(currentSpent, { digits: 0 })})</button>
                                )}
                            </div>
                            <div className="md:col-span-2">
                                <label className="block text-sm font-medium text-gray-700 mb-1">Reason / note (optional)</label>
                                <input value={requestNote} onChange={(e) => setRequestNote(e.target.value)} placeholder="e.g. Higher travel expected next quarter" className="w-full p-2 border rounded" />
                            </div>
                            <div className="md:col-span-2">
                                <button onClick={submitBudgetRequest} className="px-4 py-2 bg-primary text-white rounded-lg hover:bg-secondary">Submit request</button>
                            </div>
                        </div>
                        <p className="mt-3 text-xs text-gray-500">Amounts are normalized to a monthly limit for approval. Duplicate pending requests for the same category are blocked. Future-period advances remain held; use verified same-period reallocation where eligible and explicitly confirm the exact change.</p>
                    </div>
                );
            })()}

            {!isAdmin && pendingRequests.length > 0 && (
                <div id="budget-my-pending-requests" className="bg-gradient-to-br from-white via-blue-50 to-sky-50 rounded-lg shadow p-5 border border-blue-200">
                    <h2 className="text-lg font-semibold mb-3">My Pending Budget Requests</h2>
                    <div className="space-y-2">
                        {pendingRequests.map((r) => (
                            <div key={r.id} className="p-3 border rounded flex items-center justify-between">
                                <div>
                                    <p className="font-medium">{displayRequestType(r)} • {resolveRequestCategory(r)}</p>
                                    <p className="text-xs text-gray-500">Proposed (monthly equivalent): {formatCurrencyString(Number(r.amount || 0), { digits: 0 })}</p>
                                    {(r.note || r.request_note) && <p className="text-xs text-gray-600 mt-1">Note: {r.note || r.request_note}</p>}
                                    <p className="text-[11px] text-gray-400 mt-1">{r.created_at ? new Date(r.created_at).toLocaleString() : 'No timestamp'}</p>
                                </div>
                                <span className={`text-xs px-2 py-1 rounded ${requestStatusClasses[r.status] || 'bg-slate-100 text-slate-800'}`}>{r.status}</span>
                            </div>
                        ))}
                    </div>
                </div>
            )}


            {isAdmin && pendingRequests.length > 0 && (
                <div className="bg-gradient-to-br from-white via-amber-50 to-orange-50 rounded-lg shadow p-5 border border-amber-200">
                    <h2 className="text-lg font-semibold mb-3 flex items-center">Budget Request Review <InfoHint text="Finalize directly or adjust amount before finalizing. Rejections remain in history timeline." /></h2>
                    <div className="space-y-3">
                        {pendingRequests.map((r) => (
                            <div key={r.id} className="p-3 border rounded flex items-center justify-between gap-2">
                                <div>
                                    <p className="font-medium">{displayRequestType(r)} • {resolveRequestCategory(r)}</p>
                                    <p className="text-xs text-gray-500">
                                        {(() => {
                                            const meta = parseRequestedAmountMeta(r);
                                            if (meta.rawAmount && meta.rawPeriod) {
                                                return <>Requested: {formatCurrencyString(meta.rawAmount, { digits: 0 })} ({meta.rawPeriod}) · Monthly equivalent: {formatCurrencyString(Number(r.amount || 0), { digits: 0 })}</>;
                                            }
                                            return <>Requested (monthly equivalent): {formatCurrencyString(Number(r.amount || 0), { digits: 0 })}</>;
                                        })()}
                                    </p>
                                    {(r.note || r.request_note) && <p className="text-xs text-gray-600 mt-1">Note: {r.note || r.request_note}</p>}
                                    <p className="text-[11px] text-gray-400 mt-1">{r.created_at ? new Date(r.created_at).toLocaleString() : 'No timestamp'}</p>
                                </div>
                                <div className="flex items-center gap-2">
                                    <button onClick={() => finalizeBudgetRequest(r)} className="px-3 py-1 text-xs rounded bg-green-600 text-white">Finalize</button>
                                    <button onClick={() => {
                                        const requestedMeta = parseRequestedAmountMeta(r);
                                        const suggestedAmount = requestedMeta.rawAmount && requestedMeta.rawPeriod
                                            ? normalizeToMonthly(requestedMeta.rawAmount, requestedMeta.rawPeriod)
                                            : Number(r.amount || 0);
                                        const nextAmount = window.prompt('Approve with custom monthly limit (monthly equivalent):', String(suggestedAmount || ''));
                                        if (nextAmount == null) return;
                                        const parsed = Number(nextAmount);
                                        if (!Number.isFinite(parsed) || parsed <= 0) {
                                            alert('Please enter a valid amount greater than 0.');
                                            return;
                                        }
                                        finalizeBudgetRequest(r, parsed);
                                    }} className="px-3 py-1 text-xs rounded bg-emerald-700 text-white">Adjust & Finalize</button>
                                    <button onClick={() => rejectBudgetRequest(r.id)} className="px-3 py-1 text-xs rounded bg-red-600 text-white">Reject</button>
                                </div>
                            </div>
                        ))}
                    </div>
                </div>
            )}

            {isAdmin && (pendingRequests.length > 0 || allRespondedRequests.length > 0) && (
                <div className="bg-gradient-to-br from-white via-violet-50 to-purple-50 rounded-lg shadow p-5 border border-violet-200">
                    <div className="flex flex-wrap items-center justify-between gap-3 mb-3">
                        <h2 className="text-lg font-semibold">Budget Request Review & History</h2>
                        <div className="flex items-center gap-2">
                            <select value={requestStatusFilter} onChange={(e) => setRequestStatusFilter(e.target.value as any)} className="p-2 border rounded text-sm">
                                <option value="All">All statuses</option>
                                <option value="Pending">Pending</option>
                                <option value="Finalized">Finalized</option>
                                <option value="Rejected">Rejected</option>
                            </select>
                        </div>
                    </div>
                    {pendingRequests.length > 0 && requestStatusFilter === 'All' && (
                        <div className="mb-4 space-y-3">
                            <h3 className="text-sm font-semibold text-amber-800">Pending Review</h3>
                            {pendingRequests.map((r) => (
                                <div key={r.id} className="p-3 border rounded flex items-center justify-between gap-2 bg-white">
                                    <div>
                                        <p className="font-medium">{displayRequestType(r)} • {resolveRequestCategory(r)}</p>
                                        <p className="text-xs text-gray-500">
                                            {(() => {
                                                const meta = parseRequestedAmountMeta(r);
                                                if (meta.rawAmount && meta.rawPeriod) {
                                                    return <>Requested: {formatCurrencyString(meta.rawAmount, { digits: 0 })} ({meta.rawPeriod}) · Monthly equivalent: {formatCurrencyString(Number(r.amount || 0), { digits: 0 })}</>;
                                                }
                                                return <>Requested (monthly equivalent): {formatCurrencyString(Number(r.amount || 0), { digits: 0 })}</>;
                                            })()}
                                        </p>
                                        {(r.note || r.request_note) && <p className="text-xs text-gray-600 mt-1">Note: {r.note || r.request_note}</p>}
                                        <p className="text-[11px] text-gray-400 mt-1">{r.created_at ? new Date(r.created_at).toLocaleString() : 'No timestamp'}</p>
                                    </div>
                                    <div className="flex items-center gap-2">
                                        <button onClick={() => finalizeBudgetRequest(r)} className="px-3 py-1 text-xs rounded bg-green-600 text-white">Finalize</button>
                                        <button onClick={() => {
                                            const requestedMeta = parseRequestedAmountMeta(r);
                                            const suggestedAmount = requestedMeta.rawAmount && requestedMeta.rawPeriod
                                                ? normalizeToMonthly(requestedMeta.rawAmount, requestedMeta.rawPeriod)
                                                : Number(r.amount || 0);
                                            const nextAmount = window.prompt('Approve with custom monthly limit (monthly equivalent):', String(suggestedAmount || ''));
                                            if (nextAmount == null) return;
                                            const parsed = Number(nextAmount);
                                            if (!Number.isFinite(parsed) || parsed <= 0) {
                                                alert('Please enter a valid amount greater than 0.');
                                                return;
                                            }
                                            finalizeBudgetRequest(r, parsed);
                                        }} className="px-3 py-1 text-xs rounded bg-emerald-700 text-white">Adjust & Finalize</button>
                                        <button onClick={() => rejectBudgetRequest(r.id)} className="px-3 py-1 text-xs rounded bg-red-600 text-white">Reject</button>
                                    </div>
                                </div>
                            ))}
                        </div>
                    )}
                    {allRespondedRequests.length > 0 && (requestStatusFilter === 'All' || requestStatusFilter === 'Finalized' || requestStatusFilter === 'Rejected') && (
                        <div>
                            <div className="flex items-center justify-between mb-2">
                                <h3 className="text-sm font-semibold text-violet-800">Request History</h3>
                                <button type="button" onClick={() => setHistoryCollapsed(!historyCollapsed)} className="text-xs text-violet-600 hover:text-violet-800">
                                    {historyCollapsed ? 'Expand' : 'Collapse'}
                                </button>
                            </div>
                            {!historyCollapsed && (
                                <>
                                    <div className="overflow-x-auto max-h-[400px] overflow-y-auto">
                                        <table className="w-full text-sm border-collapse">
                                            <thead className="sticky top-0 bg-violet-50/95 z-10">
                                                <tr className="border-b border-violet-200">
                                                    <th className="text-left py-2 px-2 font-medium text-gray-700">Date</th>
                                                    <th className="text-left py-2 px-2 font-medium text-gray-700">Type</th>
                                                    <th className="text-left py-2 px-2 font-medium text-gray-700">Category</th>
                                                    <th className="text-right py-2 px-2 font-medium text-gray-700">Amount</th>
                                                    <th className="text-left py-2 px-2 font-medium text-gray-700">Status</th>
                                                    <th className="text-left py-2 px-2 font-medium text-gray-700">Note</th>
                                                </tr>
                                            </thead>
                                            <tbody>
                                                {visibleHistoryRequests.filter((r) => requestStatusFilter === 'All' || r.status === requestStatusFilter).map((r) => (
                                                    <tr key={`history-${r.id}`} className="border-b border-violet-100 hover:bg-white/60">
                                                        <td className="py-2 px-2 text-gray-600 whitespace-nowrap">{r.created_at ? new Date(r.created_at).toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' }) : '—'}</td>
                                                        <td className="py-2 px-2">{displayRequestType(r)}</td>
                                                        <td className="py-2 px-2">{resolveRequestCategory(r)}</td>
                                                        <td className="py-2 px-2 text-right font-medium">{formatCurrencyString(Number(r.amount || 0), { digits: 0 })}</td>
                                                        <td className="py-2 px-2"><span className={`text-xs px-2 py-0.5 rounded ${requestStatusClasses[r.status] || 'bg-slate-100 text-slate-800'}`}>{r.status}</span></td>
                                                        <td className="py-2 px-2 text-gray-600 max-w-[260px] align-top" title={r.note || r.request_note || ''}>
                                                            <span className="clamp-2-lines break-words">{r.note || r.request_note || '—'}</span>
                                                        </td>
                                                    </tr>
                                                ))}
                                            </tbody>
                                        </table>
                                    </div>
                                    <div className="mt-3 flex flex-wrap items-center gap-2">
                                        {hasMoreHistory && (
                                            <button onClick={() => setHistoryItemsToShow((prev) => prev + HISTORY_PAGE_SIZE)} className="px-3 py-1.5 text-xs rounded bg-violet-600 text-white hover:bg-violet-700">Load {Math.min(HISTORY_PAGE_SIZE, allRespondedRequests.length - historyItemsToShow)} more</button>
                                        )}
                                        {!hasMoreHistory && allRespondedRequests.length > HISTORY_PAGE_SIZE && (
                                            <button onClick={() => setHistoryItemsToShow(HISTORY_PAGE_SIZE)} className="px-3 py-1.5 text-xs rounded border border-violet-300 text-violet-700 hover:bg-violet-50">Show less</button>
                                        )}
                                    </div>
                                </>
                            )}
                        </div>
                    )}
                </div>
            )}

            {budgetView === 'Yearly' && (
                <div className="text-sm text-blue-700 bg-blue-50 border border-blue-100 rounded p-3">
                    Yearly view aggregates financial-year budgets and spending for FY {fiscalYearForFinancialKey(currentViewKey,monthStartDay)}.
                </div>
            )}

            </div>

            <div className={budgetSubPage === 'household' ? '' : 'hidden'}>
            <div className="rounded-2xl border border-cyan-100 bg-gradient-to-r from-cyan-50/90 to-white px-4 py-3 shadow-sm mb-6 space-y-3">
                <div className="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-2 text-sm text-slate-700">
                <div className="flex flex-wrap items-center gap-x-3 gap-y-1">
                    <span className="inline-flex items-center rounded-full bg-cyan-100 px-2.5 py-0.5 text-xs font-bold uppercase tracking-wide text-cyan-950">Household engine · SAR</span>
                    <span>
                        Income, expenses, and liquid cash in this engine are computed in <strong>SAR</strong> (USD accounts and mixed history use your FX settings).
                        {displayCurrency === 'USD' && (
                            <span className="text-slate-600"> Display currency is USD — numbers convert for viewing only.</span>
                        )}
                    </span>
                </div>
                <div className="text-xs sm:text-sm tabular-nums text-slate-600 text-right">
                    <span className="font-semibold text-slate-800">1 USD = {sarPerUsd.toFixed(2)} SAR</span>
                    {displayCurrency === 'USD' && (
                        <span className="block text-[11px] text-slate-500 mt-0.5">Example: SAR 10,000 ≈ {formatSecondaryEquivalent(10000)}</span>
                    )}
                </div>
                </div>
                <div className="w-full pt-2 border-t border-cyan-200/70 flex flex-wrap items-center gap-x-4 gap-y-2 text-xs text-slate-600">
                    <span>
                        <span className="text-slate-500">Planning year:</span>{' '}
                        <span className="font-semibold text-slate-800 tabular-nums">{currentYear}</span>
                    </span>
                    <span className="hidden sm:inline text-slate-400" aria-hidden>
                        ·
                    </span>
                    <span className="text-slate-600">
                        Projections use the same approved-transaction cashflow rules and app FX as Budget Overview (SAR-first).
                    </span>
                    {auth?.user?.id && householdProfileCloudEnabled && !householdCloudProfileReady && (
                        <span className="inline-flex items-center gap-1.5 rounded-lg bg-cyan-100/90 px-2 py-1 font-semibold text-cyan-950 ring-1 ring-cyan-200/80">
                            <span className="h-2 w-2 animate-pulse rounded-full bg-cyan-600" aria-hidden />
                            Merging saved household profile…
                        </span>
                    )}
                    {auth?.user?.id && !governanceReady && (
                        <span className="inline-flex items-center gap-1.5 rounded-lg bg-amber-50 px-2 py-1 font-semibold text-amber-900 ring-1 ring-amber-200/80">
                            <span className="h-2 w-2 animate-pulse rounded-full bg-amber-500" aria-hidden />
                            Budget permissions still syncing — bulk admin tools may update in a moment
                        </span>
                    )}
                </div>
            </div>

            <div className="flex flex-wrap items-center gap-2 mb-4" role="status">
                <span className="text-xs text-slate-600">Household profile edits are drafts until saved.</span>
                <button type="button" disabled={!householdDraft.canSave} onClick={() => void householdDraft.save()} className="btn-primary">Save household profile</button>
                <span className="text-xs">{householdDraft.status === 'saving' ? 'Saving…' : householdDraft.message}</span>
            </div>
            {!householdCloudProfileReady ? (
                <HouseholdEngineSkeleton />
            ) : (
                <>
            {householdEngineValidationWarnings.length > 0 && (
                <div className="rounded-2xl border-l-4 border-l-amber-500 bg-amber-50/90 border border-amber-100 px-4 py-3 shadow-sm mb-6" role="status">
                    <p className="text-sm font-semibold text-amber-950">Before you rely on these projections</p>
                    <ul className="text-xs text-amber-950 mt-2 space-y-1 list-disc pl-4">
                        {householdEngineValidationWarnings.map((line, i) => (
                            <li key={`hh-val-${i}`}>{line}</li>
                        ))}
                    </ul>
                </div>
            )}

            <SectionCard
                title="Household autopilot"
                className="border-slate-200 bg-gradient-to-br from-white via-slate-50 to-cyan-50/40 shadow-sm mb-6"
                collapsible
                collapsibleSummary="Expand to load year projection (deferred until opened)"
                defaultExpanded={false}
                onExpandedChange={(open) => {
                    if (open) setHouseholdEngineRequested(true);
                }}
            >
                {(() => {
                    const engineLoaded = householdEngineLoaded;
                    const engineFailed = Boolean(householdEngineComputeError);
                    const engineIssues = criticalValidationCount;
                    const hasFxIssue = !Number.isFinite(sarPerUsd) || sarPerUsd <= 0;
                    const hasNoIncome = suggestedMonthlySalary <= 0 && !(typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0);
                    const ready = engineLoaded && !hasFxIssue && !hasNoIncome && engineIssues === 0;
                    const statusTone = engineFailed
                        ? 'bad'
                        : !engineLoaded
                        ? 'warn'
                        : ready
                          ? 'good'
                          : engineIssues > 0 || hasFxIssue
                            ? 'bad'
                            : 'warn';
                    const statusBg =
                        statusTone === 'good'
                            ? 'border-emerald-200 bg-emerald-50/60'
                            : statusTone === 'bad'
                                ? 'border-rose-200 bg-rose-50/60'
                                : 'border-amber-200 bg-amber-50/60';

                    return (
                        <div className="space-y-4">
                            <div className={`rounded-2xl border p-4 ${statusBg}`}>
                                <div className="flex flex-col lg:flex-row lg:items-start lg:justify-between gap-3">
                                    <div className="min-w-0">
                                        <div className="flex flex-wrap items-center gap-2">
                                            {ready ? (
                                                <span className="inline-flex items-center gap-1 rounded-full bg-emerald-100 px-2.5 py-0.5 text-xs font-bold text-emerald-800">
                                                    <CheckCircleIcon className="h-4 w-4" />
                                                    Ready
                                                </span>
                                            ) : engineFailed ? (
                                                <span className="inline-flex items-center gap-1 rounded-full bg-rose-100 px-2.5 py-0.5 text-xs font-bold text-rose-800">
                                                    <ExclamationTriangleIcon className="h-4 w-4" />
                                                    Projection failed
                                                </span>
                                            ) : !engineLoaded ? (
                                                <span className="inline-flex items-center gap-1 rounded-full bg-slate-100 px-2.5 py-0.5 text-xs font-bold text-slate-700">
                                                    Loading projection…
                                                </span>
                                            ) : (
                                                <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2.5 py-0.5 text-xs font-bold text-amber-900">
                                                    <ExclamationTriangleIcon className="h-4 w-4" />
                                                    Needs attention
                                                </span>
                                            )}
                                            <span className="text-sm font-semibold text-slate-900">
                                                Simple view of your year (income → spending → goals) in SAR
                                            </span>
                                            <InfoHint text="This panel is fully automated from Transactions, Accounts, Budgets, Goals, and your FX rate. You only adjust family size if it changed, and optionally override salary if your income is irregular." />
                                        </div>
                                        <p className="text-xs text-slate-700 mt-2 leading-relaxed">
                                            Profile is auto-suggested from income variance and risk settings. Auto-setup clears a manual salary override and resets monthly overrides so projections match your ledger.
                                        </p>
                                        {engineFailed && (
                                            <p className="text-xs text-rose-800 mt-2">
                                                Could not build the year projection. Check transactions, FX, and try expanding this panel again.
                                            </p>
                                        )}
                                    </div>

                                    <div className="flex flex-wrap items-center gap-2 shrink-0">
                                        <button
                                            type="button"
                                            onClick={async () => {
                                                const transactions = getOriginalPurchaseBudgetTransactions(engineData ?? data);
                                                const accounts = getPersonalAccounts(engineData ?? data);
                                                const { monthlyIncome } = accumulateHouseholdYearCashflowSar(
                                                    engineData ?? data ?? null,
                                                    transactions,
                                                    accounts,
                                                    fiscalYearForFinancialKey(currentViewKey,monthStartDay),
                                                    sarPerUsd,
                                                    monthStartDay,
                                                    true,
                                                );
                                                const setup = resolveHouseholdAutoSetup({
                                                    currentProfile: engineProfile,
                                                    riskProfileRaw: String((data as any)?.settings?.riskProfile || ''),
                                                    monthlyActualIncome: monthlyIncome,
                                                    suggestedMonthlySalary,
                                                    adults: householdAdults,
                                                    kids: householdKids,
                                                });
                                                setEngineProfile(setup.profile as HouseholdEngineProfile);
                                                setExpectedMonthlySalary(setup.expectedMonthlySalary);
                                                setHouseholdAdults(setup.adults);
                                                setHouseholdKids(setup.kids);
                                                if (setup.clearOverrides) setHouseholdOverrides([]);
                                                if (setup.bulkAddSalary !== '') setBulkAddSalary(setup.bulkAddSalary);
                                                setBulkAddTargetMonth(currentMonth);
                                                setBulkAddTargetYear(currentYear);
                                                setHouseholdEngineRequested(true);
                                                toast('Auto-setup prepared a draft. Review it and choose Save household profile.', 'info');
                                            }}
                                            className="inline-flex items-center justify-center gap-2 rounded-xl bg-slate-900 px-3 py-2 text-xs font-extrabold text-white hover:bg-slate-800"
                                        >
                                            <SparklesIcon className="h-4 w-4" />
                                            Auto-setup
                                        </button>
                                        {setActivePage && (
                                            <button
                                                type="button"
                                                onClick={() => setActivePage('Transactions')}
                                                className="inline-flex items-center justify-center gap-2 rounded-xl border border-slate-200 bg-white px-3 py-2 text-xs font-bold text-slate-800 hover:bg-slate-50"
                                            >
                                                <LinkIcon className="h-4 w-4" />
                                                Open Transactions
                                            </button>
                                        )}
                                        {setActivePage && (
                                            <button
                                                type="button"
                                                onClick={() => {
                                                    window.location.hash = 'data-reconciliation';
                                                }}
                                                className="inline-flex items-center justify-center gap-2 rounded-xl border border-slate-200 bg-white px-3 py-2 text-xs font-bold text-slate-800 hover:bg-slate-50"
                                            >
                                                <LinkIcon className="h-4 w-4" />
                                                System Health
                                            </button>
                                        )}
                                    </div>
                                </div>

                                <div className="mt-4 grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-3">
                                    <div className="rounded-xl border border-white/60 bg-white/70 p-3">
                                        <p className="text-[11px] font-semibold uppercase tracking-wide text-slate-500">Estimated monthly salary</p>
                                        <p className="mt-1 text-lg font-extrabold tabular-nums text-slate-900">
                                            {formatCurrencyString(
                                                (typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0) ? expectedMonthlySalary : suggestedMonthlySalary,
                                                { digits: 0 },
                                            )}
                                        </p>
                                        <p className="text-[11px] text-slate-500 mt-1">
                                            {typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0 ? 'Manual override' : 'Auto (from income history)'}
                                        </p>
                                    </div>
                                    <div className="rounded-xl border border-white/60 bg-white/70 p-3">
                                        <p className="text-[11px] font-semibold uppercase tracking-wide text-slate-500">Projected year-end liquid</p>
                                        {cashForecastHeld ? (<p className="mt-1 text-sm font-semibold text-slate-500" role="status">N/A — cash or budget source coverage held</p>) : engineLoaded ? (
                                            <>
                                                <p className={`mt-1 text-lg font-extrabold tabular-nums ${householdBudgetEngine.balanceProjection.projectedYearEndLiquid >= 0 ? 'text-emerald-800' : 'text-rose-800'}`}>
                                                    {formatCurrencyString(householdBudgetEngine.balanceProjection.projectedYearEndLiquid, { digits: 0 })}
                                                </p>
                                                <p className="text-[11px] text-slate-500 mt-1">
                                                    {householdBudgetEngine.balanceProjection.planYearFullyElapsed
                                                        ? `Year-start ${(householdBudgetEngine.balanceProjection.openingLiquid == null ? 'N/A' : formatCurrencyString(householdBudgetEngine.balanceProjection.openingLiquid, { digits: 0 }))} (reconstructed)`
                                                        : `Now ${(householdBudgetEngine.balanceProjection.openingLiquid == null ? 'N/A' : formatCurrencyString(householdBudgetEngine.balanceProjection.openingLiquid, { digits: 0 }))} + remaining months`}
                                                </p>
                                            </>
                                        ) : (
                                            <p className="mt-1 text-sm font-semibold text-slate-500">Loading…</p>
                                        )}
                                    </div>
                                    <div className="rounded-xl border border-white/60 bg-white/70 p-3">
                                        <p className="text-[11px] font-semibold uppercase tracking-wide text-slate-500">Recorded YTD net (provisional)</p>
                                        {engineLoaded ? (
                                            <>
                                                <p className={`mt-1 text-lg font-extrabold tabular-nums ${householdBudgetEngine.plannedVsActual.actualNet >= 0 ? 'text-sky-900' : 'text-rose-800'}`}>
                                                    {formatCurrencyString(householdBudgetEngine.plannedVsActual.actualNet, { digits: 0 })}
                                                </p>
                                                <p className="text-[11px] text-slate-500 mt-1">Recorded ledger income − expense; not verified available cash</p>
                                            </>
                                        ) : (
                                            <p className="mt-1 text-sm font-semibold text-slate-500">Loading…</p>
                                        )}
                                    </div>
                                    <div className="rounded-xl border border-white/60 bg-white/70 p-3">
                                        <p className="text-[11px] font-semibold uppercase tracking-wide text-slate-500">Issues</p>
                                        {engineLoaded ? (
                                            <>
                                                <p className={`mt-1 text-lg font-extrabold tabular-nums ${engineIssues === 0 && !hasFxIssue ? 'text-emerald-800' : 'text-amber-900'}`}>
                                                    {engineIssues}{hasFxIssue ? ' + FX' : ''}
                                                </p>
                                                <p className="text-[11px] text-slate-500 mt-1">Months with invalid cashflow / settings</p>
                                            </>
                                        ) : (
                                            <p className="mt-1 text-sm font-semibold text-slate-500">Loading…</p>
                                        )}
                                    </div>
                                </div>
                            </div>

                            <details className="rounded-xl border border-slate-200 bg-white/70 p-3">
                                <summary className="cursor-pointer select-none text-sm font-semibold text-slate-800">
                                    Adjust details (optional)
                                </summary>
                                <div className="mt-3 flex flex-wrap gap-4 items-end">
                                    <div>
                                        <label className="block text-xs font-medium text-slate-500 mb-1">Profile</label>
                                        <select
                                            value={engineProfile}
                                            onChange={(e) => setEngineProfile(e.target.value as HouseholdEngineProfile)}
                                            className="p-2 border border-slate-200 rounded-lg bg-white text-sm min-w-[160px]"
                                        >
                                            {(Object.keys(HOUSEHOLD_ENGINE_PROFILES) as HouseholdEngineProfile[]).map((key) => (
                                                <option key={key} value={key}>{HOUSEHOLD_ENGINE_PROFILES[key].label}</option>
                                            ))}
                                        </select>
                                        <p className="text-xs text-slate-500 mt-1 max-w-[260px]">{HOUSEHOLD_ENGINE_PROFILES[engineProfile]?.description ?? ''}</p>
                                    </div>
                                    <div>
                                        <label className="block text-xs font-medium text-slate-500 mb-1">Monthly salary override (optional)</label>
                                        <input
                                            type="number"
                                            min={0}
                                            step={100}
                                            value={expectedMonthlySalary}
                                            onChange={(e) => setExpectedMonthlySalary(e.target.value === '' ? '' : Number(e.target.value))}
                                            placeholder={suggestedMonthlySalary ? `Auto: ${formatCurrencyString(suggestedMonthlySalary, { digits: 0 })}` : 'From transactions'}
                                            className="p-2 border border-slate-200 rounded-lg w-44 text-sm"
                                        />
                                        <p className="text-xs text-slate-500 mt-1">Leave empty to use income history</p>
                                    </div>
                                    <div className="flex gap-3">
                                        <div>
                                            <label className="block text-xs font-medium text-slate-500 mb-1">Adults</label>
                                            <input type="number" min={1} value={householdAdults} onChange={(e) => setHouseholdAdults(Math.max(1, Number(e.target.value) || 1))} className="p-2 border border-slate-200 rounded-lg w-20 text-sm" />
                                        </div>
                                        <div>
                                            <label className="block text-xs font-medium text-slate-500 mb-1">Kids</label>
                                            <input type="number" min={0} value={householdKids} onChange={(e) => setHouseholdKids(Math.max(0, Number(e.target.value) || 0))} className="p-2 border border-slate-200 rounded-lg w-20 text-sm" />
                                        </div>
                                    </div>
                                </div>
                            </details>
                        </div>
                    );
                })()}
            </SectionCard>

            <CollapsibleSection
                title="How the household engine works (plain language)"
                summary="What feeds the numbers"
                defaultExpanded={false}
                className="border border-sky-100 bg-gradient-to-br from-sky-50/80 via-white to-slate-50/50 shadow-sm mb-6"
            >
                <ul className="text-sm text-slate-700 space-y-2 list-disc pl-5 leading-relaxed">
                    <li>
                        <strong className="text-slate-900">Actual income &amp; spending</strong> come from your transactions, converted to SAR the same way as Summary and Plan (per account currency).
                    </li>
                    <li>
                        <strong className="text-slate-900">Liquid starting point</strong> uses checking + savings balances plus investable cash on investment platforms (not full brokerage holdings). Year-end projection adds only remaining months — past cashflow is already in those balances.
                    </li>
                    <li>
                        <strong className="text-slate-900">Goals</strong> use resolved “saved so far” amounts when possible (same as the Goals page).
                    </li>
                    <li>
                        <strong className="text-slate-900">Profile &amp; family size</strong> tilt how much of your income the model assigns to groceries, housing-style buckets, and savings — adjust if your situation changes.
                    </li>
                </ul>
                <p className="text-xs text-slate-500 mt-3 border-t border-slate-200/80 pt-3">Educational planning only — not tax or investment advice.</p>
            </CollapsibleSection>

            <SectionCard
                title="Advanced household engine tools"
                collapsible
                collapsibleSummary="Overrides, bulk add, and diagnostics"
                defaultExpanded={false}
                onExpandedChange={(open) => {
                    if (open) {
                        setAdvancedHouseholdOpen(true);
                        setHouseholdEngineRequested(true);
                    } else {
                        setAdvancedHouseholdOpen(false);
                    }
                }}
            >
                <div className="flex items-center justify-between mb-2">
                    <p className="text-sm text-slate-700 font-medium">
                        Advanced controls for power users. Most people should use <strong>Household autopilot</strong> above (it is fully automated and safer).
                    </p>
                    {triggerPageAction && (
                        <button
                            type="button"
                            onClick={() => triggerPageAction('Market Events', 'focus-macro')}
                            className="text-xs px-3 py-1.5 border border-indigo-300 text-indigo-700 rounded-lg hover:bg-indigo-50 whitespace-nowrap"
                        >
                            Check Market Events
                        </button>
                    )}
                </div>
                <div className="mt-4 flex flex-wrap gap-4 items-end">
                    <div>
                        <label className="block text-xs font-medium text-slate-500 mb-1">Profile</label>
                        <select
                            value={engineProfile}
                            onChange={(e) => setEngineProfile(e.target.value as HouseholdEngineProfile)}
                            className="p-2 border border-slate-200 rounded-lg bg-white text-sm min-w-[140px]"
                        >
                            {(Object.keys(HOUSEHOLD_ENGINE_PROFILES) as HouseholdEngineProfile[]).map((key) => (
                                <option key={key} value={key}>{HOUSEHOLD_ENGINE_PROFILES[key].label}</option>
                            ))}
                        </select>
                        <p className="text-xs text-slate-500 mt-1 max-w-[200px]">{HOUSEHOLD_ENGINE_PROFILES[engineProfile]?.description ?? ''}</p>
                        {householdBudgetEngine.suggestedProfile && householdBudgetEngine.suggestedProfile !== engineProfile && (
                            <p className="text-xs text-amber-700 mt-1">Suggested: {householdBudgetEngine.suggestedProfile} (income variance)</p>
                        )}
                    </div>
                    <div>
                        <label className="block text-xs font-medium text-slate-500 mb-1">Expected monthly salary (optional)</label>
                        <input
                            type="number"
                            min={0}
                            step={100}
                            value={expectedMonthlySalary}
                            onChange={(e) => setExpectedMonthlySalary(e.target.value === '' ? '' : Number(e.target.value))}
                            placeholder={suggestedMonthlySalary ? `Auto: ${formatCurrencyString(suggestedMonthlySalary, { digits: 0 })}` : 'From transactions'}
                            className="p-2 border border-slate-200 rounded-lg w-36 text-sm"
                        />
                        <p className="text-xs text-slate-500 mt-1">Leave empty to use actuals + average</p>
                    </div>
                    <div className="flex gap-3">
                        <div>
                            <label className="block text-xs font-medium text-slate-500 mb-1">Adults</label>
                            <input type="number" min={1} value={householdAdults} onChange={(e) => setHouseholdAdults(Math.max(1, Number(e.target.value) || 1))} className="p-2 border border-slate-200 rounded-lg w-16 text-sm" />
                        </div>
                        <div>
                            <label className="block text-xs font-medium text-slate-500 mb-1">Kids</label>
                            <input type="number" min={0} value={householdKids} onChange={(e) => setHouseholdKids(Math.max(0, Number(e.target.value) || 0))} className="p-2 border border-slate-200 rounded-lg w-16 text-sm" />
                        </div>
                    </div>
                </div>
                <div className="mt-4 grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-3">
                    {!householdEngineLoaded ? (
                        <>
                            <div className="rounded-lg border border-slate-200 bg-slate-50 p-3 sm:col-span-2 lg:col-span-4">
                                <p className="text-xs font-semibold text-slate-600">Loading projection…</p>
                                <p className="text-xs text-slate-500 mt-1">
                                    Advanced summaries appear after the household engine finishes (same path as Autopilot).
                                </p>
                            </div>
                        </>
                    ) : (
                        <>
                    <div
                        className={`rounded-lg border p-3 ${
                            householdBudgetEngine.plannedVsActual.plannedNet >= 0
                                ? 'border-emerald-200 bg-emerald-50/80'
                                : 'border-rose-200 bg-rose-50/80'
                        }`}
                    >
                        <p className="text-xs text-slate-600">Planned annual net</p>
                        <p
                            className={`font-bold tabular-nums ${
                                householdBudgetEngine.plannedVsActual.plannedNet >= 0 ? 'text-emerald-800' : 'text-rose-800'
                            }`}
                        >
                            {formatCurrencyString(householdBudgetEngine.plannedVsActual.plannedNet, { digits: 0 })}
                        </p>
                    </div>
                    <div
                        className={`rounded-lg border p-3 ${
                            householdBudgetEngine.plannedVsActual.actualNet >= 0
                                ? 'border-sky-200 bg-sky-50/80'
                                : 'border-rose-200 bg-rose-50/80'
                        }`}
                    >
                        <p className="text-xs text-slate-600">Recorded YTD net (provisional)</p>
                        <p
                            className={`font-bold tabular-nums ${
                                householdBudgetEngine.plannedVsActual.actualNet >= 0 ? 'text-sky-900' : 'text-rose-800'
                            }`}
                        >
                            {formatCurrencyString(householdBudgetEngine.plannedVsActual.actualNet, { digits: 0 })}
                        </p>
                    </div>
                    <div className="rounded-lg border border-emerald-200 p-3 bg-emerald-50">
                        <p className="text-xs text-slate-600">Projected year-end liquid</p>
                        <p className="font-bold text-emerald-700 tabular-nums">{cashForecastHeld ? 'N/A — cash or budget source coverage held' : formatCurrencyString(householdBudgetEngine.balanceProjection.projectedYearEndLiquid, { digits: 0 })}</p>
                    </div>
                    <div className="rounded-lg border border-indigo-200 p-3 bg-indigo-50">
                        <p className="text-xs text-slate-600">Auto-routed goal</p>
                        <p className="font-bold text-indigo-700">{householdBudgetEngine.months.find((m) => m.routedGoalName)?.routedGoalName || 'None'}</p>
                    </div>
                        </>
                    )}
                </div>
                {householdEngineLoaded && householdBudgetEngine.recommendations.length > 0 && (
                    <div className="mt-4 rounded-lg border border-slate-200 bg-white p-3">
                        <p className="text-xs font-semibold text-slate-600 mb-2">Recommendations</p>
                        <ul className="text-sm text-slate-700 list-disc pl-5 space-y-1">
                            {householdBudgetEngine.recommendations.slice(0, 4).map((item, idx) => <li key={`hh-rec-${idx}`}>{item}</li>)}
                        </ul>
                    </div>
                )}
                {householdEngineLoaded && criticalValidationCount > 0 && (
                    <div className="mt-3 rounded-lg border border-amber-200 bg-amber-50 p-3">
                        <p className="text-xs font-semibold text-amber-800">Issues in {criticalValidationCount} month(s)</p>
                        <ul className="mt-1 list-disc pl-5 text-xs text-amber-800 space-y-0.5">
                            {householdBudgetEngine.months.filter((m) => (m.validationErrors?.length || 0) > 0).slice(0, 5).map((m) => (
                                <li key={`vv-${m.month}`}>Month {m.month}: {(m.validationErrors || []).join(' ')}</li>
                            ))}
                        </ul>
                        <p className="mt-2 text-xs text-amber-700">Set a higher <strong>Salary</strong> in the table below for affected months, or reduce planned expenses/savings so they don’t exceed income.</p>
                        {(typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0) && (
                            <button
                                type="button"
                                onClick={() => {
                                    setHouseholdOverrides((prev) => {
                                        const byMonth = new Map(prev.map((o) => [o.month, { ...o }]));
                                        for (let month = 1; month <= 12; month++) {
                                            const existing = byMonth.get(month) || { month };
                                            byMonth.set(month, { ...existing, month, salary: expectedMonthlySalary });
                                        }
                                        return Array.from(byMonth.values()).sort((a, b) => (a.month ?? 0) - (b.month ?? 0));
                                    });
                                }}
                                className="mt-2 text-xs px-2 py-1 rounded border border-amber-300 bg-amber-100 text-amber-800 hover:bg-amber-200"
                            >
                                Apply expected salary ({formatCurrencyString(expectedMonthlySalary, { digits: 0 })}) to all months
                            </button>
                        )}
                    </div>
                )}
                <div className="mt-6 pt-4 border-t border-slate-200">
                    <h3 className="text-sm font-semibold text-slate-800 mb-1">Household engine: Bulk add budgets</h3>
                    <p className="text-xs text-slate-600 mb-4">One place to create or update many budgets at once. Amounts are based on <strong>salary</strong>, <strong>family size (adults &amp; kids)</strong>, and <strong>profile</strong>. When the engine has run for the target month, its projected buckets are merged in for accuracy.</p>

                    <div className="flex flex-wrap items-end gap-4 mb-4">
                        <div>
                            <label className="block text-xs text-slate-600 font-medium mb-1">Target month</label>
                            <input
                                type="month"
                                value={`${bulkAddTargetYear}-${String(bulkAddTargetMonth).padStart(2, '0')}`}
                                onChange={(e) => {
                                    const [y, m] = e.target.value.split('-').map(Number);
                                    setBulkAddTargetYear(y);
                                    setBulkAddTargetMonth(m);
                                }}
                                className="p-1.5 border border-slate-300 rounded text-sm"
                            />
                        </div>
                        <div>
                            <label className="block text-xs text-slate-600 font-medium mb-1">Monthly salary (SAR)</label>
                            <input
                                type="number"
                                min={0}
                                step={100}
                                value={bulkAddSalary}
                                onChange={(e) => setBulkAddSalary(e.target.value === '' ? '' : Number(e.target.value))}
                                placeholder={suggestedMonthlySalary > 0 ? `From income: ${formatCurrencyString(suggestedMonthlySalary, { digits: 0 })}` : (typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0 ? String(expectedMonthlySalary) : 'e.g. 15000')}
                                className="w-36 p-2 border border-slate-300 rounded text-sm"
                            />
                        </div>
                        <div className="flex items-center gap-3">
                            <div>
                                <label className="block text-xs text-slate-600 font-medium mb-1">Adults</label>
                                <input type="number" min={1} value={householdAdults} onChange={(e) => setHouseholdAdults(Math.max(1, Number(e.target.value) || 1))} className="w-14 p-2 border border-slate-300 rounded text-sm" />
                            </div>
                            <div>
                                <label className="block text-xs text-slate-600 font-medium mb-1">Kids</label>
                                <input type="number" min={0} value={householdKids} onChange={(e) => setHouseholdKids(Math.max(0, Number(e.target.value) || 0))} className="w-14 p-2 border border-slate-300 rounded text-sm" />
                            </div>
                        </div>
                        <div>
                            <label className="block text-xs text-slate-600 font-medium mb-1">Profile</label>
                            <span className="text-sm text-slate-700">{HOUSEHOLD_ENGINE_PROFILES[engineProfile]?.label ?? engineProfile}</span>
                        </div>
                        <div className="min-w-[200px]">
                            <label className="block text-xs text-slate-600 font-medium mb-1" htmlFor="bulk-limit-scale">Limit scale before create (%)</label>
                            <div className="flex items-center gap-2">
                                <input
                                    id="bulk-limit-scale"
                                    type="range"
                                    min={25}
                                    max={200}
                                    step={1}
                                    value={bulkLimitScalePercent}
                                    onChange={(e) => setBulkLimitScalePercent(Number(e.target.value))}
                                    className="flex-1 min-w-[120px] accent-emerald-600"
                                />
                                <input
                                    type="number"
                                    min={25}
                                    max={200}
                                    step={1}
                                    value={bulkLimitScalePercent}
                                    onChange={(e) => setBulkLimitScalePercent(Math.max(25, Math.min(200, Number(e.target.value) || 100)))}
                                    className="w-16 p-1.5 border border-slate-300 rounded text-sm text-center"
                                    aria-label="Limit scale percent"
                                />
                            </div>
                            <p className="text-[11px] text-slate-500 mt-1">Multiplies every suggested limit (same category split; adjust tighter or looser before generating budgets).</p>
                        </div>
                    </div>

                    <div className="rounded-lg border border-slate-200 bg-slate-50/50 p-4 space-y-4">
                            <p className="text-xs text-slate-600">Suggested limits use the same formulas as the engine (groceries scale with family size; rent, utilities, transport, schooling, etc. are consistent). If you have run the engine above for this year, amounts for the target month may reflect engine projections. Select categories to create or update.</p>
                            {bulkAddScaledCategories.length > 0 && (
                                <>
                                    <div className="flex items-center justify-between gap-2">
                                        <span className="text-xs font-medium text-slate-600">Select categories to create or update (limits sync with salary, profile & selection):</span>
                                        <span className="flex gap-2">
                                            <button type="button" onClick={() => setBulkAddSelectedCategories(bulkAddScaledCategories.map((c) => c.category))} className="text-xs text-emerald-600 hover:text-emerald-800 font-medium">Select all</button>
                                            <span className="text-slate-300">|</span>
                                            <button type="button" onClick={() => setBulkAddSelectedCategories([])} className="text-xs text-emerald-600 hover:text-emerald-800 font-medium">Deselect all</button>
                                        </span>
                                    </div>
                                    <div className="text-xs text-slate-600">
                                        Selected: <span className="font-semibold text-slate-800">{bulkAddSelectedCategoriesNormalized.length}</span>
                                        {' '}categories · Monthly equivalent:{' '}
                                        <span className="font-semibold text-slate-800">{formatCurrencyString(bulkAddSelectedMonthlyEquivalent, { digits: 0 })}/mo</span>
                                    </div>
                                    <div className="max-h-48 overflow-y-auto rounded border border-slate-200 bg-white p-2 space-y-1.5">
                                        {bulkAddScaledCategories.map((cat) => {
                                            const selected = bulkAddSelectedCategoriesNormalized.includes(cat.category);
                                            const periodLabel = cat.period === 'yearly' ? '/yr' : cat.period === 'weekly' ? '/wk' : cat.period === 'daily' ? '/day' : '/mo';
                                            return (
                                                <label key={cat.category} className="flex items-center gap-2 py-1 px-2 rounded hover:bg-slate-50 cursor-pointer">
                                                    <input
                                                        type="checkbox"
                                                        checked={selected}
                                                        onChange={() => {
                                                            if (selected) setBulkAddSelectedCategories((prev) => prev.filter((n) => n !== cat.category));
                                                            else setBulkAddSelectedCategories((prev) => (prev.includes(cat.category) ? prev : [...prev, cat.category]));
                                                        }}
                                                        className="rounded border-slate-300 text-emerald-600"
                                                    />
                                                    <span className="text-sm text-slate-800 flex-1 inline-flex items-center gap-1">
                                                        {cat.category}
                                                        <InfoHint text={(cat as { hint?: string }).hint ?? getCategoryHint(cat.category)} placement="bottom" />
                                                    </span>
                                                    <span className="text-xs text-slate-500 tabular-nums">{formatCurrencyString(cat.limit, { digits: 0 })}{periodLabel}</span>
                                                    <span className={`text-xs px-1.5 py-0.5 rounded ${cat.tier === 'Core' ? 'bg-emerald-100 text-emerald-700' : cat.tier === 'Supporting' ? 'bg-cyan-100 text-cyan-700' : 'bg-slate-100 text-slate-600'}`}>{cat.tier}</span>
                                                </label>
                                            );
                                        })}
                                    </div>
                                    <button
                                        type="button"
                                        disabled={!canManageBudgets || bulkAddSelectedCategoriesNormalized.length === 0}
                                        onClick={async () => {
                                            if (!canManageBudgets) { alert('You do not have permission to create budgets.'); return; }
                                            const salary = Number(bulkAddSalary);
                                            const fallback = (typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0) ? expectedMonthlySalary : suggestedMonthlySalary;
                                            const monthlySalary = Number.isFinite(salary) && salary > 0 ? salary : fallback;
                                            if (!monthlySalary || monthlySalary <= 0) {
                                                alert('Enter a monthly salary or use the value from the table above.');
                                                return;
                                            }
                                            const selectedSet = new Set(bulkAddSelectedCategoriesNormalized);
                                            const categories = bulkAddScaledCategories.filter((c) => selectedSet.has(c.category));
                                            if (!window.confirm(`Create or update ${categories.length} budgets for ${MONTHS[bulkAddTargetMonth - 1]} ${bulkAddTargetYear}? Existing budgets for that month will be updated.`)) return;
                                            const bulkTargetKey: FinancialMonthKey = {
                                                year: bulkAddTargetYear,
                                                month: bulkAddTargetMonth,
                                            };
                                            const existingBudgets = (data?.budgets ?? []).filter((b) =>
                                                budgetAppliesToFinancialView(b, bulkTargetKey, monthStartDay, 'Monthly'),
                                            );
                                            let created = 0, updated = 0, failed = 0;
                                            try {
                                                for (const cat of categories) {
                                                    const existing = existingBudgets.find((b) => b.category === cat.category);
                                                    if (existing) {
                                                        const ok = await updateBudget({ ...existing, limit: cat.limit, period: cat.period, tier: cat.tier });
                                                        if (ok) updated++;
                                                        else failed++;
                                                    } else {
                                                        const ok = await addBudget(
                                                            {
                                                                category: cat.category,
                                                                limit: cat.limit,
                                                                month: canonicalBudgetStorageMonth(cat.period, bulkAddTargetMonth),
                                                                year: bulkAddTargetYear,
                                                                period: cat.period,
                                                                tier: cat.tier,
                                                            },
                                                            { confirmed: true },
                                                        );
                                                        if (ok) created++;
                                                        else failed++;
                                                    }
                                                }
                                                if (failed > 0) {
                                                    alert(`Bulk add: ${created} created, ${updated} updated, ${failed} failed for ${MONTHS[bulkAddTargetMonth - 1]} ${bulkAddTargetYear}.`);
                                                } else {
                                                    alert(`Bulk add: ${created} created, ${updated} updated for ${MONTHS[bulkAddTargetMonth - 1]} ${bulkAddTargetYear}.`);
                                                }
                                            } catch (err) {
                                                console.error('Bulk add budgets failed:', err);
                                                alert(`Some budgets could not be saved. ${created} created, ${updated} updated, ${failed} failed. Check console for details.`);
                                            }
                                        }}
                                        className="px-4 py-2 bg-emerald-600 text-white rounded-lg text-sm font-medium hover:bg-emerald-700 disabled:opacity-50 disabled:cursor-not-allowed"
                                    >
                                        Create/update {bulkAddSelectedCategoriesNormalized.length} selected for {MONTHS[bulkAddTargetMonth - 1]} {bulkAddTargetYear}
                                    </button>
                                </>
                            )}
                            {((Number(bulkAddSalary) > 0) || (typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0) || (suggestedMonthlySalary > 0)) && bulkAddSuggestedCategories.length === 0 && (
                                <p className="text-xs text-slate-500">Enter a valid salary above to see suggested categories.</p>
                            )}
                        </div>

                    <div className="mt-3">
                        <button type="button" onClick={() => setShowKsaExpenseRef((v) => !v)} className="text-xs text-indigo-600 hover:text-indigo-800 font-medium">
                            {showKsaExpenseRef ? 'Hide' : 'View'} household expense reference
                        </button>
                        {showKsaExpenseRef && (
                            <div className="mt-2 p-2 rounded border border-slate-200 bg-slate-50 text-xs text-slate-700 max-h-48 overflow-y-auto">
                                {Object.entries(KSA_EXPENSE_CATEGORY_HINTS).map(([name, hint]) => (
                                    <div key={name} className="py-1 border-b border-slate-100 last:border-0">
                                        <span className="font-medium text-slate-800">{name}</span>
                                        <span className="text-slate-600"> — {hint}</span>
                                    </div>
                                ))}
                            </div>
                        )}
                    </div>
                </div>

                {/* Smart cashflow cockpit (replaces the old “show/hide” blocks) */}
                    <div className="mt-6 pt-6 border-t border-slate-200">
                    <div className="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-3 mb-4">
                        <div className="min-w-0">
                            <h4 className="text-sm font-bold text-slate-900">Smart cashflow cockpit</h4>
                            <p className="text-xs text-slate-600 mt-0.5">
                                Clear indicators + drill-down. Uses the same household engine months (actual-first) for accuracy.
                            </p>
                        </div>
                        <div className="flex flex-wrap gap-1 bg-slate-100 p-1 rounded-lg shrink-0">
                            {([
                                { id: 'trends', label: 'Trends' },
                                { id: 'forecast', label: 'Forecast' },
                                { id: 'scenarios', label: 'Scenarios' },
                                { id: 'seasonality', label: 'Seasonality' },
                            ] as const).map((t) => (
                            <button
                                    key={t.id}
                                type="button"
                                    onClick={() => setCashflowFocusTab(t.id)}
                                    className={`px-3 py-1.5 rounded-md text-xs font-semibold transition-colors ${
                                        cashflowFocusTab === t.id ? 'bg-white text-slate-900 shadow-sm' : 'text-slate-600 hover:text-slate-800'
                                    }`}
                                >
                                    {t.label}
                            </button>
                            ))}
                        </div>
                    </div>

                    {cashflowFocusTab === 'forecast' && predictiveForecasts.length > 0 && (
                        <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
                            {predictiveForecasts.map((forecast) => (
                                <div key={`fc-${forecast.offset}-${forecast.month}`} className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm">
                                    <div className="flex items-start justify-between gap-2">
                                        <p className="text-xs font-bold text-slate-800 uppercase tracking-wide">
                                            Next {forecast.offset}: {MONTHS[(forecast.month - 1) % 12]}
                                        </p>
                                        <span className={`text-[10px] px-2 py-0.5 rounded-full font-semibold ${
                                                forecast.confidence === 'high' ? 'bg-emerald-100 text-emerald-700' :
                                                forecast.confidence === 'medium' ? 'bg-amber-100 text-amber-700' :
                                                'bg-rose-100 text-rose-700'
                                            }`}>
                                            {forecast.confidence} confidence
                                            </span>
                                    </div>
                                    <div className="mt-3 grid grid-cols-2 gap-2 text-xs tabular-nums">
                                        <div className="rounded-xl border border-emerald-200 bg-emerald-50/40 px-3 py-2">
                                            <p className="text-[10px] font-semibold uppercase tracking-wide text-emerald-900/80">Income</p>
                                            <p className="text-sm font-bold text-emerald-950">{formatCurrencyString(forecast.predictedIncome, { digits: 0 })}</p>
                                        </div>
                                        <div className="rounded-xl border border-rose-200 bg-rose-50/40 px-3 py-2">
                                            <p className="text-[10px] font-semibold uppercase tracking-wide text-rose-900/80">Expense</p>
                                            <p className="text-sm font-bold text-rose-950">{formatCurrencyString(forecast.predictedExpense, { digits: 0 })}</p>
                                        </div>
                                        <div className={`col-span-2 rounded-xl border px-3 py-2 ${
                                            forecast.predictedNet >= 0 ? 'border-sky-200 bg-sky-50/40' : 'border-amber-200 bg-amber-50/40'
                                        }`}>
                                            <p className="text-[10px] font-semibold uppercase tracking-wide text-slate-700">Net</p>
                                            <p className={`text-base font-extrabold tabular-nums ${
                                                forecast.predictedNet >= 0 ? 'text-sky-900' : 'text-amber-900'
                                            }`}>
                                                {forecast.predictedNet >= 0 ? '+' : ''}{formatCurrencyString(forecast.predictedNet, { digits: 0 })}
                                            </p>
                                        </div>
                                    </div>
                                            {forecast.factors.length > 0 && (
                                        <ul className="mt-3 text-xs text-slate-600 list-disc list-inside space-y-0.5">
                                            {forecast.factors.slice(0, 3).map((factor, idx) => (
                                                <li key={`fc-factor-${idx}`}>{factor}</li>
                                                    ))}
                                                </ul>
                                            )}
                                </div>
                            ))}
                    </div>
                )}

                    {cashflowFocusTab === 'scenarios' && scenarios.length > 0 && (
                        <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
                            {scenarios.map((scenario, idx) => (
                                <div key={`sc-${idx}`} className={`rounded-2xl border-2 p-4 shadow-sm ${
                                    scenario.riskLevel === 'high' ? 'border-rose-200 bg-rose-50/50' :
                                    scenario.riskLevel === 'medium' ? 'border-amber-200 bg-amber-50/50' :
                                    'border-emerald-200 bg-emerald-50/50'
                                }`}>
                                    <div className="flex items-center justify-between mb-2 gap-2">
                                        <p className="text-sm font-extrabold text-slate-900">{scenario.name}</p>
                                        <span className={`text-[10px] px-2 py-0.5 rounded-full font-bold ${
                                            scenario.riskLevel === 'high' ? 'bg-rose-100 text-rose-700' :
                                            scenario.riskLevel === 'medium' ? 'bg-amber-100 text-amber-700' :
                                            'bg-emerald-100 text-emerald-700'
                                        }`}>
                                            {scenario.riskLevel.toUpperCase()} RISK
                                        </span>
                                    </div>
                                    <p className="text-xs text-slate-700/80 mb-3">{scenario.description}</p>
                                    <div className="grid grid-cols-2 gap-2 text-xs tabular-nums">
                                        <div className="rounded-xl border border-slate-200 bg-white/70 px-3 py-2">
                                            <p className="text-[10px] font-semibold uppercase tracking-wide text-slate-500">Year-end</p>
                                            <p className="text-sm font-bold text-slate-900">{formatCurrencyString(scenario.projectedYearEndBalance, { digits: 0 })}</p>
                                        </div>
                                        <div className="rounded-xl border border-slate-200 bg-white/70 px-3 py-2">
                                            <p className="text-[10px] font-semibold uppercase tracking-wide text-slate-500">Δ baseline</p>
                                            <p className={`text-sm font-extrabold ${
                                                scenario.projectedYearEndBalanceChange >= 0 ? 'text-emerald-700' : 'text-rose-700'
                                            }`}>
                                                {scenario.projectedYearEndBalanceChange >= 0 ? '+' : ''}{formatCurrencyString(scenario.projectedYearEndBalanceChange, { digits: 0 })}
                                            </p>
                                        </div>
                                        </div>
                                        {scenario.goalAchievementImpact.length > 0 && (
                                        <div className="mt-3 rounded-xl border border-slate-200 bg-white/70 px-3 py-2">
                                            <p className="text-xs font-semibold text-slate-800 mb-1">Goal impact (delay)</p>
                                            {scenario.goalAchievementImpact.slice(0, 3).map((impact, i) => (
                                                <div key={`impact-${i}`} className="flex justify-between gap-3 text-xs text-slate-600">
                                                        <span className="truncate">{impact.goalName}</span>
                                                    <span className="shrink-0 font-semibold tabular-nums text-slate-900">
                                                            {impact.achievementDelayMonths >= 0 ? '+' : ''}
                                                            {impact.achievementDelayMonths.toFixed(1)} mo
                                                        </span>
                                                    </div>
                                                ))}
                                            </div>
                                        )}
                                </div>
                            ))}
                    </div>
                )}

                </div>

                {/* Anomaly Detection */}
                {anomalies.length > 0 && (
                    <div className="mt-6 pt-6 border-t border-slate-200">
                        <h4 className="text-sm font-bold text-slate-900 mb-3">Spending Anomalies Detected</h4>
                        <div className="space-y-2">
                            {anomalies.slice(0, 5).map((anomaly, idx) => (
                                <div key={idx} className={`rounded-lg border p-3 ${
                                    anomaly.severity === 'high' ? 'border-rose-200 bg-rose-50' :
                                    anomaly.severity === 'medium' ? 'border-amber-200 bg-amber-50' :
                                    'border-slate-200 bg-slate-50'
                                }`}>
                                    <div className="flex items-center justify-between">
                                        <div>
                                            <p className="text-sm font-semibold text-slate-900">
                                                {MONTHS[anomaly.month - 1]} - {anomaly.category}
                                            </p>
                                            <p className="text-xs text-slate-600 mt-1">{anomaly.explanation}</p>
                                        </div>
                                        <div className="text-right">
                                            <p className="text-sm font-bold text-slate-900">{formatCurrencyString(anomaly.actualAmount)}</p>
                                            <p className="text-xs text-slate-500">Expected: {formatCurrencyString(anomaly.expectedAmount)}</p>
                                        </div>
                                    </div>
                                </div>
                            ))}
                        </div>
                    </div>
                )}

                {/* Trends (rolling through current financial month — no future clones) */}
                {cashflowFocusTab === 'trends' &&
                    householdEngineLoaded &&
                    selectHouseholdTrendMonths(householdBudgetEngine.months, trendsThroughMonth, 6).length >= 1 && (
                    <div className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm">
                        <div className="flex flex-wrap items-start justify-between gap-2 mb-3">
                            <div>
                                <p className="text-sm font-bold text-slate-900">Trends (last 6 months)</p>
                                <p className="text-xs text-slate-600 mt-0.5">
                                    Through {MONTHS[(Math.max(1, trendsThroughMonth) - 1) % 12]} {currentYear}. Click a month for the breakdown. Ledger actuals only (future months excluded).
                                </p>
                            </div>
                            <button
                                type="button"
                                onClick={() => setSelectedTrendMonthIdx(null)}
                                className="text-xs font-semibold text-slate-600 hover:underline"
                            >
                                Clear selection
                            </button>
                        </div>

                        {(() => {
                            const last6 = selectHouseholdTrendMonths(householdBudgetEngine.months, trendsThroughMonth, 6);
                            const incomes = last6.map((m) => Math.max(0, effectiveMonthIncome(m)));
                            const expenses = last6.map((m) => Math.max(0, effectiveMonthExpense(m)));
                            const maxV = Math.max(1, ...incomes, ...expenses);
                            const colCount = Math.min(6, Math.max(1, last6.length));
                            return (
                                <div className="grid gap-2 items-end" style={{ gridTemplateColumns: `repeat(${colCount}, minmax(0, 1fr))` }}>
                                    {last6.map((month, idx) => {
                                        const income = incomes[idx] ?? 0;
                                        const expense = expenses[idx] ?? 0;
                                    const net = income - expense;
                                    const monthNum = month.month ?? (month.monthIndex ?? idx) + 1;
                                        const selected = selectedTrendMonthIdx === idx;
                                    return (
                                            <button
                                                key={`trend-${currentYear}-${monthNum}`}
                                                type="button"
                                                onClick={() => setSelectedTrendMonthIdx(idx)}
                                                className={`rounded-xl border px-2 py-2 text-left transition-colors ${
                                                    selected ? 'border-indigo-300 bg-indigo-50/40' : 'border-slate-200 bg-slate-50/40 hover:bg-slate-50'
                                                }`}
                                                title="Click for details"
                                            >
                                                <p className="text-[10px] font-bold text-slate-700">{MONTHS[(monthNum - 1) % 12]}</p>
                                                <div className="mt-2 h-24 flex flex-col justify-end gap-1">
                                                    <div className="h-2.5 rounded bg-emerald-200 overflow-hidden">
                                                        <div className="h-full bg-emerald-500" style={{ width: `${Math.max(0, Math.min(100, (income / maxV) * 100))}%` }} />
                                            </div>
                                                    <div className="h-2.5 rounded bg-rose-200 overflow-hidden">
                                                        <div className="h-full bg-rose-500" style={{ width: `${Math.max(0, Math.min(100, (expense / maxV) * 100))}%` }} />
                                        </div>
                                                </div>
                                                <p className={`mt-2 text-xs font-extrabold tabular-nums ${net >= 0 ? 'text-emerald-700' : 'text-rose-700'}`}>
                                                    {net >= 0 ? '+' : ''}{formatCurrencyString(net, { digits: 0 })}
                                                </p>
                                            </button>
                                    );
                                })}
                            </div>
                            );
                        })()}

                        {selectedTrendMonthIdx != null && (() => {
                            const last6 = selectHouseholdTrendMonths(householdBudgetEngine.months, trendsThroughMonth, 6);
                            const month = last6[selectedTrendMonthIdx];
                            if (!month) return null;
                            const monthNum = month.month ?? (month.monthIndex ?? 0) + 1;
                            const income = Math.max(0, effectiveMonthIncome(month));
                            const expense = Math.max(0, effectiveMonthExpense(month));
                            const net = income - expense;
                            const monthYear: number = Number((month as any).year) || currentYear;
                            const { start: rangeStart, end: rangeEnd } = financialMonthRangeFromKey({ year: monthYear, month: monthNum }, monthStartDay);
                            const categorySpending = new Map<string, number>();
                            const sourceTxs: any[] = getOriginalPurchaseBudgetTransactions(data) as any[];
                            sourceTxs
                                .filter((t: any) => countsAsExpenseForCashflowKpi(t) && (t.status ?? 'Approved') === 'Approved')
                                .forEach((t: any) => {
                                    if (!dateInRange(t.date, rangeStart, rangeEnd)) return;
                                    const allocations = getTransactionBudgetAllocations(t as any);
                                    allocations.forEach((allocation) => {
                                        const amountSar = txAmountSar({ ...t, amount: allocation.amount });
                                        if (!(amountSar > 0)) return;
                                        categorySpending.set(allocation.category, (categorySpending.get(allocation.category) || 0) + amountSar);
                                    });
                                });
                            const categoryEntries = Array.from(categorySpending.entries())
                                .map(([category, amountSar]) => ({ category, amountSar }))
                                .filter((x) => x.amountSar > 0)
                                .sort((a, b) => b.amountSar - a.amountSar)
                                .slice(0, 8);

                            return (
                                <div className="mt-4 rounded-2xl border border-slate-200 bg-slate-50/60 p-4">
                                    <div className="flex flex-wrap items-start justify-between gap-2">
                                        <div>
                                            <p className="text-sm font-bold text-slate-900">{MONTHS[(monthNum - 1) % 12]} snapshot</p>
                                            <p className="text-xs text-slate-600 mt-0.5">Actual-first; planned income used only when actual is missing. Expenses are ledger-only.</p>
                                </div>
                                        <span className={`text-xs font-extrabold tabular-nums ${net >= 0 ? 'text-emerald-700' : 'text-rose-700'}`}>
                                            Net {net >= 0 ? '+' : ''}{formatCurrencyString(net, { digits: 0 })}
                                        </span>
                                </div>
                                    <div className="mt-3 grid grid-cols-1 sm:grid-cols-3 gap-2 text-xs tabular-nums">
                                        <div className="rounded-xl border border-emerald-200 bg-white/80 px-3 py-2">
                                            <p className="text-[10px] font-semibold uppercase tracking-wide text-slate-500">Income</p>
                                            <p className="text-sm font-extrabold text-slate-900">{formatCurrencyString(income, { digits: 0 })}</p>
                            </div>
                                        <div className="rounded-xl border border-rose-200 bg-white/80 px-3 py-2">
                                            <p className="text-[10px] font-semibold uppercase tracking-wide text-slate-500">Expense</p>
                                            <p className="text-sm font-extrabold text-slate-900">{formatCurrencyString(expense, { digits: 0 })}</p>
                        </div>
                                        <div className="rounded-xl border border-slate-200 bg-white/80 px-3 py-2">
                                            <p className="text-[10px] font-semibold uppercase tracking-wide text-slate-500">Coverage</p>
                                            <p className="text-[11px] text-slate-600">How much of expense was covered by income.</p>
                                            <p className="text-sm font-extrabold text-slate-900">
                                                {expense > 0 ? `${Math.min(999, (income / expense) * 100).toFixed(0)}%` : '—'}
                                            </p>
                                        </div>
                                    </div>

                                    {categoryEntries.length > 0 && (
                                        <div className="mt-3">
                                            <p className="text-xs font-semibold text-slate-800 mb-2">Top spend categories (from transactions)</p>
                                            <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                                                {categoryEntries.map((c) => (
                                                    <div key={`cat-${c.category}`} className="rounded-xl border border-slate-200 bg-white/80 px-3 py-2 flex items-center justify-between gap-3">
                                                        <span className="text-xs font-semibold text-slate-700 truncate">{c.category}</span>
                                                        <span className="text-xs font-extrabold tabular-nums text-slate-900">{formatCurrencyString(c.amountSar, { digits: 0 })}</span>
                                                    </div>
                                                ))}
                                            </div>
                                        </div>
                                    )}
                                </div>
                            );
                        })()}
                    </div>
                )}

                {/* Seasonality (filtered to real spending buckets, not savings) */}
                {cashflowFocusTab === 'seasonality' && seasonalityPatterns.length > 0 && (
                    <div className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm">
                        <div className="flex items-start justify-between gap-2 mb-3">
                            <div>
                                <p className="text-sm font-bold text-slate-900">Seasonality patterns</p>
                                <p className="text-xs text-slate-600 mt-0.5">Only meaningful non-savings buckets are shown.</p>
                            </div>
                        </div>
                        <div className="space-y-3">
                            {seasonalityPatterns.slice(0, 10).map((pattern, idx) => (
                                <div
                                    key={`season-${idx}`}
                                    className={`rounded-xl border p-3 ${
                                        pattern.pattern === 'peak' ? 'border-rose-200 bg-rose-50/40' :
                                        pattern.pattern === 'trough' ? 'border-emerald-200 bg-emerald-50/40' :
                                        'border-slate-200 bg-slate-50/40'
                                    }`}
                                >
                                    <div className="flex items-start justify-between gap-3">
                                        <div className="min-w-0">
                                            <p className="text-sm font-semibold text-slate-900 truncate">
                                                {pattern.monthName} · {pattern.category}
                                            </p>
                                            <p className="text-xs text-slate-600 mt-0.5">
                                                {pattern.pattern === 'peak' ? 'Peak month' : pattern.pattern === 'trough' ? 'Low month' : 'Normal'} · {pattern.confidence} confidence
                                            </p>
                                        </div>
                                        <div className="text-right tabular-nums">
                                            <p className="text-sm font-extrabold text-slate-900">{formatCurrencyString(pattern.averageAmount, { digits: 0 })}</p>
                                            <p className={`text-xs font-semibold ${pattern.deviationPct >= 0 ? 'text-rose-600' : 'text-emerald-600'}`}>
                                                {pattern.deviationPct >= 0 ? '+' : ''}{pattern.deviationPct.toFixed(1)}%
                                            </p>
                                        </div>
                                    </div>
                                </div>
                            ))}
                        </div>
                    </div>
                )}

                <details className="mt-6 rounded-lg border border-slate-200 bg-slate-50">
                    <summary className="p-3 cursor-pointer text-sm font-medium text-slate-600">Advanced: monthly overrides & scenarios</summary>
                    <div className="p-3 pt-0 space-y-3">
                        <div className="flex flex-wrap gap-2">
                            {HOUSEHOLD_ENGINE_SAMPLE_SCENARIOS.map((scenario) => (
                                <button
                                    key={scenario.id}
                                    type="button"
                                    className={`px-3 py-1.5 rounded-lg border text-sm ${selectedScenario === scenario.id ? 'bg-primary text-white border-primary' : 'bg-white border-slate-200 text-slate-700'}`}
                                    onClick={() => {
                                        setSelectedScenario(scenario.id);
                                        setHouseholdAdults(scenario.defaults.adults);
                                        setHouseholdKids(scenario.defaults.kids);
                                        setHouseholdOverrides(scenario.overrides);
                                    }}
                                >
                                    {scenario.label}
                                </button>
                            ))}
                            <button type="button" className="px-3 py-1.5 rounded-lg border text-sm bg-white border-slate-200 text-slate-700" onClick={() => setSelectedScenario('custom')}>Custom</button>
                        </div>
                        <div className="overflow-x-auto">
                            <table className="min-w-full text-xs">
                                <thead>
                                    <tr className="text-slate-500 border-b"><th className="text-left py-1 pr-2">Month</th><th className="text-left py-1 pr-2">Salary</th><th className="text-left py-1 pr-2">Adults</th><th className="text-left py-1 pr-2">Kids</th></tr>
                                </thead>
                                <tbody>
                                    {MONTHS.map((label, idx) => {
                                        const month = idx + 1;
                                        const ov = householdOverrides.find((o) => o.month === month);
                                        const defaultSalary = (typeof expectedMonthlySalary === 'number' && expectedMonthlySalary > 0) ? expectedMonthlySalary : (suggestedMonthlySalary && suggestedMonthlySalary > 0 ? suggestedMonthlySalary : undefined);
                                        const displaySalary = ov?.salary !== undefined && ov?.salary !== null ? ov.salary : defaultSalary;
                                        return (
                                            <tr key={`hh-month-${month}`} className="border-b border-slate-100">
                                                <td className="py-1 pr-2">{label}</td>
                                                <td className="py-1 pr-2"><input type="number" min={0} step={100} value={displaySalary !== undefined && displaySalary !== null ? displaySalary : ''} onChange={(e) => updateMonthlyOverride(month, { salary: e.target.value === '' ? undefined : Number(e.target.value) })} placeholder={defaultSalary == null ? 'From income' : undefined} className="w-20 p-1 border rounded" /></td>
                                                <td className="py-1 pr-2"><input type="number" min={1} value={ov?.adults ?? householdAdults} onChange={(e) => updateMonthlyOverride(month, { adults: Math.max(1, Number(e.target.value) || 1) })} className="w-12 p-1 border rounded" /></td>
                                                <td className="py-1 pr-2"><input type="number" min={0} value={ov?.kids ?? householdKids} onChange={(e) => updateMonthlyOverride(month, { kids: Math.max(0, Number(e.target.value) || 0) })} className="w-12 p-1 border rounded" /></td>
                                            </tr>
                                        );
                                    })}
                                </tbody>
                            </table>
                        </div>
                    </div>
                </details>
            </SectionCard>
                </>
            )}
            </div>

            {portfolioInsightsReady && budgetInsightsRows.length > 0 && (
                <div className="section-card border-l-4 border-slate-400">
                    <h3 className="section-title text-base">Verified envelope headroom vs deficit</h3>
                    {budgetInsights.annualEvidenceMissing?<p role="status" className="text-sm text-slate-600">Not verified — complete monthly/annual approved limits and source attribution are required. Recorded subtotals do not establish available cash.</p>:<>
                    <p className="text-lg font-semibold">Net envelope variance: {formatCurrencyString(budgetInsights.netEnvelopeVariance,{digits:2})}</p>
                    <p>Unused category envelopes: {formatCurrencyString(budgetInsights.unusedEnvelope,{digits:2})} · over-budget deficits: {formatCurrencyString(budgetInsights.totalDeficit,{digits:2})}</p>
                    <p className="text-xs text-slate-600">Unspent limits are not cash, and positive net variance does not offset a category deficit without an explicitly confirmed eligible reallocation.</p></>}
                </div>
            )}

            <SectionCard title="Budget sharing" collapsible collapsibleSummary="Shared budgets">
                <div className="mb-3 rounded-lg border border-slate-200 bg-slate-50 p-3">
                    <p className="text-xs font-semibold uppercase tracking-wide text-slate-600">Sharing audit snapshot</p>
                    <div className="mt-2 grid grid-cols-2 sm:grid-cols-4 gap-2 text-sm">
                        <div><span className="text-slate-500">Shared budget rows:</span> <span className="font-semibold text-slate-800">{sharedBudgets.length}</span></div>
                        <div><span className="text-slate-500">Consumed scopes:</span> <span className="font-semibold text-slate-800">{sharedConsumedByOwnerCategory.size}</span></div>
                        <div><span className="text-slate-500">YTD scopes (Monthly):</span> <span className="font-semibold text-slate-800">{sharedConsumedYtdByOwnerCategory.size}</span></div>
                        <div><span className="text-slate-500">Prior-window scopes:</span> <span className="font-semibold text-slate-800">{sharedConsumedPreviousByOwnerCategory.size}</span></div>
                        <div><span className="text-slate-500">Last consumed sync:</span> <span className="font-semibold text-slate-800">{sharedConsumedSyncedAt ? new Date(sharedConsumedSyncedAt).toLocaleString() : 'Not synced yet'}</span></div>
                    </div>
                    <p className="mt-2 text-xs text-slate-500">Consumed totals include owner approved expenses plus approved collaborator shared transactions within shared category scope.</p>
                </div>
                {isAdmin ? (
                    <>
                        <div className="grid grid-cols-1 md:grid-cols-2 gap-4 items-end">
                            <div>
                                <label className="block text-sm font-medium text-gray-700 mb-1">Share with user email</label>
                                <input
                                    type="email"
                                    list="budgets-shareable-users"
                                    value={shareTargetEmail}
                                    onChange={(e) => setShareTargetEmail(e.target.value)}
                                    placeholder="user@example.com"
                                    className="input-base"
                                    autoComplete="email"
                                />
                                {shareableUsers.length > 0 && (
                                    <datalist id="budgets-shareable-users">
                                        {shareableUsers.map((u) => (
                                            <option key={u.id} value={u.email} />
                                        ))}
                                    </datalist>
                                )}
                                <p className="text-xs text-slate-500 mt-1">Enter the recipient&apos;s login email. They must already have a Finova account.</p>
                            </div>
                            <div>
                                <label className="block text-sm font-medium text-gray-700 mb-1">Category scope</label>
                                <select value={shareCategory} onChange={(e) => setShareCategory(e.target.value)} className="select-base">
                                    <option value="ALL">All budget categories</option>
                                    {Array.from(new Set((data?.budgets ?? []).map((b) => b.category))).map((cat) => (
                                        <option key={cat} value={cat}>{cat}</option>
                                    ))}
                                </select>
                            </div>
                        </div>
                        <div className="mt-3 flex flex-wrap gap-3 items-center">
                            <button type="button" onClick={handleShareBudget} className="btn-primary">Share budget</button>
                            <p className="text-xs text-slate-500">Only selected budget categories are shared with the specific users you choose. Accounts, assets, transactions, investments, and all other personal details remain private per-user.</p>
                        </div>
                    </>
                ) : (
                    <p className="text-sm text-slate-600">Only Admin can share budgets. Any budgets shared with you are listed below.</p>
                )}

                {governanceReady && sharedBudgetCards.length > 0 && (
                    <div className="mt-4 space-y-3">
                        <div className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-indigo-200/70 bg-gradient-to-r from-indigo-600/[0.07] via-violet-600/[0.08] to-fuchsia-600/[0.07] px-5 py-4 shadow-lg shadow-indigo-950/5 backdrop-blur-md ring-1 ring-white/60">
                            <div>
                                <p className="text-sm font-bold tracking-tight text-slate-900">Shared budgets in your view</p>
                                <p className="text-xs text-slate-600 mt-0.5">Same envelope logic and visuals as your cards — spending affects the owner&apos;s totals.</p>
                            </div>
                            <span className="text-xs font-bold px-3 py-1.5 rounded-full bg-white/90 border border-indigo-200/90 text-indigo-800 shadow-sm tabular-nums">{sharedBudgetCards.length} shared</span>
                        </div>
                        <div className="cards-grid grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-6 items-stretch">
                            {sharedBudgetCards.map((budget) => {
                                const owner = sharedBudgetOwnerByCardId.get(budget.id) || 'Owner';
                                const utilLabel = budget.monthlyAnnualEvidence ? (budget.monthlyAnnualEvidence.decision==='over'?'Critical':budget.monthlyAnnualEvidence.decision==='unverified'?'Watch':'Healthy') : budget.budgetEvidenceUnverified||budget.annualCapUnverified||budget.annualZeroCap ? 'Watch' : budget.utilizationLabel ?? 'Healthy';
                                const periodBadge =
                                    (budget.period ?? 'monthly') === 'yearly'
                                        ? 'Yearly total'
                                        : (budget.period ?? 'monthly') === 'weekly'
                                          ? 'Weekly'
                                          : (budget.period ?? 'monthly') === 'daily'
                                            ? 'Daily'
                                            : 'Monthly';
                                return (
                                    <article
                                        key={`shared-card-${budget.id}`}
                                        className="group flex h-full min-h-0 w-full flex-col text-left transition-transform duration-300 hover:-translate-y-1 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-offset-2 focus-visible:ring-primary/80"
                                        onClick={e=>{if(e.target instanceof Element&&e.currentTarget.contains(e.target)&&!e.target.closest('button,a,input,select,textarea,[role="button"]'))handleOwnPortfolioNavigate(budget);}}
                                    >
                                        <BudgetCardShell utilizationLabel={utilLabel} budgetTier={budget.budgetTier ?? 'Optional'}>
                                            <div className="flex min-h-0 flex-1 flex-col">
                                            <div className="flex shrink-0 gap-3 sm:gap-4">
                                                {!budget.monthlyAnnualEvidence&&!budget.budgetEvidenceUnverified&&!budget.annualCapUnverified&&!budget.annualZeroCap&&<BudgetUsageDial percentage={budget.percentage} utilizationLabel={utilLabel} size={58} />}
                                                <div className="min-w-0 flex-1">
                                                    <div className="flex flex-wrap items-start justify-between gap-x-2 gap-y-2">
                                                        <div className="min-w-0">
                                                            <p className="text-[10px] font-bold uppercase tracking-wider text-indigo-700">Shared by</p>
                                                            <p className="text-xs font-semibold text-slate-800 break-all leading-snug">{owner}</p>
                                                            <h4 className="mt-2 text-lg sm:text-xl font-bold tracking-tight text-slate-900 inline-flex items-center gap-1.5">
                                                                {budget.category}
                                                                <InfoHint text={getCategoryHint(budget.category)} placement="bottom" />
                                                            </h4>
                                                            <span className="mt-2 inline-flex items-center rounded-full border border-indigo-200/80 bg-indigo-50/90 px-2.5 py-0.5 text-[10px] font-bold uppercase tracking-wider text-indigo-900 shadow-sm">
                                                                {periodBadge}
                                                            </span>
                                                        </div>
                                                        <div className="flex shrink-0 flex-row flex-wrap items-center justify-end gap-1.5">
                                                            <span
                                                                className={`text-[10px] font-bold px-2.5 py-1 rounded-full border shadow-sm backdrop-blur-sm ${
                                                                    budget.budgetTier === 'Core'
                                                                        ? 'bg-indigo-100/90 text-indigo-950 border-indigo-200/80'
                                                                        : budget.budgetTier === 'Supporting'
                                                                          ? 'bg-sky-100/90 text-sky-950 border-sky-200/80'
                                                                          : 'bg-slate-100/90 text-slate-800 border-slate-200/80'
                                                                }`}
                                                            >
                                                                {budget.budgetTier ?? 'Optional'}
                                                            </span>
                                                            <span
                                                                className={`text-[10px] font-bold px-2.5 py-1 rounded-full shadow-md ${
                                                                    utilLabel === 'Critical'
                                                                        ? 'bg-gradient-to-r from-rose-600 to-orange-600 text-white'
                                                                        : utilLabel === 'Watch'
                                                                          ? 'bg-gradient-to-r from-amber-500 to-orange-500 text-white'
                                                                          : 'bg-gradient-to-r from-emerald-600 to-teal-600 text-white'
                                                                }`}
                                                            >
                                                                {budget.monthlyAnnualEvidence?.decision==='unverified'||budget.budgetEvidenceUnverified||budget.annualCapUnverified?'Not verified':budget.annualZeroCap?'Zero approved cap':utilLabel}
                                                            </span>
                                                        </div>
                                                    </div>
                                                </div>
                                            </div>

                                            <BudgetCardMetricsBlocks
                                                budget={budget}
                                                budgetView={budgetView}
                                                currentYear={currentYear}
                                                formatCurrencyString={formatCurrencyString}
                                                periodWindowLabel={periodWindowLabel}
                                            />
                                            <button type="button" className="mt-2 shrink-0 text-xs text-center text-primary font-semibold underline focus-visible:ring-2" onClick={e=>{e.stopPropagation();handleOwnPortfolioNavigate(budget);}}>View your transactions (read-only)</button>
                                            </div>
                                        </BudgetCardShell>
                                    </article>
                                );
                            })}
                        </div>
                    </div>
                )}
            </SectionCard>

            {isAdmin && (
                <SectionCard title="Admin: Approved Budgets & Shared Account Tracking" collapsible collapsibleSummary="Admin tracking">
                    <div className="mb-4 rounded-lg border border-indigo-200 bg-indigo-50/50 p-4">
                        <h3 className="text-sm font-semibold text-indigo-900 mb-3">Approved Budgets Overview</h3>
                        <p className="text-xs text-indigo-700 mb-3">To create or update many budgets at once, use <strong>Household Engine</strong> tab → <strong>Bulk add budgets</strong>.</p>

                        {/* Filters */}
                        <div className="flex flex-wrap items-center gap-3 mb-4">
                            <div className="flex items-center gap-2">
                                <label className="text-xs text-slate-600 font-medium">Month</label>
                                <input
                                    type="month"
                                    value={`${approvedOverviewYear}-${String(approvedOverviewMonth).padStart(2, '0')}`}
                                    onChange={(e) => {
                                        const [y, m] = e.target.value.split('-').map(Number);
                                        setApprovedOverviewYear(y);
                                        setApprovedOverviewMonth(m);
                                    }}
                                    className="p-1.5 border border-slate-300 rounded text-sm"
                                />
                            </div>
                            <div className="flex items-center gap-2">
                                <label className="text-xs text-slate-600 font-medium">Period</label>
                                <select
                                    value={approvedOverviewPeriodFilter}
                                    onChange={(e) => setApprovedOverviewPeriodFilter(e.target.value as typeof approvedOverviewPeriodFilter)}
                                    className="p-1.5 border border-slate-300 rounded text-sm"
                                >
                                    <option value="all">All</option>
                                    <option value="daily">Daily</option>
                                    <option value="weekly">Weekly</option>
                                    <option value="monthly">Monthly</option>
                                    <option value="yearly">Yearly</option>
                                </select>
                            </div>
                            <div className="flex items-center gap-2">
                                <label className="text-xs text-slate-600 font-medium">Tier</label>
                                <select
                                    value={approvedOverviewTierFilter}
                                    onChange={(e) => setApprovedOverviewTierFilter(e.target.value as typeof approvedOverviewTierFilter)}
                                    className="p-1.5 border border-slate-300 rounded text-sm"
                                >
                                    <option value="all">All</option>
                                    <option value="Core">Core</option>
                                    <option value="Supporting">Supporting</option>
                                    <option value="Optional">Optional</option>
                                </select>
                            </div>
                            <div className="flex items-center gap-2">
                                <label className="text-xs text-slate-600 font-medium">Category</label>
                                <input
                                    type="text"
                                    value={approvedOverviewSearch}
                                    onChange={(e) => setApprovedOverviewSearch(e.target.value)}
                                    placeholder="Search category..."
                                    className="p-1.5 border border-slate-300 rounded text-sm w-40"
                                />
                            </div>
                        </div>

                        <div className="grid grid-cols-1 md:grid-cols-4 gap-3 text-sm mb-4">
                            <div className="bg-white rounded-lg p-3 border border-indigo-100">
                                <span className="text-indigo-600 text-xs uppercase tracking-wide">Total Categories</span>
                                <p className="font-bold text-indigo-900 text-lg">{adminApprovedOverviewFiltered.length}</p>
                            </div>
                            <div className="bg-white rounded-lg p-3 border border-indigo-100">
                                <span className="text-indigo-600 text-xs uppercase tracking-wide">Total Budget Limit (mo equiv)</span>
                                <p className="font-bold text-indigo-900 text-lg">{formatCurrencyString(adminApprovedOverviewFiltered.reduce((sum, b) => sum + b.monthlyLimit, 0), { digits: 0 })}</p>
                            </div>
                            <div className="bg-white rounded-lg p-3 border border-indigo-100">
                                <span className="text-indigo-600 text-xs uppercase tracking-wide">Total Spent</span>
                                <p className="font-bold text-indigo-900 text-lg">{formatCurrencyString(adminApprovedOverviewFiltered.reduce((sum, b) => sum + b.spent, 0), { digits: 0 })}</p>
                            </div>
                            <div className="bg-white rounded-lg p-3 border border-indigo-100">
                                <span className="text-indigo-600 text-xs uppercase tracking-wide">Remaining</span>
                                <p className="font-bold text-indigo-900 text-lg">{formatCurrencyString(adminApprovedOverviewFiltered.reduce((sum, b) => {
                                    const yearly = isYearlyPeriodBudget(b);
                                    const lim = yearly ? Number(b.limit) || 0 : b.monthlyLimit;
                                    const spent = yearly ? (b.spentYtd ?? b.spent) : b.spent;
                                    return sum + (lim - spent);
                                }, 0), { digits: 0 })}</p>
                            </div>
                        </div>

                        {adminApprovedOverviewFiltered.length > 0 && (
                            <div className="overflow-x-auto rounded-lg border border-slate-200 bg-white">
                                <table className="min-w-full text-sm">
                                    <thead className="bg-slate-50">
                                        <tr>
                                            <th className="px-3 py-2 text-left font-medium text-slate-700">Category</th>
                                            <th className="px-3 py-2 text-left font-medium text-slate-700">Period</th>
                                            <th className="px-3 py-2 text-left font-medium text-slate-700">Tier</th>
                                            <th className="px-3 py-2 text-right font-medium text-slate-700">Limit</th>
                                            <th className="px-3 py-2 text-right font-medium text-slate-700">Spent</th>
                                            <th className="px-3 py-2 text-right font-medium text-slate-700">Remaining</th>
                                            <th className="px-3 py-2 text-center font-medium text-slate-700">Utilization</th>
                                            <th className="px-3 py-2 text-center font-medium text-slate-700">Actions</th>
                                        </tr>
                                    </thead>
                                    <tbody>
                                        {adminApprovedOverviewFiltered.map((b) => {
                                            const isYearly = isYearlyPeriodBudget(b);
                                            const spentDisplay = isYearly ? (b.spentYtd ?? b.spent) : b.spent;
                                            const limitForRemain = isYearly ? Number(b.limit) || 0 : b.monthlyLimit;
                                            const remaining = limitForRemain - spentDisplay;
                                            const percentage = b.percentage ?? (limitForRemain > 0 ? (spentDisplay / limitForRemain) * 100 : 0);
                                            const periodLabel = isYearly ? 'Yearly' : (b.period ?? 'monthly') === 'weekly' ? 'Weekly' : (b.period ?? 'monthly') === 'daily' ? 'Daily' : 'Monthly';
                                            const limitWithUnit = isYearly
                                                ? `${formatCurrencyString(b.limit, { digits: 0 })}/yr`
                                                : (b.period ?? 'monthly') === 'weekly'
                                                ? `${formatCurrencyString(b.limit, { digits: 0 })}/wk`
                                                : (b.period ?? 'monthly') === 'daily'
                                                ? `${formatCurrencyString(b.limit, { digits: 0 })}/day`
                                                : `${formatCurrencyString(b.limit, { digits: 0 })}/mo`;
                                            const canEditRemove = !b.id.startsWith('synthetic-') && !b.id.startsWith('approved-request-');
                                            return (
                                                <tr key={`admin-budget-${b.id}`} className="border-t border-slate-100">
                                                    <td className="px-3 py-2 font-medium text-slate-900">
                                                        <span className="inline-flex items-center gap-1">{b.category}<InfoHint text={getCategoryHint(b.category)} placement="bottom" /></span>
                                                    </td>
                                                    <td className="px-3 py-2">
                                                        <span className="text-xs px-2 py-0.5 rounded bg-slate-100 text-slate-700">{periodLabel}</span>
                                                    </td>
                                                    <td className="px-3 py-2">
                                                        <span className={`text-xs px-2 py-0.5 rounded ${b.budgetTier === 'Core' ? 'bg-indigo-100 text-indigo-800' : b.budgetTier === 'Supporting' ? 'bg-cyan-100 text-cyan-800' : 'bg-slate-100 text-slate-700'}`}>
                                                            {b.budgetTier}
                                                        </span>
                                                    </td>
                                                    <td className="px-3 py-2 text-right tabular-nums">{limitWithUnit}</td>
                                                    <td className="px-3 py-2 text-right tabular-nums">{formatCurrencyString(spentDisplay, { digits: 0 })}{isYearly ? <span className="text-[10px] text-slate-400 ml-0.5">YTD</span> : null}</td>
                                                    <td className={`px-3 py-2 text-right tabular-nums ${remaining >= 0 ? 'text-emerald-600' : 'text-rose-600'}`}>
                                                        {remaining >= 0 ? formatCurrencyString(remaining, { digits: 0 }) : `-${formatCurrencyString(Math.abs(remaining), { digits: 0 })}`}
                                                    </td>
                                                    <td className="px-3 py-2 text-center">
                                                        <div className="flex items-center justify-center gap-2">
                                                            <div className="w-16 h-2 bg-slate-200 rounded-full overflow-hidden">
                                                                <div className={`h-full ${percentage > 100 ? 'bg-rose-500' : percentage > 90 ? 'bg-amber-500' : 'bg-emerald-500'}`} style={{ width: `${Math.min(percentage, 100)}%` }} />
                                                            </div>
                                                            <span className={`text-xs ${percentage > 100 ? 'text-rose-600 font-medium' : percentage > 90 ? 'text-amber-600' : 'text-slate-600'}`}>
                                                                {percentage.toFixed(0)}%
                                                            </span>
                                                        </div>
                                                    </td>
                                                    <td className="px-3 py-2 text-center">
                                                        {canEditRemove ? (
                                                            <div className="flex items-center justify-center gap-1">
                                                                <button
                                                                    type="button"
                                                                    onClick={() => handleOpenModal({ ...b, limit: b.displayLimit })}
                                                                    className="p-1.5 text-slate-500 hover:text-indigo-600 rounded"
                                                                    title="Edit"
                                                                >
                                                                    <PencilIcon className="h-4 w-4" />
                                                                </button>
                                                                <button
                                                                    type="button"
                                                                    onClick={() => { if (window.confirm(`Remove budget "${b.category}" for ${MONTHS[b.month - 1]} ${b.year}?`)) deleteBudget(b.category, b.month, b.year); }}
                                                                    className="p-1.5 text-slate-500 hover:text-rose-600 rounded"
                                                                    title="Remove"
                                                                >
                                                                    <TrashIcon className="h-4 w-4" />
                                                                </button>
                                                            </div>
                                                        ) : (
                                                            <span className="text-xs text-slate-400">—</span>
                                                        )}
                                                    </td>
                                                </tr>
                                            );
                                        })}
                                    </tbody>
                                </table>
                            </div>
                        )}
                        {adminApprovedOverviewFiltered.length === 0 && (
                            <p className="text-sm text-slate-500 py-3">No budgets match the selected filters for {MONTHS[approvedOverviewMonth - 1]} {approvedOverviewYear}. Adjust filters or use Household Engine → Bulk add budgets.</p>
                        )}
                    </div>

                    <div className="mb-4 rounded-lg border border-emerald-200 bg-emerald-50/50 p-4">
                        <h3 className="text-sm font-semibold text-emerald-900 mb-2">Shared Account Transaction Tracking</h3>
                        <p className="text-xs text-emerald-700 mb-3">
                            Transactions from shared accounts that affect shared budgets are tracked below. Approved transactions are deducted from budget totals.
                        </p>
                        <div className="grid grid-cols-1 md:grid-cols-3 gap-3 text-sm mb-4">
                            <div className="bg-white rounded-lg p-3 border border-emerald-100">
                                <span className="text-emerald-600 text-xs uppercase tracking-wide">Approved Shared Tx</span>
                                <p className="font-bold text-emerald-900 text-lg">
                                    {ownerSharedTransactions.filter(tx => (tx.status ?? 'Approved') === 'Approved').length}
                                </p>
                            </div>
                            <div className="bg-white rounded-lg p-3 border border-emerald-100">
                                <span className="text-emerald-600 text-xs uppercase tracking-wide">Pending Shared Tx</span>
                                <p className="font-bold text-emerald-900 text-lg">
                                    {ownerSharedTransactions.filter(tx => (tx.status ?? 'Approved') === 'Pending').length}
                                </p>
                            </div>
                            <div className="bg-white rounded-lg p-3 border border-emerald-100">
                                <span className="text-emerald-600 text-xs uppercase tracking-wide">Total from Shared</span>
                                <p className="font-bold text-emerald-900 text-lg">
                                    {formatCurrencyString(
                                        ownerSharedTransactions
                                            .filter(tx => (tx.status ?? 'Approved') === 'Approved')
                                            .reduce((sum, tx) => sum + txAmountSar(tx), 0),
                                        { digits: 0 }
                                    )}
                                </p>
                            </div>
                        </div>

                        {ownerSharedTransactions.length > 0 && (
                            <div className="overflow-x-auto rounded-lg border border-slate-200 bg-white">
                                <table className="min-w-full text-sm">
                                    <thead className="bg-slate-50">
                                        <tr>
                                            <th className="px-3 py-2 text-left font-medium text-slate-700">Date</th>
                                            <th className="px-3 py-2 text-left font-medium text-slate-700">Category</th>
                                            <th className="px-3 py-2 text-left font-medium text-slate-700">Contributor</th>
                                            <th className="px-3 py-2 text-left font-medium text-slate-700">Status</th>
                                            <th className="px-3 py-2 text-right font-medium text-slate-700">Amount</th>
                                            <th className="px-3 py-2 text-center font-medium text-slate-700">Deducted</th>
                                        </tr>
                                    </thead>
                                    <tbody>
                                        {ownerSharedTransactions
                                            .sort((a, b) => new Date(b.transaction_date || b.date).getTime() - new Date(a.transaction_date || a.date).getTime())
                                            .map((tx, idx) => {
                                                const isApproved = (tx.status ?? 'Approved') === 'Approved';
                                                const isPending = (tx.status ?? 'Approved') === 'Pending';
                                                return (
                                                    <tr key={`shared-tx-${tx.id || idx}`} className="border-t border-slate-100">
                                                        <td className="px-3 py-2">{new Date(tx.transaction_date || tx.date).toLocaleDateString()}</td>
                                                        <td className="px-3 py-2 font-medium text-slate-900">{tx.budget_category}</td>
                                                        <td className="px-3 py-2">{tx.contributor_email || tx.contributor_user_id || 'Contributor'}</td>
                                                        <td className="px-3 py-2">
                                                            <span className={`text-xs px-2 py-0.5 rounded ${isApproved ? 'bg-emerald-100 text-emerald-700' : isPending ? 'bg-amber-100 text-amber-700' : 'bg-rose-100 text-rose-700'}`}>
                                                                {tx.status ?? 'Approved'}
                                                            </span>
                                                        </td>
                                                        <td className="px-3 py-2 text-right tabular-nums font-medium">{formatCurrencyString(txAmountSar(tx), { digits: 0 })}</td>
                                                        <td className="px-3 py-2 text-center">
                                                            <span className={`text-xs ${isApproved ? 'text-emerald-600 font-medium' : 'text-slate-400'}`}>
                                                                {isApproved ? 'Yes' : 'No'}
                                                            </span>
                                                        </td>
                                                    </tr>
                                                );
                                            })}
                                    </tbody>
                                </table>
                            </div>
                        )}
                    </div>
                </SectionCard>
            )}

            {(ownerSharedTransactions.length > 0 || mySharedBudgetTransactions.length > 0) && (
                <SectionCard title="Shared Budget Transactions" collapsible collapsibleSummary="Shared tx" defaultExpanded>
                    <div className="mb-4">
                        <p className="text-xs text-slate-500 mb-3">
                            Default view is the <strong>current calendar month</strong>. Use the month filter to view history. Track all transactions from shared accounts affecting your budgets; approved transactions are deducted from budget totals.
                        </p>
                        
                        {/* Filters */}
                        <div className="flex flex-wrap items-center gap-3 mb-3">
                            <div className="flex items-center gap-2">
                                <label className="text-xs text-slate-600 font-medium">Month:</label>
                                <input
                                    type="month"
                                    value={sharedTxMonthFilter}
                                    onChange={(e) => setSharedTxMonthFilter(e.target.value)}
                                    className="p-1.5 border border-slate-300 rounded text-sm"
                                />
                                <button
                                    type="button"
                                    onClick={() => setSharedTxMonthFilter(currentCalendarMonthIso())}
                                    className="text-xs px-2 py-1 bg-slate-100 hover:bg-slate-200 rounded text-slate-600"
                                >
                                    Current
                                </button>
                            </div>
                            
                            <div className="flex items-center gap-2">
                                <label className="text-xs text-slate-600 font-medium">Status:</label>
                                <select
                                    value={sharedTxStatusFilter}
                                    onChange={(e) => setSharedTxStatusFilter(e.target.value as 'All' | 'Approved' | 'Pending' | 'Rejected')}
                                    className="p-1.5 border border-slate-300 rounded text-sm"
                                >
                                    <option value="All">All</option>
                                    <option value="Approved">Approved</option>
                                    <option value="Pending">Pending</option>
                                    <option value="Rejected">Rejected</option>
                                </select>
                            </div>
                            
                            <div className="flex items-center gap-2">
                                <label className="text-xs text-slate-600 font-medium">Category:</label>
                                <select
                                    value={sharedTxCategoryFilter}
                                    onChange={(e) => setSharedTxCategoryFilter(e.target.value)}
                                    className="p-1.5 border border-slate-300 rounded text-sm"
                                >
                                    <option value="All">All Categories</option>
                                    {[...new Set([...ownerSharedTransactions, ...mySharedBudgetTransactions].map(tx => tx.budget_category).filter(Boolean))].sort().map(cat => (
                                        <option key={cat} value={cat}>{cat}</option>
                                    ))}
                                </select>
                            </div>
                        </div>
                        
                        {/* Stats Cards */}
                        {(() => {
                            const monthRange = calendarMonthRangeFromIsoKey(sharedTxMonthFilter);
                            const filteredTxs = (ownerSharedTransactions.length > 0 ? ownerSharedTransactions : mySharedBudgetTransactions).filter((tx) => {
                                const txDay = String(tx.transaction_date || tx.date || '').slice(0, 10);
                                const matchesMonth =
                                    !monthRange || (txDay.length === 10 && dateInRange(txDay, monthRange.start, monthRange.end));
                                const matchesStatus = sharedTxStatusFilter === 'All' || (tx.status ?? 'Approved') === sharedTxStatusFilter;
                                const matchesCategory = sharedTxCategoryFilter === 'All' || tx.budget_category === sharedTxCategoryFilter;
                                return matchesMonth && matchesStatus && matchesCategory;
                            });
                            
                            const approvedTotal = filteredTxs
                                .filter(tx => (tx.status ?? 'Approved') === 'Approved')
                                .reduce((sum, tx) => sum + txAmountSar(tx), 0);
                            const pendingTotal = filteredTxs
                                .filter(tx => (tx.status ?? 'Approved') === 'Pending')
                                .reduce((sum, tx) => sum + txAmountSar(tx), 0);
                            
                            return (
                                <>
                                    <div className="grid grid-cols-2 md:grid-cols-4 gap-2 mb-4">
                                        <div className="bg-emerald-50 rounded-lg p-2 border border-emerald-100">
                                            <span className="text-emerald-600 text-xs uppercase tracking-wide">Approved</span>
                                            <p className="font-bold text-emerald-900 text-lg">{formatCurrencyString(approvedTotal, { digits: 0 })}</p>
                                            <span className="text-xs text-emerald-600">{filteredTxs.filter(tx => (tx.status ?? 'Approved') === 'Approved').length} transactions</span>
                                        </div>
                                        <div className="bg-amber-50 rounded-lg p-2 border border-amber-100">
                                            <span className="text-amber-600 text-xs uppercase tracking-wide">Pending</span>
                                            <p className="font-bold text-amber-900 text-lg">{formatCurrencyString(pendingTotal, { digits: 0 })}</p>
                                            <span className="text-xs text-amber-600">{filteredTxs.filter(tx => (tx.status ?? 'Approved') === 'Pending').length} transactions</span>
                                        </div>
                                        <div className="bg-slate-50 rounded-lg p-2 border border-slate-100">
                                            <span className="text-slate-600 text-xs uppercase tracking-wide">Total Transactions</span>
                                            <p className="font-bold text-slate-900 text-lg">{filteredTxs.length}</p>
                                            <span className="text-xs text-slate-600">Showing filtered</span>
                                        </div>
                                        <div className="bg-primary/5 rounded-lg p-2 border border-primary/10">
                                            <span className="text-primary text-xs uppercase tracking-wide">Deducted from Budget</span>
                                            <p className="font-bold text-primary text-lg">{formatCurrencyString(approvedTotal, { digits: 0 })}</p>
                                            <span className="text-xs text-primary/80">Approved only</span>
                                        </div>
                                    </div>
                                    
                                    <div className="overflow-x-auto rounded-lg border border-slate-200">
                                        <table className="min-w-full text-sm">
                                            <thead className="bg-slate-50">
                                                <tr>
                                                    <th className="px-3 py-2 text-left font-medium text-slate-700">Date</th>
                                                    <th className="px-3 py-2 text-left font-medium text-slate-700">Category</th>
                                                    <th className="px-3 py-2 text-left font-medium text-slate-700">Contributor</th>
                                                    <th className="px-3 py-2 text-left font-medium text-slate-700">Description</th>
                                                    <th className="px-3 py-2 text-center font-medium text-slate-700">Status</th>
                                                    <th className="px-3 py-2 text-center font-medium text-slate-700">Deducted</th>
                                                    <th className="px-3 py-2 text-right font-medium text-slate-700">Amount</th>
                                                </tr>
                                            </thead>
                                            <tbody>
                                                {filteredTxs.length > 0 ? (
                                                    filteredTxs.sort((a, b) => new Date(b.transaction_date || b.date).getTime() - new Date(a.transaction_date || a.date).getTime()).map((tx, idx) => {
                                                        const isApproved = (tx.status ?? 'Approved') === 'Approved';
                                                        const isPending = (tx.status ?? 'Approved') === 'Pending';
                                                        return (
                                                            <tr key={`${tx.source_transaction_id || idx}`} className="border-t border-slate-100 hover:bg-slate-50">
                                                                <td className="px-3 py-2">{new Date(tx.transaction_date || tx.date).toLocaleDateString()}</td>
                                                                <td className="px-3 py-2 font-medium text-slate-900">{tx.budget_category}</td>
                                                                <td className="px-3 py-2">{tx.contributor_email || tx.contributor_user_id || 'Contributor'}</td>
                                                                <td className="px-3 py-2 text-slate-500">{tx.description || '—'}</td>
                                                                <td className="px-3 py-2 text-center">
                                                                    <span className={`text-xs px-2 py-0.5 rounded font-medium ${isApproved ? 'bg-emerald-100 text-emerald-700' : isPending ? 'bg-amber-100 text-amber-700' : 'bg-rose-100 text-rose-700'}`}>
                                                                        {tx.status ?? 'Approved'}
                                                                    </span>
                                                                </td>
                                                                <td className="px-3 py-2 text-center">
                                                                    <span className={`text-xs ${isApproved ? 'text-emerald-600 font-medium' : 'text-slate-400'}`}>
                                                                        {isApproved ? 'Yes' : 'No'}
                                                                    </span>
                                                                </td>
                                                                <td className="px-3 py-2 text-right tabular-nums font-medium">{formatCurrencyString(txAmountSar(tx), { digits: 0 })}</td>
                                                            </tr>
                                                        );
                                                    })
                                                ) : (
                                                    <tr>
                                                        <td colSpan={7} className="px-3 py-4 text-center text-slate-500">No transactions found for selected filters</td>
                                                    </tr>
                                                )}
                                            </tbody>
                                        </table>
                                    </div>
                                </>
                            );
                        })()}
                    </div>
                </SectionCard>
            )}

            <div className="rounded-xl border border-slate-200/90 bg-gradient-to-r from-slate-50/95 via-white/90 to-indigo-50/50 px-4 py-3 text-xs text-slate-700 shadow-sm">
                <div className="flex flex-wrap items-center gap-x-4 gap-y-2">
                    <span className="font-bold uppercase tracking-wide text-slate-800">Data scope</span>
                    <span>
                        <span className="text-slate-500">View:</span> <span className="font-semibold text-slate-900">{budgetView}</span>
                    </span>
                    <span className="tabular-nums">
                        <span className="text-slate-500">Window:</span>{' '}
                        <span className="font-semibold text-slate-900">{periodWindowLabel}</span>
                    </span>
                    <span className="tabular-nums">
                        <span className="text-slate-500">Financial month starts:</span>{' '}
                        <span className="font-semibold text-slate-900">day {monthStartDay}</span>
                    </span>
                    <span>
                        <span className="text-slate-500">Display currency:</span>{' '}
                        <span className="font-semibold text-slate-900">{displayCurrency}</span>
                    </span>
                    {auth?.user?.id && (sharedTotalsSyncing || !governanceReady) ? (
                        <span className="inline-flex items-center gap-1.5 rounded-lg bg-amber-50 px-2 py-1 font-semibold text-amber-900 ring-1 ring-amber-200/80">
                            <span className="h-2 w-2 animate-pulse rounded-full bg-amber-500" aria-hidden />
                            {governanceReady ? 'Refreshing shared totals…' : 'Syncing permissions…'}
                        </span>
                    ) : null}
                    <InfoHint text="Totals use approved expenses only, converted to SAR at your app FX rate (transaction splits respected). Shared-budget cards use the same date window via owner consumed totals when synced. Unpaid installments count on their due dates." />
                </div>
            </div>

            <div
                id="budget-category-cards"
                className="cards-grid grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-6 items-stretch"
            >
                {visibleBudgetCards.map((budget) => (
                    <BudgetOwnPortfolioCard
                        key={budget.id}
                        budget={budget}
                        dataBudgetCategory={budget.category}
                        budgetView={budgetView}
                        currentYear={currentYear}
                        periodWindowLabel={periodWindowLabel}
                        expanded={Boolean(expandedCards[budget.id])}
                        getCategoryHint={getCategoryHint}
                        formatCurrencyString={formatCurrencyString}
                        onNavigateToTransactions={handleOwnPortfolioNavigate}
                        onToggleExpand={toggleBudgetCardSize}
                        onEdit={handleOwnPortfolioEdit}
                        onDelete={handleOwnPortfolioDelete}
                        onBorrowFromNextMonth={undefined}
                        canDelete={canManageBudgets}
                    />
                ))}
            </div>
            {hasMoreBudgetCards ? (
                <div className="mt-4 flex justify-center">
                    <button
                        type="button"
                        className="rounded-xl border border-slate-200 bg-white px-4 py-2 text-sm font-semibold text-slate-800 shadow-sm hover:bg-slate-50"
                        onClick={() =>
                            setBudgetCardsVisibleCount((n) =>
                                Math.min(orderedBudgetData.length, n + BUDGET_CARDS_PAGE_SIZE),
                            )
                        }
                    >
                        Show more categories ({orderedBudgetData.length - budgetCardsVisibleCount} remaining)
                    </button>
                </div>
            ) : null}
             {governanceReady && budgetData.length === 0 && (
                <div className="text-center py-14 px-6 rounded-3xl border border-dashed border-slate-300/90 bg-gradient-to-b from-slate-50 via-white to-indigo-50/30 shadow-[inset_0_1px_0_rgba(255,255,255,0.9)]">
                    <p className="text-slate-600 font-medium">No budgets set for this month.</p>
                    <p className="mt-1 text-sm text-slate-500">Budgets are never created automatically — use Add budget or Copy last month when you are ready.</p>
                    {setActivePage && (
                        <p className="mt-2 text-sm text-slate-600">
                            Add a budget above, or{' '}
                            <button type="button" onClick={() => setActivePage('Transactions')} className="text-primary font-medium hover:underline inline-flex items-center gap-1.5">
                                <CreditCardIcon className="h-4 w-4" />
                                track spending in Cash Flow
                            </button>
                            {' '}to compare later on the Plan page.
                        </p>
                    )}
                </div>
            )}

            <BudgetModal isOpen={isModalOpen} onClose={() => setIsModalOpen(false)} onSave={handleSaveBudget} budgetToEdit={budgetToEdit} currentMonth={currentMonth} currentYear={currentYear} />
            {suggestedAdjustments && (
                <Modal isOpen onClose={() => { trackSuggestionFeedback('budget-suggested-adjustments', 'Budgets', false); setSuggestedAdjustments(null); }} title="Suggested budget adjustments">
                    <p className="text-sm text-slate-600 mb-4">Based on your spending history. Apply to update limits.</p>
                    <ul className="space-y-2 mb-4 max-h-64 overflow-y-auto">
                        {suggestedAdjustments.map(({ orig, proposed }) => (
                            <li key={orig.id ?? orig.category} className="flex justify-between items-center text-sm">
                                <span className="font-medium">{orig.category}</span>
                                <span>
                                    <span className="text-slate-500 line-through">{formatCurrencyString(orig.limit)}</span>
                                    {' → '}
                                    <span className="text-emerald-600 font-medium">{formatCurrencyString(proposed.limit)}</span>
                                </span>
                            </li>
                        ))}
                    </ul>
                    <div className="flex gap-2 justify-end">
                        <button type="button" onClick={() => { trackSuggestionFeedback('budget-suggested-adjustments', 'Budgets', false); setSuggestedAdjustments(null); }} className="px-4 py-2 border border-slate-300 rounded-lg text-sm hover:bg-slate-50">Cancel</button>
                        <button type="button" disabled className="px-4 py-2 bg-slate-300 rounded-lg text-sm">Preview only — apply through verified reallocation</button>
                    </div>
                </Modal>
            )}
        </PageLayout>
    );
};

export default Budgets;
