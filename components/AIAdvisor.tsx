import {useConsolidatedSourceHold} from './SourceInvestmentAuthorityPanel';
import {usePrivacyMask} from '../context/PrivacyContext';
import {AuthContext} from '../context/AuthContext';
import {hasOriginalRefundAccounting} from '../services/originalRefundAttribution';
import React, { useState, useCallback, useContext, useMemo, useEffect, useRef } from 'react';
import { DataContext } from '../context/DataContext';
import {
    getAIDashboardInsight,
    getAIExecutiveSummary,
    getInvestmentAIAnalysis,
    getAIPlanAnalysis,
    getAIHouseholdEngineAnalysis,
    getAITransactionAnalysis,
    getAIGoalStrategyAnalysis,
    getAIAnalysisPageInsights,
    getAILiabilitiesInsight,
    getAIForecastInsight,
    type LiabilitiesInsightMetrics,
    type ForecastInsightInput,
    getAILogicEnginesInsight,
    getAINotificationsDigest,
    getAISettingsGuidance,
    getAISystemHealthDigest,
    getAIDataReconciliationAccountantReview,
    getAICommoditiesInsight,
    getAIWealthUltraInsight,
    type CommoditiesAiContext,
    type WealthUltraAiContext,
    type InvestmentHubAiMeta,
    type LogicEnginesAiContext,
    type NotificationDigestItem,
    type SettingsGuidanceContext,
    type SystemHealthAiContext,
    type DataReconciliationAiContext,
    formatAiError,
    translateFinancialInsightToArabic,
} from '../services/geminiService';
import {
    buildRuleBasedActionCards,
    splitInsightAndActionCards,
    type AiActionCard,
} from '../services/aiActionCards';
import { buildAiPersonalWealthGrounding } from '../services/aiPersonalWealthGrounding';
import AiActionCardsPanel from './AiActionCardsPanel';
import SafeMarkdownRenderer from './SafeMarkdownRenderer';
import { SparklesIcon } from './icons/SparklesIcon';
import { LightBulbIcon } from './icons/LightBulbIcon';
import { FinancialData, type Holding } from '../types';
import { useAI } from '../context/AiContext';
import AiProxyUnavailableHint from './AiProxyUnavailableHint';
import { useCanonicalSimulatedPrices } from '../hooks/useCanonicalFinancialMetrics';
import { useCanonicalSpotFx } from '../hooks/useCanonicalFinancialMetrics';
import type { AiInsightOptions } from '../services/geminiService';

type AIContext =
    | 'dashboard'
    | 'investments'
    | 'plan'
    | 'summary'
    | 'cashflow'
    | 'goals'
    | 'analysis'
    | 'forecast'
    | 'liabilities'
    | 'zakat'
    | 'assets'
    | 'engines'
    | 'notifications'
    | 'settings'
    | 'systemHealth'
    | 'dataReconciliation'
    | 'commodities'
    | 'wealthUltra';

type InsightSectionVariant = 'info' | 'success' | 'warning' | 'danger' | 'neutral';

interface AIAdvisorProps {
    pageContext: AIContext;
    contextData?: any;
    title?: string;
    subtitle?: string;
    buttonLabel?: string;
}

function inferSectionVariant(title: string): InsightSectionVariant {
    const t = title.toLowerCase();
    if (/risk|debt|caution|warn|concern|issue|problem|weak|loss|threat|declin|downside/.test(t)) return 'warning';
    if (/opportunit|strength|positive|strong|growth|gain|upside|momentum/.test(t)) return 'success';
    if (/summary|overview|snapshot|headline|key|takeaway|bottom line/.test(t)) return 'info';
    return 'neutral';
}

function splitInsightIntoSections(raw: string): { title: string | null; body: string; variant: InsightSectionVariant }[] {
    const text = (raw || '').trim();
    if (!text) return [];
    const parts = text
        .split(/\n(?=###\s)/)
        .map((p) => p.trim())
        .filter(Boolean);
    return parts.map((part) => {
        const m = part.match(/^###\s+(.+?)(?:\n([\s\S]*))?$/);
        if (m) {
            const secTitle = m[1].trim();
            const body = (m[2] ?? '').trim();
            return { title: secTitle, body, variant: inferSectionVariant(secTitle) };
        }
        return { title: null, body: part, variant: 'neutral' as const };
    });
}

function isLikelyErrorInsight(text: string): boolean {
    return /AI Service Error|AI not configured|not configured|temporarily unavailable|usage limit|timed out/i.test(text);
}

const sectionShell: Record<InsightSectionVariant, string> = {
    info: 'border-l-sky-500 bg-sky-50/90 text-slate-800',
    success: 'border-l-emerald-500 bg-emerald-50/90 text-slate-800',
    warning: 'border-l-amber-500 bg-amber-50/90 text-slate-900',
    danger: 'border-l-rose-500 bg-rose-50/90 text-rose-950',
    neutral: 'border-l-slate-400 bg-slate-50/90 text-slate-800',
};

const sectionLabel: Record<InsightSectionVariant, string> = {
    info: 'Insight',
    success: 'Positive signal',
    warning: 'Watch',
    danger: 'Alert',
    neutral: 'Note',
};

function normalizeAnalysisRows(
    rows: Array<{ name?: string; category?: string; value: number }>,
): { name: string; value: number }[] {
    return (rows ?? []).map((r) => ({
        name: String(r.name ?? r.category ?? '—'),
        value: Number(r.value) || 0,
    }));
}

function normalizeTrendRows(
    rows: Array<{ name?: string; month?: string; value?: number; income?: number; expenses?: number }>,
): { name: string; income: number; expenses: number }[] {
    return (rows ?? []).map((r) => ({
        name: String(r.name ?? r.month ?? '—'),
        income: Number(r.income ?? r.value) || 0,
        expenses: Number(r.expenses) || 0,
    }));
}

const getAnalysisForPage = (
    context: AIContext,
    data: FinancialData,
    contextData: any,
    sarPerUsd: number,
    getAvailableCashForAccount: (accountId: string) => { SAR: number; USD: number },
    insightOpts: AiInsightOptions,
): Promise<string> => {
    switch (context) {
        case 'dashboard':
            return getAIDashboardInsight(data, {
                ...insightOpts,
                exchangeRate: sarPerUsd,
                getAvailableCashForAccount,
                simulatedPrices: insightOpts.simulatedPrices ?? contextData?.simulatedPrices,
                page: insightOpts.page ?? 'dashboard',
            });
        case 'summary':
            return getAIExecutiveSummary(data, {
                ...insightOpts,
                exchangeRate: sarPerUsd,
                getAvailableCashForAccount,
                simulatedPrices: insightOpts.simulatedPrices ?? contextData?.simulatedPrices,
                page: insightOpts.page ?? 'summary',
            });
        case 'investments': {
            const holdings = ((data as any)?.personalInvestments ?? data?.investments ?? []).flatMap((p: { holdings?: unknown[] }) => p.holdings ?? []) as Holding[];
            const meta = contextData as InvestmentHubAiMeta | undefined;
            return getInvestmentAIAnalysis(holdings, meta, {
                ...insightOpts,
                data,
                page: 'investments',
            });
        }
        case 'commodities': {
            const ctx = contextData as CommoditiesAiContext | undefined;
            if (!ctx || typeof ctx.totalValueSar !== 'number' || typeof ctx.sarPerUsd !== 'number') {
                return Promise.resolve('Not enough commodity context. Reload the page or add a holding, then try again.');
            }
            return getAICommoditiesInsight(ctx);
        }
        case 'wealthUltra': {
            const ctx = contextData as WealthUltraAiContext | undefined;
            if (!ctx || typeof ctx.totalPortfolioValueUsd !== 'number') {
                return Promise.resolve('Not enough Wealth Ultra context. Reload the page and try again.');
            }
            return getAIWealthUltraInsight(ctx);
        }
        case 'plan':
             if (contextData?.householdEngine) {
                return getAIHouseholdEngineAnalysis(contextData.householdEngine, contextData?.scenarios);
             }
             if (contextData?.totals && contextData?.scenarios) {
                return getAIPlanAnalysis(contextData.totals, contextData.scenarios);
             }
             return Promise.resolve("Not enough data for plan analysis.");
        case 'cashflow':
            if (contextData?.transactions && contextData?.budgets) {
                return getAITransactionAnalysis(contextData.transactions, contextData.budgets, data, {
                    ...insightOpts,
                    page: 'cashflow',
                    data,
                });
            }
            return Promise.resolve("Not enough data for cashflow analysis.");
        case 'goals':
            if (contextData?.goals && typeof contextData?.monthlySavings !== 'undefined') {
                return getAIGoalStrategyAnalysis(contextData.goals, contextData.monthlySavings, data, {
                    ...insightOpts,
                    page: 'goals',
                    data,
                });
            }
            return Promise.resolve("Not enough data for goal strategy analysis.");
        case 'analysis':
            if (contextData?.spendingData && contextData?.trendData && contextData?.compositionData) {
                const spending = normalizeAnalysisRows(contextData.spendingData);
                const trend = normalizeTrendRows(contextData.trendData);
                const composition = normalizeAnalysisRows(contextData.compositionData);
                return getAIAnalysisPageInsights(spending, trend, composition, data, insightOpts);
            }
            return Promise.resolve("Not enough data for a full analysis.");
        case 'liabilities': {
            const metrics = (contextData?.metrics ?? contextData) as LiabilitiesInsightMetrics | undefined;
            if (!metrics || typeof metrics.totalDebtSar !== 'number') {
                return Promise.resolve('Not enough liabilities context. Reload the page and try again.');
            }
            return getAILiabilitiesInsight(metrics, data, insightOpts);
        }
        case 'zakat':
            if (contextData?.zakatableTotal != null) {
                const spending = [
                    { name: 'Zakatable assets', value: Number(contextData.zakatableTotal) || 0 },
                    { name: 'Deductible liabilities', value: Number(contextData.deductibleLiabilities) || 0 },
                    { name: 'Net zakatable wealth', value: Number(contextData.netZakatable) || 0 },
                    { name: 'Outstanding zakat', value: Number(contextData.outstandingZakat) || 0 },
                ];
                const composition = (contextData.composition ?? []).map((r: { name: string; value: number }) => ({
                    name: r.name,
                    value: Number(r.value) || 0,
                }));
                const trend = (contextData.paymentTrend ?? []).map((r: { month: string; value: number }) => ({
                    name: r.month,
                    income: Number(r.value) || 0,
                    expenses: 0,
                }));
                return getAIAnalysisPageInsights(spending, trend, composition, data, insightOpts);
            }
            return Promise.resolve('Not enough Zakat context. Complete the calculator first.');
        case 'assets':
            if (contextData?.spendingData && contextData?.compositionData) {
                const spending = normalizeAnalysisRows(contextData.spendingData);
                const trend = normalizeTrendRows(contextData.trendData ?? []);
                const composition = normalizeAnalysisRows(contextData.compositionData);
                return getAIAnalysisPageInsights(spending, trend, composition, data, insightOpts);
            }
            return Promise.resolve('Not enough assets context. Add assets or commodities first.');
        case 'forecast': {
            const raw = (contextData?.forecast ?? contextData) as Record<string, unknown> | undefined;
            if (raw && (raw.baselineNetWorthSar != null || raw.baselineNetWorth != null) && (raw.projectedNetWorthSar != null || raw.projectedNetWorth != null)) {
                const input: ForecastInsightInput = {
                    baselineNetWorthSar: Number(raw.baselineNetWorthSar ?? raw.baselineNetWorth) || 0,
                    baselineInvestmentsSar: Number(raw.baselineInvestmentsSar ?? raw.baselineInvestments) || 0,
                    projectedNetWorthSar: Number(raw.projectedNetWorthSar ?? raw.projectedNetWorth) || 0,
                    projectedInvestmentsSar: Number(raw.projectedInvestmentsSar) || undefined,
                    monthlySavingsSar: Number(raw.monthlySavingsSar ?? raw.monthlySavings) || 0,
                    horizonYears: Number(raw.horizonYears) || 10,
                    investmentGrowthAnnualPct: Number(raw.investmentGrowthAnnualPct ?? raw.investmentGrowth) || 7,
                    savingsGrowthAnnualPct: Number(raw.savingsGrowthAnnualPct ?? raw.incomeGrowth) || 3,
                    scenarioPresets: raw.scenarioPresets as ForecastInsightInput['scenarioPresets'],
                    confidenceLowSar: Number(raw.confidenceLowSar) || undefined,
                    confidenceHighSar: Number(raw.confidenceHighSar) || undefined,
                    trendSample: (raw.trendSample ?? contextData?.forecastTrendSample) as ForecastInsightInput['trendSample'],
                };
                return getAIForecastInsight(input, data, insightOpts);
            }
            return Promise.resolve('Projections are still loading. Adjust sliders or check your data.');
        }
        case 'engines': {
            const ctx = contextData as LogicEnginesAiContext | undefined;
            if (!ctx || typeof ctx.netWorthSar !== 'number') {
                return Promise.resolve('Not enough context for Money Tools AI. Refresh data and try again.');
            }
            return getAILogicEnginesInsight(ctx);
        }
        case 'notifications': {
            const raw = contextData?.notificationItems as NotificationDigestItem[] | undefined;
            const items = Array.isArray(raw) ? raw : [];
            const unreadCount = typeof contextData?.unreadCount === 'number' ? contextData.unreadCount : 0;
            return getAINotificationsDigest(items, { unreadCount, sarPerUsd });
        }
        case 'settings': {
            const ctx = contextData as SettingsGuidanceContext | undefined;
            if (!ctx || typeof ctx.profileSetupPct !== 'number') {
                return Promise.resolve('Not enough settings context. Reload the page and try again.');
            }
            return getAISettingsGuidance(ctx);
        }
        case 'systemHealth': {
            const ctx = contextData as SystemHealthAiContext | undefined;
            if (!ctx || typeof ctx.healthScore !== 'number') {
                return Promise.resolve('Not enough system health context. Run checks first.');
            }
            return getAISystemHealthDigest(ctx);
        }
        case 'dataReconciliation': {
            const ctx = contextData as DataReconciliationAiContext | undefined;
            if (!ctx || typeof ctx.sarPerUsd !== 'number') {
                return Promise.resolve('Not enough reconciliation context. Reload after opening Accounts.');
            }
            return getAIDataReconciliationAccountantReview(ctx);
        }
        default:
            return Promise.resolve("AI analysis for this section is not configured yet.");
    }
};


const DEFAULT_AI_LANG_KEY = 'finova_default_ai_lang_v1';

function readDefaultAiLang(): 'en' | 'ar' {
    try {
        if (typeof localStorage === 'undefined') return 'en';
        return localStorage.getItem(DEFAULT_AI_LANG_KEY) === 'ar' ? 'ar' : 'en';
    } catch {
        return 'en';
    }
}

function rulesMarkdownFromCards(cards: AiActionCard[], page: string): string {
    if (!cards.length) {
        return `### Recommendations\nNo rule-based recommendations for your ${page} data right now. Check cash, budgets, and holdings when you refresh.`;
    }
    return cards.map((c) => `### ${c.title}\n${c.rationale}`).join('\n\n');
}

const AIAdvisor: React.FC<AIAdvisorProps> = ({ pageContext, contextData, title = 'Financial Advisor', subtitle = 'Expert financial & investment insights', buttonLabel = 'Get AI Insights' }) => {
    const [insightEn, setInsightEn] = useState<string>('');
    const [insightAr, setInsightAr] = useState<string | null>(null);
    const [actionCards, setActionCards] = useState<AiActionCard[]>([]);
    const [cardsSource, setCardsSource] = useState<'ai' | 'rules' | 'mixed' | null>(null);
    const [displayLang, setDisplayLang] = useState<'en' | 'ar'>(readDefaultAiLang);
    const [isLoading, setIsLoading] = useState(false);
    const [isTranslating, setIsTranslating] = useState(false);
    const [translateError, setTranslateError] = useState<string | null>(null);
    const { data, getAvailableCashForAccount } = useContext(DataContext)!;
    const auth=useContext(AuthContext);
    const {held:sourceHeld}=useConsolidatedSourceHold();
    const {maskSensitive}=usePrivacyMask();
    const adviceHeld=maskSensitive||!auth?.isAdmin||sourceHeld||!data||data.accounts.some(a=>a.currency!=='SAR');
    const currentScope=`${auth?.user?.id??''}:${pageContext}:${adviceHeld?'held':'ready'}`;
    const scopeRef=useRef({key:currentScope,revision:0});if(scopeRef.current.key!==currentScope)scopeRef.current={key:currentScope,revision:scopeRef.current.revision+1};
    const [renderedScope,setRenderedScope]=useState(currentScope);
    useEffect(()=>{setInsightEn('');setInsightAr(null);setActionCards([]);setCardsSource(null);setIsLoading(false);setIsTranslating(false);setRenderedScope(currentScope);},[currentScope]);
    const sarPerUsd = useCanonicalSpotFx();
    const simulatedPrices = useCanonicalSimulatedPrices();
    const { isAiAvailable, aiHealthChecked, aiActionsEnabled } = useAI();

    const insightSource = useMemo(() => {
        if (!insightEn && !actionCards.length) return null;
        if (cardsSource === 'rules' || !aiActionsEnabled) return 'Deterministic fallback';
        const text = (insightEn || '').toLowerCase();
        if (text.includes('deterministic') || text.includes('fallback') || text.includes('provider unavailable')) return 'Deterministic fallback';
        if (cardsSource === 'mixed') return 'Deterministic fallback';
        return 'AI provider';
    }, [insightEn, actionCards.length, cardsSource, aiActionsEnabled]);

    const activeText = displayLang === 'ar' ? (insightAr ?? insightEn) : insightEn;

    const sections = useMemo(() => {
        if (!activeText) return [];
        const base = splitInsightIntoSections(activeText);
        if (isLikelyErrorInsight(activeText)) {
            return [{ title: 'Something went wrong', body: activeText, variant: 'danger' as const }];
        }
        return base.map((s) =>
            s.title ? s : { ...s, title: 'Summary', variant: s.variant === 'neutral' ? ('info' as const) : s.variant }
        );
    }, [activeText]);

    useEffect(() => {
        if (adviceHeld || displayLang !== 'ar' || !insightEn || insightAr != null) return;
        if (!aiActionsEnabled) {
            setTranslateError('Arabic translation uses the same AI service as insights. Configure your API key in settings, or switch to English.');
            setIsTranslating(false);
            return;
        }
        let cancelled = false;
        (async () => {
            setIsTranslating(true);
            setTranslateError(null);
            try {
                const ar = await translateFinancialInsightToArabic(insightEn);
                if (!cancelled) setInsightAr(ar);
            } catch (e) {
                if (!cancelled) setTranslateError(formatAiError(e));
            } finally {
                if (!cancelled) setIsTranslating(false);
            }
        })();
        return () => { cancelled = true; };
    }, [displayLang, insightEn, insightAr, aiActionsEnabled, adviceHeld]);

    const handleGenerate = useCallback(async () => {
        if(adviceHeld||data?.retirementProviderScopeHeld||hasOriginalRefundAccounting(data)){setInsightEn('Financial advice unavailable: non-market provider valuation or original-period refund cashflow requires separate verified reports.');setActionCards([]);setInsightAr(null);return;}
        const requestScope=scopeRef.current;
        setIsLoading(true);
        setInsightEn('');
        setInsightAr(null);
        setActionCards([]);
        setCardsSource(null);
        setTranslateError(null);
        setDisplayLang('en');

        let wealth = null as ReturnType<typeof buildAiPersonalWealthGrounding> | null;
        try {
            wealth = buildAiPersonalWealthGrounding({
                data,
                exchangeRate: sarPerUsd,
                getAvailableCashForAccount,
                simulatedPrices,
            });
        } catch {
            wealth = null;
        }

        const applyRulesFallback = (prefixMd?: string) => {
            if(scopeRef.current!==requestScope)return;
            const cards = wealth ? buildRuleBasedActionCards(wealth, data, pageContext) : [];
            const md = [prefixMd?.trim(), rulesMarkdownFromCards(cards, pageContext)].filter(Boolean).join('\n\n');
            setInsightEn(md);
            setActionCards(cards);
            setCardsSource('rules');
        };

        if (!aiActionsEnabled) {
            applyRulesFallback();
            setIsLoading(false);
            return;
        }

        try {
            const insightOpts: AiInsightOptions = {
                exchangeRate: sarPerUsd,
                getAvailableCashForAccount,
                simulatedPrices,
                page: pageContext,
            };
            const mergedContext = { ...contextData, simulatedPrices };
            const result = await getAnalysisForPage(
                pageContext,
                data,
                mergedContext,
                sarPerUsd,
                getAvailableCashForAccount,
                insightOpts,
            );
            if(scopeRef.current!==requestScope)return;
            const split = splitInsightAndActionCards(result);
            let cards = split.actionCards;
            let source: 'ai' | 'rules' | 'mixed' = split.source;
            if (!cards.length && wealth) {
                cards = buildRuleBasedActionCards(wealth, data, pageContext);
                source = cards.length ? 'mixed' : 'ai';
            }
            setInsightEn(split.markdown || result);
            setActionCards(cards);
            setCardsSource(source);
        } catch (error) {
            console.error("AI analysis failed:", error);
            applyRulesFallback(formatAiError(error));
        }
        if(scopeRef.current===requestScope)setIsLoading(false);
    }, [pageContext, data, contextData, sarPerUsd, getAvailableCashForAccount, simulatedPrices, aiActionsEnabled, adviceHeld]);

    const handleLangChange = (lang: 'en' | 'ar') => {
        setDisplayLang(lang);
        try {
            localStorage.setItem(DEFAULT_AI_LANG_KEY, lang);
        } catch {
            /* ignore */
        }
        if (lang === 'en') setTranslateError(null);
    };

    if(adviceHeld||renderedScope!==currentScope)return <section aria-label={title} className="rounded-xl border border-amber-200 bg-amber-50 p-4"><h2 className="font-semibold">{title}</h2><p role="status" className="text-sm text-amber-950">Personal financial advice is held until source coverage, currency and privacy are verified. No aggregate-based recommendation or AI request is generated.</p></section>;
    return (
        <div className="bg-white p-6 rounded-lg shadow-md border border-slate-100">
            <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center mb-4 gap-4">
                <div className="flex flex-col min-w-0">
                    <div className="flex items-center gap-2">
                        <LightBulbIcon className="h-6 w-6 text-amber-500 shrink-0" />
                        <h2 className="text-xl font-semibold text-dark">{title}</h2>
                    </div>
                    <p className="text-xs text-slate-500 mt-0.5">{subtitle}</p>
                </div>
                <div className="flex flex-col sm:flex-row gap-2 w-full sm:w-auto sm:items-center">
                    {insightEn && !isLoading && (
                        <div className="flex rounded-lg border border-slate-200 p-0.5 bg-slate-50" role="group" aria-label="Response language">
                            <button
                                type="button"
                                onClick={() => handleLangChange('en')}
                                className={`px-3 py-1.5 text-xs font-semibold rounded-md transition-colors ${displayLang === 'en' ? 'bg-white text-primary shadow-sm' : 'text-slate-600 hover:text-slate-900'}`}
                            >
                                English
                            </button>
                            <button
                                type="button"
                                onClick={() => handleLangChange('ar')}
                                title={!aiActionsEnabled ? 'Translation needs AI — you will see a note if the service is off' : 'عرض بالعربية'}
                                className={`px-3 py-1.5 text-xs font-semibold rounded-md transition-colors ${displayLang === 'ar' ? 'bg-white text-primary shadow-sm' : 'text-slate-600 hover:text-slate-900'}`}
                            >
                                العربية
                            </button>
                        </div>
                    )}
                    <button
                        type="button"
                        onClick={handleGenerate}
                        disabled={isLoading}
                        title={
                            !aiActionsEnabled
                                ? 'AI is off — Generate still shows rules-based recommendations from your live KPIs.'
                                : 'Get AI Insights'
                        }
                        className="w-full sm:w-auto flex items-center justify-center px-4 py-2 bg-primary text-white rounded-lg hover:bg-secondary disabled:bg-slate-400 disabled:cursor-not-allowed transition-colors"
                    >
                        <SparklesIcon className="h-5 w-5 mr-2 shrink-0" />
                        {isLoading ? 'Analyzing...' : !aiActionsEnabled ? 'Generate recommendations' : buttonLabel}
                    </button>
                </div>
            </div>

            {isLoading && (
                <div className="rounded-lg border border-sky-200 bg-sky-50 px-4 py-3 flex items-center gap-3 text-sky-900 text-sm" role="status">
                    <span className="inline-flex h-2.5 w-2.5 rounded-full bg-sky-500 animate-pulse shrink-0" aria-hidden />
                    Generating personalized insights…
                </div>
            )}

            {insightEn && !isLoading && (
                <div className="space-y-3 mt-2">
                    <div className="flex flex-wrap items-center gap-2">
                        {insightSource && (
                            <span className={`text-[11px] px-2.5 py-1 rounded-full font-medium border ${insightSource === 'AI provider' ? 'bg-indigo-50 border-indigo-200 text-indigo-800' : 'bg-amber-50 border-amber-200 text-amber-900'}`}>
                                {insightSource === 'AI provider' ? '● Live model' : '● Rule-based fallback'}
                            </span>
                        )}
                        {displayLang === 'ar' && (
                            <span className="text-[11px] px-2.5 py-1 rounded-full font-medium bg-violet-50 text-violet-800 border border-violet-200">
                                العربية — ترجمة تلقائية
                            </span>
                        )}
                    </div>

                    {displayLang === 'ar' && isTranslating && (
                        <div className="rounded-lg border border-violet-200 bg-violet-50 px-3 py-2 text-sm text-violet-900 flex items-center gap-2" role="status">
                            <span className="h-2 w-2 rounded-full bg-violet-500 animate-pulse" />
                            جاري الترجمة…
                        </div>
                    )}
                    {displayLang === 'ar' && translateError && (
                        <div className="rounded-lg border border-rose-200 bg-rose-50 px-3 py-2 text-sm text-rose-900" role="alert">
                            {translateError}
                        </div>
                    )}

                    <div className={`space-y-3 ${displayLang === 'ar' ? 'font-sans' : ''}`} dir={displayLang === 'ar' ? 'rtl' : 'ltr'} lang={displayLang === 'ar' ? 'ar' : 'en'}>
                        {sections.map((sec, idx) => {
                            const shell = sectionShell[isLikelyErrorInsight(activeText) ? 'danger' : sec.variant];
                            const label = sectionLabel[isLikelyErrorInsight(activeText) ? 'danger' : sec.variant];
                            return (
                                <div
                                    key={`${sec.title}-${idx}`}
                                    className={`rounded-r-lg rounded-l-md border border-slate-100 border-l-4 pl-4 pr-3 py-3 shadow-sm ${shell}`}
                                >
                                    {sec.title && (
                                        <div className="flex items-center gap-2 mb-2">
                                            <span className="text-[10px] font-bold uppercase tracking-wide text-slate-500">{label}</span>
                                            <h3 className="text-sm font-bold text-slate-900">{sec.title}</h3>
                                        </div>
                                    )}
                                    {sec.body.trim() ? (
                                        <SafeMarkdownRenderer content={sec.body} className="!prose-sm" />
                                    ) : null}
                                </div>
                            );
                        })}
                    </div>

                    <AiActionCardsPanel
                        cards={actionCards}
                        title={cardsSource === 'rules' || !aiActionsEnabled ? 'Rules-based recommendations' : 'Recommendations'}
                    />
                </div>
            )}

            {aiHealthChecked && !isAiAvailable ? (
                <AiProxyUnavailableHint
                    className="mt-2"
                    title="AI غير مفعّل — التوصيات القواعدية ما زالت متاحة / AI off — rules-based recommendations still available"
                />
            ) : null}
            {!insightEn && !isLoading && (
                <div className="text-center p-4 text-slate-500 border border-dashed border-slate-200 rounded-lg bg-slate-50/50 text-sm">
                    اضغط للحصول على تحليل بيانات {pageContext} / Click &quot;{!aiActionsEnabled ? 'Generate recommendations' : buttonLabel}&quot; for an analysis of your {pageContext} data.
                </div>
            )}
        </div>
    );
};

export default AIAdvisor;
