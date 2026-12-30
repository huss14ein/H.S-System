import {hasHeldReviewedMarketSettlement} from '../services/reviewedMarketSettlement';
import {useSourceNativeRecovery,sourceRecoveryHeld} from '../hooks/useSourceNativeRecovery';
import {SourceNativeRecoveryPanel} from '../components/SourceNativeRecoveryPanel';
import React, { useState, useCallback, useContext, useMemo, useEffect } from 'react';
import { supabase } from '../services/supabaseClient';
import type { Page } from '../types';
import { probeGeminiProxyHealth, type DataReconciliationAiContext, type SystemHealthAiContext } from '../services/geminiService';
import { resolveSarPerUsd } from '../utils/currencyMath';
import { useCurrency } from '../context/CurrencyContext';
import { getPersonalAccounts, getPersonalInvestments, getPersonalTransactions } from '../utils/wealthScope';
import AIAdvisor from '../components/AIAdvisor';
import { getMarketStatus, getMarketHolidays, finnhubFetch, resolveQuotePrice, type MarketStatusItem, type MarketHoliday } from '../services/finnhubService';
import { AuthContext } from '../context/AuthContext';
import { DataContext } from '../context/DataContext';
import { MarketDataContext } from '../context/MarketDataContext';
import { toast } from '../context/ToastContext';
import {
  computeHeadlinePersonalInvestmentRoiDecimal,
  computePersonalInvestmentKpiBreakdown,
  getPersonalInvestmentTransactionsForKpis,
  type InvestmentCapitalSource,
} from '../services/investmentKpiCore';
import type { SimulatedPriceMap } from '../services/investmentPlatformCardMetrics';
import { tradableCashBucketToSARSigned } from '../utils/currencyMath';
import { ArrowPathIcon } from '../components/icons/ArrowPathIcon';
import { CheckCircleIcon } from '../components/icons/CheckCircleIcon';
import { ExclamationTriangleIcon } from '../components/icons/ExclamationTriangleIcon';
import { XCircleIcon } from '../components/icons/XCircleIcon';
import { CloudIcon } from '../components/icons/CloudIcon';
import { LightBulbIcon } from '../components/icons/LightBulbIcon';
import { reconcileCashAccountBalance, reconcileCreditAccountBalance, buildFinancialIntegrityReport } from '../services/dataQuality';
import {
  filterUnackedCashDriftWarnings,
  isInvestmentCashLedgerDriftAcked,
  resolveCashBalanceDriftAcks,
  resolveHoldingsIntegrityAcks,
  acknowledgeCashBalanceDriftDurable,
  acknowledgeInvestmentCashLedgerDriftDurable,
  mergeUiAcks,
} from '../services/uiAcks';
import { filterUnackedDriftRows, filterUnackedMissingRows } from '../services/holdingsIntegrityAck';
import { countsAsExpenseForCashflowKpi } from '../services/transactionFilters';
import { reconcileHoldingsWithCorporateActionsSync, reconciliationExceptionReport } from '../services/reconciliationEngine';
import { buildHoldingsDividendReconciliationReport } from '../services/holdingsDividendReconciliation';
import { findHoldingsValueOutliers, type HoldingOutlierRow } from '../services/holdingsOutlierAudit';
import type { HoldingsReconcileRow } from '../services/holdingsDividendReconciliation';
import { listMissingLedgerHoldingsAcrossPortfolios } from '../services/holdingsIntegrityRepair';
import HoldingsQtyIntegrityPanel from '../components/investments/HoldingsQtyIntegrityPanel';
import ReconciliationAuditPanel from '../components/reconciliation/ReconciliationAuditPanel';
import DashboardKpiQualityPanel from '../components/DashboardKpiQualityPanel';
import { buildTransferClearanceReport } from '../services/transferClearance';
import {
  validateSystemIntegrity,
  detectBrokenReferences,
  repairSuggestionEngine,
  pushException,
  clearExceptionQueue,
  getExceptionQueue,
} from '../services/exceptionHandlingEngine';
import type { Transaction, Account, Goal, Liability } from '../types';
import { useCanonicalFinancialMetrics, useExtendedMetricsReady } from '../hooks/useCanonicalFinancialMetrics';

const EMPTY_SIMULATED_PRICES: SimulatedPriceMap = {};

type SystemHealthTab = 'apis' | 'data' | 'developer';

const HASH_TO_TAB = (hash: string): SystemHealthTab => {
  const h = hash.replace(/^#/, '');
  if (
    h === 'data-reconciliation' ||
    h === 'investment-kpi-reconciliation' ||
    h === 'holdings-qty-integrity' ||
    h === 'reconciliation-audit-log'
  ) {
    return 'data';
  }
  if (h === 'developer') return 'developer';
  return 'apis';
};

type ServiceStatus = 'Operational' | 'Degraded Performance' | 'Outage' | 'Checking...' | 'Simulated';

interface Service {
  name: string;
  status: ServiceStatus;
  responseTime?: number;
  error?: string;
}

interface HealthIncident {
  at: string;
  service: string;
  status: ServiceStatus;
  message?: string;
}

const AUTO_REFRESH_SECONDS = 90;
const INCIDENTS_KEY = 'system-health-incidents:v1';

const TransferClearancePanel: React.FC<{ setActivePage?: (page: Page) => void }> = ({ setActivePage }) => {
  const appDataCtx = useContext(DataContext);
  const report = useMemo(
    () => buildTransferClearanceReport(appDataCtx?.data?.transactions ?? []),
    [appDataCtx?.data?.transactions],
  );
  return (
    <section className="rounded-xl border border-amber-200/80 bg-white p-4 shadow-sm">
      <h3 className="text-sm font-semibold text-slate-800 mb-1">Transfer clearance</h3>
      <p className="text-xs text-slate-600 mb-2">
        Transfer groups should have matching principal_out and principal_in legs. Unpaired or imbalanced groups distort cashflow if treated as income/expense.
      </p>
      <ul className="text-sm text-slate-700 space-y-1">
        <li>Transfer groups: {report.groups.length}</li>
        <li className={report.unpaired.length ? 'text-amber-800 font-medium' : ''}>
          Unpaired: {report.unpaired.length}
        </li>
        <li className={report.imbalanced.length ? 'text-amber-800 font-medium' : ''}>
          Imbalanced: {report.imbalanced.length}
        </li>
      </ul>
      {(report.unpaired.length > 0 || report.imbalanced.length > 0) && (
        <ul className="mt-2 max-h-40 overflow-y-auto text-xs text-slate-600 space-y-1">
          {[...report.unpaired, ...report.imbalanced].slice(0, 12).map((g) => (
            <li key={g.transferGroupId} className="font-mono">
              {g.transferGroupId.slice(0, 8)}… · legs {g.legCount} · out {g.outAmount} / in {g.inAmount}
              {!g.hasOut || !g.hasIn ? ' · unpaired' : ` · Δ ${g.imbalance}`}
            </li>
          ))}
        </ul>
      )}
      {setActivePage ? (
        <button
          type="button"
          className="mt-2 text-sm text-indigo-700 underline"
          onClick={() => setActivePage('Transactions')}
        >
          Open Transactions →
        </button>
      ) : null}
    </section>
  );
};

const initialServices: Service[] = [
  { name: 'Authentication Service (Supabase)', status: 'Operational' },
  { name: 'Database Service (Supabase)', status: 'Operational' },
  { name: 'AI Services API (Gemini)', status: 'Operational' },
  { name: 'Market Data API (Finnhub)', status: 'Operational' },
  { name: 'Users table (Supabase)', status: 'Operational' },
];

const getStatusInfo = (status: ServiceStatus) => {
  switch (status) {
    case 'Operational': return { color: 'bg-green-500', icon: <CheckCircleIcon className="h-5 w-5 text-green-600" />, text: 'text-green-700' };
    case 'Degraded Performance': return { color: 'bg-yellow-500', icon: <ExclamationTriangleIcon className="h-5 w-5 text-yellow-600" />, text: 'text-yellow-700' };
    case 'Outage': return { color: 'bg-red-500', icon: <XCircleIcon className="h-5 w-5 text-red-600" />, text: 'text-red-700' };
    case 'Simulated': return { color: 'bg-blue-500', icon: <CloudIcon className="h-5 w-5 text-blue-600" />, text: 'text-blue-700' };
    default: return { color: 'bg-gray-400 animate-pulse', icon: <div className="h-5 w-5"><div className="animate-spin rounded-full h-4 w-4 border-t-2 border-b-2 border-gray-500"></div></div>, text: 'text-gray-500' };
  }
};

const statusWeight: Record<ServiceStatus, number> = {
  Operational: 100,
  'Degraded Performance': 70,
  Outage: 25,
  'Checking...': 50,
  Simulated: 85,
};

type InvestmentKpiReconciliation = {
  /** Stocks + broker cash only (same as `computePersonalInvestmentKpiBreakdown`; excludes commodities & Sukuk). */
  totalValueSar: number;
  holdingsValueSar: number;
  brokerageCashSar: number;
  /** Signed SAR equivalent of broker buckets (may be negative if the ledger is inconsistent). */
  brokerageCashRawSar: number;
  netCapitalSar: number;
  totalGainLossSar: number;
  roi: number | null;
  roiQuality?: 'recorded' | 'estimated' | 'incomplete';
  capitalSource: InvestmentCapitalSource;
  depositsSar: number;
  withdrawalsSar: number;
  buysSar: number;
  sellsSar: number;
  dividendsSar: number;
  feesSar: number;
  vatSar: number;
  inferredInvestedFromLedgerSar: number;
  holdingsCostBasisSar: number;
  fallbackInvestedSar: number;
  /** Transaction-dated SAR ledger cash identity (matches KPI flow sums). */
  expectedCashFromLedgerDatedSar: number;
  /** Spot FX ledger cash — used for drift vs signed broker balance. */
  expectedCashFromLedgerSpotSar: number;
  cashLedgerDriftSar: number;
  /** Net capital if deposit gross were chosen (always shown for transparency). */
  netCapitalIfDepositPathSar: number;
  /** Net capital if inferred ledger gross were chosen (hypothetical when deposits exist too). */
  netCapitalIfInferredPathSar: number;
  /** Net capital if cost-basis fallback gross were chosen. */
  netCapitalIfFallbackPathSar: number;
  /** Mirrors Investments page headline: `computeHeadlinePersonalInvestmentRoiDecimal` + live quotes. */
  investmentsHeadline: {
    totalValueSar: number;
    platformsRollupSar: number;
    commoditiesValueSar: number;
    sukukValueSar: number;
    commodityCostSar: number;
    sukukCostSar: number;
    combinedNetCapitalSar: number;
    combinedGainLossSar: number;
    /** Stocks-only net capital from ledger/deposit/fallback rules (before headline floor). */
    stocksNetCapitalBeforeFloorSar: number;
    holdingsCostBasisPlusBrokerCashSar: number;
    /** max(stocks net capital, holdings cost basis + broker cash) — platform capital after headline floor. */
    platformNetAfterFloorSar: number;
    economicFloorApplied: boolean;
    headlineRoiDecimal: number | null;
    roiQuality?: 'recorded' | 'estimated' | 'incomplete';
  };
  notes: string[];
};

function formatSarFixed2(n: unknown): string {
  const v = Number(n);
  return Number.isFinite(v) ? v.toFixed(2) : '—';
}

function formatRoiDecimalAsPct(decimal: number | null, quality?: string): string {
  return decimal == null || quality !== 'recorded' || !Number.isFinite(decimal) ? 'N/A' : (decimal * 100).toFixed(2) + '%';
}

const SystemHealth: React.FC<{
  setActivePage?: (page: Page) => void;
  triggerPageAction?: (page: Page, action: string) => void;
}> = ({ setActivePage, triggerPageAction }) => {
  const [activeTab, setActiveTab] = useState<SystemHealthTab>('apis');
  const [services, setServices] = useState<Service[]>(initialServices);
  const [isLoading, setIsLoading] = useState(false);
  const [marketStatus, setMarketStatus] = useState<MarketStatusItem | null>(null);
  const [marketHolidays, setMarketHolidays] = useState<MarketHoliday[]>([]);
  const [lastCheckedAt, setLastCheckedAt] = useState<string | null>(null);
  const [nextRefreshIn, setNextRefreshIn] = useState(AUTO_REFRESH_SECONDS);
  const [incidents, setIncidents] = useState<HealthIncident[]>([]);
  const appDataCtx = useContext(DataContext);
  const auth = useContext(AuthContext);
  const sourceWalletRecovery=useSourceNativeRecovery(auth?.user?.id);
  const sourceWalletHeld=sourceRecoveryHeld(sourceWalletRecovery)||hasHeldReviewedMarketSettlement(appDataCtx?.data?.investmentTransactions);
  const marketDataCtx = useContext(MarketDataContext);
  const { exchangeRate } = useCurrency();
  const { salaryInvestment: salaryInvestmentFromCanonical } = useCanonicalFinancialMetrics();
  const metricsExtendedReady = useExtendedMetricsReady();
  const [quoteCooldownSec, setQuoteCooldownSec] = useState<number>(0);
  const [quoteQueueLen, setQuoteQueueLen] = useState<number>(0);
  const salaryInvestmentHealth = salaryInvestmentFromCanonical;

  useEffect(() => {
    if (!marketDataCtx) return;
    const tick = () => {
      const ms = marketDataCtx.quoteRefreshCooldownRemainingMs?.() ?? 0;
      setQuoteCooldownSec(ms > 0 ? Math.ceil(ms / 1000) : 0);
      setQuoteQueueLen(marketDataCtx.quoteRefreshQueueLength?.() ?? 0);
    };
    tick();
    const id = window.setInterval(tick, 1000);
    return () => window.clearInterval(id);
  }, [marketDataCtx]);

  const runHealthChecks = useCallback(async (_trigger: 'manual' | 'auto' = 'manual') => {
    setIsLoading(true);
    setServices((prev) =>
      prev.map((s) =>
        s.status !== 'Simulated' ? { ...s, status: 'Checking...', responseTime: undefined, error: undefined } : s
      )
    );

    const checkSupabaseAuth = async (): Promise<Partial<Service>> => {
      if (!supabase) return { status: 'Outage', error: 'Supabase client is not configured.' };
      try {
        const start = performance.now();
        const { error } = await supabase.auth.getSession();
        if (error) throw error;
        const duration = Math.round(performance.now() - start);
        return { status: duration > 1500 ? 'Degraded Performance' : 'Operational', responseTime: duration };
      } catch {
        return { status: 'Outage', error: 'Could not connect to Supabase Auth.' };
      }
    };

    const checkSupabaseDB = async (): Promise<Partial<Service>> => {
      if (!supabase) return { status: 'Outage', error: 'Supabase client is not configured.' };
      try {
        const start = performance.now();
        const { error } = await supabase.from('accounts').select('id', { count: 'exact', head: true });
        if (error) throw error;
        const duration = Math.round(performance.now() - start);
        return { status: duration > 1500 ? 'Degraded Performance' : 'Operational', responseTime: duration };
      } catch {
        return { status: 'Outage', error: 'Could not connect to Supabase Database.' };
      }
    };

    const checkAIService = async (): Promise<Partial<Service>> => {
      try {
        const r = await probeGeminiProxyHealth();
        if (!r.ok) {
          return { status: 'Outage', responseTime: r.ms, error: r.error ?? 'AI proxy unhealthy.' };
        }
        return {
          status: r.ms > 3500 ? 'Degraded Performance' : 'Operational',
          responseTime: r.ms,
          error: undefined,
        };
      } catch (e) {
        const errorMessage = e instanceof Error ? e.message : 'AI health probe failed.';
        return { status: 'Outage', error: errorMessage };
      }
    };

    const checkFinnhubService = async (): Promise<Partial<Service>> => {
      const finnhubApiKey = import.meta.env.VITE_FINNHUB_API_KEY;
      if (!finnhubApiKey) return { status: 'Outage', error: 'Finnhub API key missing. Set VITE_FINNHUB_API_KEY.' };
      try {
        const start = performance.now();
        const response = await finnhubFetch(`https://finnhub.io/api/v1/quote?symbol=AAPL&token=${encodeURIComponent(finnhubApiKey)}`);
        if (response.status === 429) throw new Error('Rate limit exceeded (60/min). Try again in a minute.');
        if (!response.ok) throw new Error(`HTTP ${response.status}`);
        const quote = await response.json();
        const price = resolveQuotePrice(quote ?? {});
        if (!Number.isFinite(price) || price <= 0) throw new Error('Invalid Finnhub quote payload.');
        const duration = Math.round(performance.now() - start);
        return { status: duration > 2000 ? 'Degraded Performance' : 'Operational', responseTime: duration };
      } catch (e) {
        const msg = e instanceof Error ? e.message : 'Could not connect to Finnhub Market Data API.';
        return { status: 'Outage', error: msg };
      }
    };

    const checkMultiUserAccess = async (): Promise<Partial<Service>> => {
      if (!supabase) return { status: 'Outage', error: 'Supabase client is not configured.' };
      try {
        const start = performance.now();
        const { count, error } = await supabase.from('users').select('id', { count: 'exact', head: true });
        if (error) throw error;
        const duration = Math.round(performance.now() - start);
        const n = Number(count ?? 0);
        if (n <= 0) {
          return {
            status: 'Degraded Performance',
            responseTime: duration,
            error: 'No rows in `users` table (unexpected for a signed-in app).',
          };
        }
        return {
          status: duration > 1500 ? 'Degraded Performance' : 'Operational',
          responseTime: duration,
          error: undefined,
        };
      } catch {
        return { status: 'Outage', error: 'Could not read `users` table (RLS or schema).' };
      }
    };

    const [auth, db, ai, finnhub, multiUser] = await Promise.all([
      checkSupabaseAuth(),
      checkSupabaseDB(),
      checkAIService(),
      checkFinnhubService(),
      checkMultiUserAccess(),
    ]);

    const nowIso = new Date().toISOString();
    let mergedRows: Service[] = [];
    setServices((prev) => {
      mergedRows = prev.map((s) => {
        if (s.status === 'Simulated') return s;
        if (s.name.includes('Authentication')) return { ...s, ...auth } as Service;
        if (s.name.includes('Database')) return { ...s, ...db } as Service;
        if (s.name.includes('AI Services')) return { ...s, ...ai } as Service;
        if (s.name.includes('Market Data API (Finnhub)')) return { ...s, ...finnhub } as Service;
        if (s.name.includes('Users table')) return { ...s, ...multiUser } as Service;
        return s;
      });
      return mergedRows;
    });
    setLastCheckedAt(nowIso);
    setNextRefreshIn(AUTO_REFRESH_SECONDS);

    const newIncidents = mergedRows
      .filter((s) => s.status === 'Outage' || s.status === 'Degraded Performance')
      .map((s) => ({ at: nowIso, service: s.name, status: s.status, message: s.error } as HealthIncident));
    if (newIncidents.length > 0) {
      setIncidents((prev) => {
        const merged = [...newIncidents, ...prev].slice(0, 30);
        try { localStorage.setItem(INCIDENTS_KEY, JSON.stringify(merged)); } catch {}
        return merged;
      });
    }

    if (finnhub.status === 'Operational' && import.meta.env.VITE_FINNHUB_API_KEY) {
      Promise.all([getMarketStatus('US').catch(() => null), getMarketHolidays('US').catch(() => [])]).then(([status, holidays]) => {
        setMarketStatus(status || null);
        setMarketHolidays(Array.isArray(holidays) ? holidays.slice(0, 5) : []);
      });
    } else {
      setMarketStatus(null);
      setMarketHolidays([]);
    }

    setIsLoading(false);
  }, []);

  useEffect(() => {
    try {
      const raw = localStorage.getItem(INCIDENTS_KEY);
      if (raw) {
        const parsed = JSON.parse(raw);
        if (Array.isArray(parsed)) setIncidents(parsed.slice(0, 30));
      }
    } catch {}
  }, []);

  useEffect(() => {
    runHealthChecks('auto');
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    const timer = window.setInterval(() => {
      setNextRefreshIn((prev) => {
        if (prev <= 1) {
          runHealthChecks('auto');
          return AUTO_REFRESH_SECONDS;
        }
        return prev - 1;
      });
    }, 1000);
    return () => window.clearInterval(timer);
  }, [runHealthChecks]);

  const scrollToHashTarget = useCallback((hash: string) => {
    const id = hash.replace(/^#/, '');
    if (
      id !== 'investment-kpi-reconciliation' &&
      id !== 'data-reconciliation' &&
      id !== 'holdings-qty-integrity' &&
      id !== 'reconciliation-audit-log'
    ) {
      return;
    }
    window.requestAnimationFrame(() => {
      document.getElementById(id)?.scrollIntoView({ behavior: 'smooth', block: 'start' });
    });
  }, []);

  useEffect(() => {
    const sync = () => {
      setActiveTab(HASH_TO_TAB(window.location.hash || ''));
      scrollToHashTarget(window.location.hash || '');
    };
    sync();
    window.addEventListener('hashchange', sync);
    return () => window.removeEventListener('hashchange', sync);
  }, [scrollToHashTarget]);

  const overallStatus = useMemo((): ServiceStatus => {
    if (services.some((s) => s.status === 'Outage')) return 'Outage';
    if (services.some((s) => s.status === 'Degraded Performance')) return 'Degraded Performance';
    if (!services.length||services.some((s) => s.status === 'Checking...')) return 'Checking...';
    if(services.some(s=>s.status==='Simulated'))return 'Simulated';
    return 'Operational';
  }, [services]);

  const healthScore = useMemo(() => {
    const valid = services.filter((s) => s.status !== 'Checking...'&&s.status!=='Simulated');
    if (valid.length === 0||services.some(s=>s.status==='Checking...')) return null;
    return Math.round(valid.reduce((sum, s) => sum + statusWeight[s.status], 0) / valid.length);
  }, [services]);

  const smartInsights = useMemo(() => {
    const degraded = services.filter((s) => s.status === 'Degraded Performance').length;
    const outages = services.filter((s) => s.status === 'Outage').length;
    const withRt=services.filter(s=>s.status!=='Simulated'&&s.status!=='Checking...'&&Number.isFinite(s.responseTime));
    const avgLatency =
      withRt.length===0?null:Math.round(withRt.reduce((sum, s) => sum + (s.responseTime ?? 0), 0) / withRt.length);
    const topIncident = incidents[0];

    const recommendations: string[] = [];
    if (outages > 0) recommendations.push('Resolve active outages first (credentials, deployment, or API quota).');
    if (degraded > 0) recommendations.push('Degraded services detected: tune retries/timeouts and check upstream response ceilings.');
    if (avgLatency!==null&&avgLatency>1800) recommendations.push('Average probe latency is high; check network path to your proxy/API region.');
    const checking=services.filter(s=>s.status==='Checking...').length;const simulated=services.filter(s=>s.status==='Simulated').length;const observed=services.length-checking-simulated;
    if(checking||!observed)recommendations.push('Health checks are still pending or unavailable; no complete healthy status is asserted.');
    else if(simulated)recommendations.push('Simulated services are excluded from verified probe health.');
    else if(!recommendations.length)recommendations.push('All observed service probes are operational. Keep auto-check cadence active.');

    return {degraded,outages,avgLatency,checking,simulated,observed,topIncident,recommendations: recommendations.slice(0, 3) };
  }, [services, incidents]);

  const liveQuoteMap = marketDataCtx?.simulatedPrices ?? EMPTY_SIMULATED_PRICES;

  const integritySummary = useMemo(() => {
    const financialData = appDataCtx?.data;
    if (!financialData) return null;

    const accounts = getPersonalAccounts(financialData) as Account[];
    const transactions = getPersonalTransactions(financialData) as Transaction[];
    const goals = (financialData.goals ?? []) as Goal[];
    const rate = resolveSarPerUsd(financialData, exchangeRate);
    const personalAccountIds = new Set(accounts.map((a) => a.id));

    const ledgerReport = buildFinancialIntegrityReport(accounts, transactions, {
      sarPerUsd: rate,
      liabilities: (financialData.liabilities ?? []) as Liability[],
    });

    const integrity = validateSystemIntegrity({
      accounts: accounts.map((a) => ({ id: a.id, balance: a.balance })),
      transactions: transactions.map((t) => ({ accountId: t.accountId })),
      goals: goals.map((g) => ({ id: g.id })),
    });

    const brokenRefs = detectBrokenReferences({
      goals: goals.map((g) => ({ id: g.id })),
      accounts: accounts.map((a) => ({ id: a.id })),
      transactions: transactions.map((t) => ({ accountId: t.accountId, goalId: (t as any).goalId })),
    });

    const cashDriftAcks = resolveCashBalanceDriftAcks(auth?.user?.id ?? null, financialData.settings);
    const cashExceptionsRaw = accounts
      .filter((a) => a.type === 'Checking' || a.type === 'Savings')
      .map((a) => {
        const r = reconcileCashAccountBalance(a as Account, transactions);
        if (r == null || !r.showWarning) return null;
        const bookCurrency: 'USD' | 'SAR' = a.currency === 'USD' ? 'USD' : 'SAR';
        return {
          accountId: r.accountId,
          drift: r.drift,
          showWarning: r.showWarning,
          storedBalance: r.storedBalance,
          transactionNet: r.transactionNet,
          bookCurrency,
          accountLabel: a.name?.trim() || r.accountId,
        };
      })
      .filter((x): x is NonNullable<typeof x> => x != null);
    const cashExceptions = filterUnackedCashDriftWarnings(cashExceptionsRaw, cashDriftAcks);

    const creditExceptionsRaw = accounts
      .filter((a) => a.type === 'Credit')
      .map((a) => {
        const r = reconcileCreditAccountBalance(a as Account, transactions);
        if (r == null || !r.showWarning) return null;
        const bookCurrency: 'USD' | 'SAR' = a.currency === 'USD' ? 'USD' : 'SAR';
        return {
          accountId: r.accountId,
          drift: r.drift,
          showWarning: r.showWarning,
          storedBalance: r.storedBalance,
          transactionNet: r.transactionNet,
          bookCurrency,
          accountLabel: a.name?.trim() || r.accountId,
        };
      })
      .filter((x): x is NonNullable<typeof x> => x != null);
    const creditExceptions = filterUnackedCashDriftWarnings(creditExceptionsRaw, cashDriftAcks);

    /** Same attribution as `computePersonalInvestmentKpiBreakdown` (includes portfolio-linked rows). */
    const investmentTxs = getPersonalInvestmentTransactionsForKpis(financialData);

    const investmentKpiReconciliation: InvestmentKpiReconciliation | null = (() => {
      const getAvailableCash = appDataCtx?.getAvailableCashForAccount;
      if (!getAvailableCash||hasHeldReviewedMarketSettlement(financialData.investmentTransactions)) return null;

      const b = computePersonalInvestmentKpiBreakdown(
        financialData,
        rate,
        getAvailableCash,
        liveQuoteMap as SimulatedPriceMap,
      );

      const netCapitalIfDepositPathSar = b.depositsRecordedSar - b.totalWithdrawnSar;
      const netCapitalIfInferredPathSar = Math.max(0, b.inferredInvestedFromLedgerSar - b.totalWithdrawnSar);
      const netCapitalIfFallbackPathSar = Math.max(0, b.fallbackInvestedSar - b.totalWithdrawnSar);

      let brokerageCashRawSar = 0;
      for (const account of accounts) {
        if (account.type !== 'Investment' || !personalAccountIds.has(account.id)) continue;
        const cash = getAvailableCash(account.id);
        brokerageCashRawSar += tradableCashBucketToSARSigned({ SAR: cash?.SAR ?? 0, USD: cash?.USD ?? 0 }, rate);
      }

      /** Book balances are spot-valued; reconciliation must use spot ledger sums (not transaction-date USD FX). */
      const cashLedgerDriftSar = brokerageCashRawSar - b.expectedCashFromLedgerSpotSar;

      const headlineRoi = computeHeadlinePersonalInvestmentRoiDecimal(financialData, rate, getAvailableCash, liveQuoteMap as SimulatedPriceMap);

      const platformNetAfterFloorSar = headlineRoi.platformNetForHeadlineSar;
      const economicFloorApplied = headlineRoi.economicFloorApplied;

      const notes: string[] = [];
      if (headlineRoi.roiQuality === 'incomplete') notes.push('Headline investment ROI and gain/loss unavailable: ' + (headlineRoi.roiQualityReason ?? 'Incomplete valuations or cashflow history.'));
      else if (headlineRoi.roiQuality === 'estimated') notes.push('Headline ROI and gain/loss await independent statement verification.');
      if (!(b.depositsRecordedSar > 0) && (b.buysSar > 0 || b.sellsSar > 0)) {
        notes.push(
          'No deposit transactions found — net capital uses ledger-inferred or average-cost fallback (see capital source). Add deposits/withdrawals that match your broker funding for trustworthy ROI.',
        );
      }
      if (b.capitalSource === 'deposits') {
        notes.push(
          'Deposit history exists — headline ROI uses deposits − withdrawals (not cost basis). Withdrawals reduce net invested so growth is measured on money still in the platform.',
        );
      }
      if (b.capitalSource === 'ledger_inferred') {
        notes.push(
          'Ledger-inferred gross uses max(0, buys − sells − dividends + floored broker cash + withdrawals). Net capital if this path wins is max(0, that gross − withdrawals) — withdrawals enter the gross heuristic and again when forming net capital; see step-by-step.',
        );
      }
      if (b.capitalSource === 'cost_basis_fallback') {
        notes.push(
          'Using holdings average-cost basis + broker cash + withdrawals as gross invested — use when there are no deposits and inferred ledger capital is zero.',
        );
      }
      if (b.capitalSource === 'mixed') {
        notes.push(
          'Mixed funding history — funded portfolios use deposits − withdrawals; portfolios without deposit/withdrawal history floor at cost basis + cash so sibling market value is not counted as free profit.',
        );
      }
      if (Math.abs(cashLedgerDriftSar) > 50) {
        notes.push(
          'Legacy cash drift compares signed broker balances with reference-converted ledger totals. A difference is a review signal, not an independently verified missing movement or fee. Check verified historical broker cash movements and settlement evidence.',
        );
      }
      if (b.feesSar > 0 || b.vatSar > 0) {
        notes.push('Fees/VAT reduce cash in the ledger identity and are expected to affect drift vs a deposits-only mental model.');
      }
      if (brokerageCashRawSar < -1) {
        notes.push(
          'Broker cash (signed) is negative — the transaction ledger implies more spending than recorded funding. KPI display still floors cash at zero per currency when summing value.',
        );
      }

      return {
        totalValueSar: b.totalInvestmentsValueSar,
        holdingsValueSar: b.holdingsValueSar,
        brokerageCashSar: b.brokerageCashSar,
        brokerageCashRawSar,
        netCapitalSar: b.netCapitalSar,
        totalGainLossSar: b.totalGainLossSar,
        roi: b.roiDecimal ?? null,
        roiQuality: b.roiQuality,
        capitalSource: b.capitalSource,
        depositsSar: b.depositsRecordedSar,
        withdrawalsSar: b.totalWithdrawnSar,
        buysSar: b.buysSar,
        sellsSar: b.sellsSar,
        dividendsSar: b.dividendsSar,
        feesSar: b.feesSar,
        vatSar: b.vatSar,
        inferredInvestedFromLedgerSar: b.inferredInvestedFromLedgerSar,
        holdingsCostBasisSar: b.holdingsCostBasisSar,
        fallbackInvestedSar: b.fallbackInvestedSar,
        expectedCashFromLedgerDatedSar: b.expectedCashFromLedgerDatedSar,
        expectedCashFromLedgerSpotSar: b.expectedCashFromLedgerSpotSar,
        cashLedgerDriftSar,
        netCapitalIfDepositPathSar,
        netCapitalIfInferredPathSar,
        netCapitalIfFallbackPathSar,
        investmentsHeadline: {
          totalValueSar: headlineRoi.totalExposureSar,
          platformsRollupSar: headlineRoi.platformsRollupSar,
          commoditiesValueSar: headlineRoi.commoditiesValueSar,
          sukukValueSar: headlineRoi.sukukPositionsValueSar,
          commodityCostSar: headlineRoi.commodityCostSar,
          sukukCostSar: headlineRoi.sukukPositionsCostSar,
          combinedNetCapitalSar: headlineRoi.netCapitalSar,
          combinedGainLossSar: headlineRoi.totalGainLossSar,
          stocksNetCapitalBeforeFloorSar: b.netCapitalSar,
          holdingsCostBasisPlusBrokerCashSar: headlineRoi.economicDeployedPlatformSar,
          platformNetAfterFloorSar,
          economicFloorApplied,
          headlineRoiDecimal: headlineRoi.roiDecimal ?? null,
          roiQuality: headlineRoi.roiQuality,
        },
        notes,
      };
    })();

    const holdingsAcks = resolveHoldingsIntegrityAcks(auth?.user?.id ?? null, financialData.settings);
    const portfolios = getPersonalInvestments(financialData);
    const corporateActionEvents = financialData.corporateActionEvents ?? [];
    const holdingExceptionsRaw: {
      portfolioId: string;
      symbol: string;
      storedQuantity: number;
      drift: number;
      label: string;
    }[] = [];
    for (const portfolio of portfolios) {
      for (const h of portfolio.holdings ?? []) {
        const sym = String(h.symbol ?? '').toUpperCase();
        if (!sym) continue;
        const storedQuantity = Number(h.quantity) || 0;
        const rec = reconcileHoldingsWithCorporateActionsSync({
          portfolio,
          symbol: sym,
          transactions: investmentTxs,
          corporateActionEvents,
        });
        if (!rec.ok) {
          holdingExceptionsRaw.push({
            portfolioId: portfolio.id,
            symbol: sym,
            storedQuantity,
            drift: rec.drift,
            label: portfolios.length > 1 ? `${sym} (${portfolio.name ?? portfolio.id})` : sym,
          });
        }
      }
    }
    const holdingExceptionsUnacked = filterUnackedDriftRows(holdingExceptionsRaw, holdingsAcks);
    const holdingExceptions = holdingExceptionsUnacked.map((r) => ({
      symbol: r.label,
      drift: r.drift,
    }));

    const reconciliation = reconciliationExceptionReport({
      cashExceptions: [...cashExceptions, ...creditExceptions],
      holdingExceptions,
    });

    const missingCategory = (transactions ?? []).some((t) => countsAsExpenseForCashflowKpi(t) && !t.budgetCategory);
    const firstCash = cashExceptions[0];
    const cashDrift = firstCash
      ? {
          accountId: firstCash.accountId,
          drift: firstCash.drift,
          accountName: firstCash.accountLabel,
          bookCurrency: firstCash.bookCurrency,
        }
      : undefined;
    const repairSuggestions = repairSuggestionEngine({ cashDrift, missingCategory });

    // Populate the in-memory exception queue so other UI can consume it later.
    clearExceptionQueue();
    const invCashAck = financialData.settings?.uiAcks?.investmentCashLedgerDrift;
    const combined = [
      ...(integrity.exceptions ?? []),
      ...(brokenRefs ?? []),
      ...reconciliation.map((r) => ({
        code: `RECONCILE_${r.type.toUpperCase()}`,
        message: r.message,
        entity: r.type,
        entityId: r.id,
        severity: r.severity,
      })),
    ];
    if (investmentKpiReconciliation) {
      const kpiDrift = investmentKpiReconciliation.cashLedgerDriftSar;
      if (
        Math.abs(kpiDrift) > 50 &&
        !isInvestmentCashLedgerDriftAcked(invCashAck, kpiDrift)
      ) {
        combined.push({
          code: 'RECONCILE_INVESTMENT_CASH_LEDGER',
          message: `Investment reference cash drift: ${kpiDrift.toFixed(2)} SAR (legacy book diagnostic; settlement unverified)`,
          entity: 'investment',
          entityId: 'cash-ledger',
          severity: Math.abs(kpiDrift) > 500 ? 'error' : 'warning',
        } as any);
      }
      if (investmentKpiReconciliation.roiQuality === 'recorded' && investmentKpiReconciliation.totalGainLossSar < 0) {
        combined.push({
          code: 'KPI_INVESTMENT_UNREALIZED_NEGATIVE',
          message: `Investments show negative net gain/loss (${investmentKpiReconciliation.totalGainLossSar.toFixed(2)} SAR). This can be real performance, but verify reconciliation below.`,
          entity: 'investment',
          entityId: 'pnl',
          severity: 'warning',
        } as any);
      }
    }
    if (missingCategory) {
      combined.push({
        code: 'RECONCILE_BUDGET_MAPPING',
        message: 'Approved expense rows are missing budget mapping.',
        entity: 'transaction',
        entityId: 'budgetCategory',
        severity: 'warning',
      } as any);
    }
    /** Critical missing holdings (ledger trades, no open row) — same queue as qty drift. */
    const missingOpen = filterUnackedMissingRows(
      listMissingLedgerHoldingsAcrossPortfolios(financialData).filter((r) => r.likelyOpen),
      holdingsAcks,
    );
    for (const row of missingOpen.slice(0, 40)) {
      combined.push({
        code: 'HOLDINGS_CRITICAL_MISSING',
        message: `Critical missing: ${row.symbol} has ledger trades but no open holding${
          portfolios.length > 1 ? ` (${row.portfolioName ?? row.portfolioId})` : ''
        }.`,
        entity: 'holding',
        entityId: `${row.portfolioId}:${row.symbol}`,
        severity: 'error',
      } as any);
    }
    combined.forEach((ex: any) => pushException(ex));
    const queue = getExceptionQueue();

    const holdingsDividendReportRaw = buildHoldingsDividendReconciliationReport(financialData);
    const holdingsDividendRows = holdingsDividendReportRaw.rows.filter((r) => {
      if (r.category !== 'holdings_qty' || !r.portfolioId) return true;
      return filterUnackedDriftRows(
        [{ portfolioId: r.portfolioId, symbol: r.symbol, storedQuantity: Number(r.actual) || 0 }],
        holdingsAcks,
      ).length > 0;
    });
    const holdingsMismatchCount = holdingsDividendRows.filter((r) => r.category === 'holdings_qty').length;
    const dividendMismatchCount = holdingsDividendRows.filter((r) => r.category === 'dividend_cash').length;
    const holdingsDividendReport = {
      ...holdingsDividendReportRaw,
      rows: holdingsDividendRows,
      holdingsMismatchCount,
      dividendMismatchCount,
      isClean: holdingsMismatchCount === 0 && dividendMismatchCount === 0,
    };
    const holdingsValueOutliers = findHoldingsValueOutliers(financialData);

    const ackedAccountIds = new Set([
      ...cashExceptionsRaw.filter((r) => !cashExceptions.some((u) => u.accountId === r.accountId)).map((r) => r.accountId),
      ...creditExceptionsRaw.filter((r) => !creditExceptions.some((u) => u.accountId === r.accountId)).map((r) => r.accountId),
    ]);
    const filteredIssues = ledgerReport.issues.filter(
      (iss) =>
        !(
          (iss.code === 'ACCOUNT_BALANCE_DRIFT' || iss.code === 'CREDIT_CARD_MIRROR_DRIFT') &&
          iss.accountId &&
          ackedAccountIds.has(iss.accountId)
        ),
    );
    const ledgerReportForUi =
      ackedAccountIds.size === 0
        ? ledgerReport
        : {
            ...ledgerReport,
            issues: filteredIssues,
            isAccurate: !filteredIssues.some((iss) => iss.severity === 'warning' || iss.severity === 'critical'),
          };

    return {
      integrityOk: integrity.ok,
      integrityExceptions: integrity.exceptions,
      brokenRefs,
      cashExceptions,
      creditExceptions,
      holdingExceptions,
      reconciliation,
      investmentKpiReconciliation,
      holdingsDividendReport,
      holdingsValueOutliers,
      repairSuggestions,
      queue,
      ledgerReport: ledgerReportForUi,
    };
  }, [appDataCtx?.data, appDataCtx?.getAvailableCashForAccount, exchangeRate, liveQuoteMap, auth?.user?.id]);

  const sarPerUsdHealth = useMemo(
    () => resolveSarPerUsd(appDataCtx?.data ?? null, exchangeRate),
    [appDataCtx?.data, exchangeRate]
  );

  const healthAiContext = useMemo((): SystemHealthAiContext => {
    const serviceLines = services
      .map((s) => {
        const ms = Number.isFinite(s.responseTime) ? ` (${s.responseTime} ms)` : '';
        const err = s.error ? ` — ${s.error}` : '';
        return `- ${s.name}: ${s.status}${ms}${err}`;
      })
      .join('\n');
    const integritySummaryLine = integritySummary
      ? `Queued ${integritySummary.queue?.length ?? 0} · Reconciliation ${integritySummary.reconciliation.length} · integrityOk=${integritySummary.integrityOk}`
      : 'Financial data not loaded — open Accounts after sign-in.';
    return {
      overallStatus,
      healthScore:healthScore??0,
      degradedCount: smartInsights.degraded,
      outageCount: smartInsights.outages,
      avgLatencyMs:smartInsights.avgLatency??0,
      serviceLines,
      integritySummaryLine,
      sarPerUsd: sarPerUsdHealth,
      lastCheckedLabel: lastCheckedAt ? new Date(lastCheckedAt).toLocaleString() : undefined,
    };
  }, [
    services,
    overallStatus,
    healthScore,
    smartInsights.degraded,
    smartInsights.outages,
    smartInsights.avgLatency,
    integritySummary,
    lastCheckedAt,
    sarPerUsdHealth,
  ]);

  const dataReconciliationAiContext = useMemo((): DataReconciliationAiContext => {
    const sar = sarPerUsdHealth;
    if (!integritySummary) {
      return { sarPerUsd: sar, dataLoaded: false };
    }
    const q = integritySummary.queue ?? [];
    const inv = integritySummary.investmentKpiReconciliation;
    let investmentKpiNarrative = '';
    if (inv) {
      const lines = [
        `Section A (stocks + broker): total value SAR ${formatSarFixed2(inv.totalValueSar)}; net capital ${formatSarFixed2(inv.netCapitalSar)} (source: ${String(inv.capitalSource ?? 'unknown')}); stocks-slice ROI ${formatRoiDecimalAsPct(inv.roi, inv.roiQuality)}.`,
        `Flows: deposits ${formatSarFixed2(inv.depositsSar)} · withdrawals ${formatSarFixed2(inv.withdrawalsSar)} SAR · broker vs legacy reference cash drift (diagnostic, not verified settlement) ${formatSarFixed2(inv.cashLedgerDriftSar)} SAR.`,
        `Hypothetical net capital if deposit gross only: ${formatSarFixed2(inv.netCapitalIfDepositPathSar)}; if inferred gross: ${formatSarFixed2(inv.netCapitalIfInferredPathSar)}; if cost-basis fallback gross: ${formatSarFixed2(inv.netCapitalIfFallbackPathSar)} SAR.`,
      ];
      const h = inv.investmentsHeadline;
      if (h && typeof h === 'object') {
        lines.push(
          `Section B (headline): exposure ${formatSarFixed2(h.totalValueSar)} SAR; headline net capital ${formatSarFixed2(h.combinedNetCapitalSar)}; headline ROI ${formatRoiDecimalAsPct(h.headlineRoiDecimal, h.roiQuality)}; economic floor on platform capital applied: ${String(h.economicFloorApplied ?? 'unknown')}.`,
        );
      }
      investmentKpiNarrative = lines.join('\n');
    }
    return {
      sarPerUsd: sar,
      dataLoaded: true,
      integrityOk: integritySummary.integrityOk,
      queueLength: q.length,
      ledgerIsAccurate: integritySummary.ledgerReport.isAccurate,
      ledgerIssueCount: integritySummary.ledgerReport.issues.length,
      reconciliationWarningCount: integritySummary.reconciliation.length,
      holdingMismatchCount: integritySummary.holdingExceptions.length,
      cashDriftAccountCount: integritySummary.cashExceptions.length,
      creditDriftAccountCount: integritySummary.creditExceptions.length,
      topExceptions: q.slice(0, 14).map((ex: { severity?: string; code?: string; message?: string }) => ({
        severity: String(ex.severity ?? 'unknown'),
        code: ex.code != null ? String(ex.code) : undefined,
        message: String(ex.message ?? '').slice(0, 280),
      })),
      repairSuggestionLines: (integritySummary.repairSuggestions ?? []).slice(0, 10).map((s) =>
        [s.action, s.detail].filter(Boolean).join(' — ').slice(0, 320),
      ),
      investmentKpiNarrative: investmentKpiNarrative || undefined,
    };
  }, [integritySummary, sarPerUsdHealth]);

  const OverallStatusCard: React.FC<{ status: ServiceStatus }> = ({ status }) => {
    const { text, icon } = getStatusInfo(status);
    const message = {
      Operational: 'All systems are running smoothly.',
      'Degraded Performance': 'Some services are slow or partially unavailable.',
      Outage: 'One or more critical services are down.',
      'Checking...': 'Running health checks...',
      Simulated: 'Simulation mode enabled.',
    }[status];

    return (
      <div className={`p-4 rounded-lg border-l-4 ${
        status === 'Operational' ? 'bg-green-50 border-green-500' :
        status === 'Degraded Performance' ? 'bg-yellow-50 border-yellow-500' :
        status === 'Outage' ? 'bg-red-50 border-red-500' :
        'bg-gray-50 border-gray-500'
      }`}>
        <div className="flex items-center">
          <div className="flex-shrink-0">{icon}</div>
          <div className="ml-3">
            <p className={`text-sm font-bold ${text}`}>{status}</p>
            <p className="text-sm text-gray-600">{message}</p>
          </div>
        </div>
      </div>
    );
  };

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap justify-between items-center gap-3">
        <div>
          <h1 className="text-3xl font-bold text-dark">System & APIs Health</h1>
          <p className="text-sm text-slate-500 mt-1">
            Automated probes for Supabase, AI proxy (no full LLM on each tick), and Finnhub. Data checks use your <strong>personal</strong> ledger. FX reference for the app:{' '}
            <span className="font-mono tabular-nums">1 USD = {sarPerUsdHealth.toFixed(4)} SAR</span>.
          </p>
          {marketDataCtx && (quoteCooldownSec > 0 || quoteQueueLen > 0) && (
            <div className="mt-2 flex flex-wrap items-center gap-2 text-xs">
              {quoteCooldownSec > 0 && (
                <span className="px-2 py-1 rounded-full border border-amber-200 bg-amber-50 text-amber-800">
                  Quotes cooldown: {quoteCooldownSec}s
                </span>
              )}
              {quoteQueueLen > 0 && (
                <span className="px-2 py-1 rounded-full border border-slate-200 bg-white text-slate-700">
                  Quote queue: {quoteQueueLen}
                </span>
              )}
            </div>
          )}
        </div>
        <div className="flex items-center gap-2">
          <span className="text-xs px-2 py-1 rounded-full border border-indigo-200 bg-indigo-50 text-indigo-700">Auto refresh in {nextRefreshIn}s</span>
          <button onClick={() => runHealthChecks('manual')} disabled={isLoading} className="flex items-center px-4 py-2 bg-primary text-white rounded-lg hover:bg-secondary disabled:bg-gray-400 transition-colors">
            <ArrowPathIcon className={`h-5 w-5 mr-2 ${isLoading ? 'animate-spin' : ''}`} />
            {isLoading ? 'Checking...' : 'Run now'}
          </button>
        </div>
      </div>

      <nav className="flex flex-wrap gap-2 border-b border-slate-200 pb-3" aria-label="System health sections">
        <button
          type="button"
          onClick={() => {
            setActiveTab('apis');
            const base = `${window.location.pathname}${window.location.search}`;
            window.history.replaceState(null, '', base);
          }}
          className={`px-4 py-2 rounded-xl text-sm font-semibold transition-colors ${
            activeTab === 'apis' ? 'bg-primary text-white shadow-sm' : 'bg-slate-100 text-slate-700 hover:bg-slate-200'
          }`}
        >
          APIs &amp; probes
        </button>
        <button
          type="button"
          onClick={() => {
            setActiveTab('data');
            window.location.hash = 'data-reconciliation';
          }}
          className={`px-4 py-2 rounded-xl text-sm font-semibold transition-colors ${
            activeTab === 'data' ? 'bg-primary text-white shadow-sm' : 'bg-slate-100 text-slate-700 hover:bg-slate-200'
          }`}
        >
          Data reconciliation
        </button>
        {import.meta.env.DEV && (
          <button
            type="button"
            onClick={() => {
              setActiveTab('developer');
              window.location.hash = 'developer';
            }}
            className={`px-4 py-2 rounded-xl text-sm font-semibold transition-colors ${
              activeTab === 'developer' ? 'bg-primary text-white shadow-sm' : 'bg-slate-100 text-slate-700 hover:bg-slate-200'
            }`}
          >
            Developer
          </button>
        )}
      </nav>

      {activeTab === 'data' && (
        <div id="data-reconciliation" className="space-y-6 scroll-mt-24">
          <section className="rounded-xl border border-indigo-100 bg-indigo-50/50 p-4 text-sm text-slate-700">
            <p className="font-semibold text-slate-900">Single source of truth</p>
            <p className="mt-1 leading-relaxed">
              Headline net worth and dashboard KPIs use shared services:{' '}
              <code className="text-xs bg-white/80 px-1 rounded border border-indigo-100">computePersonalHeadlineNetWorthSar</code> in{' '}
              <code className="text-xs bg-white/80 px-1 rounded border border-indigo-100">personalNetWorth.ts</code>,{' '}
              <code className="text-xs bg-white/80 px-1 rounded border border-indigo-100">computeDashboardKpiSnapshot</code> in{' '}
              <code className="text-xs bg-white/80 px-1 rounded border border-indigo-100">dashboardKpiSnapshot.ts</code>, and investment ROI in{' '}
              <code className="text-xs bg-white/80 px-1 rounded border border-indigo-100">investmentKpiCore.ts</code>. This tab audits ledger consistency; it does not re-derive those headline figures on a separate path.
            </p>
            <p className="mt-2 text-xs text-slate-600">
              Cash drift? Use <strong>Reconcile Balance</strong> on Accounts (append-only delta) — do not overwrite opening balances.
              Deep-link: <a className="text-indigo-700 underline" href="#reconciliation-audit-log">reconciliation audit log</a>.
            </p>
          </section>

          {salaryInvestmentHealth ? (
            <section className="rounded-xl border border-cyan-200/80 bg-white p-4 shadow-sm">
              <h3 className="text-sm font-semibold text-slate-800 mb-1">Salary-invest attribution health</h3>
              <p className="text-xs text-slate-600 mb-3">
                Tracks whether salary tagging and broker funding links are strong enough for the salary-to-investment KPI family.
              </p>
              <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
                <Metric
                  title="Detection confidence"
                  value={String(salaryInvestmentHealth.salaryDetectionConfidence ?? 'unknown')}
                  tone={salaryInvestmentHealth.salaryDetectionConfidence === 'high' ? 'good' : salaryInvestmentHealth.salaryDetectionConfidence === 'medium' ? 'warn' : 'bad'}
                />
                <Metric
                  title="Unlinked broker funding"
                  value={`SAR ${formatSarFixed2(salaryInvestmentHealth.unlinkedBrokerFundingSar)}`}
                  tone={salaryInvestmentHealth.unlinkedBrokerFundingSar > 0 ? 'warn' : 'good'}
                />
                <Metric
                  title="Non-salary funding"
                  value={`SAR ${formatSarFixed2(salaryInvestmentHealth.nonSalaryFundingSar)}`}
                  tone={salaryInvestmentHealth.nonSalaryFundingSar > 0 ? 'warn' : 'good'}
                />
                <Metric
                  title="Funded not deployed"
                  value={`SAR ${formatSarFixed2(salaryInvestmentHealth.fundedNotDeployedSar)}`}
                  tone={salaryInvestmentHealth.fundedNotDeployedSar > 0 ? 'warn' : 'good'}
                />
              </div>
              <div className="mt-3 flex flex-wrap gap-3 text-sm">
                {setActivePage ? (
                  <button type="button" className="text-indigo-700 underline" onClick={() => setActivePage('Settings')}>
                    Open Settings →
                  </button>
                ) : null}
                {setActivePage ? (
                  <button type="button" className="text-indigo-700 underline" onClick={() => setActivePage('Accounts')}>
                    Review account roles →
                  </button>
                ) : null}
                {setActivePage ? (
                  <button type="button" className="text-indigo-700 underline" onClick={() => setActivePage('Transactions')}>
                    Review salary tags →
                  </button>
                ) : null}
              </div>
            </section>
          ) : !metricsExtendedReady ? (
            <section className="rounded-xl border border-slate-200 bg-slate-50 p-4 text-sm text-slate-600" aria-busy="true">
              Computing salary-invest attribution health…
            </section>
          ) : null}

          <ReconciliationAuditPanel />

          <section className="rounded-xl border border-violet-200/80 bg-white p-4 shadow-sm">
            <h3 className="text-sm font-semibold text-slate-800 mb-1">Rewards integrity</h3>
            <p className="text-xs text-slate-600 mb-2">
              Manual loyalty ledger (no live APIs). Cashback categories must never inflate income KPIs.
              Schedule Edge Function <code className="text-[11px]">rewards-expiry-scan</code> after deploy for T-30 warnings.
            </p>
            <ul className="text-sm text-slate-700 space-y-1">
              <li>Accounts: {(appDataCtx?.data?.rewardsAccounts ?? []).length}</li>
              <li>Transactions: {(appDataCtx?.data?.rewardsTransactions ?? []).length}</li>
              <li>
                Open lots:{' '}
                {(appDataCtx?.data?.rewardsLots ?? []).filter((l) => (Number(l.quantityRemaining) || 0) > 0).length}
              </li>
              <li>
                Incomplete redeems:{' '}
                {(appDataCtx?.data?.rewardsTransactions ?? []).filter((t) => t.status === 'incomplete').length}
              </li>
              <li>
                Orphan links (missing reward tx):{' '}
                {(() => {
                  const ids = new Set((appDataCtx?.data?.rewardsTransactions ?? []).map((t) => t.id));
                  return (appDataCtx?.data?.rewardsTxLinks ?? []).filter((l) => !ids.has(l.rewardTxId)).length;
                })()}
              </li>
            </ul>
            {setActivePage ? (
              <button
                type="button"
                className="mt-2 text-sm text-indigo-700 underline"
                onClick={() => setActivePage('Rewards')}
              >
                Open Rewards →
              </button>
            ) : null}
          </section>

          <TransferClearancePanel setActivePage={setActivePage} />

          <section className="rounded-xl border border-emerald-200/80 bg-gradient-to-br from-emerald-50/50 via-white to-slate-50 p-4 shadow-sm">
            <p className="text-sm font-semibold text-slate-900">Senior accountant AI</p>
            <p className="text-xs text-slate-600 mt-1 max-w-3xl leading-relaxed">
              Reads the same automated checks as this tab (ledger report, exception queue, investment KPI bridge). Framed as a CPA-style triage: materiality, plausible causes, and prioritized clean-up steps. Numbers below are passed verbatim to the model — it should not invent balances.
            </p>
            <div className="mt-4">
              <AIAdvisor
                pageContext="dataReconciliation"
                contextData={dataReconciliationAiContext}
                title="Reconciliation review (accountant lens)"
                subtitle="Materiality · hypotheses · next steps · English / العربية"
                buttonLabel="Get accountant-style review"
              />
            </div>
          </section>

      {appDataCtx?.data && <DashboardKpiQualityPanel />}

          {integritySummary && (
            <section className="rounded-xl border border-slate-200 bg-white p-4 shadow-sm">
              <h3 className="text-sm font-semibold text-slate-800 mb-1">Full ledger report</h3>
              <p className="text-xs text-slate-600 mb-3">
                Balances vs transaction nets, transfer groups, and credit-card mirror checks via{' '}
                <code className="text-[11px]">buildFinancialIntegrityReport</code>.
              </p>
              <p className={`text-sm font-medium mb-2 ${integritySummary.ledgerReport.isAccurate ? 'text-emerald-700' : 'text-amber-800'}`}>
                {integritySummary.ledgerReport.isAccurate
                  ? 'No warning or critical issues from this pass.'
                  : `${integritySummary.ledgerReport.issues.length} issue(s) — review below.`}
              </p>
              {integritySummary.ledgerReport.issues.length > 0 && (
                <div className="mt-2 max-h-52 overflow-y-auto border border-slate-200 rounded-lg">
                  <table className="min-w-full text-xs">
                    <thead className="bg-slate-50 sticky top-0">
                      <tr className="text-left text-slate-600">
                        <th className="p-2">Severity</th>
                        <th className="p-2">Code</th>
                        <th className="p-2">Message</th>
                      </tr>
                    </thead>
                    <tbody>
                      {integritySummary.ledgerReport.issues.map((iss, i) => (
                        <tr key={`${iss.code}-${i}`} className="border-t border-slate-100">
                          <td className="p-2">{iss.severity}</td>
                          <td className="p-2 font-mono">{iss.code}</td>
                          <td className="p-2 text-slate-800">{iss.message}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
              <details className="mt-3 rounded-lg border border-slate-100 bg-slate-50/50 p-2">
                <summary className="cursor-pointer text-sm font-semibold text-slate-800">Account ledger summaries</summary>
                <div className="mt-2 max-h-56 overflow-auto">
                  <table className="min-w-full text-xs">
                    <thead className="bg-slate-100">
                      <tr className="text-left text-slate-600">
                        <th className="p-2">Account</th>
                        <th className="p-2">Type</th>
                        <th className="p-2">Stored</th>
                        <th className="p-2">Verified opening</th>
                        <th className="p-2">Neutral source observation</th>
                        <th className="p-2">Tx net</th>
                        <th className="p-2">Drift</th>
                        <th className="p-2">Economic tx</th><th className="p-2">Approved raw / excluded audit</th>
                      </tr>
                    </thead>
                    <tbody>
                      {integritySummary.ledgerReport.accountSummaries.map((row) => (
                        <tr key={row.accountId} className="border-t border-slate-100">
                          <td className="p-2 font-mono break-all">{row.accountId}</td>
                          <td className="p-2">{row.accountType}</td>
                          <td className="p-2 tabular-nums">{row.storedBalance.toFixed(2)}</td>
                          <td className="p-2 tabular-nums">{row.sourceOpeningBalance===undefined?'—':row.sourceOpeningBalance.toFixed(2)}</td>
                          <td className="p-2 tabular-nums">{row.sourceNeutralObservation===undefined?'—':row.sourceNeutralObservation.toFixed(2)}</td>
                          <td className="p-2 tabular-nums">{row.transactionNet.toFixed(2)}</td>
                          <td className="p-2 tabular-nums">{row.drift.toFixed(2)}</td>
                          <td className="p-2">{row.transactionCount}</td><td className="p-2 tabular-nums">{row.rawApprovedTransactionCount??row.transactionCount} / {row.excludedAuditedObservationCount??0}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </details>
              <details className="mt-2 rounded-lg border border-slate-100 bg-slate-50/50 p-2">
                <summary className="cursor-pointer text-sm font-semibold text-slate-800">Transfer groups</summary>
                <div className="mt-2 max-h-48 overflow-y-auto">
                  {integritySummary.ledgerReport.transferGroups.length === 0 ? (
                    <p className="text-xs text-slate-500">No transfer groups in ledger.</p>
                  ) : (
                    <table className="min-w-full text-xs">
                      <thead className="bg-slate-100">
                        <tr className="text-left text-slate-600">
                          <th className="p-2">Group ID</th>
                          <th className="p-2">Out #</th>
                          <th className="p-2">In #</th>
                          <th className="p-2">Out SAR</th>
                          <th className="p-2">In SAR</th>
                        </tr>
                      </thead>
                      <tbody>
                        {integritySummary.ledgerReport.transferGroups.map((g) => (
                          <tr key={g.transferGroupId} className="border-t border-slate-100">
                            <td className="p-2 font-mono break-all">{g.transferGroupId}</td>
                            <td className="p-2">{g.outCount}</td>
                            <td className="p-2">{g.inCount}</td>
                            <td className="p-2 tabular-nums">{g.outAmountSar.toFixed(2)}</td>
                            <td className="p-2 tabular-nums">{g.inAmountSar.toFixed(2)}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  )}
                </div>
              </details>
            </section>
          )}

      {integritySummary && (
        <div className="bg-white shadow rounded-lg p-4 border border-slate-200">
          <div className="flex items-start gap-3">
            <div className="py-1">
              <ExclamationTriangleIcon className="h-6 w-6 text-amber-600" />
            </div>
            <div className="flex-1">
              <h3 className="text-sm font-semibold text-slate-700 mb-1">Data integrity & reconciliation</h3>
              <p className="text-sm text-slate-600">
                {integritySummary.integrityOk ? 'Basic checks look good.' : 'Potential integrity issues detected.'}{' '}
                ({(integritySummary.queue?.length ?? 0)} exception(s))
              </p>
              {integritySummary.reconciliation.length > 0 && (
                <p className="text-xs text-slate-500 mt-1">
                  Reconciliation warnings: {integritySummary.reconciliation.length} (cash + credit + holdings + budget mapping checks).
                </p>
              )}
              {(integritySummary.creditExceptions?.length ?? 0) > 0 && (
                <p className="text-xs text-slate-500 mt-1">
                  Credit-account drift warnings: {integritySummary.creditExceptions.length}.
                </p>
              )}
              {((integritySummary.cashExceptions?.length ?? 0) > 0 ||
                (integritySummary.creditExceptions?.length ?? 0) > 0) &&
                appDataCtx?.updateSettings && (
                  <div className="mt-3 space-y-2">
                    <p className="text-xs font-semibold text-slate-600">Dismiss balance drift (Keep stored)</p>
                    {[...(integritySummary.cashExceptions ?? []), ...(integritySummary.creditExceptions ?? [])].map(
                      (row) => (
                        <div
                          key={row.accountId}
                          className="flex flex-wrap items-center justify-between gap-2 text-sm border border-slate-200 rounded-lg px-2 py-1.5 bg-white"
                        >
                          <span>
                            {row.accountLabel}: drift {row.drift.toFixed(2)} {row.bookCurrency}
                          </span>
                          <button
                            type="button"
                            className="text-xs px-2 py-1 rounded border border-slate-400 hover:bg-slate-50"
                            onClick={() => {
                              void (async () => {
                                try {
                                  await acknowledgeCashBalanceDriftDurable({
                                    userId: auth?.user?.id,
                                    accountId: row.accountId,
                                    storedBalance: row.storedBalance,
                                    transactionNet: row.transactionNet,
                                    currentUiAcks: appDataCtx.data?.settings?.uiAcks,
                                    persistUiAcks: async (partial) => {
                                      await appDataCtx.updateSettings({
                                        uiAcks: mergeUiAcks(appDataCtx.data?.settings?.uiAcks, partial),
                                      });
                                    },
                                  });
                                  toast(`Kept stored balance for ${row.accountLabel}.`, 'success');
                                } catch (err) {
                                  toast(err instanceof Error ? err.message : 'Dismiss failed.', 'error');
                                }
                              })();
                            }}
                          >
                            Keep stored balance
                          </button>
                        </div>
                      ),
                    )}
                  </div>
                )}
              {integritySummary.investmentKpiReconciliation &&
                Math.abs(integritySummary.investmentKpiReconciliation.cashLedgerDriftSar) > 50 &&
                !isInvestmentCashLedgerDriftAcked(
                  appDataCtx?.data?.settings?.uiAcks?.investmentCashLedgerDrift,
                  integritySummary.investmentKpiReconciliation.cashLedgerDriftSar,
                ) &&
                appDataCtx?.updateSettings && (
                  <div className="mt-3 flex flex-wrap items-center justify-between gap-2 text-sm border border-amber-200 rounded-lg px-2 py-1.5 bg-amber-50/60">
                    <span>
                      Investment KPI cash ledger drift (legacy reference diagnostic):{' '}
                      {integritySummary.investmentKpiReconciliation.cashLedgerDriftSar.toFixed(2)} SAR
                    </span>
                    <button
                      type="button"
                      className="text-xs px-2 py-1 rounded border border-slate-400 bg-white hover:bg-slate-50"
                      onClick={() => {
                        void (async () => {
                          try {
                            await acknowledgeInvestmentCashLedgerDriftDurable({
                              driftSar: integritySummary.investmentKpiReconciliation!.cashLedgerDriftSar,
                              currentUiAcks: appDataCtx.data?.settings?.uiAcks,
                              persistUiAcks: async (partial) => {
                                await appDataCtx.updateSettings({
                                  uiAcks: mergeUiAcks(appDataCtx.data?.settings?.uiAcks, partial),
                                });
                              },
                            });
                            toast('Investment cash ledger warning dismissed until drift changes.', 'success');
                          } catch (err) {
                            toast(err instanceof Error ? err.message : 'Dismiss failed.', 'error');
                          }
                        })();
                      }}
                    >
                      Dismiss KPI cash drift
                    </button>
                  </div>
                )}
            </div>
          </div>

          {integritySummary.queue?.length ? (
            <div className="mt-3">
              <p className="text-xs font-semibold text-slate-500 mb-2">Top issues</p>
              <ul className="space-y-2 max-h-44 overflow-y-auto pr-2">
                {integritySummary.queue.slice(0, 8).map((ex, i) => (
                  <li key={`${ex.code}-${ex.entityId ?? i}-${i}`} className="text-sm border border-slate-200 rounded-lg p-2 bg-slate-50">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className={`text-xs font-semibold px-2 py-0.5 rounded ${ex.severity === 'error' ? 'bg-rose-100 text-rose-800' : 'bg-amber-100 text-amber-800'}`}>
                        {ex.severity.toUpperCase()}
                      </span>
                      <span className="font-medium text-slate-800">{ex.message}</span>
                      {ex.code === 'HOLDINGS_CRITICAL_MISSING' && (
                        <button
                          type="button"
                          className="text-xs text-primary underline font-semibold"
                          onClick={() => {
                            if (triggerPageAction) {
                              triggerPageAction('Investments', 'focus-holdings-integrity');
                            } else {
                              const el = document.getElementById('holdings-qty-integrity');
                              el?.scrollIntoView({ behavior: 'smooth', block: 'start' });
                            }
                          }}
                        >
                          Open integrity
                        </button>
                      )}
                    </div>
                  </li>
                ))}
              </ul>
            </div>
          ) : (
            <p className="text-sm text-emerald-800 mt-3">No exceptions queued.</p>
          )}

          {(integritySummary.repairSuggestions ?? []).length > 0 && (
            <div className="mt-4 pt-4 border-t border-slate-200">
              <p className="text-xs font-semibold text-slate-500 mb-2">Repair suggestions</p>
              <ul className="space-y-1 text-sm text-slate-700">
                {(integritySummary.repairSuggestions ?? []).map((s, i) => (
                  <li key={`repair-${i}`}>
                    {s.action}
                    {s.detail ? ` — ${s.detail}` : ''}
                    {s.entityId ? ` · id ${s.entityId}` : ''}
                  </li>
                ))}
              </ul>
            </div>
          )}

          <HoldingsQtyIntegrityPanel
            onReconcileQuantity={({ holdingId }) => {
              if (triggerPageAction) {
                triggerPageAction('Investments', `open-reconcile-quantity:${holdingId}`);
              } else {
                setActivePage?.('Investments');
              }
            }}
          />

          {integritySummary.holdingsDividendReport && !integritySummary.holdingsDividendReport.isClean && (
            <div className="mt-4 pt-4 border-t border-slate-200">
              <h4 className="text-sm font-semibold text-slate-800">Holdings &amp; dividend reconciliation</h4>
              <ul className="mt-2 text-sm text-slate-700 space-y-1 list-disc pl-5">
                {integritySummary.holdingsDividendReport.rows.slice(0, 12).map((r: HoldingsReconcileRow) => (
                  <li key={r.id}>
                    <span className={r.severity === 'fail' ? 'text-rose-800 font-medium' : 'text-amber-900'}>
                      [{r.category}] {r.symbol}: {r.message}
                    </span>
                    {setActivePage && (
                      <button
                        type="button"
                        className="ml-2 text-xs text-primary underline"
                        onClick={() => setActivePage(r.drillTarget)}
                      >
                        Open {r.drillTarget}
                      </button>
                    )}
                  </li>
                ))}
              </ul>
            </div>
          )}

          {(integritySummary.holdingsValueOutliers?.length ?? 0) > 0 && (
            <div className="mt-4 pt-4 border-t border-rose-200 bg-rose-50/40 rounded-lg p-3">
              <h4 className="text-sm font-semibold text-rose-950">Holdings value outliers</h4>
              <p className="text-xs text-rose-900/90 mt-1">
                Stored <code className="text-[11px]">current_value</code> looks corrupt — fix in Supabase or re-record trades. Inflated values break net worth and ROI.
              </p>
              <ul className="mt-2 text-sm text-rose-950 space-y-1 list-disc pl-5">
                {integritySummary.holdingsValueOutliers.slice(0, 8).map((r: HoldingOutlierRow) => (
                  <li key={r.holdingId}>
                    {r.symbol} ({r.portfolioName}): {formatSarFixed2(r.currentValue)} SAR — {r.reason}
                  </li>
                ))}
              </ul>
            </div>
          )}

          {sourceWalletHeld&&<div id="investment-kpi-reconciliation" className="rounded-lg border border-amber-200 bg-amber-50 p-3"><h4>Investment economic totals held</h4><p>Combined present value, capital, investment cash drift and market ROI remain unavailable while cross-account, legal and provider histories are unresolved. Verified provider account economics are shown separately.</p><SourceNativeRecoveryPanel reports={sourceWalletRecovery.reports}/></div>}
          {!sourceWalletHeld&&integritySummary.investmentKpiReconciliation && (
            <div id="investment-kpi-reconciliation" className="mt-4 pt-4 border-t border-slate-200 scroll-mt-20">
              <h4 className="text-sm font-semibold text-slate-800">Investment KPI reconciliation</h4>
              <p className="text-xs text-slate-600 mt-1 leading-relaxed">
                <strong>Section A</strong> uses <code className="text-[11px]">computePersonalInvestmentKpiBreakdown</code> (same SAR basis as portfolio/account balances).{' '}
                <strong>Section B</strong> uses <code className="text-[11px]">computeHeadlinePersonalInvestmentRoiDecimal</code>: live equity quotes from Market Data, commodities/Sukuk marks, and <strong>hybrid platform net invested</strong> — deposits − withdrawals on funded portfolios; cost basis + cash floor on portfolios without deposit history (<code className="text-[11px]">capitalSource: mixed</code> when both exist). Identical to the Investments headline cards.
              </p>

              <p className="text-[11px] font-semibold text-slate-500 uppercase tracking-wide mt-3 mb-1">A — Stocks &amp; broker cash only (canonical)</p>
              <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-2 text-sm">
                <div className="rounded-lg border border-slate-200 bg-slate-50 p-3">
                  <p className="text-xs font-semibold text-slate-500 uppercase tracking-wide">Total value (SAR)</p>
                  <p className="font-semibold tabular-nums text-slate-900">{integritySummary.investmentKpiReconciliation.totalValueSar.toFixed(2)}</p>
                  <p className="text-xs text-slate-600 mt-1">
                    Holdings {integritySummary.investmentKpiReconciliation.holdingsValueSar.toFixed(2)} + broker cash {integritySummary.investmentKpiReconciliation.brokerageCashSar.toFixed(2)}{' '}
                    <span className="text-slate-500">(cash floored per currency before SAR sum)</span>
                  </p>
        </div>
                <div className="rounded-lg border border-slate-200 bg-slate-50 p-3">
                  <p className="text-xs font-semibold text-slate-500 uppercase tracking-wide">Net capital (SAR)</p>
                  <p className="font-semibold tabular-nums text-slate-900">{integritySummary.investmentKpiReconciliation.netCapitalSar.toFixed(2)}</p>
                  <p className="text-xs text-slate-600 mt-1">
                    max(0, gross invested − withdrawals). Gross ={' '}
                    <span className="font-medium">
                      {integritySummary.investmentKpiReconciliation.capitalSource === 'deposits' && 'sum(deposits)'}
                      {integritySummary.investmentKpiReconciliation.capitalSource === 'ledger_inferred' && 'ledger-inferred (see detail)'}
                      {integritySummary.investmentKpiReconciliation.capitalSource === 'cost_basis_fallback' && 'cost-basis fallback (see detail)'}
                      {integritySummary.investmentKpiReconciliation.capitalSource === 'mixed' && 'hybrid (funded sleeves + incomplete-books floors)'}
                    </span>
                  </p>
                </div>
                <div className={`rounded-lg border p-3 ${
                  integritySummary.investmentKpiReconciliation.totalGainLossSar >= 0
                    ? 'border-emerald-200 bg-emerald-50/60'
                    : 'border-rose-200 bg-rose-50/60'
                }`}>
                  <p className="text-xs font-semibold text-slate-500 uppercase tracking-wide">Net gain/loss (SAR)</p>
                  <p className={`font-semibold tabular-nums ${
                    integritySummary.investmentKpiReconciliation.totalGainLossSar >= 0 ? 'text-emerald-800' : 'text-rose-800'
                  }`}>
                    {integritySummary.investmentKpiReconciliation.roiQuality !== 'recorded' ? 'N/A' :  integritySummary.investmentKpiReconciliation.totalGainLossSar.toFixed(2)}
                  </p>
                  <p className="text-xs text-slate-600 mt-1">total value − net capital (unrealized on this slice)</p>
                </div>
                <div className="rounded-lg border border-indigo-100 bg-indigo-50/50 p-3">
                  <p className="text-xs font-semibold text-slate-500 uppercase tracking-wide">ROI (stocks slice)</p>
                  <p className="font-semibold tabular-nums text-indigo-900">
                    {formatRoiDecimalAsPct(integritySummary.investmentKpiReconciliation.roi, integritySummary.investmentKpiReconciliation.roiQuality)}
                  </p>
                  <p className="text-xs text-slate-600 mt-1">gain/loss ÷ net capital</p>
                </div>
              </div>

              <details className="mt-3 rounded-lg border border-slate-200 bg-white p-3">
                <summary className="cursor-pointer text-sm font-semibold text-slate-800 select-none">
                  Net capital — step-by-step (same order as code)
                </summary>
                <div className="mt-2 space-y-2 text-xs text-slate-700">
                  <p className="font-semibold text-slate-800">Deposit path</p>
                  <ul className="list-none space-y-0.5 tabular-nums pl-0">
                    <li>Deposits (sum of deposit transactions, SAR): {integritySummary.investmentKpiReconciliation.depositsSar.toFixed(2)}</li>
                    <li>Withdrawals (sum, SAR): {integritySummary.investmentKpiReconciliation.withdrawalsSar.toFixed(2)}</li>
                  </ul>
                  <p className="tabular-nums text-slate-800 pt-1">
                    → If gross invested = deposits: net capital = deposits − withdrawals ={' '}
                    {integritySummary.investmentKpiReconciliation.netCapitalIfDepositPathSar.toFixed(2)}
                  </p>
                  <p className="font-semibold text-slate-800 pt-1">Ledger-inferred gross (when deposits = 0 this path can win)</p>
                  <p className="text-[11px] text-slate-600 leading-relaxed">
                    inferredGross = max(0, buys − sells − dividends + floored broker cash + withdrawals) ={' '}
                    {integritySummary.investmentKpiReconciliation.inferredInvestedFromLedgerSar.toFixed(2)}
                  </p>
                  <p className="tabular-nums text-slate-800 pt-1">
                    → If gross invested = inferredGross: net capital = max(0, inferredGross − withdrawals) = max(0,{' '}
                    {integritySummary.investmentKpiReconciliation.inferredInvestedFromLedgerSar.toFixed(2)} −{' '}
                    {integritySummary.investmentKpiReconciliation.withdrawalsSar.toFixed(2)}) ={' '}
                    {integritySummary.investmentKpiReconciliation.netCapitalIfInferredPathSar.toFixed(2)}
                    <span className="text-slate-500 font-normal"> (hypothetical unless capital source is ledger_inferred)</span>
                  </p>
                  <p className="font-semibold text-slate-800 pt-1">Cost-basis fallback gross (when deposits = 0 and inferred path loses ratio checks)</p>
                  <ul className="list-none space-y-0.5 tabular-nums">
                    <li>Holdings avg-cost basis (SAR): {integritySummary.investmentKpiReconciliation.holdingsCostBasisSar.toFixed(2)}</li>
                    <li>+ broker cash (SAR, floored): {integritySummary.investmentKpiReconciliation.brokerageCashSar.toFixed(2)}</li>
                    <li>+ withdrawals (SAR): {integritySummary.investmentKpiReconciliation.withdrawalsSar.toFixed(2)}</li>
                    <li className="font-semibold">→ fallback gross (max with 0): {integritySummary.investmentKpiReconciliation.fallbackInvestedSar.toFixed(2)}</li>
                  </ul>
                  <p className="tabular-nums text-slate-800 pt-1">
                    → If gross invested = fallback gross: net capital = max(0, fallback gross − withdrawals) ={' '}
                    {integritySummary.investmentKpiReconciliation.netCapitalIfFallbackPathSar.toFixed(2)}
                  </p>
                  <p className="pt-2 border-t border-slate-100 font-semibold text-slate-900">
                    Net capital used in Section A = max(0, chosen gross invested − withdrawals) = {integritySummary.investmentKpiReconciliation.netCapitalSar.toFixed(2)}{' '}
                    <span className="font-normal text-slate-600">
                      (capital source: {integritySummary.investmentKpiReconciliation.capitalSource})
                    </span>
                  </p>
                  {integritySummary.investmentKpiReconciliation.depositsSar > 0 &&
                    integritySummary.investmentKpiReconciliation.capitalSource === 'deposits' && (
                      <p className="text-[11px] text-slate-600 pt-1 leading-relaxed">
                        Deposits are recorded, so gross invested follows the deposit path. Inferred-only net capital would be{' '}
                        {integritySummary.investmentKpiReconciliation.netCapitalIfInferredPathSar.toFixed(2)} SAR — shown for comparison only.
                      </p>
                    )}
                </div>
              </details>

              <p className="text-[11px] font-semibold text-slate-500 uppercase tracking-wide mt-4 mb-1">B — Investments page headline (includes commodities &amp; Sukuk)</p>
              <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-2 text-sm">
                <div className="rounded-lg border border-slate-200 bg-amber-50/40 p-3">
                  <p className="text-xs font-semibold text-slate-500 uppercase tracking-wide">Headline total value</p>
                  <p className="font-semibold tabular-nums text-slate-900">
                    {integritySummary.investmentKpiReconciliation.investmentsHeadline.totalValueSar.toFixed(2)} SAR
                  </p>
                  <p className="text-xs text-slate-600 mt-1 tabular-nums leading-relaxed">
                    Platforms {integritySummary.investmentKpiReconciliation.investmentsHeadline.platformsRollupSar.toFixed(2)} + commodities{' '}
                    {integritySummary.investmentKpiReconciliation.investmentsHeadline.commoditiesValueSar.toFixed(2)} + Sukuk{' '}
                    {integritySummary.investmentKpiReconciliation.investmentsHeadline.sukukValueSar.toFixed(2)}
                  </p>
                </div>
                <div className="rounded-lg border border-slate-200 bg-amber-50/40 p-3">
                  <p className="text-xs font-semibold text-slate-500 uppercase tracking-wide">Headline net capital</p>
                  <p className="font-semibold tabular-nums text-slate-900">
                    {integritySummary.investmentKpiReconciliation.investmentsHeadline.combinedNetCapitalSar.toFixed(2)} SAR
                  </p>
                  <p className="text-xs text-slate-600 mt-1 tabular-nums leading-relaxed">
                    Platform net invested {integritySummary.investmentKpiReconciliation.investmentsHeadline.platformNetAfterFloorSar.toFixed(2)} + commodity cost{' '}
                    {integritySummary.investmentKpiReconciliation.investmentsHeadline.commodityCostSar.toFixed(2)} + Sukuk cost{' '}
                    {integritySummary.investmentKpiReconciliation.investmentsHeadline.sukukCostSar.toFixed(2)}. Capital source:{' '}
                    <span className="font-medium">{integritySummary.investmentKpiReconciliation.capitalSource}</span>
                    {' — '}
                    {integritySummary.investmentKpiReconciliation.capitalSource === 'mixed'
                      ? 'funded sleeves use deposits − withdrawals; incomplete sleeves floor at cost + cash.'
                      : integritySummary.investmentKpiReconciliation.capitalSource === 'deposits'
                        ? `deposits − withdrawals (${integritySummary.investmentKpiReconciliation.investmentsHeadline.stocksNetCapitalBeforeFloorSar.toFixed(2)}).`
                        : `cost/ledger path; economic floor ${integritySummary.investmentKpiReconciliation.investmentsHeadline.economicFloorApplied ? 'applied' : 'not used'} (cost+cash ${integritySummary.investmentKpiReconciliation.investmentsHeadline.holdingsCostBasisPlusBrokerCashSar.toFixed(2)}).`}
                  </p>
                </div>
                <div className={`rounded-lg border p-3 ${
                  integritySummary.investmentKpiReconciliation.investmentsHeadline.combinedGainLossSar >= 0
                    ? 'border-emerald-200 bg-emerald-50/60'
                    : 'border-rose-200 bg-rose-50/60'
                }`}>
                  <p className="text-xs font-semibold text-slate-500 uppercase tracking-wide">Headline net gain/loss</p>
                  <p className={`font-semibold tabular-nums ${
                    integritySummary.investmentKpiReconciliation.investmentsHeadline.combinedGainLossSar >= 0 ? 'text-emerald-800' : 'text-rose-800'
                  }`}>
                    {integritySummary.investmentKpiReconciliation.investmentsHeadline.roiQuality !== 'recorded' ? 'N/A' :  integritySummary.investmentKpiReconciliation.investmentsHeadline.combinedGainLossSar.toFixed(2)}
                  </p>
                  <p className="text-xs text-slate-600 mt-1">headline value − headline net capital</p>
                </div>
              </div>
              <p className="text-[11px] text-slate-600 mt-2 tabular-nums leading-relaxed">
                Headline ROI (same as Investments / Dashboard):{' '}
                {formatRoiDecimalAsPct(integritySummary.investmentKpiReconciliation.investmentsHeadline.headlineRoiDecimal, integritySummary.investmentKpiReconciliation.investmentsHeadline.roiQuality)} = net gain/loss ÷ headline net capital.
              </p>

              <p className="mt-2 text-xs text-slate-600">Historical cash is not verified by reference conversion or a matching legacy diagnostic. <a href="#verified-historical-settlement" className="underline">Read verified historical broker cash movements</a> for native source evidence, coverage and missing movements.</p>
              <details className="mt-3 rounded-lg border border-slate-200 bg-white p-3">
                <summary className="cursor-pointer text-sm font-semibold text-slate-800 select-none">
                  Legacy book flow breakdown &amp; reference cash drift (not verified settlement)
                </summary>
                <div className="mt-2 grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-2 text-xs">
                  <div className="rounded-lg border border-slate-200 bg-slate-50 p-2">
                    <p className="font-semibold text-slate-700">Legacy reference ledger totals (SAR)</p>
                    <p className="tabular-nums text-slate-700 mt-1">Buys: {integritySummary.investmentKpiReconciliation.buysSar.toFixed(2)}</p>
                    <p className="tabular-nums text-slate-700">Sells: {integritySummary.investmentKpiReconciliation.sellsSar.toFixed(2)}</p>
                    <p className="tabular-nums text-slate-700">Dividends: {integritySummary.investmentKpiReconciliation.dividendsSar.toFixed(2)}</p>
                    <p className="tabular-nums text-slate-700">Fees: {integritySummary.investmentKpiReconciliation.feesSar.toFixed(2)}</p>
                    <p className="tabular-nums text-slate-700">VAT: {integritySummary.investmentKpiReconciliation.vatSar.toFixed(2)}</p>
                  </div>
                  <div className="rounded-lg border border-slate-200 bg-slate-50 p-2">
                    <p className="font-semibold text-slate-700">Legacy reference cash indicator (spot FX)</p>
                    <p className="tabular-nums text-slate-900 mt-1">{integritySummary.investmentKpiReconciliation.expectedCashFromLedgerSpotSar.toFixed(2)} SAR</p>
                    <p className="text-[11px] text-slate-600 mt-1 leading-relaxed">
                      Reference conversion of book flows; not source settlement or a current balance. Dated-FX book indicator:{' '}
                      {integritySummary.investmentKpiReconciliation.expectedCashFromLedgerDatedSar.toFixed(2)} SAR
                    </p>
                  </div>
                  <div className={`rounded-lg border p-2 ${
                    Math.abs(integritySummary.investmentKpiReconciliation.cashLedgerDriftSar) <= 50 ||
                    isInvestmentCashLedgerDriftAcked(
                      appDataCtx?.data?.settings?.uiAcks?.investmentCashLedgerDrift,
                      integritySummary.investmentKpiReconciliation.cashLedgerDriftSar,
                    )
                      ? 'border-emerald-200 bg-emerald-50/60'
                      : 'border-amber-200 bg-amber-50/60'
                  }`}>
                    <p className="font-semibold text-slate-700">Reference difference (signed broker − legacy indicator)</p>
                    <p
                      className={`tabular-nums mt-1 font-semibold ${
                        Math.abs(integritySummary.investmentKpiReconciliation.cashLedgerDriftSar) <= 50 ||
                        isInvestmentCashLedgerDriftAcked(
                          appDataCtx?.data?.settings?.uiAcks?.investmentCashLedgerDrift,
                          integritySummary.investmentKpiReconciliation.cashLedgerDriftSar,
                        )
                          ? 'text-emerald-800'
                          : 'text-amber-900'
                      }`}
                    >
                      {integritySummary.investmentKpiReconciliation.cashLedgerDriftSar.toFixed(2)} SAR
                    </p>
                    <p className="tabular-nums text-slate-700 mt-1">
                      Broker signed SAR: {integritySummary.investmentKpiReconciliation.brokerageCashRawSar.toFixed(2)}
                    </p>
                    <p className="text-[11px] text-slate-600 mt-1 leading-relaxed">
                      {Math.abs(integritySummary.investmentKpiReconciliation.cashLedgerDriftSar) <= 50
                        ? 'Within legacy review threshold; this does not certify historical cash.'
                        : isInvestmentCashLedgerDriftAcked(
                              appDataCtx?.data?.settings?.uiAcks?.investmentCashLedgerDrift,
                              integritySummary.investmentKpiReconciliation.cashLedgerDriftSar,
                            )
                          ? 'Dismissed for this drift fingerprint — will resurface if drift changes.'
                          : 'Investigate verified cash events, dates, source settlement and currency tags. Do not adjust current cash from this reference difference alone.'}
                    </p>
                  </div>
                </div>

                {(integritySummary.investmentKpiReconciliation.notes?.length ?? 0) > 0 && (
                  <ul className="mt-3 text-xs text-slate-700 space-y-1 list-disc pl-5">
                    {integritySummary.investmentKpiReconciliation.notes.map((n: string, i: number) => (
                      <li key={`inv-note-${i}`}>{n}</li>
                    ))}
                  </ul>
                )}
              </details>
            </div>
          )}
        </div>
      )}

          <section className="rounded-xl border border-slate-200 bg-white p-4 shadow-sm">
            <h3 className="text-sm font-semibold text-slate-800 mb-1">Statement imports</h3>
            <p className="text-sm text-slate-600">
              Reconcile uploaded statements against your ledger on Statement History. That page keeps the operational Reconcile workflow; this tab focuses on diagnostics.
            </p>
            {setActivePage && (
              <button
                type="button"
                onClick={() => setActivePage('Statement History')}
                className="mt-3 px-4 py-2 rounded-xl bg-slate-900 text-white text-sm font-semibold hover:bg-slate-800"
              >
                Open Statement History
              </button>
            )}
          </section>
        </div>
      )}

      {activeTab === 'apis' && (
      <>
      <OverallStatusCard status={overallStatus} />

      <div className="grid grid-cols-1 md:grid-cols-4 gap-3">
        <Metric title="Health score" value={healthScore===null?'N/A — checking':`${healthScore}/100`} tone={healthScore===null?'warn':healthScore>=85?'good':healthScore>=60?'warn':'bad'} />
        <Metric title="Degraded services" value={smartInsights.checking||!smartInsights.observed?'N/A':String(smartInsights.degraded)} tone={smartInsights.checking||!smartInsights.observed||smartInsights.degraded>0?'warn':'good'} />
        <Metric title="Outages" value={smartInsights.checking||!smartInsights.observed?'N/A':String(smartInsights.outages)} tone={smartInsights.outages>0?'bad':smartInsights.checking||!smartInsights.observed?'warn':'good'} />
        <Metric title="Avg latency" value={smartInsights.avgLatency===null?'N/A':`${smartInsights.avgLatency} ms`} tone={smartInsights.avgLatency===null||smartInsights.avgLatency>1800?'warn':'good'} />
      </div>

      <div className="bg-white p-4 rounded-lg shadow border border-gray-200">
        <h3 className="text-sm font-semibold text-slate-700 mb-2">Smart Recommendations</h3>
        <ul className="list-disc pl-5 text-sm text-slate-700 space-y-1">
          {smartInsights.recommendations.map((item, idx) => <li key={`rec-${idx}`}>{item}</li>)}
        </ul>
        {lastCheckedAt && <p className="text-xs text-slate-500 mt-2">Last checked: {new Date(lastCheckedAt).toLocaleString()}</p>}
      </div>

      {(marketStatus || marketHolidays.length > 0) && (
        <div className="bg-white p-4 rounded-lg shadow border border-gray-200">
          <h3 className="text-lg font-semibold text-dark mb-2">Finnhub: Market status & holidays</h3>
          {marketStatus && (
            <p className="text-sm text-gray-700">
              US: <span className={marketStatus.isOpen ? 'text-green-600 font-medium' : 'text-amber-600 font-medium'}>{marketStatus.isOpen ? 'Open' : 'Closed'}</span>
              {marketStatus.session && marketStatus.session !== 'unknown' && ` · ${marketStatus.session}`}
              {marketStatus.tztime && ` · ${marketStatus.tztime}`}
            </p>
          )}
          {marketHolidays.length > 0 && (
            <p className="text-sm text-gray-600 mt-1">Upcoming holidays: {marketHolidays.map((h) => `${h.name} (${h.date})`).join(', ')}</p>
          )}
        </div>
      )}

      {healthScore!==null&&smartInsights.avgLatency!==null&&<AIAdvisor
        pageContext="systemHealth"
        contextData={healthAiContext}
        title="AI system brief"
        subtitle="Operational summary · English / العربية"
        buttonLabel="Summarize system health"
      />}

      <div className="bg-blue-50 border-l-4 border-blue-400 text-blue-800 p-4 rounded-r-lg shadow-sm">
        <div className="flex">
          <div className="py-1"><LightBulbIcon className="h-6 w-6 text-blue-500 mr-3" /></div>
          <div>
            <p className="font-bold">AI Service Troubleshooting</p>
            <p className="text-sm mt-1">
              The health check calls the same proxy as the app with a lightweight <code className="text-xs bg-blue-100 px-1 rounded">health</code> ping (no full model generation). An &quot;Outage&quot; usually means the function is not deployed or no provider key is configured. Market rows use <code className="text-xs bg-blue-100 px-1 rounded">VITE_FINNHUB_API_KEY</code>.
            </p>
            <a href="https://docs.netlify.com/functions/overview/" target="_blank" rel="noopener noreferrer" className="text-sm font-semibold text-blue-600 hover:underline mt-2 inline-block">
              Learn about Netlify Functions &rarr;
            </a>
          </div>
        </div>
      </div>

      <div className="bg-white shadow rounded-lg overflow-hidden">
        <ul className="divide-y divide-gray-200">
          {services.map((service) => {
            const { icon, text } = getStatusInfo(service.status);
            return (
              <li key={service.name} className="p-4 flex flex-col sm:flex-row justify-between sm:items-center">
                <div className="flex-1">
                  <p className="font-medium text-dark">{service.name}</p>
                  <div className="flex items-center space-x-2 mt-1">
                    {icon}
                    <span className={`text-sm font-semibold ${text}`}>{service.status}</span>
                  </div>
                  {service.error && (
                    <div className="mt-2 text-xs text-red-700 bg-red-50 p-2 rounded-md border border-red-200">
                      <strong>Error:</strong> {service.error}
                    </div>
                  )}
                </div>
                <div className="text-left sm:text-right mt-2 sm:mt-0">
                  <p className="font-semibold text-dark">{service.responseTime ? `${service.responseTime} ms` : service.status === 'Checking...' ? '...' : '--'}</p>
                  <p className="text-xs text-gray-500">Response Time</p>
                </div>
              </li>
            );
          })}
        </ul>
      </div>

      <div className="bg-white shadow rounded-lg p-4 border border-slate-200">
        <h3 className="text-sm font-semibold text-slate-700 mb-2">Recent incident timeline</h3>
        {incidents.length === 0 ? (
          <p className="text-sm text-slate-500">No degraded/outage incidents recorded yet.</p>
        ) : (
          <ul className="space-y-2 max-h-48 overflow-y-auto">
            {incidents.slice(0, 8).map((inc, idx) => (
              <li key={`${inc.at}-${inc.service}-${idx}`} className="text-sm border rounded p-2 bg-slate-50">
                <span className="font-medium text-slate-800">{inc.service}</span>
                <span className={`ml-2 text-xs px-2 py-0.5 rounded ${inc.status === 'Outage' ? 'bg-red-100 text-red-700' : 'bg-amber-100 text-amber-700'}`}>{inc.status}</span>
                <p className="text-xs text-slate-500 mt-1">{new Date(inc.at).toLocaleString()}</p>
                {inc.message && <p className="text-xs text-slate-600 mt-1">{inc.message}</p>}
              </li>
            ))}
          </ul>
        )}
      </div>
      </>
      )}

      {activeTab === 'developer' && import.meta.env.DEV && (
        <div className="rounded-xl border border-dashed border-slate-300 bg-slate-50 p-4 text-sm text-slate-700">
          <p className="font-semibold text-slate-900">Developer</p>
          <p className="mt-1 leading-relaxed">
            Live bucket-sum vs net worth checks log in the browser console from the net worth composition chart (dev). Use the <strong>Data reconciliation</strong> tab for the full{' '}
            <code className="text-xs">buildFinancialIntegrityReport</code> output.
          </p>
        </div>
      )}
    </div>
  );
};

function Metric({ title, value, tone }: { title: string; value: string; tone: 'good' | 'warn' | 'bad' }) {
  const toneClasses = tone === 'good' ? 'border-emerald-200 bg-emerald-50 text-emerald-800' : tone === 'warn' ? 'border-amber-200 bg-amber-50 text-amber-800' : 'border-rose-200 bg-rose-50 text-rose-800';
  return (
    <div className={`rounded-lg border p-3 ${toneClasses}`}>
      <p className="text-xs opacity-80">{title}</p>
      <p className="text-xl font-semibold">{value}</p>
    </div>
  );
}

export default SystemHealth;
