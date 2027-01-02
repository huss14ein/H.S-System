import HistoricalCardAnchorRecoveryPanel from "../components/reconciliation/HistoricalCardAnchorRecoveryPanel";
import LegacyPayrollCorrectionPanel from "../components/LegacyPayrollCorrectionPanel";
import BudgetPeriodRegister from '../components/BudgetPeriodRegister';
import BudgetPeriodPicker from '../components/BudgetPeriodPicker';
import type {BudgetPeriodIntent} from '../services/budgetPeriodAttribution';
import {missingEnvelopeRegistrations} from '../services/transactionBudgetRegistration';
import {useCurrentActiveSalaryPlan,useDatedSalaryCategoryPolicy} from '../hooks/useCurrentActiveSalaryPlan';
import {detailedBudgetCategoryGuide} from '../services/budgetCategoryGuide';
import RecordedExpenseClassificationReview from '../components/RecordedExpenseClassificationReview';
import CrossScopeRefundAuthorityPanel from '../components/CrossScopeRefundAuthorityPanel';
import {currentRiyadhRecordDate} from '../services/recordConfirmBridge';
import ManualLedgerAuditPanel from '../components/ManualLedgerAuditPanel';
import {hasRetirementMixedAccounting} from '../services/retirementMixedBudget';
import IssuerRefundInventory from '../components/IssuerRefundInventory';
import ReimbursementTracker from '../components/ReimbursementTracker';
import OriginalRefundRegister from '../components/OriginalRefundRegister';
import RecurringBillPanel from '../components/recurring/RecurringBillPanel';
import {isExpectedOnlyRecurringExpense} from '../services/recurringBillObservation';
import {useSourceNativeRecovery} from '../hooks/useSourceNativeRecovery';
import {SourceNativeRecoveryPanel} from '../components/SourceNativeRecoveryPanel';
import RajhiCardPeerLedgerPanel from '../components/RajhiCardPeerLedgerPanel';
import CompleteBankEconomicSourcePanel from '../components/accounts/CompleteBankEconomicSourcePanel';
import React, { useMemo, useState, useContext, useEffect, useCallback } from 'react';
import { DataContext } from '../context/DataContext';
import { Transaction, Account, Budget, Page, UserRole, RecurringTransaction } from '../types';
import Card from '../components/Card';
import NativeBankStatementLedgerPanel from '../components/NativeBankStatementLedgerPanel';
import ThirdPartyReimbursementsPanel from '../components/ThirdPartyReimbursementsPanel';
import ExceptionalMovementReviewPanel from '../components/ExceptionalMovementReviewPanel';
import Modal from '../components/Modal';
import PageLayout from '../components/PageLayout';
import SectionCard from '../components/SectionCard';
import { PencilIcon } from '../components/icons/PencilIcon';
import { TrashIcon } from '../components/icons/TrashIcon';
import AIAdvisor from '../components/AIAdvisor';
import { useFormatCurrency } from '../hooks/useFormatCurrency';
import ExpenseBreakdownChart from '../components/charts/ExpenseBreakdownChart';
import { getAICategorySuggestion } from '../services/geminiService';
import { useAI } from '../context/AiContext';
import { SparklesIcon } from '../components/icons/SparklesIcon';
import InfoHint from '../components/InfoHint';
import { StatementIcons } from '../constants/statementIcons';
import { supabase } from '../services/supabaseClient';
import { encodeInstallmentPaymentNote } from '../services/installments/installmentLinkNote';
import { AuthContext } from '../context/AuthContext';
import { useSelfLearning } from '../context/SelfLearningContext';
import { useConfirmAction } from '../hooks/useConfirmAction';
import {
  summarizeApplyRecurringForConfirm,
  summarizeRecurringForConfirm,
} from '../utils/recordConfirmMessages';
import { fetchSharedAccountsForMe } from '../services/sharedAccountsRpc';
import { fetchPendingTransactionsForAdmin, invalidatePendingTransactionsCache } from '../services/pendingTransactionsRpc';
import {
    validateTransactionRequiredFields,
    findDuplicateTransactions,
} from '../services/dataQuality';
import {
    countsAsExpenseForCashflowKpi,
    countsAsIncomeForCashflowKpi,
    isInternalTransferTransaction,
    isSourceMovementClassificationHeld,
} from '../services/transactionFilters';
import { isReconciliationLedgerCategory } from '../services/reconciliation/constants';
import { isTransferLeg } from '../services/reconciliation/transferSafety';
import { toast } from '../context/ToastContext';
import { validateSplitTotal } from '../services/transactionIntelligence';
import { encodeNoteWithSplits } from '../services/transactionSplitNote';
import { bookedMinorUnits } from '../services/transactionBudgetAllocations';
import { aggregatePersonalBudgetSpendEvidenceSar, bookedAmountToSarMinor } from '../services/budgetSpendMath';
import { evaluateStrictBudgetDecision } from '../services/strictBudgetEvidenceDecision';
import {
    buildTransactionBudgetConfirmWarning,
    evaluateTransactionBudgetCoverageState,
    getTransactionBudgetSubmitBlockReason,
} from '../services/transactionBudgetCoverage';
import {
    buildNormalizedSpendLookup,
    resolveBudgetCategoryHeadroom,
    spendFromNormalizedLookup,
    ytdRangeForFinancialMonth,
} from '../services/budgetOverspendGate';
import { normalizeBudgetCategoryKey } from '../utils/budgetPeriod';
import { useCurrency } from '../context/CurrencyContext';
import { toSAR, fromSAR } from '../utils/currencyMath';
import { usePageDeferredData } from '../context/PageDeferredDataContext';
import { useCanonicalSpotFx, useDashboardCanonicalMetrics } from '../hooks/useCanonicalFinancialMetrics';
import { useDebouncedValue } from '../hooks/useDebouncedValue';
import { financialMonthNetCashflowSar } from '../services/dashboardKpiSnapshot';
import { getPersonalAccounts, getScopedCashTransactions } from '../utils/wealthScope';
import { filterTransactionsForLedgerView, filterTransactionsForLedgerExport, parseFilterByBudgetPageAction, ledgerDateRangeForFilters, formatLedgerDateYmd, budgetDrillDownDateRange, defaultLedgerMonthMode, initialLedgerMonthIso } from '../utils/transactionLedgerFilters';
import { scheduleClearPageAction } from '../utils/scheduleClearPageAction';
import { accountBookCurrency, transactionBookCurrency } from '../utils/cashAccountDisplay';
import { exportCashTransactionsToCsv } from '../services/reportingEngine';
import { computeMonthlyCashflowKpisSar } from '../services/financeTruth';
import {
    financialMonthKey,
    financialMonthRangeFromKey,
    financialMonthLabel,
    resolveMonthStartDayFromData,
    DEFAULT_FINANCIAL_MONTH_START_DAY,
    calendarMonthRangeFromIsoKey,
    currentCalendarMonthIso,
    currentFinancialMonthIso,
    budgetsForFinancialMonthView,
    parseCalendarDateLocal,
    addMonthsToKey,
} from '../utils/financialMonth';
import {
    budgetCardCategoryNames,
    coerceBudgetCategorySelection,
    matchBudgetCardCategory,
} from '../utils/budgetCardCategories';
import { sortByNewestFirst } from '../utils/sortRecency';
import { summarizeIncomeTaxonomy } from '../services/incomeTaxonomy';
import { computeIncomeStability } from '../services/incomeStability';

function startOfUtcDayFromYmd(ymd: string): Date {
    const [y, m, d] = ymd.split('-').map(Number);
    return new Date(y, (m || 1) - 1, d || 1, 0, 0, 0, 0);
}

function endOfUtcDayFromYmd(ymd: string): Date {
    const [y, m, d] = ymd.split('-').map(Number);
    return new Date(y, (m || 1) - 1, d || 1, 23, 59, 59, 999);
}

/**
 * Income-specific categories. Do not include "Transfer" / "Transfers": those labels are reserved for
 * internal account moves and are excluded from cashflow KPIs (`isInternalTransferTransaction` in
 * `transactionFilters.ts`), so offering them here would suggest income that never appears in KPIs.
 */
const INCOME_CATEGORIES = ['Salary', 'Bonus', 'Investment Income', 'Freelance', 'Rental Income', 'Other Income'];
const TRANSACTIONS_LIST_PAGE_SIZE = 80;

/** Map AI/local strings onto a real category from `allowed` (exact, case-insensitive, then substring fuzzy). */
function matchToAllowedCategory(suggested: string, allowed: string[]): string | null {
    const s = String(suggested ?? '').trim();
    if (!s || allowed.length === 0) return null;
    if (allowed.includes(s)) return s;
    const lower = s.toLowerCase();
    const ci = allowed.find((a) => a.toLowerCase() === lower);
    if (ci) return ci;
    return (
        allowed.find(
            (a) => a.toLowerCase().includes(lower) || lower.includes(a.toLowerCase())
        ) ?? null
    );
}

type RecoverableIntent={counterparty:string;amount:string;dueDate:string|null;classification:'reimbursable_outlay'|'personal_loan_receivable'};
const TransactionModal: React.FC<{
    isOpen: boolean;
    onClose: () => void;
    onSave: (transaction: Omit<Transaction, 'id'> | Transaction,recoverable?:RecoverableIntent,manual?:{requestId:string;sourceReference:string;correctionReason?:string;budgetPeriodIntent?:BudgetPeriodIntent}) => void | Promise<void>;
    onSaveAndTrade: (transaction: Omit<Transaction, 'id'>,manual?:{requestId:string;sourceReference:string}) => void | Promise<void>;
    transactionToEdit: Transaction | null;
    budgets: Budget[],
    allCategories: string[],
    accounts: Account[],
    existingTransactions: Transaction[],
    sarPerUsd: number;
    monthStartDay: number;
    mappingUserRole: UserRole;
    permittedBudgetCategories: string[];
    sharedBudgetCategories: string[];
    finalizedNewCategoryNames: string[];
}> = ({
    isOpen,
    onClose,
    onSave,
    onSaveAndTrade,
    transactionToEdit,
    budgets,
    allCategories,
    accounts,
    existingTransactions,
    sarPerUsd,
    monthStartDay,
    mappingUserRole,
    permittedBudgetCategories,
    sharedBudgetCategories,
    finalizedNewCategoryNames,
}) => {
    const { data } = useContext(DataContext)!;
    const confirmAction = useConfirmAction();
    const { aiActionsEnabled } = useAI();
    const { formatCurrencyString } = useFormatCurrency();
    const { getLearnedDefault, trackFormDefault } = useSelfLearning();
    const incomeCategoryOptions = React.useMemo(
        () => [
            ...new Set([
                ...INCOME_CATEGORIES,
                ...(existingTransactions ?? [])
                    .filter((t) => countsAsIncomeForCashflowKpi(t))
                    .map((t) => t.category)
                    .filter(Boolean),
            ]),
        ],
        [existingTransactions]
    );
    const [date, setDate] = useState(currentRiyadhRecordDate);
    const currentActivePolicy = useCurrentActiveSalaryPlan();
    const datedPolicy=useDatedSalaryCategoryPolicy(date,isOpen);
    const activeDatedPolicy=datedPolicy.status==='active_policy';
    const datedPolicyHeld=datedPolicy.status==='held'||datedPolicy.status==='pending'||(datedPolicy.status==='unavailable'&&currentActivePolicy);
    const [description, setDescription] = useState('');
    const [amount, setAmount] = useState('');
    const debouncedAmount = useDebouncedValue(amount, 300);
    const [category, setCategory] = useState(allCategories[0] || '');
    const [subcategory, setSubcategory] = useState('');
    const [budgetCategory, setBudgetCategory] = useState('');
    const [type, setType] = useState<'income' | 'expense'>('expense');
    const [accountId, setAccountId] = useState('');
    const [transactionNature, setTransactionNature] = useState<'Fixed' | 'Variable'>('Variable');
    const [expenseType, setExpenseType] = useState<'Core' | 'Discretionary'>('Core');
    const [userNote, setUserNote] = useState('');
    const [sourceReference,setSourceReference]=useState('');const manualRequestRef=React.useRef(crypto.randomUUID());
    const [futureBudgetEnabled,setFutureBudgetEnabled]=useState(false),[futureBudgetIntent,setFutureBudgetIntent]=useState<BudgetPeriodIntent|null>(null);
    useEffect(()=>{setFutureBudgetEnabled(false);setFutureBudgetIntent(null)},[isOpen,transactionToEdit?.id]);
    useEffect(()=>{if(isOpen){manualRequestRef.current=crypto.randomUUID();setSourceReference('');}},[isOpen,transactionToEdit?.id]);
    const [recoverable,setRecoverable]=useState(false),[recoverPerson,setRecoverPerson]=useState(''),[recoverAmount,setRecoverAmount]=useState(''),[recoverDue,setRecoverDue]=useState(''),[recoverClassification,setRecoverClassification]=useState<'reimbursable_outlay'|'personal_loan_receivable'>('reimbursable_outlay');
    useEffect(()=>{setRecoverable(false);setRecoverPerson('');setRecoverAmount('');setRecoverDue('');setRecoverClassification('reimbursable_outlay');},[isOpen,transactionToEdit?.id]);
    const [linkInstallmentId, setLinkInstallmentId] = useState<string>('');
    const [linkInstallmentOptions, setLinkInstallmentOptions] = useState<Array<{ id: string; label: string }>>([]);
    const [useSplitExpense, setUseSplitExpense] = useState(false);
    const [splitRows, setSplitRows] = useState<{ category: string; amount: string }[]>([
        { category: '', amount: '' },
        { category: '', amount: '' },
    ]);

    const categoriesForTransactionDate = React.useCallback(
        (ymd: string) =>
            budgetCardCategoryNames({
                budgets,
                viewKey: financialMonthKey(parseCalendarDateLocal(ymd || new Date().toISOString().slice(0, 10)), monthStartDay),
                monthStartDay,
                userRole: mappingUserRole,
                permittedCategories: permittedBudgetCategories,
                sharedCategories: sharedBudgetCategories,
                finalizedNewCategoryNames,
            }),
        [
            budgets,
            monthStartDay,
            mappingUserRole,
            permittedBudgetCategories,
            sharedBudgetCategories,
            finalizedNewCategoryNames,
        ],
    );
    const [isSuggestingCategory, setIsSuggestingCategory] = useState(false);
    const [aiSuggestionNote, setAiSuggestionNote] = useState<{ tone: 'info' | 'success' | 'warning'; text: string } | null>(null);

    const suggestCategoryLocally = (rawDescription: string): string | null => {
        const normalized = rawDescription.toLowerCase();
        const keywordMap: Array<{ keywords: string[]; category: string }> = [
            { keywords: ['grocery', 'groceries', 'supermarket', 'food', 'restaurant', 'cafe', 'coffee'], category: 'Food' },
            { keywords: ['uber', 'taxi', 'fuel', 'gas', 'petrol', 'bus', 'metro', 'transport'], category: 'Transportation' },
            { keywords: ['rent', 'mortgage', 'lease', 'home'], category: 'Housing' },
            { keywords: ['electric', 'water', 'internet', 'phone', 'utility'], category: 'Utilities' },
            { keywords: ['doctor', 'clinic', 'hospital', 'pharmacy', 'medicine', 'health'], category: 'Health' },
            { keywords: ['tuition', 'school', 'course', 'education', 'book'], category: 'Education' },
            { keywords: ['movie', 'cinema', 'game', 'subscription', 'entertainment'], category: 'Entertainment' },
            { keywords: ['shopping', 'clothes', 'fashion', 'mall'], category: 'Shopping' },
            { keywords: ['investment', 'saving', 'savings'], category: 'Savings & Investments' },
        ];

        for (const row of keywordMap) {
            if (row.keywords.some((k) => normalized.includes(k))) {
                return row.category;
            }
        }

        return null;
    };


    const formInitIdentity=React.useRef<string|null>(null);
    React.useEffect(() => {
        if(!isOpen){formInitIdentity.current=null;return;}
        const identity=transactionToEdit?.id??'new-original-record';
        if(formInitIdentity.current===identity)return;
        formInitIdentity.current=identity; // Hydration must not wipe the entered original date, amount or source.
        if (transactionToEdit) {
            const editDate = new Date(transactionToEdit.date).toISOString().split('T')[0];
            setDate(editDate);
            setDescription(transactionToEdit.description);
            setAmount(String(Math.abs(transactionToEdit.amount)));
            setCategory(transactionToEdit.type === 'income' && !incomeCategoryOptions.includes(transactionToEdit.category)
                ? (incomeCategoryOptions[0] || 'Salary')
                : transactionToEdit.category);
            setSubcategory(transactionToEdit.subcategory || '');
            setBudgetCategory(transactionToEdit.budgetCategory || '');
            setType(transactionToEdit.type);
            setAccountId(transactionToEdit.accountId);
            setTransactionNature(transactionToEdit.transactionNature || 'Variable');
            setExpenseType(transactionToEdit.expenseType || 'Core');
            setUserNote((transactionToEdit.note || '').trim());
            setLinkInstallmentId('');
            const sl = transactionToEdit.splitLines;
            if (sl && sl.length > 0) {
                setUseSplitExpense(true);
                setSplitRows(
                    sl.map((x) => ({
                        category: x.category,
                        amount: String(x.amount),
                    })).concat({ category: '', amount: '' })
                );
            } else {
                setUseSplitExpense(false);
                setSplitRows([
                    { category: '', amount: '' },
                    { category: '', amount: '' },
                ]);
            }
        } else {
            const today=currentRiyadhRecordDate();
            const learnedAccount = getLearnedDefault('transaction-add', 'accountId') as string | undefined;
            const learnedType = getLearnedDefault('transaction-add', 'type') as 'income' | 'expense' | undefined;
            const learnedCategory = getLearnedDefault('transaction-add', 'category') as string | undefined;
            // New financial records must receive an explicit budget allocation, not a learned unrelated category.
            const validAccount = learnedAccount && accounts.some(a => a.id === learnedAccount) ? learnedAccount : accounts[0]?.id || '';
            const validCategory = learnedCategory && allCategories.includes(learnedCategory) ? learnedCategory : allCategories[0] || 'Groceries';
            const validBudgetCat = '';
            setDate(today);
            setDescription('');
            setAmount('');
            setCategory(validCategory);
            setSubcategory('');
            setBudgetCategory(validBudgetCat);
            setType(learnedType === 'income' || learnedType === 'expense' ? learnedType : 'expense');
            setAccountId(validAccount);
            setTransactionNature('Variable');
            setExpenseType('Core');
            setUserNote('');
            setLinkInstallmentId('');
            setUseSplitExpense(false);
            setSplitRows([
                { category: '', amount: '' },
                { category: '', amount: '' },
            ]);
        }
        setAiSuggestionNote(null);
    }, [transactionToEdit, isOpen, categoriesForTransactionDate, allCategories, accounts, incomeCategoryOptions, getLearnedDefault]);

    React.useEffect(() => {
        const loadInstallmentOptions = async () => {
            if (!supabase || !isOpen || transactionToEdit || type !== 'expense') {
                setLinkInstallmentOptions([]);
                return;
            }
            const now = new Date();
            const finKey = financialMonthKey(now, monthStartDay);
            const { start } = financialMonthRangeFromKey(addMonthsToKey(finKey, -1), monthStartDay);
            const { end } = financialMonthRangeFromKey(addMonthsToKey(finKey, 1), monthStartDay);
            const startDay = formatLedgerDateYmd(start);
            const endDay = formatLedgerDateYmd(end);
            const { data: rows, error } = await supabase
                .from('installments')
                .select('id,sequence,due_date,amount_minor,status,installment_plans!inner(currency,metadata)')
                .gte('due_date', startDay)
                .lte('due_date', endDay);
            if (error) {
                setLinkInstallmentOptions([]);
                return;
            }
            const opts = (rows ?? [])
                .filter((r: any) => !['PAID', 'REFUNDED', 'CANCELLED', 'WAIVED'].includes(String(r.status ?? '').toUpperCase()) && !['source_linked_lifecycle','existing_obligation_only'].includes(r.installment_plans?.metadata?.mode ?? ''))
                .map((r: any) => {
                    const plan = r.installment_plans as any;
                    const meta = plan?.metadata && typeof plan.metadata === 'object' ? plan.metadata : {};
                    const bc = String(meta?.budgetCategory ?? meta?.budget_category ?? 'Installments').trim() || 'Installments';
                    const amt = (Number(r.amount_minor) || 0) / 100;
                    const cur = plan?.currency === 'USD' ? 'USD' : 'SAR';
                    return { id: String(r.id), label: `#${Number(r.sequence)} · ${String(r.due_date)} · ${bc} · ${amt.toFixed(2)} ${cur}` };
                });
            setLinkInstallmentOptions(opts);
        };
        loadInstallmentOptions();
    }, [isOpen, transactionToEdit, type, monthStartDay]);

    const selectedAccountCurrency = useMemo<'SAR' | 'USD'>(() => {
        const acc = accounts.find((a) => a.id === accountId);
        return acc?.currency === 'USD' ? 'USD' : 'SAR';
    }, [accounts, accountId]);

    const currentBudgetRows = useMemo(() => {
        const parsedDate = parseCalendarDateLocal(date || new Date().toISOString().slice(0, 10));
        const key = financialMonthKey(parsedDate, monthStartDay);
        return budgetsForFinancialMonthView(budgets, key, monthStartDay);
    }, [budgets, date, monthStartDay]);

    /** Same category names as Budgets page cards for this transaction's financial month. */
    const currentEnvelopeCategories = useMemo(
        () => activeDatedPolicy?datedPolicy.categories:datedPolicyHeld?[]:categoriesForTransactionDate(date || currentRiyadhRecordDate()),
        [categoriesForTransactionDate,date,activeDatedPolicy,datedPolicyHeld,datedPolicy.categories],
    );
    const missingEnvelopeCategories=useMemo(()=>missingEnvelopeRegistrations(budgets,currentEnvelopeCategories,String(mappingUserRole).toLowerCase()==='admin',activeDatedPolicy,datedPolicyHeld),[budgets,currentEnvelopeCategories,mappingUserRole,activeDatedPolicy,datedPolicyHeld]);
    const mappableBudgetCategories=useMemo(()=>[...currentEnvelopeCategories,...missingEnvelopeCategories],[currentEnvelopeCategories,missingEnvelopeCategories]);

    const activeCategoryDateRef=React.useRef<string|null>(null);
    React.useEffect(() => {
        if(!isOpen){activeCategoryDateRef.current=null;return;}
        if (type !== 'expense' || datedPolicyHeld) return;
        if(activeDatedPolicy&&activeCategoryDateRef.current!==date){activeCategoryDateRef.current=date;if(!transactionToEdit){setBudgetCategory('');setSplitRows(rows=>rows.map(row=>({...row,category:''})));return;}}
        if(!activeDatedPolicy)activeCategoryDateRef.current=null;
        setBudgetCategory((prev) => coerceBudgetCategorySelection(prev, mappableBudgetCategories, false));
        setSplitRows((rows) =>
            rows.map((row) => ({
                ...row,
                category: row.category
                    ? coerceBudgetCategorySelection(row.category, mappableBudgetCategories, false)
                    : row.category,
            })),
        );
    }, [isOpen, type,date,mappableBudgetCategories,activeDatedPolicy,datedPolicyHeld,transactionToEdit]);

    const transactionFinancialMonthBounds = useMemo(() => {
        const parsedDate = parseCalendarDateLocal(date || new Date().toISOString().slice(0, 10));
        const key = financialMonthKey(parsedDate, monthStartDay);
        return financialMonthRangeFromKey(key, monthStartDay);
    }, [date, monthStartDay]);

    const transactionFinKey = useMemo(() => {
        const parsedDate = parseCalendarDateLocal(date || new Date().toISOString().slice(0, 10));
        return financialMonthKey(parsedDate, monthStartDay);
    }, [date, monthStartDay]);

    /**
     * Single TX pass → month/YTD spend + normalized lookups + per-category headroom.
     * Downstream remaining / coverage / soft-gate all read this (no rescans, no O(n²) finds).
     */
    const transactionBudgetSpendMaps = useMemo(() => {
        const { start: monthStart, end: monthEnd } = transactionFinancialMonthBounds;
        const { start: ytdStart, end: ytdEnd } = ytdRangeForFinancialMonth(transactionFinKey, monthStartDay);
        const currencyByAccountId = new Map(accounts.map(a=>[String(a.id),(a.currency==='USD'?'USD':'SAR') as 'SAR'|'USD']));
        const eligible=existingTransactions.filter(t=>t.id!==transactionToEdit?.id);
        const month=aggregatePersonalBudgetSpendEvidenceSar(eligible,monthStart,monthEnd,currencyByAccountId,data,sarPerUsd);
        const ytd=aggregatePersonalBudgetSpendEvidenceSar(eligible,ytdStart,ytdEnd,currencyByAccountId,data,sarPerUsd);
        return {monthSpent:month.spending,ytdSpent:ytd.spending,monthLookup:buildNormalizedSpendLookup(month.spending),ytdLookup:buildNormalizedSpendLookup(ytd.spending),evidenceComplete:month.complete&&ytd.complete};
    }, [accounts,existingTransactions,sarPerUsd,transactionToEdit?.id,transactionFinancialMonthBounds,transactionFinKey,monthStartDay,data]);

    /** Headroom without upcoming amount — stable remaining for coverage cards. */
    const headroomByCategoryKey = useMemo(() => {
        const map = new Map<string, ReturnType<typeof resolveBudgetCategoryHeadroom>>();
        const { monthLookup, ytdLookup } = transactionBudgetSpendMaps;
        currentBudgetRows.forEach((b) => {
            const cat = String(b.category || '').trim();
            if (!cat) return;
            const key = normalizeBudgetCategoryKey(cat);
            if (map.has(key)) return;
            map.set(
                key,
                resolveBudgetCategoryHeadroom({
                    category: cat,
                    finKey: transactionFinKey,
                    monthStartDay,
                    budgets,
                    monthSpentSar: spendFromNormalizedLookup(monthLookup, cat),
                    ytdSpentSar: spendFromNormalizedLookup(ytdLookup, cat),
                }),
            );
        });
        return map;
    }, [
        budgets,
        currentBudgetRows,
        transactionBudgetSpendMaps,
        transactionFinKey,
        monthStartDay,
    ]);

    const remainingByCategory = useMemo(() => {
        const map = new Map<string, number>();
        currentBudgetRows.forEach((b) => {
            const cat = String(b.category || '').trim();
            if (!cat) return;
            const h = headroomByCategoryKey.get(normalizeBudgetCategoryKey(cat));
            if (h) map.set(cat, h.remainingSar);
        });
        return map;
    }, [currentBudgetRows, headroomByCategoryKey]);

    const remainingForCategory = (cat: string): number => {
        const direct = remainingByCategory.get(cat);
        if (direct != null) return direct;
        const h = headroomByCategoryKey.get(normalizeBudgetCategoryKey(cat));
        return h?.remainingSar ?? 0;
    };

    const headroomForCategory = (cat: string) =>
        headroomByCategoryKey.get(normalizeBudgetCategoryKey(cat));

    const inputAmountSar = useMemo(() => {
        const abs = Math.abs(Number(debouncedAmount) || 0);
        return toSAR(abs, selectedAccountCurrency, sarPerUsd);
    }, [debouncedAmount, selectedAccountCurrency, sarPerUsd]);

    const splitCoverage = useMemo(() => {
        if (type !== 'expense') return [];
        const limitForCategory = (cat: string, entryLimit: number) => {
            const h = headroomForCategory(cat);
            return h?.hasAnnualEnvelope ? h.limitSar : entryLimit;
        };
        const parsedLines = splitRows
            .map((row) => {
                const raw = Math.abs(Number(row.amount) || 0);
                const amountSar = toSAR(raw, selectedAccountCurrency, sarPerUsd);
                return {
                    category: String(row.category || '').trim(),
                    amountSar,
                };
            })
            .filter((row) => row.category && row.amountSar > 0);
        if (parsedLines.length === 0) {
            const cat = String(budgetCategory || '').trim();
            const entry = currentBudgetRows.find((b) => b.category === cat);
            const remainingSar = remainingForCategory(cat);
            return cat
                ? [{
                    category: cat,
                    amountSar: inputAmountSar,
                    remainingSar,
                    shortfallSar: Math.max(0, inputAmountSar - remainingSar),
                    limitSar: limitForCategory(cat, entry ? Number(entry.limit) || 0 : 0),
                }]
                : [];
        }
        return parsedLines.map((line) => {
            const remainingSar = remainingForCategory(line.category);
            const entry = currentBudgetRows.find((b) => b.category === line.category);
            return {
                category: line.category,
                amountSar: line.amountSar,
                remainingSar,
                shortfallSar: Math.max(0, line.amountSar - remainingSar),
                limitSar: limitForCategory(line.category, entry ? Number(entry.limit) || 0 : 0),
            };
        });
    }, [
        type,
        splitRows,
        selectedAccountCurrency,
        sarPerUsd,
        budgetCategory,
        inputAmountSar,
        remainingByCategory,
        headroomByCategoryKey,
        currentBudgetRows,
    ]);

    const splitCoverageRows = useMemo(
        () =>
            splitRows.map((row, index) => {
                const category = String(row.category || '').trim();
                const entry = currentBudgetRows.find((b) => b.category === category);
                const remainingSar = remainingForCategory(category);
                const rawAmount = Math.abs(Number(row.amount) || 0);
                const amountSar = toSAR(rawAmount, selectedAccountCurrency, sarPerUsd);
                const shortfall = Math.max(0, amountSar - remainingSar);
                return {
                    index,
                    category,
                    entry,
                    amountSar,
                    remainingSar,
                    shortfall,
                    remainingLabel: formatCurrencyString(Math.max(0, remainingSar), { inCurrency: 'SAR' }),
                    shortfallLabel: formatCurrencyString(shortfall, { inCurrency: 'SAR' }),
                };
            }),
        [splitRows, currentBudgetRows, remainingByCategory, headroomByCategoryKey, selectedAccountCurrency, sarPerUsd, formatCurrencyString],
    );

    const budgetCoverageSummary = useMemo(() => {
        if (type !== 'expense') return null;
        const cat = String(budgetCategory || '').trim();
        if (!cat) return null;
        if(missingEnvelopeCategories.includes(cat))return null;
        const entry = currentBudgetRows.find((b) => b.category === cat);
        const { monthLookup, ytdLookup } = transactionBudgetSpendMaps;
        // Include upcoming amount only for the active category (projected annual util).
        const headroom = resolveBudgetCategoryHeadroom({
            category: cat,
            finKey: transactionFinKey,
            monthStartDay,
            budgets,
            monthSpentSar: spendFromNormalizedLookup(monthLookup, cat),
            ytdSpentSar: spendFromNormalizedLookup(ytdLookup, cat),
            upcomingSar: inputAmountSar,
        });
        const base = headroomForCategory(cat);
        const limitSar = headroom.hasAnnualEnvelope
            ? headroom.limitSar
            : entry
              ? Number(entry.limit) || 0
              : 0;
        const remainingSar = remainingForCategory(cat) || (base?.remainingSar ?? limitSar);
        const spentSar = headroom.hasAnnualEnvelope
            ? headroom.spentSar
            : Math.max(0, limitSar - remainingSar);
        const shortfallSar = Math.max(0, inputAmountSar - remainingSar);
        return {
            category: cat,
            limitSar,
            spentSar,
            remainingSar,
            shortfallSar,
            hasAnnualEnvelope: headroom.hasAnnualEnvelope,
            lumpyMonthWithinAnnual: headroom.lumpyMonthWithinAnnual,
            limitLabel: formatCurrencyString(limitSar, { inCurrency: 'SAR' }),
            spentLabel: formatCurrencyString(spentSar, { inCurrency: 'SAR' }),
            remainingLabel: formatCurrencyString(Math.max(0, remainingSar), { inCurrency: 'SAR' }),
            shortfallLabel: formatCurrencyString(shortfallSar, { inCurrency: 'SAR' }),
        };
    }, [
        type,
        budgetCategory,
        missingEnvelopeCategories,
        currentBudgetRows,
        remainingByCategory,
        headroomByCategoryKey,
        inputAmountSar,
        formatCurrencyString,
        transactionBudgetSpendMaps,
        transactionFinKey,
        monthStartDay,
        budgets,
    ]);
    // This is an affordability check, not authority to suppress or refuse a
    // factual expense. Missing recorded splits or cap evidence must not turn green.
    const strictCoverageDecision = useMemo((): 'within'|'over'|'unverified'|undefined => {
        if (type!=='expense'||!String(amount||'').trim()) return undefined;
        const inputs=useSplitExpense?splitRows.map(r=>({category:String(r.category||'').trim(),amount:r.amount})):[{category:String(budgetCategory||'').trim(),amount}];
        const grouped=new Map<string,{category:string;minor:number}>();
        let allocatedNative=0;
        for(const line of inputs){
            const minor=bookedMinorUnits(line.amount);
            if(!line.category||missingEnvelopeCategories.includes(line.category)||minor==null||minor<0||!Number.isSafeInteger(allocatedNative+minor))return 'unverified';
            allocatedNative+=minor;
            const converted=bookedAmountToSarMinor(minor,selectedAccountCurrency,sarPerUsd);
            if(converted==null)return 'unverified';
            const key=normalizeBudgetCategoryKey(line.category),old=grouped.get(key);
            grouped.set(key,{category:line.category,minor:(old?.minor??0)+converted});
        }
        const parentNative=bookedMinorUnits(amount);
        const parentConverted=parentNative==null?null:bookedAmountToSarMinor(parentNative,selectedAccountCurrency,sarPerUsd);
        if(!grouped.size||allocatedNative!==parentNative||parentConverted==null||[...grouped.values()].reduce((s,r)=>s+r.minor,0)!==parentConverted)return 'unverified';
        const {monthLookup,ytdLookup,evidenceComplete}=transactionBudgetSpendMaps;
        const decisions=[...grouped.values()].map(({category,minor})=>evaluateStrictBudgetDecision({category,finKey:transactionFinKey,monthStartDay,budgets,monthSpentSar:spendFromNormalizedLookup(monthLookup,category),ytdSpentSar:spendFromNormalizedLookup(ytdLookup,category),upcomingSar:minor/100,evidenceComplete}));
        if(decisions.some(d=>d.status==='over'))return 'over';
        return decisions.every(d=>d.status==='within')?'within':'unverified';
    },[type,amount,useSplitExpense,splitRows,budgetCategory,selectedAccountCurrency,sarPerUsd,transactionBudgetSpendMaps,transactionFinKey,monthStartDay,budgets,missingEnvelopeCategories]);

    const budgetCoverageState = useMemo(
        () =>
            evaluateTransactionBudgetCoverageState({
                transactionType: type,
                hasAmount: Boolean(String(amount || '').trim()),
                budgetCategory,
                useSplitExpense,
                splitCoverage,
                budgetCoverageSummary: budgetCoverageSummary
                    ? {
                        limitSar: budgetCoverageSummary.limitSar,
                        remainingSar: budgetCoverageSummary.remainingSar,
                        spentSar: budgetCoverageSummary.spentSar,
                      }
                    : null,
                inputAmountSar,
                strictDecision: strictCoverageDecision,
            }),
        [type, amount, budgetCategory, splitCoverage, useSplitExpense, budgetCoverageSummary, inputAmountSar, strictCoverageDecision],
    );

    /** Active expense categories → projected headroom (upcoming included; reuses spend lookups). */
    const activeExpenseHeadrooms = useMemo(() => {
        if (type !== 'expense') return [] as Array<ReturnType<typeof resolveBudgetCategoryHeadroom>>;
        const cats = useSplitExpense
            ? splitCoverage.map((l) => l.category).filter(Boolean)
            : [String(budgetCategory || '').trim()].filter(Boolean);
        if (cats.length === 0) return [];
        const { monthLookup, ytdLookup } = transactionBudgetSpendMaps;
        return cats.map((cat) => {
            const lineAmt = useSplitExpense
                ? splitCoverage.find((l) => l.category === cat)?.amountSar ?? 0
                : inputAmountSar;
            return resolveBudgetCategoryHeadroom({
                category: cat,
                finKey: transactionFinKey,
                monthStartDay,
                budgets,
                monthSpentSar: spendFromNormalizedLookup(monthLookup, cat),
                ytdSpentSar: spendFromNormalizedLookup(ytdLookup, cat),
                upcomingSar: lineAmt,
            });
        });
    }, [
        type,
        useSplitExpense,
        splitCoverage,
        budgetCategory,
        transactionBudgetSpendMaps,
        transactionFinKey,
        monthStartDay,
        budgets,
        inputAmountSar,
    ]);

    /** Suppress over-budget confirm when annual plan envelope still has headroom (lumpy months). */
    const suppressBudgetOverWarn = useMemo(
        () =>
            strictCoverageDecision==='within' && activeExpenseHeadrooms.length > 0 &&
            activeExpenseHeadrooms.every(
                (h) => h.hasAnnualEnvelope && h.annualUtilizationPct <= 100.0001,
            ),
        [activeExpenseHeadrooms,strictCoverageDecision],
    );

    /** Soft UX: month is hot vs monthly-eq but yearly plan still OK. */
    const lumpyMonthWithinAnnualHint = useMemo(
        () => activeExpenseHeadrooms.some((h) => h.lumpyMonthWithinAnnual),
        [activeExpenseHeadrooms],
    );
    const splitCoverageError = useMemo(() => {
        if (!useSplitExpense) return '';
        const missing = splitRows.some((row) => String(row.category || '').trim() === '');
        if (missing) return 'Each split line needs a budget category.';
        const invalid = splitRows.some((row) => String(row.amount || '').trim() !== '' && !(Number(row.amount) > 0));
        if (invalid) return 'Each split line amount must be a positive number.';
        return '';
    }, [splitRows, useSplitExpense]);
    const buildTransactionData = (): Omit<Transaction, 'id'> | null => {
        if(!/^\d{1,14}(\.\d{1,2})?$/.test(amount)){window.alert('Enter exact currency amount with at most two decimal places.');return null;}
        const absAmt = Math.abs(parseFloat(amount));
        let noteOut: string | undefined = userNote.trim() || undefined;
        if (type === 'income') {
            noteOut = userNote.trim() || undefined;
        } else if (type === 'expense' && useSplitExpense) {
            const lines = splitRows
                .map((r) => ({
                    category: r.category.trim() || 'Uncategorized',
                    amount: parseFloat(r.amount),
                }))
                .filter((r) => Number.isFinite(r.amount) && r.amount > 0);
            if (lines.length < 2) {
                window.alert('Split expense: add at least two lines with amounts.');
                return null;
            }
            const v = validateSplitTotal(absAmt, lines);
            if (!v.ok) {
                window.alert(v.message);
                return null;
            }
            noteOut = encodeNoteWithSplits(userNote, lines);
        } else if (type === 'expense') {
            noteOut = userNote.trim() || undefined;
        }
        if (type === 'expense' && linkInstallmentId) {
            noteOut = encodeInstallmentPaymentNote(noteOut, linkInstallmentId);
        }
        return {
            date,
            description,
            amount: type === 'expense' ? -absAmt : absAmt,
            category,
            subcategory: subcategory || undefined,
            budgetCategory: type === 'expense' ? budgetCategory : undefined,
            type,
            accountId,
            transactionNature: type === 'expense' ? transactionNature : undefined,
            expenseType: type === 'expense' ? expenseType : undefined,
            note: noteOut,
        };
    };

    const handleSubmit = async (e: React.FormEvent) => {
        e.preventDefault();
        if(type==='expense'&&datedPolicyHeld){window.alert('The dated budget policy is unavailable or still loading. Refresh before classifying this expense.');return;}
        if(type==='expense'&&activeDatedPolicy&&(!mappableBudgetCategories.includes(budgetCategory)||(useSplitExpense&&splitRows.some(r=>!mappableBudgetCategories.includes(r.category))))){window.alert('Choose the explicit active category or Unallocated Review. No automatic mapping.');return;}
        const transactionData = buildTransactionData();
        if (!transactionData) return;
        if(recoverable&&type==='expense'&&(!recoverPerson.trim()||!/^\d{1,15}\.\d{2}$/.test(recoverAmount)||Number(recoverAmount)<=0||Number(recoverAmount)>Math.abs(transactionData.amount))){window.alert('Enter the person and exact recoverable portion, not more than this payment.');return;}

        const validation = validateTransactionRequiredFields({
            date: transactionData.date,
            description: transactionData.description,
            amount: transactionData.amount,
            accountId: transactionData.accountId,
            type: transactionData.type,
            category: transactionData.category,
        });
        if (!validation.valid) {
            window.alert(validation.errors.join('\n'));
            return;
        }

        const dupOpts = {
            excludeId: transactionToEdit?.id,
            dateToleranceDays: 2,
            requireSameAccount: true,
        };
        const dups = findDuplicateTransactions(
            {
                date: transactionData.date,
                amount: transactionData.amount,
                description: transactionData.description,
                accountId: transactionData.accountId,
                type: transactionData.type,
            },
            existingTransactions,
            dupOpts
        );
        if (dups.length > 0) {
            const sample = dups[0];
            const sampleDate = new Date(sample.date).toLocaleDateString();
            const dupOk = await confirmAction({
                title: 'Possible duplicate',
                message:
                    `A similar transaction already exists (${sampleDate} · ${sample.description.slice(0, 60)}). Save anyway?`,
                confirmLabel: 'Save anyway',
                variant: 'danger',
            });
            if (!dupOk) return;
        }
        if (type === 'expense' && useSplitExpense && splitCoverageError) {
            window.alert(splitCoverageError);
            return;
        }

        if(futureBudgetEnabled&&(!futureBudgetIntent||transactionToEdit||type!=='expense'||selectedAccountCurrency!=='SAR'||useSplitExpense||recoverable||linkInstallmentId||budgetCategory==='Savings & Investments'||String(mappingUserRole).toLowerCase()!=='admin')){window.alert('Future budget allocation requires an approved owner native SAR ordinary expense, exact future periods, and reason.');return;}
        const formatBudgetSar = (sar: number) => formatCurrencyString(sar, { inCurrency: 'SAR' });
        const budgetBlockReason = activeDatedPolicy||futureBudgetEnabled?null:getTransactionBudgetSubmitBlockReason(budgetCoverageState, formatBudgetSar);
        if (budgetBlockReason) {
            window.alert(budgetBlockReason);
            return;
        }
        const budgetConfirmWarning = futureBudgetEnabled?'Future budget allocation; actual payment date stays unchanged. Future approved headroom is not verified.':activeDatedPolicy?null:buildTransactionBudgetConfirmWarning(budgetCoverageState, formatBudgetSar, {
            suppressOverWarn: suppressBudgetOverWarn,
        });

        const acc = accounts.find((a) => a.id === accountId);
        const confirmOk = await confirmAction({
            title: transactionToEdit ? 'Save transaction?' : 'Add transaction?',
            message: budgetConfirmWarning
                ? budgetConfirmWarning
                : transactionToEdit
                  ? 'Update this transaction in your ledger?'
                  : 'Add this transaction to your ledger?',
            confirmLabel: transactionToEdit ? 'Save' : 'Add',
            variant: budgetConfirmWarning ? 'danger' : 'primary',
            details: [
                `Date: ${transactionData.date}`,
                `Description: ${transactionData.description}`,
                `Amount: ${transactionData.amount} (${transactionData.type})`,
                acc ? `Account: ${acc.name}` : '',
                transactionData.budgetCategory ? `Budget: ${transactionData.budgetCategory}` : '',
                ...(futureBudgetEnabled&&futureBudgetIntent?futureBudgetIntent.allocations.map(r=>`Budget cycle ${r.cycle_start}: ${Number(r.amount_minor)/100} SAR`):[]),
            ].filter(Boolean),
        });
        if (!confirmOk) return;

        try {
            if (type === 'expense' && budgetCategory === 'Savings & Investments') {
                await onSaveAndTrade(transactionData,{requestId:manualRequestRef.current,sourceReference});
            } else if (transactionToEdit) {
                await onSave({ ...transactionData, id: transactionToEdit.id },recoverable&&type==='expense'&&String(mappingUserRole).toLowerCase()==='admin'?{counterparty:recoverPerson.trim(),amount:recoverAmount,dueDate:recoverDue||null,classification:recoverClassification}:undefined,{requestId:manualRequestRef.current,sourceReference});
            } else {
                await onSave(transactionData,recoverable&&type==='expense'&&String(mappingUserRole).toLowerCase()==='admin'?{counterparty:recoverPerson.trim(),amount:recoverAmount,dueDate:recoverDue||null,classification:recoverClassification}:undefined,{requestId:manualRequestRef.current,sourceReference,budgetPeriodIntent:futureBudgetEnabled?futureBudgetIntent??undefined:undefined});
            }
            if (!transactionToEdit) {
                trackFormDefault('transaction-add', 'accountId', accountId);
                trackFormDefault('transaction-add', 'type', type);
                trackFormDefault('transaction-add', 'category', category);
                trackFormDefault('transaction-add', 'budgetCategory', budgetCategory);
            }
            onClose();
        } catch (error) {
            // Error already alerted in DataContext
        }
    };

    /** Preserve only an exact registered category; guessing the first envelope is forbidden. */
    const applyBudgetForSuggestedCategory = (suggestedCat: string) => {
        const matched = matchBudgetCardCategory(suggestedCat, mappableBudgetCategories);
        setBudgetCategory(matched ?? '');
    };

    const handleSuggestCategory = async () => {
        if (!description) return;
        setIsSuggestingCategory(true);
        setAiSuggestionNote(null);
        try {
            const categoriesToUse = mappableBudgetCategories.length > 0 ? mappableBudgetCategories : allCategories;
            if (!aiActionsEnabled) {
                const fallback = suggestCategoryLocally(description);
                const matched = fallback ? matchToAllowedCategory(fallback, allCategories) : null;
                if (matched) {
                    setCategory(matched);
                    applyBudgetForSuggestedCategory(matched);
                    setAiSuggestionNote({ tone: 'warning', text: `AI proxy off — smart fallback: ${matched}` });
                } else {
                    setAiSuggestionNote({ tone: 'info', text: 'AI unavailable. Pick a category from the list.' });
                }
                return;
            }
            const suggested = await getAICategorySuggestion(description, categoriesToUse, {
                data,
                amount: Math.abs(Number(amount) || 0),
                date,
                type,
            });
            if (suggested && categoriesToUse.includes(suggested)) {
                setCategory(suggested);
                applyBudgetForSuggestedCategory(suggested);
                setAiSuggestionNote({ tone: 'success', text: `Category suggested: ${suggested}` });
            } else if (suggested) {
                const matched =
                    matchToAllowedCategory(suggested, categoriesToUse) ??
                    matchToAllowedCategory(suggested, allCategories);
                if (matched) {
                    setCategory(matched);
                    applyBudgetForSuggestedCategory(matched);
                    const relabel =
                        matched !== suggested.trim()
                            ? `Category suggested: ${matched} (matched from “${suggested.trim()}”)`
                            : `Category suggested: ${matched}`;
                    setAiSuggestionNote({ tone: 'success', text: relabel });
                } else {
                    setAiSuggestionNote({
                        tone: 'warning',
                        text: `AI suggested “${String(suggested).trim()}”, which doesn’t match your categories. Pick one from the list.`,
                    });
                }
            } else {
                const fallback = suggestCategoryLocally(description);
                const matched = fallback ? matchToAllowedCategory(fallback, allCategories) : null;
                if (matched) {
                    setCategory(matched);
                    applyBudgetForSuggestedCategory(matched);
                    setAiSuggestionNote({ tone: 'warning', text: `AI unavailable, applied smart fallback: ${matched}` });
                } else {
                    setAiSuggestionNote({ tone: 'info', text: 'No suggestion available. You can continue with your selected category.' });
                }
            }
        } catch (e) {
            console.error("Category suggestion failed", e);
            const fallback = suggestCategoryLocally(description);
            const matched = fallback ? matchToAllowedCategory(fallback, allCategories) : null;
            if (matched) {
                setCategory(matched);
                applyBudgetForSuggestedCategory(matched);
                setAiSuggestionNote({ tone: 'warning', text: `AI timeout/unavailable. Smart fallback applied: ${matched}` });
            } else {
                setAiSuggestionNote({ tone: 'warning', text: 'AI timeout/unavailable. Please continue manually.' });
            }
        } finally {
            setIsSuggestingCategory(false);
        }
    };

    const handleSuggestCategoryRef = React.useRef(handleSuggestCategory);
    handleSuggestCategoryRef.current = handleSuggestCategory;

    // Auto-suggest when adding new expense: debounced on description (5+ chars)
    React.useEffect(() => {
        if (!isOpen || transactionToEdit || type !== 'expense' || !description?.trim() || description.trim().length < 5) return;
        const t = window.setTimeout(() => handleSuggestCategoryRef.current(), 700);
        return () => clearTimeout(t);
    }, [description, type, isOpen, transactionToEdit, aiActionsEnabled]);

    const isInvestmentTransfer = type === 'expense' && budgetCategory === 'Savings & Investments';

    return (
        <Modal isOpen={isOpen} onClose={onClose} title={transactionToEdit ? 'Edit Transaction' : 'Add Transaction'}>
            <form onSubmit={handleSubmit} className="space-y-4">
                 <div className="grid grid-cols-2 gap-4">
                    <div>
                        <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">Date <InfoHint text="Transaction date; used for monthly reports and budget tracking." hintId="transaction-date" hintPage="Transactions" /></label>
                        <input type="date" value={date} onChange={e => setDate(e.target.value)} required className="w-full p-2 border border-gray-300 rounded-md"/>
                    </div>
                    <div>
                        <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">
                        Amount{' '}
                        <InfoHint text="Enter a positive number in this account’s currency (SAR or USD—same as the account balance). Stored as + for income and − for expense. Transfers use one expense and one income leg and are excluded from Income/Expense KPIs when labeled Transfer/Transfers." hintId="transaction-amount" hintPage="Transactions" />
                    </label>
                        <input type="number" placeholder="Amount" value={amount} onChange={e => setAmount(e.target.value)} required min="0.01" step="0.01" className="w-full p-2 border border-gray-300 rounded-md"/>
                    </div>
                </div>
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">Description <InfoHint text="Short description for the transaction; AI can suggest category from this." hintId="transaction-description" hintPage="Transactions" /></label>
                    <input type="text" placeholder="Description" value={description} onChange={e => setDescription(e.target.value)} required className="w-full p-2 border border-gray-300 rounded-md"/>
                </div>
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">Account <InfoHint text="The cash or credit account this transaction affects." /></label>
                    <select id="account" value={accountId} onChange={e => setAccountId(e.target.value)} required className="w-full p-2 border border-gray-300 rounded-md">
                        <option value="" disabled>Select an Account</option>
                        {accounts.filter(a => a.type !== 'Investment').map(acc => <option key={acc.id} value={acc.id}>{acc.name}</option>)}
                    </select>
                </div>
                <div className="flex space-x-4">
                    <label className="flex items-center"><input type="radio" value="expense" checked={type === 'expense'} onChange={() => { setType('expense'); setCategory(allCategories[0] || 'Groceries'); }} className="form-radio h-4 w-4 text-primary"/> <span className="ml-2">Expense</span></label>
                    <label className="flex items-center"><input type="radio" value="income" checked={type === 'income'} onChange={() => { setType('income'); setCategory(incomeCategoryOptions[0] || 'Salary'); }} className="form-radio h-4 w-4 text-primary"/> <span className="ml-2">Income</span></label>
                </div>
                {type === 'income' && (
                    <div>
                        <label htmlFor="income-category" className="block text-sm font-medium text-gray-700 mb-1">Category</label>
                        <select id="income-category" value={incomeCategoryOptions.includes(category) ? category : (incomeCategoryOptions[0] || 'Salary')} onChange={e => setCategory(e.target.value)} className="w-full p-2 border border-gray-300 rounded-md">
                            {incomeCategoryOptions.map(c => <option key={c} value={c}>{c}</option>)}
                        </select>
                        <p className="mt-1 text-xs text-slate-500">
                            Tag recurring pay as <strong>Salary</strong> so salary-to-investment KPIs and alerts stay accurate.
                        </p>
                    </div>
                )}
                 {type === 'expense' && (
                     <div className="space-y-4 border-t pt-4">
                        <div className="grid grid-cols-2 gap-4">
                            <div>
                                <label htmlFor="category" className="block text-sm font-medium text-gray-700 flex items-center">Category <InfoHint text="Spending category; use AI suggest (sparkle) to auto-fill from description." hintId="transaction-category" hintPage="Transactions" /></label>
                                <div className="relative">
                                    <input list="categories" id="category-input" value={category} onChange={e => setCategory(e.target.value)} className="w-full p-2 border border-gray-300 rounded-md pr-10"/>
                                    <datalist id="categories">{allCategories.map(c => <option key={c} value={c} />)}</datalist>
                                    <button type="button" onClick={handleSuggestCategory} disabled={!description || isSuggestingCategory} className="absolute inset-y-0 right-0 flex items-center pr-3 disabled:opacity-50" title="Suggest Category with AI">
                                        {isSuggestingCategory ? <svg className="animate-spin h-5 w-5 text-primary" xmlns="http://www.w3.org/2000/svg" fill="none" viewBox="0 0 24 24"><circle className="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" strokeWidth="4"></circle><path className="opacity-75" fill="currentColor" d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"></path></svg> : <SparklesIcon className="h-5 w-5 text-primary hover:text-secondary" />}
                                    </button>
                                </div>
                                {aiSuggestionNote && (
                                    <p className={`mt-1 text-xs ${aiSuggestionNote.tone === 'success' ? 'text-emerald-700' : aiSuggestionNote.tone === 'warning' ? 'text-amber-700' : 'text-slate-600'}`}>
                                        {aiSuggestionNote.text}
                                    </p>
                                )}
                            </div>
                            <div>
                                <label htmlFor="subcategory" className="block text-sm font-medium text-gray-700 flex items-center">Subcategory (Optional) <InfoHint text="Optional finer grouping (e.g. Groceries → Supermarket)." /></label>
                                <input type="text" id="subcategory" value={subcategory} onChange={e => setSubcategory(e.target.value)} className="w-full p-2 border border-gray-300 rounded-md" />
                            </div>
                        </div>
                        <div className="space-y-2">
                            <label htmlFor="budget-category" className="block text-sm font-medium text-gray-700 mb-1 flex items-center">Map to Budget <InfoHint text="Links this expense to a budget category so spending is tracked against limits." /></label>
                            <select
                                id="budget-category"
                                value={budgetCategory}
                                onChange={(e) => setBudgetCategory(e.target.value)}
                                required={mappableBudgetCategories.length > 0}
                                disabled={datedPolicyHeld}
                                className="w-full p-2 border border-gray-300 rounded-md"
                            >
                                <option value="">
                                    {mappableBudgetCategories.length > 0 ? 'Select budget category' : '— No budget categories —'}
                                </option>
                                {currentEnvelopeCategories.map(c=><option key={c} value={c}>{c}</option>)}
                                {missingEnvelopeCategories.length>0&&<optgroup label="Registered · no approved limit this cycle">{missingEnvelopeCategories.map(c=><option key={c} value={c}>{c} · no active limit</option>)}</optgroup>}
                            </select>
                        </div>
                        {missingEnvelopeCategories.includes(budgetCategory)&&<p role="status" className="text-amber-800 text-xs">This category is registered but has no approved envelope this cycle. Save the actual expense once; budget headroom remains unavailable until the limit is reviewed.</p>}
                        {type==='expense'&&datedPolicyHeld&&<p role="status" className="text-amber-800 text-xs">Dated category policy pending or unavailable. No automatic remapping.</p>}{type==='expense'&&activeDatedPolicy&&<p role="status" className="text-xs text-slate-600">Use the active financial-year category; actual budget coverage is separately verified in Budgets. {detailedBudgetCategoryGuide(budgetCategory)??(budgetCategory==='Unallocated Review'?'Exact expense is recorded once; classification remains held.':'Select the actual category.')}</p>}{type === 'expense' && !activeDatedPolicy && !datedPolicyHeld && (budgetCoverageState.tone !== 'neutral' || Boolean(budgetCategory.trim())) && (
                            <div
                                className={`rounded-xl border px-3.5 py-3 text-sm ${
                                    suppressBudgetOverWarn && budgetCoverageState.tone === 'red'
                                        ? 'border-teal-200 bg-teal-50 text-teal-950'
                                        : budgetCoverageState.tone === 'red'
                                        ? 'border-rose-200 bg-rose-50 text-rose-950'
                                        : budgetCoverageState.tone === 'yellow'
                                          ? 'border-amber-200 bg-amber-50 text-amber-950'
                                          : budgetCoverageState.tone === 'green'
                                            ? 'border-emerald-200 bg-emerald-50 text-emerald-950'
                                            : 'border-slate-200 bg-slate-50 text-slate-700'
                                }`}
                                role="status"
                            >
                                <p className="font-semibold tracking-tight">
                                    {suppressBudgetOverWarn && budgetCoverageState.tone === 'red'
                                        ? 'Within yearly plan'
                                        : budgetCoverageState.title}
                                </p>
                                <p className="mt-1 text-[13px] leading-snug opacity-90">
                                    {suppressBudgetOverWarn && budgetCoverageState.tone === 'red'
                                        ? 'This amount fits the yearly plan even if this month looks high vs a monthly pace.'
                                        : budgetCoverageState.summary}
                                </p>
                                {lumpyMonthWithinAnnualHint ? (
                                    <p className="mt-2 text-[12px] font-medium leading-snug text-teal-900/90">
                                        Lumpy month within yearly plan — overspend alerts stay quiet until YTD exceeds the annual cap.
                                    </p>
                                ) : null}
                                {budgetCoverageState.detail && budgetCoverageState.detail.limitSar > 0 && (
                                    <dl className="mt-2.5 grid grid-cols-2 gap-x-3 gap-y-1 text-xs tabular-nums sm:grid-cols-4">
                                        <div>
                                            <dt className="opacity-70">Limit</dt>
                                            <dd className="font-medium">
                                                {formatCurrencyString(budgetCoverageState.detail.limitSar, { inCurrency: 'SAR' })}
                                            </dd>
                                        </div>
                                        <div>
                                            <dt className="opacity-70">Spent</dt>
                                            <dd className="font-medium">
                                                {formatCurrencyString(budgetCoverageState.detail.spentSar, { inCurrency: 'SAR' })}
                                            </dd>
                                        </div>
                                        <div>
                                            <dt className="opacity-70">Remaining</dt>
                                            <dd className="font-medium">
                                                {formatCurrencyString(Math.max(0, budgetCoverageState.detail.remainingSar), {
                                                    inCurrency: 'SAR',
                                                })}
                                            </dd>
                                        </div>
                                        <div>
                                            <dt className="opacity-70">After this</dt>
                                            <dd className="font-medium">
                                                {formatCurrencyString(budgetCoverageState.detail.afterSar, { inCurrency: 'SAR' })}
                                            </dd>
                                        </div>
                                    </dl>
                                )}
                                {budgetCoverageState.shortfalls.length > 0 && (
                                    <ul className="mt-2 list-disc list-inside text-xs space-y-1">
                                        {budgetCoverageState.shortfalls.map((row, idx) => (
                                            <li key={`${row.category}-${idx}`}>
                                                {row.category}: short by {formatCurrencyString(row.shortfallSar, { inCurrency: 'SAR' })}
                                            </li>
                                        ))}
                                    </ul>
                                )}
                            </div>
                        )}
                        <div className="grid grid-cols-2 gap-4">
                            <div>
                                <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">Nature <InfoHint text="Fixed: recurring (rent). Variable: changes each month (groceries)." /></label>
                                <select value={transactionNature} onChange={e => setTransactionNature(e.target.value as any)} className="w-full p-2 border border-gray-300 rounded-md">
                                    <option value="Variable">Variable Nature</option>
                                    <option value="Fixed">Fixed Nature</option>
                                </select>
                            </div>
                            <div>
                                <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">Type <InfoHint text="Core: essentials. Discretionary: optional spending for analytics." /></label>
                                <select value={expenseType} onChange={e => setExpenseType(e.target.value as any)} className="w-full p-2 border border-gray-300 rounded-md">
                                    <option value="Core">Core Expense</option>
                                    <option value="Discretionary">Discretionary Expense</option>
                                </select>
                            </div>
                        </div>
                        <div className="border border-dashed border-slate-200 rounded-lg p-3 space-y-2 bg-slate-50/80">
                            <label className="flex items-center gap-2 text-sm font-medium text-slate-700 cursor-pointer">
                                <input
                                    type="checkbox"
                                    checked={useSplitExpense}
                                    onChange={(e) => setUseSplitExpense(e.target.checked)}
                                    className="rounded border-slate-300"
                                />
                                Split across budget categories
                            </label>
                            {useSplitExpense && (
                                <>
                                    <p className="text-xs text-slate-500">
                                        Line amounts must sum to the expense total. Over-budget lines show a warning but can still be saved.
                                    </p>
                                    {splitCoverageError && (
                                        <p className="text-xs text-rose-700 font-medium">
                                            {splitCoverageError}
                                        </p>
                                    )}
                                    {splitRows.map((row, i) => (
                                        <div key={i} className="flex gap-2 flex-wrap items-end">
                                            <select
                                                value={row.category}
                                                onChange={(e) => {
                                                    const next = [...splitRows];
                                                    next[i] = { ...next[i], category: e.target.value };
                                                    setSplitRows(next);
                                                }}
                                                className="flex-1 min-w-[140px] p-2 border rounded-md text-sm"
                                            >
                                                <option value="">Select category</option>
                                                {mappableBudgetCategories.map(c=><option key={c} value={c}>{c}{missingEnvelopeCategories.includes(c)?' · no active limit':''}</option>)}
                                            </select>
                                            <input
                                                type="number"
                                                min="0.01"
                                                step="0.01"
                                                placeholder="Amount"
                                                value={row.amount}
                                                onChange={(e) => {
                                                    const next = [...splitRows];
                                                    next[i] = { ...next[i], amount: e.target.value };
                                                    setSplitRows(next);
                                                }}
                                                className="w-28 p-2 border rounded-md text-sm"
                                            />
                                            <div className="min-w-[220px] text-[11px] text-slate-600">
                                                {(() => {
                                                    if(activeDatedPolicy||datedPolicyHeld)return 'Verified remaining amount: see Budgets';
                                                    const cover = splitCoverageRows.find((x) => x.index === i);
                                                    if (!cover || !cover.category) return 'Select budget + amount';
                                                    if (!cover.entry) return 'Budget category not found for current month';
                                                    if (!(cover.amountSar > 0)) {
                                                        return `Remaining ${cover.remainingLabel}`;
                                                    }
                                                    return cover.shortfall > 0
                                                        ? `Remaining ${cover.remainingLabel} • short ${cover.shortfallLabel}`
                                                        : `Remaining ${cover.remainingLabel} • covers line`;
                                                })()}
                                            </div>
                                            {splitRows.length > 2 && (
                                                <button
                                                    type="button"
                                                    className="text-xs text-red-600 px-2"
                                                    onClick={() => setSplitRows(splitRows.filter((_, j) => j !== i))}
                                                >
                                                    Remove
                                                </button>
                                            )}
                                        </div>
                                    ))}
                                    <button
                                        type="button"
                                        className="text-sm text-primary font-medium"
                                        onClick={() => setSplitRows([...splitRows, { category: activeDatedPolicy?'':mappableBudgetCategories[0] || '', amount: '' }])}
                                    >
                                        + Add split line
                                    </button>
                                </>
                            )}
                            {!activeDatedPolicy && !datedPolicyHeld && !useSplitExpense && budgetCoverageSummary?.shortfallSar && budgetCoverageSummary.shortfallSar > 0.0001 && (
                                <button
                                    type="button"
                                    className="text-sm text-primary font-medium"
                                    onClick={() => {
                                        const firstCat = String(budgetCategory || '').trim();
                                        const firstRemainingSar = Math.max(0, remainingByCategory.get(firstCat) ?? 0);
                                        const firstAmountInAccountCur = selectedAccountCurrency === 'SAR'
                                            ? firstRemainingSar
                                            : fromSAR(firstRemainingSar, selectedAccountCurrency, sarPerUsd);
                                        const secondAmount = Math.max(0, Math.abs(Number(amount) || 0) - firstAmountInAccountCur);
                                        const fallbackSecond = '';
                                        setUseSplitExpense(true);
                                        setSplitRows([
                                            { category: firstCat, amount: firstAmountInAccountCur > 0 ? firstAmountInAccountCur.toFixed(2) : '' },
                                            { category: fallbackSecond, amount: secondAmount > 0 ? secondAmount.toFixed(2) : '' },
                                        ]);
                                    }}
                                >
                                    Auto-split by remaining budget
                                </button>
                            )}
                        </div>
                    </div>
                 )}
                {(futureBudgetEnabled||(!transactionToEdit&&type==='expense'&&String(mappingUserRole).toLowerCase()==='admin'&&selectedAccountCurrency==='SAR'&&!useSplitExpense&&!recoverable&&!linkInstallmentId&&budgetCategory!=='Savings & Investments'))&&<div className="space-y-2"><label className="flex gap-2 items-center"><input type="checkbox" checked={futureBudgetEnabled} onChange={e=>{setFutureBudgetEnabled(e.target.checked);setFutureBudgetIntent(null)}}/>Allocate payment to a future budget period</label>{futureBudgetEnabled&&<BudgetPeriodPicker key={date} date={date} amountText={amount} day={monthStartDay} onChange={setFutureBudgetIntent}/>}</div>}

                {!transactionToEdit&&<div className="block"><span>Original source reference (if available)</span><input aria-label="Original source reference" className="input-base" maxLength={180} value={sourceReference} onChange={e=>setSourceReference(e.target.value)}/></div>}
                {(type === 'income' || (type === 'expense' && !useSplitExpense)) && (
                    <div>
                        <label className="block text-sm font-medium text-gray-700">Memo (optional)</label>
                        
                        <textarea
                            value={userNote}
                            onChange={(e) => setUserNote(e.target.value)}
                            rows={2}
                            className="w-full p-2 border border-gray-300 rounded-md text-sm mt-1"
                            placeholder="Private notes"
                        />
                    </div>
                )}
                {type==='expense'&&String(mappingUserRole).toLowerCase()==='admin'&&<div className="rounded border p-2 space-y-2"><label><input type="checkbox" checked={recoverable} onChange={e=>setRecoverable(e.target.checked)}/> قابلة للاسترداد / تسليف · Track recoverable payment or loan</label>{recoverable&&<><label className="block">Recovery classification<select className="input-base w-full" value={recoverClassification} onChange={e=>setRecoverClassification(e.target.value as RecoverableIntent['classification'])}><option value="reimbursable_outlay">Paid a bill for someone (reimbursement)</option><option value="personal_loan_receivable">Money lent to someone (loan principal)</option></select></label><label className="block">Person / counterparty<input className="input-base w-full" value={recoverPerson} onChange={e=>setRecoverPerson(e.target.value)} maxLength={140}/></label><label className="block">Exact recoverable SAR portion<input inputMode="decimal" className="input-base w-full" placeholder="100.00" value={recoverAmount} onChange={e=>setRecoverAmount(e.target.value)}/></label><label className="block">Agreed due date (only if known)<input type="date" className="input-base w-full" value={recoverDue} onChange={e=>setRecoverDue(e.target.value)}/></label><p className="text-sm">Private tracking marker only; the original payment stays booked once. The marker remains unverified until exact source and reimbursement or loan terms evidence is linked. A debt you owe belongs in Liabilities, not here.</p></>}</div>}
                {type === 'expense' && !useSplitExpense && linkInstallmentOptions.length > 0 && (
                    <div>
                        <label className="block text-sm font-medium text-gray-700">Link to installment (prevents double counting)</label>
                        <select
                            value={linkInstallmentId}
                            onChange={(e) => setLinkInstallmentId(e.target.value)}
                            className="w-full p-2 border border-gray-300 rounded-md text-sm mt-1"
                        >
                            <option value="">Not an installment payment</option>
                            {linkInstallmentOptions.map((o) => (
                                <option key={o.id} value={o.id}>
                                    {o.label}
                                </option>
                            ))}
                        </select>
                        <p className="mt-1 text-xs text-slate-500">
                            When linked, this payment will mark the installment as paid so Budgets won’t count it twice.
                        </p>
                    </div>
                )}
                {type === 'expense' && useSplitExpense && (
                    <div>
                        <label className="block text-sm font-medium text-gray-700">Memo (optional, prepended to split record)</label>
                        <textarea
                            value={userNote}
                            onChange={(e) => setUserNote(e.target.value)}
                            rows={2}
                            className="w-full p-2 border border-gray-300 rounded-md text-sm mt-1"
                        />
                    </div>
                )}
                <button type="submit" disabled={type==='expense'&&datedPolicyHeld} className={`w-full px-4 py-2 text-white rounded-lg transition-colors ${isInvestmentTransfer ? 'bg-secondary hover:bg-violet-700' : 'bg-primary hover:bg-secondary'}`}>
                    {isInvestmentTransfer ? 'Save & Record Trade' : 'Save Transaction'}
                </button>
            </form>
        </Modal>
    );
};

const FilterButton: React.FC<{ label: string, value: string, current: string, onClick: (value: string) => void }> = ({ label, value, current, onClick }) => (
    <button onClick={() => onClick(value)} className={`px-3 py-1 text-sm font-medium rounded-full transition-colors ${current === value ? 'bg-primary text-white shadow-sm' : 'bg-gray-100 text-gray-600 hover:bg-gray-200'}`}>
        {label}
    </button>
);

interface TransactionsProps {
  pageAction?: string | null;
  clearPageAction?: () => void;
  setActivePage?: (page: Page) => void;
  triggerPageAction: (page: Page, action: string) => void;
}

const RecurringModal: React.FC<{
    isOpen: boolean;
    onClose: () => void;
    onSave: (r: Omit<RecurringTransaction, 'id' | 'user_id'>) => void;
    recurring: RecurringTransaction | null;
    accounts: Account[];
    budgetCategories: string[];
}> = ({ isOpen, onClose, onSave, recurring, accounts, budgetCategories }) => {
    const confirmAction = useConfirmAction();
    const incomeCategoryOptions = React.useMemo(() => [...new Set([...INCOME_CATEGORIES, ...(recurring?.type === 'income' && recurring?.category && !INCOME_CATEGORIES.includes(recurring.category) ? [recurring.category] : [])])], [recurring]);
    const [description, setDescription] = useState('');
    const [amount, setAmount] = useState('');
    const [type, setType] = useState<'income' | 'expense'>('expense');
    const [accountId, setAccountId] = useState('');
    const [budgetCategory, setBudgetCategory] = useState('');
    const [category, setCategory] = useState('');
    const [dayOfMonth, setDayOfMonth] = useState('1');
    const [enabled, setEnabled] = useState(true);
    const [addManually, setAddManually] = useState(false);

    React.useEffect(() => {
        if (recurring) {
            setDescription(recurring.description);
            setAmount(String(recurring.amount));
            setType(recurring.type);
            setAccountId(recurring.accountId);
            setBudgetCategory(recurring.budgetCategory ?? '');
            setCategory(recurring.type === 'income' ? (incomeCategoryOptions.includes(recurring.category) ? recurring.category : (incomeCategoryOptions[0] || 'Salary')) : recurring.category);
            setDayOfMonth(String(recurring.dayOfMonth));
            setEnabled(recurring.enabled);
            setAddManually(recurring.addManually === true);
        } else {
            setDescription('');
            setAmount('');
            setType('expense');
            setAccountId(accounts[0]?.id ?? '');
            setBudgetCategory(budgetCategories[0] ?? '');
            setCategory(budgetCategories[0] ?? 'Rent');
            setDayOfMonth('1');
            setEnabled(true);
            setAddManually(false);
        }
    }, [recurring, isOpen, accounts, budgetCategories, incomeCategoryOptions]);

    const handleSubmit = async (e: React.FormEvent) => {
        e.preventDefault();
        const num = parseFloat(amount);
        const day = Math.min(28, Math.max(1, parseInt(dayOfMonth, 10) || 1));
        if (!description.trim() || !Number.isFinite(num) || num <= 0 || !accountId) {
            alert('Please fill description, positive amount, and account.');
            return;
        }
        if (type === 'expense' && budgetCategories.length && !budgetCategory) {
            alert('Please select a budget category for expenses.');
            return;
        }
        const acc = accounts.find((a) => a.id === accountId);
        const ok = await confirmAction(
            summarizeRecurringForConfirm({
                description: description.trim(),
                amount: num,
                type,
                dayOfMonth: day,
                accountName: acc?.name,
                isEdit: !!recurring,
            }),
        );
        if (!ok) return;
        onSave({
            description: description.trim(),
            amount: num,
            type,
            accountId,
            budgetCategory: type === 'expense' ? (budgetCategory || undefined) : undefined,
            category: category.trim() || description.trim(),
            dayOfMonth: day,
            enabled,
            addManually,
        });
        onClose();
    };

    return (
        <Modal isOpen={isOpen} onClose={onClose} title={recurring ? 'Edit recurring transaction' : 'Add recurring transaction'}>
            <form onSubmit={handleSubmit} className="space-y-4">
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1">Description</label>
                    <input type="text" value={description} onChange={e => setDescription(e.target.value)} className="input-base" placeholder="e.g. Salary, Rent" required />
                </div>
                <div className="grid grid-cols-2 gap-4">
                    <div>
                        <label className="block text-sm font-medium text-gray-700 mb-1">Type</label>
                        <select value={type} onChange={e => {
                            const next = e.target.value as 'income' | 'expense';
                            setType(next);
                            setCategory(next === 'income' ? (incomeCategoryOptions[0] || 'Salary') : (budgetCategories[0] || 'Rent'));
                        }} className="select-base">
                            <option value="income">Income</option>
                            <option value="expense">Expense</option>
                        </select>
                    </div>
                    <div>
                        <label className="block text-sm font-medium text-gray-700 mb-1">Amount</label>
                        <input type="number" step="0.01" min="0.01" value={amount} onChange={e => setAmount(e.target.value)} className="input-base" required />
                    </div>
                </div>
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1">Account</label>
                    <select value={accountId} onChange={e => setAccountId(e.target.value)} className="select-base" required>
                        <option value="">Select account</option>
                        {accounts.map(a => <option key={a.id} value={a.id}>{a.name}</option>)}
                    </select>
                </div>
                {type === 'expense' && budgetCategories.length > 0 && (
                    <div>
                        <label className="block text-sm font-medium text-gray-700 mb-1">Budget category</label>
                        <select value={budgetCategory} onChange={e => setBudgetCategory(e.target.value)} className="select-base">
                            <option value="">—</option>
                            {budgetCategories.map(c => <option key={c} value={c}>{c}</option>)}
                        </select>
                    </div>
                )}
                {type === 'income' ? (
                    <div>
                        <label className="block text-sm font-medium text-gray-700 mb-1">Category</label>
                        <select value={incomeCategoryOptions.includes(category) ? category : (incomeCategoryOptions[0] || 'Salary')} onChange={e => setCategory(e.target.value)} className="select-base">
                            {incomeCategoryOptions.map(c => <option key={c} value={c}>{c}</option>)}
                        </select>
                        <p className="mt-1 text-xs text-slate-500">
                            Use <strong>Salary</strong> for paycheck rows when you want broker-funding attribution to count toward salary-invest KPIs.
                        </p>
                    </div>
                ) : (
                    <div>
                        <label className="block text-sm font-medium text-gray-700 mb-1">Category (e.g. Rent)</label>
                        <input type="text" value={category} onChange={e => setCategory(e.target.value)} className="input-base" placeholder="Rent" />
                    </div>
                )}
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1">Day of month (1–28)</label>
                    <input type="number" min={1} max={28} value={dayOfMonth} onChange={e => setDayOfMonth(e.target.value)} className="input-base" />
                </div>
                <div className="flex items-center gap-2">
                    <input type="checkbox" id="recurring-enabled" checked={enabled} onChange={e => setEnabled(e.target.checked)} />
                    <label htmlFor="recurring-enabled" className="text-sm text-gray-700">Enabled (include when applying)</label>
                </div>
                <div className="flex items-center gap-2">
                    <input type="checkbox" id="recurring-add-manually" checked={addManually} onChange={e => setAddManually(e.target.checked)} />
                    <label htmlFor="recurring-add-manually" className="text-sm text-gray-700">Add manually only (do not auto-record on the day)</label>
                </div>
                <p className="text-xs text-slate-500">Existing eligible salary and transfer templates can be recorded automatically. Ordinary expense templates remain expected only regardless of this setting.</p>
                <div className="flex justify-end gap-2 pt-2">
                    <button type="button" onClick={onClose} className="btn-ghost">Cancel</button>
                    <button type="submit" className="btn-primary">{recurring ? 'Update' : 'Add'}</button>
                </div>
            </form>
        </Modal>
    );
};

const Transactions: React.FC<TransactionsProps> = ({ pageAction, clearPageAction, setActivePage, triggerPageAction }) => {
    const { data, updateTransaction, addTransaction, deleteTransaction, addRecurringTransaction, updateRecurringTransaction, deleteRecurringTransaction, applyRecurringForMonth, applyRecurringRuleForMonth, transactionsLoadWarning } = useContext(DataContext)!;
    const { computeData } = usePageDeferredData();
    const engineData = computeData ?? data;
    const confirmAction = useConfirmAction();
    const { exchangeRate } = useCurrency();
    const sarPerUsd = useCanonicalSpotFx();
    const { kpiSnapshot } = useDashboardCanonicalMetrics();
    const recurringList = data?.recurringTransactions ?? [];
    const auth = useContext(AuthContext);
    const sourceWalletRecovery=useSourceNativeRecovery(auth?.user?.id);
    const { formatCurrency, formatCurrencyString } = useFormatCurrency();
    const [userRole, setUserRole] = useState<UserRole>(() => (auth?.isAdmin ? 'Admin' : 'Restricted'));
    const [governanceReady, setGovernanceReady] = useState(false);
    const [permittedBudgetCategories, setPermittedBudgetCategories] = useState<string[]>([]);
    const [sharedBudgetCategories, setSharedBudgetCategories] = useState<string[]>([]);
    const [adminPendingTransactions, setAdminPendingTransactions] = useState<any[]>([]);
    const [isPendingLoading, setIsPendingLoading] = useState(false);
    const [pendingLoadError, setPendingLoadError] = useState<string | null>(null);
    const [pendingRefreshKey, setPendingRefreshKey] = useState(0);
    const [selectedPendingIds, setSelectedPendingIds] = useState<string[]>([]);
    const [isBulkReviewing, setIsBulkReviewing] = useState(false);
    const [pendingBudgetEdits, setPendingBudgetEdits] = useState<Record<string, string>>({});
    const [sharedAccounts, setSharedAccounts] = useState<Account[]>([]);

    const [recoveryFocus,setRecoveryFocus]=useState<string|null>(null);
    const [isTransactionModalOpen, setIsTransactionModalOpen] = useState(false);
    const [transactionToEdit, setTransactionToEdit] = useState<Transaction | null>(null);
    const [itemToDelete, setItemToDelete] = useState<Transaction | null>(null);
    const [cancelReason,setCancelReason]=useState('');
    const [isRecurringModalOpen, setIsRecurringModalOpen] = useState(false);
    const [recurringToEdit, setRecurringToEdit] = useState<RecurringTransaction | null>(null);
    const [applyingRecurring, setApplyingRecurring] = useState(false);
    const [applyingRecurringRuleId, setApplyingRecurringRuleId] = useState<string | null>(null);
    
    const monthStartDay = useMemo(() => resolveMonthStartDayFromData(data), [data]);

    const [filters, setFilters] = useState({ 
        accountId: 'all', 
        month: initialLedgerMonthIso(DEFAULT_FINANCIAL_MONTH_START_DAY),
        allMonths: false,
        monthMode: defaultLedgerMonthMode(DEFAULT_FINANCIAL_MONTH_START_DAY) as 'calendar' | 'fiscal',
        dateRangeOverride: undefined as { start: Date; end: Date } | undefined,
        nature: 'all' as 'all' | 'Fixed' | 'Variable',
        expenseType: 'all' as 'all' | 'Core' | 'Discretionary',
        budgetCategory: 'all' as 'all' | string,
        searchText: '',
        approvalStatus: 'all' as 'all' | 'Approved' | 'Pending' | 'Rejected',
        merchantQuery: '',
        recordedTransactionId: '',
    });
    const [sourceReviewHolds, setSourceReviewHolds] = useState<Array<{reason: string; source_count: number; blocks_account_application: boolean}>>([]);
    useEffect(() => {
        let active = true;
        setSourceReviewHolds([]);
        if (!supabase || !auth?.isAdmin || filters.accountId === 'all') return;
        void supabase.rpc('read_recovered_bank_scope', { p_account: filters.accountId }).then(({ data: review, error }) => {
            if (active && !error && Array.isArray(review?.holds)) setSourceReviewHolds(review.holds.filter((h: any) => typeof h?.reason === 'string' && Number.isSafeInteger(Number(h?.source_count))));
        }, () => {});
        return () => { active = false; };
    }, [filters.accountId, auth?.isAdmin]);
    const [transactionsVisibleCount, setTransactionsVisibleCount] = useState(TRANSACTIONS_LIST_PAGE_SIZE);
    const transactionListRef = React.useRef<HTMLDivElement>(null);

    useEffect(() => {
        setTransactionsVisibleCount(TRANSACTIONS_LIST_PAGE_SIZE);
    }, [filters.accountId, filters.month, filters.allMonths, filters.nature, filters.expenseType, filters.budgetCategory, filters.searchText, filters.approvalStatus, filters.merchantQuery, filters.recordedTransactionId]);

    useEffect(() => {
        setFilters((f) => {
            if (f.budgetCategory !== 'all') return f;
            return {
                ...f,
                month: initialLedgerMonthIso(monthStartDay),
                monthMode: defaultLedgerMonthMode(monthStartDay),
                dateRangeOverride: undefined,
            };
        });
    }, [monthStartDay]);

    const selectedMonthRangeLabel = useMemo(() => {
        if (filters.allMonths) return null;
        const range = ledgerDateRangeForFilters(filters, monthStartDay);
        if (!range) return null;
        if (monthStartDay === 1 && filters.monthMode !== 'fiscal') {
            return `${formatLedgerDateYmd(range.start)} – ${formatLedgerDateYmd(range.end)}`;
        }
        const [year, month] = filters.month.split('-').map(Number);
        if (!Number.isFinite(year) || !Number.isFinite(month)) return null;
        return financialMonthLabel({ year, month }, monthStartDay);
    }, [filters, monthStartDay]);

    const defaultMonthDateBounds = useMemo(() => {
        const range = ledgerDateRangeForFilters(filters, monthStartDay);
        if (!range) {
            const now = new Date();
            const fallback =
                monthStartDay === 1
                    ? calendarMonthRangeFromIsoKey(currentCalendarMonthIso(now))
                    : financialMonthRangeFromKey(
                          financialMonthKey(now, monthStartDay),
                          monthStartDay,
                      );
            if (!fallback) {
                return { from: '', to: '' };
            }
            return {
                from: formatLedgerDateYmd(fallback.start),
                to: formatLedgerDateYmd(fallback.end),
            };
        }
        return {
            from: formatLedgerDateYmd(range.start),
            to: formatLedgerDateYmd(range.end),
        };
    }, [filters.month, filters.monthMode, filters.allMonths, filters.dateRangeOverride, monthStartDay]);

    const [exportAccountId, setExportAccountId] = useState<string>('all');
    const [exportDateFrom, setExportDateFrom] = useState('');
    const [exportDateTo, setExportDateTo] = useState('');

    useEffect(() => {
        setExportDateFrom(defaultMonthDateBounds.from);
        setExportDateTo(defaultMonthDateBounds.to);
    }, [defaultMonthDateBounds.from, defaultMonthDateBounds.to]);

    useEffect(() => {
        setExportAccountId(filters.accountId);
    }, [filters.accountId]);

    useEffect(() => {
        let cancelled = false;
        const loadGovernanceData = async () => {
            if (cancelled) return;
            if (!supabase || !auth?.user) {
                setGovernanceReady(true);
                return;
            }

            setGovernanceReady(false);
            const role = (auth.isAdmin ? 'Admin' : 'Restricted') as UserRole;
            setUserRole(role);

            if (role === 'Restricted') {
                const { data: permissions } = await supabase
                    .from('permissions')
                    .select('category_id, categories(name)')
                    .eq('user_id', auth.user.id);

                const allowed = (permissions || []).map((p: any) => p.categories?.name).filter(Boolean);
                if (cancelled) return;
                setPermittedBudgetCategories(allowed);

                const { data: sharedRows } = await supabase
                    .rpc('get_shared_budgets_for_me')
                    .then((r) => r, () => ({ data: [] as any[] } as any));
                const sharedCats = Array.from(new Set(((sharedRows || []) as any[])
                    .map((row) => String(row?.category || '').trim())
                    .filter(Boolean)));
                if (cancelled) return;
                setSharedBudgetCategories(sharedCats);
            } else {
                setPermittedBudgetCategories([]);
                setSharedBudgetCategories([]);
            }

            if (!cancelled) setGovernanceReady(true);
        };

        void loadGovernanceData(); // Interactive entry permissions are required before submission, not background work.

        return () => {
            cancelled = true;

        };
    }, [auth?.user?.id, auth?.isAdmin]);

    useEffect(() => {
        const loadSharedAccounts = async () => {
            if (!supabase || !auth?.user?.id) {
                setSharedAccounts([]);
                return;
            }
            const { data: sharedRows } = await fetchSharedAccountsForMe(supabase, auth.user.id);
            const mapped = ((sharedRows || []) as any[])
                .map((r) => ({
                    id: String(r.account_id ?? r.id ?? ''),
                    name: String(r.name ?? 'Shared Account'),
                    type: (() => {
                        const t = String(r.type ?? '').trim().toLowerCase();
                        if (t.includes('credit')) return 'Credit';
                        if (t.includes('invest')) return 'Investment';
                        if (t.includes('sav')) return 'Savings';
                        return 'Checking';
                    })() as Account['type'],
                    balance: Number(r.balance ?? 0),
                    owner: r.owner ?? undefined,
                }))
                .filter((a) => !!a.id);
            setSharedAccounts(mapped);
        };
        loadSharedAccounts();
    }, [auth?.user?.id]);

    const availableAccounts = useMemo(() => {
        const base =
            userRole === 'Admin'
                ? ((data?.accounts ?? []) as Account[])
                : (getPersonalAccounts(data) as Account[]);
        const map = new Map<string, Account>();
        base.forEach((a) => map.set(a.id, a));
        sharedAccounts.forEach((a) => {
            if (!map.has(a.id)) map.set(a.id, a);
        });
        return Array.from(map.values());
    }, [data, sharedAccounts, userRole]);

    const scopedCashTransactions = useMemo(
        () => getScopedCashTransactions(engineData, availableAccounts.map((a) => a.id)),
        [engineData, availableAccounts],
    );

    const orphanTransactionCount = useMemo(() => {
        const pool = (data?.transactions ?? []).length;
        return Math.max(0, pool - scopedCashTransactions.length);
    }, [data?.transactions, scopedCashTransactions.length]);

    useEffect(() => {
        const loadPendingTransactions = async () => {
            const userId = auth?.user?.id;
            if (!supabase || !userId || !auth?.isAdmin) {
                setAdminPendingTransactions([]);
                setPendingLoadError(null);
                return;
            }
            setIsPendingLoading(true);
            setPendingLoadError(null);
            const db = supabase;
            const fetchPendingRows = async (selectClause: string) => {
                return db
                    .from('transactions')
                    .select(selectClause)
                    .eq('user_id', userId)
                    .in('status', ['Pending', 'pending'])
                    .order('date', { ascending: false });
            };

            let pendingRows: any[] = [];
            let pendingError: any = null;

            const rpcResult = await fetchPendingTransactionsForAdmin(db, userId);
            if (!rpcResult.error && Array.isArray(rpcResult.data)) {
                pendingRows = rpcResult.data;
            } else {
                for (let attempt = 0; attempt < 2; attempt++) {
                    const snakeCaseResult = await fetchPendingRows('id, user_id, description, amount, budget_category, date, status');
                    pendingRows = snakeCaseResult.data || [];
                    pendingError = snakeCaseResult.error;

                    if (pendingError?.code === '42703' || pendingError?.code === 'PGRST204') {
                        const camelCaseResult = await fetchPendingRows('id, user_id, description, amount, budgetCategory, date, status');
                        pendingRows = camelCaseResult.data || [];
                        pendingError = camelCaseResult.error;
                    }

                    if (!pendingError) break;
                    if (attempt < 1) {
                        await new Promise((resolve) => setTimeout(resolve, 250));
                    }
                }

                if (pendingError) {
                    console.error('Error loading admin pending transactions:', pendingError);
                    setAdminPendingTransactions([]);
                    const base = pendingError.message || 'Could not load pending transactions.';
                    const hint = /approve_pending_transaction|reject_pending_transaction|get_pending_transactions_for_admin|transactions|policy|rls/i.test(base)
                        ? ' Verify latest DB SQL migrations are applied. If RLS limits direct transaction reads, install the get_pending_transactions_for_admin RPC.'
                        : /approve_pending_transaction|reject_pending_transaction|transactions/i.test(base)
                        ? ' Verify latest DB SQL migrations are applied.'
                        : '';
                    setPendingLoadError(`${base}${hint}`);
                    setIsPendingLoading(false);
                    return;
                }
            }

            const normalized = (pendingRows || []).map((row: any) => ({
                ...row,
                budgetCategory: row.budgetCategory ?? row.budget_category ?? null,
            }));
            setAdminPendingTransactions(normalized);
            setPendingBudgetEdits((prev) => {
                const next: Record<string, string> = {};
                normalized.forEach((row: any) => {
                    next[String(row.id)] = prev[String(row.id)] ?? String(row.budgetCategory ?? '').trim();
                });
                return next;
            });
            setSelectedPendingIds((prev) => prev.filter((id) => normalized.some((row: any) => row.id === id)));
            setIsPendingLoading(false);
        };

        loadPendingTransactions();
    }, [auth?.isAdmin, auth?.user?.id, pendingRefreshKey]);

    const accountsById = useMemo(
        () => new Map<string, Account>(availableAccounts.map((a: Account) => [a.id, a])),
        [availableAccounts],
    );

    const formatCashTransactionDisplay = useCallback(
        (t: Transaction) => {
            const book = transactionBookCurrency(t, accountsById);
            return formatCurrencyString(t.amount, { inCurrency: book, showSecondary: true });
        },
        [accountsById, formatCurrencyString],
    );

    const formatRecurringDisplay = useCallback(
        (r: RecurringTransaction) => {
            const book = accountBookCurrency(accountsById.get(r.accountId));
            return formatCurrencyString(r.amount, { inCurrency: book, showSecondary: true });
        },
        [accountsById, formatCurrencyString],
    );

    const ledgerVisibilityScope = useMemo(
        () => ({
            mode: userRole === 'Admin' ? 'owner' as const : 'collaborator' as const,
            allowedBudgetCategories:
                userRole === 'Admin'
                    ? undefined
                    : Array.from(new Set([...permittedBudgetCategories, ...sharedBudgetCategories])),
            governanceReady: userRole === 'Admin' || governanceReady,
        }),
        [userRole, permittedBudgetCategories, sharedBudgetCategories, governanceReady],
    );

    const filteredTransactions = useMemo(() => {
        const filtered = filterTransactionsForLedgerView(
            scopedCashTransactions,
            filters,
            monthStartDay,
            ledgerVisibilityScope,
        );
        return sortByNewestFirst(filtered);
    }, [scopedCashTransactions, filters, monthStartDay, ledgerVisibilityScope]);

    const visibleTransactions = useMemo(
        () => filteredTransactions.slice(0, transactionsVisibleCount),
        [filteredTransactions, transactionsVisibleCount],
    );
    const hasMoreTransactions = filteredTransactions.length > visibleTransactions.length;

    const filteredTransactionsForExport = useMemo(() => {
        const start = exportDateFrom ? startOfUtcDayFromYmd(exportDateFrom) : null;
        const end = exportDateTo ? endOfUtcDayFromYmd(exportDateTo) : null;
        if (!start || !end) return [] as Transaction[];
        const filtered = filterTransactionsForLedgerExport(
            scopedCashTransactions,
            filters,
            {
                dateFrom: start,
                dateTo: end,
                accountId: exportAccountId,
                visibilityScope: ledgerVisibilityScope,
            },
            monthStartDay,
        );
        return sortByNewestFirst(filtered);
    }, [
        scopedCashTransactions,
        filters,
        exportAccountId,
        exportDateFrom,
        exportDateTo,
        monthStartDay,
        ledgerVisibilityScope,
    ]);

    const handleExportFilteredCsv = useCallback(() => {
        if (!exportDateFrom || !exportDateTo) {
            alert('Choose a start and end date for export.');
            return;
        }
        const start = startOfUtcDayFromYmd(exportDateFrom);
        const end = endOfUtcDayFromYmd(exportDateTo);
        if (start > end) {
            alert('End date must be on or after start date.');
            return;
        }
        if (filteredTransactionsForExport.length === 0) {
            alert('No transactions match this account and period.');
            return;
        }
        const rows = filteredTransactionsForExport.map((t: Transaction) => ({
            id: t.id,
            date: t.date,
            description: t.description,
            amount: t.amount,
            category: t.category,
            budgetCategory: t.budgetCategory,
            subcategory: t.subcategory,
            type: t.type,
            transactionNature: t.transactionNature,
            expenseType: t.expenseType,
            status: t.status,
            accountId: t.accountId,
            accountName: accountsById.get(t.accountId)?.name ?? '',
            transferGroupId: t.transferGroupId,
            transferRole: t.transferRole,
        }));
        const csv = exportCashTransactionsToCsv(rows);
        const blob = new Blob([csv], { type: 'text/csv;charset=utf-8' });
        const url = URL.createObjectURL(blob);
        const a = document.createElement('a');
        const accSlug =
            exportAccountId === 'all'
                ? 'all-accounts'
                : (accountsById.get(exportAccountId)?.name ?? exportAccountId).replace(/[^\w\-]+/g, '_').slice(0, 48);
        a.href = url;
        a.download = `finova-transactions-${accSlug}-${exportDateFrom}_to_${exportDateTo}.csv`;
        a.click();
        URL.revokeObjectURL(url);
    }, [exportDateFrom, exportDateTo, filteredTransactionsForExport, accountsById, exportAccountId]);

    const currentFinancialMonthKey = useMemo(
        () => currentFinancialMonthIso(new Date(), monthStartDay),
        [monthStartDay],
    );

    const transactionsForMonthKpis = useMemo(() => {
        if (filters.allMonths) return [] as Transaction[];
        return filterTransactionsForLedgerView(
            scopedCashTransactions,
            { ...filters, budgetCategory: 'all' },
            monthStartDay,
            ledgerVisibilityScope,
        );
    }, [scopedCashTransactions, filters, monthStartDay, ledgerVisibilityScope]);

    const usesCanonicalFinancialMonthKpis = useMemo(
        () =>
            filters.accountId === 'all' &&
            filters.nature === 'all' &&
            filters.expenseType === 'all' &&
            filters.budgetCategory === 'all' &&
            !filters.allMonths &&
            !filters.dateRangeOverride &&
            !filters.recordedTransactionId &&
            (filters.monthMode ?? defaultLedgerMonthMode(monthStartDay)) === 'fiscal' &&
            filters.month === currentFinancialMonthKey,
        [filters, currentFinancialMonthKey, monthStartDay],
    );

    const { monthlyIncome, monthlyExpenses, netCashflow, expenseBreakdown } = useMemo(() => {
        if (usesCanonicalFinancialMonthKpis && data && kpiSnapshot) {
            const cf = financialMonthNetCashflowSar(data, exchangeRate);
            const kpis = computeMonthlyCashflowKpisSar({
                data,
                uiSarPerUsd: exchangeRate,
                accounts: availableAccounts,
                transactions: transactionsForMonthKpis as Transaction[],
            });
            return {
                monthlyIncome: cf.monthlyIncomeSar,
                monthlyExpenses: cf.monthlyExpensesSar,
                netCashflow: cf.monthlyPnLSar,
                expenseBreakdown: kpis.expenseBreakdown,
            };
        }
        const kpis = computeMonthlyCashflowKpisSar({
            data,
            uiSarPerUsd: exchangeRate,
            accounts: availableAccounts,
            transactions: transactionsForMonthKpis as Transaction[],
        });
        return {
            monthlyIncome: kpis.incomeSar,
            monthlyExpenses: kpis.expenseSar,
            netCashflow: kpis.netSar,
            expenseBreakdown: kpis.expenseBreakdown,
        };
    }, [
        usesCanonicalFinancialMonthKpis,
        data,
        kpiSnapshot,
        exchangeRate,
        availableAccounts,
        transactionsForMonthKpis,
    ]);
    
    const allCategories = useMemo(
        (): string[] => Array.from(new Set(scopedCashTransactions.map((t) => t.category))),
        [scopedCashTransactions],
    );
    const finalizedNewCategoryNames = useMemo(
        () =>
            (data?.budgetRequests ?? [])
                .filter((r) => r.status === 'Finalized' && r.requestType === 'NewCategory')
                .map((r) => String(r.categoryName || '').trim())
                .filter(Boolean),
        [data?.budgetRequests],
    );
    /** Same names as Budgets page cards for the current financial month (not all historical budget rows). */
    const budgetCategories = useMemo(() => {
        const viewKey = financialMonthKey(new Date(), monthStartDay);
        return budgetCardCategoryNames({
            budgets: data?.budgets ?? [],
            viewKey,
            monthStartDay,
            userRole,
            permittedCategories: permittedBudgetCategories,
            sharedCategories: sharedBudgetCategories,
            finalizedNewCategoryNames,
        });
    }, [
        data?.budgets,
        monthStartDay,
        userRole,
        permittedBudgetCategories,
        sharedBudgetCategories,
        finalizedNewCategoryNames,
    ]);

    const transactionValidationWarnings = useMemo(() => {
        const warnings: string[] = [];
        const approved = filteredTransactions.filter((t: Transaction) => (t.status ?? 'Approved') === 'Approved');
        const uncategorized = approved.filter((t: Transaction) => countsAsExpenseForCashflowKpi(t) && !String(t.budgetCategory ?? t.category ?? '').trim()).length;
        if (uncategorized > 0) warnings.push(`${uncategorized} approved expense transaction(s) are missing budget category mapping.`);
        const invalidDates = approved.filter((t: Transaction) => Number.isNaN(new Date(t.date).getTime())).length;
        if (invalidDates > 0) warnings.push(`${invalidDates} transaction(s) have invalid dates.`);
        const unknownAccounts = approved.filter((t: Transaction) => !availableAccounts.some((a) => a.id === t.accountId)).length;
        if (unknownAccounts > 0) warnings.push(`${unknownAccounts} transaction(s) reference missing accounts.`);
        const invalidAmounts = approved.filter((t: Transaction) => !Number.isFinite(Number(t.amount)) || Number(t.amount) === 0).length;
        if (invalidAmounts > 0) warnings.push(`${invalidAmounts} transaction(s) have invalid/zero amount.`);
        return warnings;
    }, [filteredTransactions, availableAccounts]);

    const handleOpenTransactionModal = (transaction: Transaction | null = null) => {
        if (transaction && isReconciliationLedgerCategory(transaction.category)) {
            toast(
                'Reconciliation / Opening Balance rows are protocol-managed. Use Accounts → Reconcile Balance, or reverse from System Health → Reconciliation audit.',
                'info',
            );
            if (typeof window !== 'undefined') {
                window.location.hash = 'reconciliation-audit-log';
            }
            return;
        }
        if (transaction && isTransferLeg(transaction)) {
            toast(
                'This is one leg of a transfer: amount, account, date and direction are locked so the paired leg cannot be orphaned. Description and memo can still be edited.',
                'info',
            );
        }
        setTransactionToEdit(transaction);
        setIsTransactionModalOpen(true);
    };

    useEffect(() => {
        if (!pageAction) return;
        if(pageAction.startsWith('filter-by-recorded-id:')){
            const id=pageAction.slice('filter-by-recorded-id:'.length);
            if(auth?.isAdmin&&auth.isApproved===true&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id)){
                setFilters(prev=>({...prev,recordedTransactionId:id,accountId:'all',allMonths:true,dateRangeOverride:undefined,nature:'all',expenseType:'all',budgetCategory:'all',searchText:'',approvalStatus:'Approved',merchantQuery:''}));
                window.setTimeout(()=>transactionListRef.current?.scrollIntoView({behavior:'smooth',block:'start'}),120);
            }
            return scheduleClearPageAction(clearPageAction);
        }
        setFilters(prev=>prev.recordedTransactionId?{...prev,recordedTransactionId:''}:prev);
        if(/^focus-recovery:(verified_source_review|booked_claims|marked_payment|existing_liability):[0-9a-f-]{36}$/i.test(pageAction)){setRecoveryFocus(pageAction.slice('focus-recovery:'.length));return scheduleClearPageAction(clearPageAction);}
        if (pageAction === 'open-transaction-modal') {
            handleOpenTransactionModal();
            return scheduleClearPageAction(clearPageAction);
        }
        if (pageAction.startsWith('filter-by-budget:')) {
            const parsed = parseFilterByBudgetPageAction(pageAction);
            if (!parsed) {
                return scheduleClearPageAction(clearPageAction);
            }
            const { category, period, year, month } = parsed;
            const monthIso = `${year.toString().padStart(4, '0')}-${month.toString().padStart(2, '0')}`;
            if (period === 'monthly') {
                setFilters((prev) => ({
                    ...prev,
                    accountId: 'all',
                    month: monthIso,
                    allMonths: false,
                    monthMode: 'fiscal',
                    dateRangeOverride: undefined,
                    nature: 'all',
                    expenseType: 'all',
                    budgetCategory: category || 'all',
                }));
            } else {
                const range = budgetDrillDownDateRange(parsed, monthStartDay);
                setFilters((prev) => ({
                    ...prev,
                    accountId: 'all',
                    month: monthIso,
                    allMonths: false,
                    monthMode: 'calendar',
                    dateRangeOverride: range,
                    nature: 'all',
                    expenseType: 'all',
                    budgetCategory: category || 'all',
                }));
            }
            window.setTimeout(() => {
                transactionListRef.current?.scrollIntoView({ behavior: 'smooth', block: 'start' });
            }, 120);
            return scheduleClearPageAction(clearPageAction);
        }
        if (pageAction.startsWith('filter-by-month:')) {
            const monthKey = decodeURIComponent(pageAction.slice('filter-by-month:'.length));
            setFilters((prev) => ({
                ...prev,
                month: monthKey,
                allMonths: false,
                monthMode: defaultLedgerMonthMode(monthStartDay),
                dateRangeOverride: undefined,
                budgetCategory: 'all',
            }));
            return scheduleClearPageAction(clearPageAction);
        }
        if (pageAction.startsWith('filter-by-merchant:')) {
            const merchant = decodeURIComponent(pageAction.slice('filter-by-merchant:'.length));
            setFilters((prev) => ({
                ...prev,
                merchantQuery: merchant,
                searchText: merchant,
            }));
            return scheduleClearPageAction(clearPageAction);
        }
        if (pageAction.startsWith('filter-plan-expense:')) {
            const [, rawYear, rawMonth, ...catParts] = pageAction.split(':');
            const year = Number(rawYear) || new Date().getFullYear();
            const month = Math.min(12, Math.max(1, Number(rawMonth) || 1));
            const category = decodeURIComponent(catParts.join(':') || '');
            setFilters((prev) => ({
                ...prev,
                month: `${year.toString().padStart(4, '0')}-${month.toString().padStart(2, '0')}`,
                monthMode: defaultLedgerMonthMode(monthStartDay),
                dateRangeOverride: undefined,
                budgetCategory: category || 'all',
                nature: 'all',
                expenseType: 'all',
            }));
            window.setTimeout(() => {
                transactionListRef.current?.scrollIntoView({ behavior: 'smooth', block: 'start' });
            }, 120);
            return scheduleClearPageAction(clearPageAction);
        }
    }, [pageAction, clearPageAction, monthStartDay]);

    const handleSaveTransaction = async (transaction: Omit<Transaction, 'id'> | Transaction,recoverable?:RecoverableIntent,manual?:{requestId:string;sourceReference:string;correctionReason?:string;budgetPeriodIntent?:BudgetPeriodIntent}) => {
        const markRecoverable=async(id:string)=>{if(!recoverable||!supabase)return;const r=await supabase.rpc('record_typed_recovery_intent',{p_transaction:id,p_counterparty:recoverable.counterparty,p_amount:recoverable.amount,p_due_date:recoverable.dueDate,p_classification:recoverable.classification});if(r.error||r.data?.financial_posting!==false)throw Error('Payment saved but private marker not confirmed');};
        if(userRole==='Restricted'&&!governanceReady){alert('Assigned category permissions are still loading. Try again after they are verified.');throw Error('Permissions pending');}
        const allowedRestrictedCategories = new Set([...permittedBudgetCategories, ...sharedBudgetCategories]);
        if (userRole === 'Restricted' && transaction.type === 'expense' && (!transaction.budgetCategory || !allowedRestrictedCategories.has(transaction.budgetCategory))) {
            alert('You can only submit expenses under your assigned budget categories.');
            throw new Error('Restricted category');
        }

        if ('id' in transaction) {
            const ok = await updateTransaction(transaction, { confirmed: true,manualRequestId:manual?.requestId,sourceReference:manual?.sourceReference,correctionReason:manual?.correctionReason });
            if (!ok) throw new Error('Transaction blocked');
            if(recoverable)try{await markRecoverable(transaction.id);}catch{alert('Payment saved. Recoverable marker not confirmed; retry on this existing transaction.');}
        } else {
            const nextStatus = userRole === 'Restricted' ? 'Pending' : 'Approved';
            const ok = await addTransaction({ ...transaction, status: nextStatus }, { confirmed: true,onCreated:recoverable?markRecoverable:undefined,manualRequestId:manual?.requestId,sourceReference:manual?.sourceReference,budgetPeriodIntent:manual?.budgetPeriodIntent });
            if (!ok) throw new Error('Transaction blocked');
        }
    };
    
    const handleSaveAndTrade = async (transaction: Omit<Transaction, 'id'>,manual?:{requestId:string;sourceReference:string}) => {
        if(userRole==='Restricted'&&!governanceReady){alert('Assigned category permissions are still loading. Try again after they are verified.');throw Error('Permissions pending');}
        const allowedRestrictedCategories = new Set([...permittedBudgetCategories, ...sharedBudgetCategories]);
        if (userRole === 'Restricted' && (!transaction.budgetCategory || !allowedRestrictedCategories.has(transaction.budgetCategory))) {
            alert('You can only submit expenses under your assigned budget categories.');
            throw new Error('Restricted category');
        }
        const nextStatus = userRole === 'Restricted' ? 'Pending' : 'Approved';
        const ok = await addTransaction({ ...transaction, status: nextStatus }, { confirmed: true,manualRequestId:manual?.requestId,sourceReference:manual?.sourceReference });
        if (!ok) throw new Error('Transaction blocked');
        triggerPageAction('Investments', `open-trade-modal:with-amount:${Math.abs(transaction.amount)}`);
    };
    
    const handleConfirmDelete = () => {
        if (!itemToDelete) return;
        if(cancelReason.trim().length<3)return;
        void deleteTransaction(itemToDelete.id,cancelReason.trim());
        setItemToDelete(null);setCancelReason('');
    };

    const handleSaveRecurring = (r: Omit<RecurringTransaction, 'id' | 'user_id'>) => {
        if (recurringToEdit) {
            updateRecurringTransaction({ ...recurringToEdit, ...r });
            setRecurringToEdit(null);
        } else {
            addRecurringTransaction(r, { confirmed: true });
        }
        setIsRecurringModalOpen(false);
    };

    const handleApplyRecurringForMonth = async () => {
        const [year, month] = filters.month.split('-').map(Number);
        const activeRules = recurringList.filter((r) => r.enabled && !r.addManually).length;
        const monthLabel = filters.month;
        const ok = await confirmAction(summarizeApplyRecurringForConfirm(monthLabel, activeRules));
        if (!ok) return;
        setApplyingRecurring(true);
        try {
            const { applied, skipped } = await applyRecurringForMonth(year, month);
            alert(
                `Recurring: ${applied} transaction(s) created, ${skipped} not posted (e.g. already in this month, rule missing, or post failed — see any error above).`,
            );
        } catch (e) {
            // already alerted in context
        } finally {
            setApplyingRecurring(false);
        }
    };

    const handleApplyOneRecurringForMonth = async (ruleId: string) => {
        const [year, month] = filters.month.split('-').map(Number);
        const rule = recurringList.find((r) => r.id === ruleId);
        const ok = await confirmAction({
            title: 'Apply this recurring rule?',
            message: `Create one transaction from "${rule?.description ?? 'this rule'}" for ${filters.month}?`,
            confirmLabel: 'Apply',
            details: rule
                ? [`${rule.type} · ${rule.amount}`, `Day ${rule.dayOfMonth} of month`]
                : [],
        });
        if (!ok) return;
        setApplyingRecurringRuleId(ruleId);
        try {
            const res = await applyRecurringRuleForMonth(ruleId, year, month);
            if (res.applied) {
                alert('Created 1 transaction from this rule for the selected month.');
            } else if (res.skipReason === 'already') {
                alert('This rule already has a matching transaction in that month (nothing added).');
            } else if (res.skipReason === 'disabled') {
                alert('This recurring rule is paused. Enable it, then apply again.');
            } else if (res.skipReason === 'manual') {
                alert('This rule is set to add manually only — use Add transaction instead.');
            } else if (res.skipReason === 'not_found') {
                alert('That recurring rule no longer exists. Refresh the page.');
            } else {
                alert('Could not create the transaction. If an error appeared above, fix it and try again.');
            }
        } finally {
            setApplyingRecurringRuleId(null);
        }
    };
    
    const toHijri = (gregorianDateStr: string): string => {
        const date = new Date(gregorianDateStr);
        return new Intl.DateTimeFormat('ar-SA-u-ca-islamic', { day: 'numeric', month: 'long', year: 'numeric', numberingSystem: 'latn' }).format(date);
    };


    const ensurePendingStatusCleared = async (transactionId: string, nextStatus: 'Approved' | 'Rejected', rejectionReason?: string) => {
        if (!supabase || !auth?.user?.id) return;
        const uid = auth.user.id;
        const { data: verifyRow } = await supabase
            .from('transactions')
            .select('id, status')
            .eq('id', transactionId)
            .eq('user_id', uid)
            .maybeSingle();
        const status = String((verifyRow as any)?.status || '').toLowerCase();
        if (status && status !== 'pending') return;
        const patch: Record<string, unknown> = { status: nextStatus };
        if (nextStatus === 'Rejected') patch.rejection_reason = rejectionReason || null;
        await supabase
            .from('transactions')
            .update(patch)
            .eq('id', transactionId)
            .eq('user_id', uid)
            .in('status', ['Pending', 'pending']);
    };

    const persistPendingBudgetCategory = async (transactionId: string, budgetCategory: string | undefined) => {
        if (!supabase || !auth?.user?.id) return;
        const uid = auth.user.id;
        const normalizedBudget = String(budgetCategory ?? '').trim();
        const payloads = [{ budget_category: normalizedBudget || null }, { budgetCategory: normalizedBudget || null }];
        for (const payload of payloads) {
            const { error } = await supabase
                .from('transactions')
                .update(payload as any)
                .eq('id', transactionId)
                .eq('user_id', uid)
                .in('status', ['Pending', 'pending']);
            if (!error) break;
        }
        setAdminPendingTransactions((prev) =>
            prev.map((t) => (String(t.id) === String(transactionId) ? { ...t, budgetCategory: normalizedBudget || undefined } : t)),
        );
    };

    const reviewPendingTransaction = async (transactionId: string, status: 'Approved' | 'Rejected') => {
        if (!supabase || !auth?.user?.id) return;
        const uid = auth.user.id;
        const pendingRow = adminPendingTransactions.find((t) => String(t.id) === String(transactionId));
        const selectedBudget = String(pendingBudgetEdits[transactionId] ?? pendingRow?.budgetCategory ?? '').trim();
        const manualReview=await supabase.rpc('read_my_manual_pending_reviews');
        const managed=Array.isArray(manualReview.data)?manualReview.data.find((x:any)=>x.transaction_id===transactionId):undefined;
        if(managed){
            if(status==='Approved'&&selectedBudget&&selectedBudget!==managed.budget_category){alert('The contributor must correct the exact original submitted category; reviewers cannot rewrite it.');return;}
            const reason=status==='Rejected'?window.prompt('Optional rejection reason for original audit:'):'';
            if(reason===null)return;
            const r=await supabase.rpc('apply_my_manual_ledger_transition',{p_id:crypto.randomUUID(),p_transaction:transactionId,p_req:{action:status==='Approved'?'approve':'reject',reason,confirmed:true}});
            if(r.error||!r.data?.status){alert(r.error?.message??'Manual source review not confirmed.');return;}
            setAdminPendingTransactions(prev=>prev.filter(t=>t.id!==transactionId));setSelectedPendingIds(prev=>prev.filter(id=>id!==transactionId));setPendingRefreshKey(k=>k+1);invalidatePendingTransactionsCache(uid);window.dispatchEvent(new Event('finova:manual-ledger-changed'));return;
        }

        if (status === 'Approved') {
            if (!selectedBudget) {
                alert('Please map this transaction to a budget category before approval.');
                return;
            }
            await persistPendingBudgetCategory(transactionId, selectedBudget);
        }

        if (status === 'Approved') {
            const { data: approved, error: approveError } = await supabase.rpc('approve_pending_transaction', {
                p_transaction_id: transactionId,
            });

            // DB returns false when transaction not found (no exception); or we get P0001 from old DB
            const notFound = approved === false || approveError?.code === 'P0001' || approveError?.message?.includes('not found');
            if (notFound) {
                setAdminPendingTransactions(prev => prev.filter(t => t.id !== transactionId));
                setSelectedPendingIds((prev) => prev.filter((id) => id !== transactionId));
                return;
            }

            if (approveError) {
                // Backward-compatible fallback for environments where the new RPC isn't deployed yet.
                const { error: statusError } = await supabase
                    .from('transactions')
                    .update({ status })
                    .eq('id', transactionId)
                    .eq('user_id', uid);
                if (statusError) {
                    // If transaction doesn't exist, remove from UI instead of showing error
                    if (statusError.message?.includes('not found') || statusError.code === 'PGRST116') {
                        setAdminPendingTransactions(prev => prev.filter(t => t.id !== transactionId));
                        setSelectedPendingIds((prev) => prev.filter((id) => id !== transactionId));
                        return;
                    }
                    alert(`Failed to approve transaction: ${approveError.message}`);
                    return;
                }

                const row = adminPendingTransactions.find((t) => t.id === transactionId);
                if (row?.budgetCategory && row.amount) {
                    const { error: applyError } = await supabase.rpc('apply_approved_transaction_to_category', {
                        p_category_name: row.budgetCategory,
                        p_amount: Math.abs(Number(row.amount))
                    });
                    if (applyError) {
                        alert(`Transaction approved but category balance update failed: ${applyError.message}`);
                    }
                }
            }

            await ensurePendingStatusCleared(transactionId, 'Approved');
            
            // Refresh transaction data to get updated status and sync to shared budgets
            const { data: updatedTx } = await supabase
                .from('transactions')
                .select('*')
                .eq('id', transactionId)
                .eq('user_id', uid)
                .maybeSingle();
            
            if (updatedTx) {
                // Find the transaction in local state and update it, which will trigger sync to shared budgets.
                // system: true — DB already approved; skip posting-policy toast on zero-balance accounts.
                const existingTx = data?.transactions?.find(t => t.id === transactionId);
                if (existingTx) {
                    await updateTransaction(
                        {
                            ...existingTx,
                            status: 'Approved' as const,
                        },
                        { system: true },
                    );
                } else {
                    const newTx = {
                        id: updatedTx.id,
                        date: updatedTx.date,
                        description: updatedTx.description,
                        amount: Number(updatedTx.amount),
                        category: updatedTx.category,
                        subcategory: updatedTx.subcategory,
                        budgetCategory: updatedTx.budget_category || updatedTx.budgetCategory,
                        type: updatedTx.type,
                        accountId: updatedTx.account_id || updatedTx.accountId,
                        status: 'Approved' as const,
                        transactionNature: updatedTx.transaction_nature || updatedTx.transactionNature,
                        expenseType: updatedTx.expense_type || updatedTx.expenseType,
                    };
                    await updateTransaction(newTx as Transaction, { system: true });
                }
            }
            
            // Successfully approved - remove from UI
            setAdminPendingTransactions(prev => prev.filter(t => t.id !== transactionId));
            setSelectedPendingIds((prev) => prev.filter((id) => id !== transactionId));
            setPendingBudgetEdits((prev) => {
                const next = { ...prev };
                delete next[transactionId];
                return next;
            });
            setPendingRefreshKey((k) => k + 1);
            if (auth?.user?.id) invalidatePendingTransactionsCache(auth.user.id);
        } else {
            const reason = window.prompt('Optional rejection reason for audit/history:');
            if (reason === null) {
                // User cancelled the prompt
                return;
            }
            const rejectionReason = reason || '';
            const { data: rejected, error: rejectError } = await supabase.rpc('reject_pending_transaction', {
                p_transaction_id: transactionId,
                p_reason: rejectionReason,
            });

            // DB returns false when transaction not found (no exception); or we get P0001 from old DB
            const notFoundReject = rejected === false || rejectError?.code === 'P0001' || rejectError?.message?.includes('not found');
            if (notFoundReject) {
                setAdminPendingTransactions(prev => prev.filter(t => t.id !== transactionId));
                setSelectedPendingIds((prev) => prev.filter((id) => id !== transactionId));
                return;
            }

            if (rejectError) {
                // Backward-compatible fallback for environments where the new RPC isn't deployed yet
                const { error: updateError } = await supabase
                    .from('transactions')
                    .update({ status: 'Rejected', rejection_reason: rejectionReason || null })
                    .eq('id', transactionId)
                    .eq('user_id', uid);
                if (updateError) {
                    // If transaction doesn't exist, remove from UI instead of showing error
                    if (updateError.message?.includes('not found') || updateError.code === 'PGRST116') {
                        setAdminPendingTransactions(prev => prev.filter(t => t.id !== transactionId));
                        setSelectedPendingIds((prev) => prev.filter((id) => id !== transactionId));
                        return;
                    }
                    alert(`Failed to reject transaction: ${rejectError.message}`);
                    return;
                }
            }

            await ensurePendingStatusCleared(transactionId, 'Rejected', rejectionReason);
            // Successfully rejected - remove from UI
            setAdminPendingTransactions(prev => prev.filter(t => t.id !== transactionId));
            setSelectedPendingIds((prev) => prev.filter((id) => id !== transactionId));
            setPendingBudgetEdits((prev) => {
                const next = { ...prev };
                delete next[transactionId];
                return next;
            });
            setPendingRefreshKey((k) => k + 1);
            if (auth?.user?.id) invalidatePendingTransactionsCache(auth.user.id);
        }
    };

    const togglePendingSelection = (transactionId: string) => {
        setSelectedPendingIds((prev) => prev.includes(transactionId) ? prev.filter((id) => id !== transactionId) : [...prev, transactionId]);
    };

    const handleBulkReview = async (status: 'Approved' | 'Rejected') => {
        if (selectedPendingIds.length === 0) return;
        setIsBulkReviewing(true);
        for (const id of selectedPendingIds) {
            await reviewPendingTransaction(id, status);
        }
        setIsBulkReviewing(false);
    };

    return (
        <PageLayout
            title="Transactions"
            description="Track income and expenses. Import from bank or trading statements for less manual entry."
            action={
                <div className="flex flex-wrap items-center gap-2">
                    {setActivePage && (
                        <button type="button" onClick={() => setActivePage('Statement Upload')} className="btn-outline flex items-center gap-2">
                            <StatementIcons.upload className="h-5 w-5" />
                            Import from statements
                        </button>
                    )}
                    <button type="button" onClick={() => handleOpenTransactionModal()} className="btn-primary">Add Transaction</button>
                </div>
            }
        >
            {auth?.isAdmin&&<SourceNativeRecoveryPanel reports={sourceWalletRecovery.reports.filter(r=>r.source_type==='wallet'&&(filters.accountId==='all'||filters.accountId===r.account_id))}/> }
            <NativeBankStatementLedgerPanel accountId={filters.accountId} />
            <RecordedExpenseClassificationReview/>
            <RajhiCardPeerLedgerPanel accountId={filters.accountId} />
            {filters.accountId!=='all' && <CompleteBankEconomicSourcePanel accountId={filters.accountId}/>}
            {sourceReviewHolds.some(h => h.blocks_account_application) && (
              <div role="status" className="section-card p-3 text-sm text-amber-800 bg-amber-50">Source account attribution is held: historical shared household budget classification needs corroboration before changing recorded expenses. No existing budget amount was changed.</div>
            )}
            {sourceReviewHolds.some(h => h.reason === 'owner_closed_savings_archive_relationship_no_balance') && (<div role="status" className="section-card p-3 text-sm text-amber-800 bg-amber-50">Owner-confirmed closed savings relationship: exact historical bank transfers only. No active account, opening balance, personal expense or earned income inferred.</div>)}
            {sourceReviewHolds.some(h => h.reason === 'owner_reimbursement_original_bill_unlinked') && (<div role="status" className="section-card p-3 text-sm text-amber-800 bg-amber-50">Owner-confirmed account movements match the source balance. Reimbursement is not earned income; original bill linkage remains unverified. Personal shared expense retained.</div>)}
            {sourceReviewHolds.some(h => h.reason === 'owner_future_third_party_reimbursement_review_nonledger') && (
              <div role="status" className="section-card p-3 text-sm text-amber-800 bg-amber-50">Third-party reimbursement is a separate future review note. No new repayment, income or receivable was inferred.</div>
            )}
            {(data?.recoveredBankBrokerRoutes ?? []).map(r => (
              <div role="status" key={r.id} aria-label="Verified effective bank transfer" className="section-card p-3 text-sm text-slate-700">Reviewed source bank-to-investment transfer {r.source_date}. Cash and capital are unchanged; original source ledger and broker funding record are preserved.</div>
            ))}
            {(data?.transactions ?? []).some(t => isSourceMovementClassificationHeld(t) || String(t.rejectionReason ?? "").startsWith("Source attribution held:")) && (
              <div role="status" className="section-card p-3 text-sm text-amber-800 bg-amber-50">Verified source cash movements may have their economic classification held. They remain in the ledger without counting as earned income or personal expense. Original wrong-account attribution is retained for review.</div>
            )}
            <ReimbursementTracker focusCase={recoveryFocus} openLiabilities={setActivePage?()=>setActivePage('Liabilities'):undefined}/><ThirdPartyReimbursementsPanel /><OriginalRefundRegister/><CrossScopeRefundAuthorityPanel/><IssuerRefundInventory/><ExceptionalMovementReviewPanel />
            <BudgetPeriodRegister/><ManualLedgerAuditPanel/><LegacyPayrollCorrectionPanel/><HistoricalCardAnchorRecoveryPanel/>
<RecurringBillPanel/>
            <SectionCard
                title="Recurring (monthly) transactions"
                collapsible
                collapsibleSummary="Legacy templates · ordinary expenses expected only"
                defaultExpanded
                headerAction={
                    <div className="flex items-center gap-2">
                        <InfoHint text="Legacy salary/transfer templates retain their existing controls. Ordinary expense rules are expected only; record an actual posting once and link its monthly bill receipt above." />
                        <button
                            type="button"
                            onClick={handleApplyRecurringForMonth}
                            disabled={applyingRecurring || applyingRecurringRuleId !== null || recurringList.length === 0}
                            className="btn-primary disabled:opacity-50 disabled:cursor-not-allowed"
                        >
                            {applyingRecurring ? 'Applying…' : `Apply all for ${new Date(filters.month + '-01').toLocaleDateString('en-US', { month: 'short', year: 'numeric' })}`}
                        </button>
                        <button type="button" onClick={() => { setRecurringToEdit(null); setIsRecurringModalOpen(true); }} className="btn-outline">
                            Add recurring
                        </button>
                    </div>
                }
            >
                {recurringList.length === 0 ? (
                    <p className="empty-state">No recurring rules yet. Add one (e.g. salary to an account, or rent from an account and budget).</p>
                ) : (
                    <ul className="space-y-2">
                        {recurringList.map((r) => (
                            <li key={r.id} className={`flex flex-wrap items-center justify-between gap-2 p-3 rounded-lg border ${r.enabled ? 'bg-slate-50/50 border-slate-200' : 'bg-gray-100/50 border-gray-200 opacity-75'}`}>
                                <div className="flex-1 min-w-0">
                                    <span className="font-medium text-dark">{r.description}</span>
                                    <span className={`ml-2 text-sm font-medium ${r.type === 'income' ? 'text-green-700' : 'text-red-700'}`}>
                                        {r.type === 'income' ? '+' : '−'}{formatRecurringDisplay(r)}
                                    </span>
                                    <span className="text-xs text-gray-500 ml-2">
                                        • Day {r.dayOfMonth} • {availableAccounts.find(a => a.id === r.accountId)?.name ?? r.accountId}
                                        {r.type === 'expense' && r.budgetCategory && ` • ${r.budgetCategory}`}
                                        {isExpectedOnlyRecurringExpense(r) ? <span className="ml-1 text-slate-500">(expected only)</span> : r.addManually ? <span className="ml-1 text-slate-500">(manual)</span> : <span className="ml-1 text-emerald-600">(auto)</span>}
                                    </span>
                                    {!r.enabled && <span className="ml-2 text-xs text-amber-600">(paused)</span>}
                                </div>
                                <div className="flex flex-wrap items-center gap-1">
                                    <button
                                        type="button"
                                        onClick={() => handleApplyOneRecurringForMonth(r.id)}
                                        disabled={
                                            applyingRecurring ||
                                            applyingRecurringRuleId !== null ||
                                            !r.enabled ||
                                            isExpectedOnlyRecurringExpense(r) ||
                                            r.addManually === true
                                        }
                                        className="btn-outline text-xs px-2 py-1 whitespace-nowrap disabled:opacity-50 disabled:cursor-not-allowed"
                                        title={
                                            isExpectedOnlyRecurringExpense(r) ? 'Expected expense only; link actual bill receipt above.' : !r.enabled
                                                ? 'Enable this rule to post from it.'
                                                : r.addManually
                                                  ? 'Manual-only rules are not auto-posted.'
                                                  : `Post this rule once for ${new Date(filters.month + '-01').toLocaleDateString('en-US', { month: 'short', year: 'numeric' })}`
                                        }
                                    >
                                        {applyingRecurringRuleId === r.id ? 'Applying…' : 'Apply'}
                                    </button>
                                    <button type="button" onClick={() => { setRecurringToEdit(r); setIsRecurringModalOpen(true); }} className="p-1.5 text-gray-500 hover:text-primary rounded" title="Edit"><PencilIcon className="h-4 w-4" /></button>
                                    <button type="button" onClick={() => deleteRecurringTransaction(r.id)} className="p-1.5 text-gray-500 hover:text-red-600 rounded" title="Delete"><TrashIcon className="h-4 w-4" /></button>
                                </div>
                            </li>
                        ))}
                    </ul>
                )}
            </SectionCard>

            {userRole === 'Admin' && (
                <div className="bg-white p-5 rounded-xl shadow-md border border-amber-200">
                    <div className="flex flex-wrap items-center justify-between gap-2 mb-3">
                        <div className="flex items-center gap-2">
                            <h2 className="text-xl font-semibold text-dark">Admin Review Queue</h2>
                            <span className="text-xs px-2 py-0.5 rounded-full bg-amber-100 text-amber-800 border border-amber-200">{adminPendingTransactions.length} pending</span>
                        </div>
                        <div className="flex items-center gap-2">
                            <button type="button" disabled={selectedPendingIds.length === 0 || isBulkReviewing} onClick={() => handleBulkReview('Approved')} className="btn-outline text-xs disabled:opacity-50">Approve selected</button>
                            <button type="button" disabled={selectedPendingIds.length === 0 || isBulkReviewing} onClick={() => handleBulkReview('Rejected')} className="btn-outline text-xs disabled:opacity-50">Reject selected</button>
                            <button type="button" onClick={() => { if (auth?.user?.id) invalidatePendingTransactionsCache(auth.user.id); setPendingRefreshKey((k) => k + 1); }} className="btn-outline text-xs">Refresh pending</button>
                        </div>
                    </div>
                    {pendingLoadError && <p className="text-xs text-rose-700 mb-2">{pendingLoadError}</p>}
                    {isPendingLoading ? (
                        <p className="text-sm text-slate-500">Loading pending transactions…</p>
                    ) : adminPendingTransactions.length === 0 ? (
                        <p className="text-sm text-slate-600">No pending transactions right now. When restricted users submit expenses, they appear here for approval.</p>
                    ) : (
                        <div className="space-y-3">
                            {adminPendingTransactions.map((pending) => (
                                <div key={pending.id} className="p-3 rounded-lg border flex flex-col md:flex-row md:items-center md:justify-between gap-2">
                                    <div>
                                        <label className="inline-flex items-center gap-2 mr-2">
                                            <input type="checkbox" checked={selectedPendingIds.includes(pending.id)} onChange={() => togglePendingSelection(pending.id)} />
                                            <span className="text-xs text-slate-500">Select</span>
                                        </label>
                                        <p className="font-semibold">{pending.description}</p>
                                        <p className="text-xs text-gray-500">{pending.budgetCategory || 'Unmapped'} • {new Date(pending.date).toLocaleDateString()}</p>
                                        <div className="mt-1">
                                            <label htmlFor={`pending-budget-${pending.id}`} className="sr-only">Map to budget</label>
                                            <select
                                                id={`pending-budget-${pending.id}`}
                                                value={pendingBudgetEdits[String(pending.id)] ?? pending.budgetCategory ?? ''}
                                                onChange={(e) => setPendingBudgetEdits((prev) => ({ ...prev, [String(pending.id)]: e.target.value }))}
                                                className="text-xs rounded border border-slate-300 px-2 py-1"
                                            >
                                                <option value="">Map to budget…</option>
                                                {budgetCategories.map((c) => (
                                                    <option key={`${pending.id}-${c}`} value={c}>{c}</option>
                                                ))}
                                            </select>
                                        </div>
                                    </div>
                                    <div className="flex items-center gap-2">
                                        <span className="font-semibold text-amber-700">
                                            {formatCurrencyString(Number(pending.amount) || 0, {
                                                inCurrency: accountBookCurrency(
                                                    accountsById.get(String((pending as { accountId?: string }).accountId ?? (pending as { account_id?: string }).account_id ?? '')),
                                                ),
                                                showSecondary: true,
                                            })}
                                        </span>
                                        <button onClick={() => reviewPendingTransaction(pending.id, 'Approved')} className="px-3 py-1 text-xs rounded bg-green-600 text-white">Approve</button>
                                        <button onClick={() => reviewPendingTransaction(pending.id, 'Rejected')} className="px-3 py-1 text-xs rounded bg-red-600 text-white">Reject</button>
                                    </div>
                                </div>
                            ))}
                        </div>
                    )}
                </div>
            )}

            <div className="cards-grid grid grid-cols-1 md:grid-cols-3">
                <Card title="Income" value={hasRetirementMixedAccounting(data)?'N/A — mixed source cashflow held':formatCurrencyString(monthlyIncome)} />
                <Card title="Expenses" value={hasRetirementMixedAccounting(data)?'N/A — use exact budget expense allocation':formatCurrencyString(monthlyExpenses)} />
                <Card title="Net Flow" value={hasRetirementMixedAccounting(data)?'N/A — mixed source cashflow held':formatCurrency(netCashflow, { colorize: true })} trend={hasRetirementMixedAccounting(data)?undefined:netCashflow >= 0 ? 'SURPLUS' : 'DEFICIT'} />
            </div>

            {data && (() => {
                const incomeStability = computeIncomeStability(data);
                const incomeTaxonomy = summarizeIncomeTaxonomy(filteredTransactions);
                if (incomeTaxonomy.length === 0 && incomeStability.label === 'moderate') return null;
                return (
                    <SectionCard title="Income taxonomy & stability" collapsible collapsibleSummary="Classified income sources" defaultExpanded={false}>
                        <p className="text-sm text-slate-600 mb-2">
                            Stability score <strong>{incomeStability.score}</strong> ({incomeStability.label}) — coefficient of variation {incomeStability.cvPct.toFixed(0)}% over recent financial months.
                        </p>
                        {incomeTaxonomy.length > 0 ? (
                            <ul className="text-sm space-y-1">
                                {incomeTaxonomy.map((row) => (
                                    <li key={row.label}>
                                        <span className="font-medium capitalize">{row.label}</span>: {row.count} tx · {formatCurrencyString(row.totalSar)}
                                    </li>
                                ))}
                            </ul>
                        ) : (
                            <p className="text-sm text-slate-500">No classified income in the filtered month.</p>
                        )}
                    </SectionCard>
                );
            })()}

            {transactionValidationWarnings.length > 0 && (
                <SectionCard title="Transactions validation checks" collapsible collapsibleSummary="Data quality checks" defaultExpanded>
                    <ul className="space-y-1 text-sm text-amber-800">
                        {transactionValidationWarnings.slice(0, 6).map((w, i) => (
                            <li key={`tv-${i}`}>- {w}</li>
                        ))}
                    </ul>
                </SectionCard>
            )}
            
            <div className="cards-grid grid grid-cols-1 lg:grid-cols-2">
                 <AIAdvisor pageContext="cashflow" contextData={{ transactions: filteredTransactions, budgets: data?.budgets ?? [] }} />
                 <SectionCard title="Expense Breakdown" className="h-[400px] flex flex-col" collapsible collapsibleSummary="Category chart" defaultExpanded>
                    <div className="flex-1 min-h-0"><ExpenseBreakdownChart data={expenseBreakdown} dataContext={data} setActivePage={setActivePage} triggerPageAction={triggerPageAction} /></div>
                </SectionCard>
            </div>

            <SectionCard title="Transaction History" collapsible collapsibleSummary="List, filters" defaultExpanded>
                <div ref={transactionListRef} />
                {transactionsLoadWarning && (
                    <p className="text-sm text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-3 py-2 mb-3" role="alert">
                        {transactionsLoadWarning}
                    </p>
                )}
                {userRole !== 'Admin' && !governanceReady && (
                    <p className="text-sm text-slate-600 bg-slate-50 border border-slate-200 rounded-lg px-3 py-2 mb-3" role="status">
                        Loading permissions…
                    </p>
                )}
                {orphanTransactionCount > 0 && (
                    <p className="text-sm text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-3 py-2 mb-3" role="status">
                        {orphanTransactionCount} transaction(s) on file could not be matched to a visible account (missing or legacy account id).
                    </p>
                )}
                <p className="text-sm text-slate-600 mb-3" role="status">
                    Ledger: <strong>{scopedCashTransactions.length}</strong> transaction(s) on your visible accounts
                    {filters.allMonths
                        ? ' (all months)'
                        : (filters.monthMode ?? defaultLedgerMonthMode(monthStartDay)) === 'fiscal'
                            ? ` · financial month ${filters.month}`
                            : ` · calendar month ${filters.month}`}
                    . Showing <strong>{filteredTransactions.length}</strong> after filters.
                    {filters.recordedTransactionId&&<span className="inline-flex flex-wrap gap-2 items-center ml-2"><span className="badge-neutral">Exact recorded report transaction</span><button type="button" className="text-xs text-primary underline" onClick={()=>setFilters(prev=>({...prev,recordedTransactionId:'',approvalStatus:'all'}))}>Clear recorded transaction filter</button></span>}
                    {filters.budgetCategory !== 'all' && (
                        <span className="inline-flex items-center gap-1.5 ml-2">
                            <span className="badge-neutral">Budget: {filters.budgetCategory}</span>
                            {(filters.monthMode ?? defaultLedgerMonthMode(monthStartDay)) === 'fiscal' && (
                                <span className="badge-neutral">Financial month</span>
                            )}
                            <button
                                type="button"
                                className="text-xs font-medium text-primary hover:underline"
                                onClick={() => setFilters((prev) => ({ ...prev, budgetCategory: 'all' }))}
                            >
                                Clear budget filter
                            </button>
                        </span>
                    )}
                    {userRole !== 'Admin' && governanceReady && (
                        <span className="block text-xs text-slate-500 mt-1">
                            Shared/permitted budget view — only your transactions mapped to assigned categories.
                        </span>
                    )}
                    {usesCanonicalFinancialMonthKpis && (
                        <span className="block text-xs text-emerald-800 mt-1">
                            Income / expense cards above match Dashboard KPIs for this financial month.
                        </span>
                    )}
                </p>
                <div className="flex flex-wrap items-center gap-3 mb-4 p-3 bg-slate-50 rounded-xl">
                    <input
                        type="month"
                        value={filters.month}
                        disabled={filters.allMonths}
                        onChange={(e) =>
                            setFilters({
                                ...filters,
                                month: e.target.value,
                                allMonths: false,
                                monthMode: defaultLedgerMonthMode(monthStartDay),
                                dateRangeOverride: undefined,
                            })
                        }
                        className="input-base w-auto min-w-[140px] disabled:opacity-50"
                        title={
                            monthStartDay !== 1
                                ? `Financial month (starts day ${monthStartDay})`
                                : 'Calendar month'
                        }
                    />
                    {selectedMonthRangeLabel && !filters.allMonths && (
                        <span className="text-xs text-slate-600 whitespace-nowrap" title="Financial month date range">
                            {selectedMonthRangeLabel}
                        </span>
                    )}
                    <label className="inline-flex items-center gap-1.5 text-xs font-medium text-slate-600 cursor-pointer">
                        <input
                            type="checkbox"
                            checked={filters.allMonths}
                            onChange={(e) => setFilters({ ...filters, allMonths: e.target.checked })}
                            className="rounded border-slate-300"
                        />
                        All months
                    </label>
                    <select aria-label="Filter transactions by account" value={filters.accountId} onChange={(e) => setFilters({...filters, accountId: e.target.value})} className="select-base w-auto min-w-[160px]">
                        <option value="all">All Accounts</option>
                        {availableAccounts.map(c => <option key={c.id} value={c.id}>{c.name}</option>)}
                    </select>
                    <input
                        type="search"
                        placeholder="Search description / merchant"
                        value={filters.searchText}
                        onChange={(e) => setFilters((f) => ({ ...f, searchText: e.target.value }))}
                        className="input-base w-auto min-w-[180px] text-sm"
                        aria-label="Search transactions"
                    />
                    <select
                        value={filters.approvalStatus}
                        onChange={(e) => setFilters((f) => ({ ...f, approvalStatus: e.target.value as typeof filters.approvalStatus }))}
                        className="select-base w-auto min-w-[120px] text-sm"
                        aria-label="Approval status"
                    >
                        <option value="all">All statuses</option>
                        <option value="Approved">Approved</option>
                        <option value="Pending">Pending</option>
                        <option value="Rejected">Rejected</option>
                    </select>
                    <div className="flex items-center gap-1">
                        <span className="text-xs font-medium text-slate-500 mr-1">Nature:</span>
                        <FilterButton label="All" value="all" current={filters.nature} onClick={(v) => setFilters(f => ({...f, nature: v as any}))} />
                        <FilterButton label="Variable" value="Variable" current={filters.nature} onClick={(v) => setFilters(f => ({...f, nature: v as any}))} />
                        <FilterButton label="Fixed" value="Fixed" current={filters.nature} onClick={(v) => setFilters(f => ({...f, nature: v as any}))} />
                    </div>
                    <div className="flex items-center gap-1">
                        <span className="text-xs font-medium text-slate-500 mr-1">Type:</span>
                        <FilterButton label="All" value="all" current={filters.expenseType} onClick={(v) => setFilters(f => ({...f, expenseType: v as any}))} />
                        <FilterButton label="Core" value="Core" current={filters.expenseType} onClick={(v) => setFilters(f => ({...f, expenseType: v as any}))} />
                        <FilterButton label="Discretionary" value="Discretionary" current={filters.expenseType} onClick={(v) => setFilters(f => ({...f, expenseType: v as any}))} />
                    </div>
                    <span className="hidden sm:inline text-xs text-slate-400 shrink-0" aria-hidden="true">·</span>
                    <button
                        type="button"
                        onClick={() => {
                            setExportDateFrom(defaultMonthDateBounds.from);
                            setExportDateTo(defaultMonthDateBounds.to);
                            setExportAccountId(filters.accountId);
                        }}
                        className="text-xs font-medium text-primary hover:underline whitespace-nowrap"
                        title="Set export dates to match the selected month and account filter"
                    >
                        Sync export with filters
                    </button>
                </div>
                <div className="mb-4 p-3 rounded-xl border border-slate-200 bg-white flex flex-wrap items-end gap-3">
                    <div>
                        <label className="block text-xs font-medium text-slate-600 mb-1">Export account</label>
                        <select
                            value={exportAccountId}
                            onChange={(e) => setExportAccountId(e.target.value)}
                            className="select-base text-sm min-w-[180px]"
                            aria-label="Account for CSV export"
                        >
                            <option value="all">All accounts</option>
                            {availableAccounts.map((c) => (
                                <option key={c.id} value={c.id}>
                                    {c.name}
                                </option>
                            ))}
                        </select>
                    </div>
                    <div>
                        <label className="block text-xs font-medium text-slate-600 mb-1">From date</label>
                        <input
                            type="date"
                            value={exportDateFrom}
                            onChange={(e) => setExportDateFrom(e.target.value)}
                            className="input-base text-sm"
                            aria-label="Export period start date"
                        />
                    </div>
                    <div>
                        <label className="block text-xs font-medium text-slate-600 mb-1">To date</label>
                        <input
                            type="date"
                            value={exportDateTo}
                            onChange={(e) => setExportDateTo(e.target.value)}
                            className="input-base text-sm"
                            aria-label="Export period end date"
                        />
                    </div>
                    <button type="button" className="btn-primary text-sm py-2" onClick={handleExportFilteredCsv}>
                        Export CSV ({filteredTransactionsForExport.length})
                    </button>
                    <p className="text-xs text-slate-500 w-full sm:w-auto flex-1 min-w-[200px]">
                        Includes every cash-account transaction row in range (including transfers between accounts). Investment trades use the Investments page exports.
                    </p>
                </div>
                <ul className="divide-y divide-slate-100">
                    {visibleTransactions.map((transaction: Transaction) => (
                        <li key={transaction.id} className="list-row flex-col items-start sm:flex-row sm:items-center">
                            <div className="flex-1 min-w-0">
                                <p className="font-semibold text-dark">{transaction.description}</p>
                                <div className="text-sm text-slate-500 flex flex-wrap items-center gap-x-2 gap-y-0.5 mt-0.5">
                                    <span>{new Date(transaction.date).toLocaleDateString()} ({toHijri(transaction.date)})</span>
                                    <span className="badge-neutral">{transaction.category}</span>
                                    {isReconciliationLedgerCategory(transaction.category) && (
                                        <span className="text-[10px] font-semibold uppercase tracking-wide text-emerald-800 bg-emerald-100 px-1.5 py-0.5 rounded">
                                            Book adjust
                                        </span>
                                    )}
                                    {isInternalTransferTransaction(transaction) && (
                                        <span className="text-[10px] font-semibold uppercase tracking-wide text-sky-800 bg-sky-100 px-1.5 py-0.5 rounded">
                                            Between accounts
                                        </span>
                                    )}
                                    {transaction.status && (
                                        <span className={transaction.status === 'Approved' ? 'badge-success' : transaction.status === 'Rejected' ? 'badge-danger' : 'badge-warning'}>{transaction.status}</span>
                                    )}
                                    {transaction.splitLines && transaction.splitLines.length > 0 && (
                                        <span className="text-[10px] font-bold uppercase tracking-wide text-violet-700 bg-violet-100 px-1.5 py-0.5 rounded">Split ×{transaction.splitLines.length}</span>
                                    )}
                                </div>
                            </div>
                            <div className="flex w-full sm:w-auto items-center justify-between sm:justify-end gap-2 sm:gap-3 flex-shrink-0">
                                <p
                                    className={`font-bold text-base sm:text-lg tabular-nums text-right leading-tight break-words max-w-[13.5rem] sm:max-w-none ${
                                        transaction.amount > 0 ? 'text-success' : transaction.amount < 0 ? 'text-danger' : 'text-dark'
                                    }`}
                                >
                                    {formatCashTransactionDisplay(transaction)}
                                </p>
                                <button type="button" onClick={() => handleOpenTransactionModal(transaction)} className="p-2 rounded-lg text-slate-400 hover:text-primary hover:bg-slate-100 focus:outline-none focus:ring-2 focus:ring-primary/50" aria-label="Edit"><PencilIcon className="h-5 w-5"/></button>
                                <button type="button" onClick={() => {setCancelReason('');setItemToDelete(transaction);}} className="p-2 rounded-lg text-slate-400 hover:text-danger hover:bg-red-50 focus:outline-none focus:ring-2 focus:ring-danger/50" aria-label="Cancel erroneous record"><TrashIcon className="h-5 w-5"/></button>
                            </div>
                        </li>
                    ))}
                    {hasMoreTransactions && (
                        <li className="py-4 text-center">
                            <button
                                type="button"
                                className="btn-secondary text-sm"
                                onClick={() => setTransactionsVisibleCount((n) => n + TRANSACTIONS_LIST_PAGE_SIZE)}
                            >
                                Show more ({filteredTransactions.length - visibleTransactions.length} remaining)
                            </button>
                        </li>
                    )}
                    {filteredTransactions.length === 0 && (
                        <li className="empty-state flex flex-col items-center gap-2 py-6">
                            <span>
                                {scopedCashTransactions.length > 0
                                    ? filters.allMonths
                                        ? `No transactions match the current filters (${scopedCashTransactions.length} on file). Set Nature and Type to “All”, or pick another account/month.`
                                        : `No transactions in ${filters.month}. You have ${scopedCashTransactions.length} on file — try “All months” or another month.`
                                    : 'No transactions found for the selected period.'}
                            </span>
                            {setActivePage && (
                                <button type="button" onClick={() => setActivePage('Statement Upload')} className="text-sm font-medium text-primary hover:underline inline-flex items-center gap-1.5">
                                    <StatementIcons.upload className="h-4 w-4" />
                                    Import from statements →
                                </button>
                            )}
                        </li>
                    )}
                </ul>
            </SectionCard>
            
            <TransactionModal 
                isOpen={isTransactionModalOpen} 
                onClose={() => setIsTransactionModalOpen(false)} 
                onSave={handleSaveTransaction}
                onSaveAndTrade={handleSaveAndTrade}
                transactionToEdit={transactionToEdit} 
                budgets={data?.budgets ?? []}
                allCategories={allCategories}
                accounts={availableAccounts}
                existingTransactions={scopedCashTransactions}
                sarPerUsd={sarPerUsd}
                monthStartDay={monthStartDay}
                mappingUserRole={userRole}
                permittedBudgetCategories={permittedBudgetCategories}
                sharedBudgetCategories={sharedBudgetCategories}
                finalizedNewCategoryNames={finalizedNewCategoryNames}
            />
            <Modal isOpen={!!itemToDelete} onClose={()=>setItemToDelete(null)} title="Cancel erroneous manual record">
              <p className="text-sm text-slate-700">This preserves original audit history and reverses the entire manual transfer group if applicable. Source-linked historical records require their own review. Actual bank reversal is a separate original-date source receipt.</p>
              <label className="block mt-3">Cancellation reason<input className="input-base" value={cancelReason} onChange={e=>setCancelReason(e.target.value)}/></label>
              <div className="flex justify-end gap-2 mt-3"><button className="btn-outline" onClick={()=>setItemToDelete(null)}>Keep record</button><button className="btn-primary" disabled={cancelReason.trim().length<3} onClick={handleConfirmDelete}>Confirm audited cancellation</button></div>
            </Modal>
            <RecurringModal
                isOpen={isRecurringModalOpen}
                onClose={() => { setIsRecurringModalOpen(false); setRecurringToEdit(null); }}
                onSave={handleSaveRecurring}
                recurring={recurringToEdit}
                accounts={availableAccounts}
                budgetCategories={budgetCategories}
            />
        </PageLayout>
    );
};

export default Transactions;
