import {reviewedMarketCashAmount} from './reviewedMarketSettlement';
import {sourceReversalSar,signedNativeDistributionAmount} from '../utils/investmentTransactionCash';
import {isDividendMovement,isDividendReversal} from '../utils/investmentTransactionType';
/**
 * Pure metrics for Investments → platform card (capital flows, value, P&L).
 * Keeps UI and tests aligned with a single implementation.
 */

import type { Account, FinancialData, Holding, InvestmentPortfolio, InvestmentTransaction, TradeCurrency } from '../types';
import {
  resolveQuoteChangePerShare,
  toSAR,
  tradableCashBucketToSAR,
} from '../utils/currencyMath';
import { effectiveHoldingValueInBookCurrency, holdingUsesLiveQuote, holdingValueEvidenceInBookCurrency, type HoldingValueEvidence } from '../utils/holdingValuation';
import { lookupLiveQuoteForSymbol } from '../services/finnhubService';
import { computeHoldingDailyPnLInBookCurrency, buildSameDayTradeIndex, computeCommodityDailyPnLSar, type DailyPnLPrefs } from './holdingDailyPnL';
import { appCalendarTodayYmd } from './reconciliation/constants';
import type { CorporateActionEvent } from '../types';
import {
  inferInvestmentTransactionCurrency,
  portfolioBelongsToAccount,
  resolveInvestmentTransactionAccountId,
  resolveCanonicalAccountId,
} from '../utils/investmentLedgerCurrency';
import { isInvestmentTransactionType } from '../utils/investmentTransactionType';
import { getInvestmentTransactionCashAmount } from '../utils/investmentTransactionCash';
import { investmentTransactionCashAmountSarDated } from '../utils/investmentTransactionSar';
import { isCapitalInvestmentDeposit, isCapitalInvestmentWithdrawal } from './reconciliation/cashDelta';
import {
  earliestCapitalDepositYmd,
  formatInvestmentAgeLabel,
  investmentAgeDaysFromYmd,
} from './investmentCapitalAge';
import {
  describeInvestmentNetInvested,
  resolveScopedInvestmentCapitalSar,
  type InvestmentCapitalSource,
} from './investmentCapitalResolve';
import {
  getPersonalAccounts,
  getPersonalCommodityHoldings,
  getPersonalInvestments,
} from '../utils/wealthScope';
import { resolveInvestmentPortfolioCurrency } from '../utils/investmentPortfolioCurrency';

export type SimulatedPriceRow = { price: number; change?: number; changePercent?: number };
export type SimulatedPriceMap = Record<string, SimulatedPriceRow>;

/** @deprecated Import from `utils/currencyMath` — re-exported for existing call sites. */
export { resolveQuoteChangePerShare };

export interface PlatformCardMetrics {
  totalValue: number;
  totalValueInSAR: number;
  /** Holdings / positions only — excludes broker cash (tradable cash bucket). Same FX basis as total value. */
  holdingsValue: number;
  holdingsValueInSAR: number;
  totalGainLoss: number;
  dailyPnL: number;
  totalInvested: number;
  totalWithdrawn: number;
  roi: number;
  /** Null when denominator is nonpositive; legacy numeric ROI remains zero for compatibility. */
  roiPct?: number | null;
  roiQuality?: 'recorded' | 'estimated' | 'incomplete';
  /** Why ROI is not statement-verified; per-position marks preserve provenance, not invented freshness. */
  roiQualityReason?: string;
  valuationEvidence?: HoldingValueEvidence[];
  totalAvailable: number;
  /** Same P&L as `totalGainLoss` but always in SAR (for consistent headers across USD/SAR platforms). */
  totalGainLossSAR: number;
  dailyPnLSAR: number;
  totalInvestedSAR: number;
  totalWithdrawnSAR: number;
  netCapitalSAR: number;
  /** Sum of qty×avg cost (SAR) for lots with both set — diagnostic only; ROI uses net invested. */
  holdingsCostBasisSAR?: number;
  /** When set on output, unrealized P/L and ROI use holdings vs cost (legacy). Default is net invested. */
  unrealizedPnLBasis?: 'net_capital' | 'holdings_cost';
  /** Earliest economic deposit (YYYY-MM-DD) in the scoped ledger. */
  firstCapitalDepositYmd?: string | null;
  investmentAgeDays?: number | null;
  /** Deposits exist, leftover net invested ≤ 1 SAR, present value remains. */
  principalFullyRecovered?: boolean;
  /** Raw deposit amounts in SAR (before incomplete-books inference). */
  depositsRecordedSAR?: number;
  /** How net invested was resolved for this scope (deposits / inferred / cost floor / mixed siblings). */
  capitalSource?: InvestmentCapitalSource;
}

export interface PlatformMetricValidationResult {
  ok: boolean;
  issues: string[];
}

export interface ComputePlatformCardMetricsArgs {
  /** Explicit platform account when there may be no ordinary portfolio/ledger rows. */
  scopeAccountId?: string;
  portfolios: InvestmentPortfolio[];
  transactions: InvestmentTransaction[];
  accounts: Account[];
  allInvestments: InvestmentPortfolio[];
  sarPerUsd: number;
  availableCashByCurrency: { SAR: number; USD: number };
  simulatedPrices: SimulatedPriceMap;
  /** Single portfolio currency, or undefined when mixed / unknown (same fallbacks as PlatformCard). */
  platformCurrency: TradeCurrency | undefined;
  /**
   * `net_capital` (default): present value − hybrid net invested (deposits − withdrawals on funded
   * sleeves; cost + cash floor on incomplete books).
   * `holdings_cost`: leftover diagnostic vs qty×avg cost (not the investor ROI question).
   */
  unrealizedPnLBasis?: 'net_capital' | 'holdings_cost';
  /** Session clock for daily P/L (defaults to now). */
  asOf?: Date;
  /** Live quote map for daily P/L — defaults to `simulatedPrices`. Use session/live ticks so `change` is fresh. */
  dailyPnLPrices?: SimulatedPriceMap;
  /**
   * When set, deposits/withdrawals convert USD→SAR with transaction-dated FX (same as headline ROI).
   * Spot `sarPerUsd` remains for holdings marks and display conversion.
   */
  datedFxData?: FinancialData | null;
  /** Today P/L prefs (realized-on-sells / session gate). Defaults preserve open-MTM broker style. */
  dailyPnLPrefs?: DailyPnLPrefs | null;
  /** Same-day stock-dividend / DRIP CA slices for Today P/L. */
  corporateActionEvents?: CorporateActionEvent[] | null;
}

/**
 * Mirrors `PlatformCard` useMemo (Investments.tsx): deposits/withdrawals → invested & withdrawn;
 * holdings (sim or stored) + tradable cash → value; P&L = value − (invested − withdrawn).
 *
 * When multiple sibling portfolios are passed, capital is resolved **per portfolio** (funded sleeves use
 * deposits − withdrawals; incomplete sleeves floor at cost + cash share) then summed — so one portfolio
 * with deposit history (e.g. Awaed) does not leave sibling market value with $0 net invested.
 */
export function computePlatformCardMetrics(args: ComputePlatformCardMetricsArgs): PlatformCardMetrics {
  const portfolios = args.portfolios ?? [];
  const transactions = args.transactions ?? [];
  const normalizedArgs = {...args, portfolios, transactions};
  const m = portfolios.length > 1 && (args.unrealizedPnLBasis ?? 'net_capital') === 'net_capital'
    ? computePlatformCardMetricsFromPortfolioBundle(normalizedArgs)
    : computePlatformCardMetricsForSingleScope(normalizedArgs);
  const ids = new Set([args.scopeAccountId, ...transactions.map(t => t.accountId), ...portfolios.map(p => p.accountId)]);
  if (transactions.some(t => /^SUKUK:[^:]+:(PRINCIPAL|COUPON)$/i.test(t.symbol)) ||
      args.datedFxData?.sukukPositions?.some(p => ids.has(p.investmentAccountId))) {
    m.roiQuality = 'incomplete';
    m.roiPct = null;
    m.roiQualityReason = 'Direct Sukuk purchase and principal repayment cashflows are incomplete.';
  } else {
    const evidence = portfolios.flatMap(p => (p.holdings ?? []).filter(h => Number(h.quantity) > 0).map(h => holdingValueEvidenceInBookCurrency(h, resolveInvestmentPortfolioCurrency(p), args.simulatedPrices ?? {}, args.sarPerUsd)));
    m.valuationEvidence = evidence;
    if (evidence.some(e => e.provenance === 'cost_fallback' || e.provenance === 'missing' || ((e.provenance === 'stored_unit' || e.provenance === 'stored_value') && !e.observedAt) || !Number.isFinite(e.value) || e.value <= 0)) {
      m.roiQuality = 'incomplete';
      m.roiPct = null;
      m.roiQualityReason = 'At least one holding lacks a usable quote or dated stored market/NAV mark; cost fallback is not investment performance.';
    } else if (m.roiQuality !== 'incomplete') {
      // The model has no authoritative statement-completeness or common-cutoff evidence.
      m.roiQuality = 'estimated';
      m.roiQualityReason = 'Ledger-based estimate: funding history and valuation cutoff are not independently statement-verified.' + (evidence.some(e => e.observedAt) ? ' Includes last recorded marks (not live): ' + [...new Set(evidence.map(e => e.observedAt).filter(Boolean))].sort().join(', ') + '.' : '');
    }
  }
  return m;
}

/** Aggregate platform KPIs from per-portfolio nets (hybrid incomplete-books floors). */
function computePlatformCardMetricsFromPortfolioBundle(
  args: ComputePlatformCardMetricsArgs,
): PlatformCardMetrics {
  const {
    portfolios,
    transactions,
    accounts: accList,
    allInvestments: invList,
    sarPerUsd: rate,
    availableCashByCurrency,
    simulatedPrices,
    platformCurrency,
    unrealizedPnLBasis = 'net_capital',
    dailyPnLPrices,
    datedFxData = null,
  } = args;

  const bundle = computePortfolioMetricsBundle({
    siblingPortfolios: portfolios,
    transactions,
    accounts: accList,
    allInvestments: invList,
    sarPerUsd: rate,
    simulatedPrices,
    dailyPnLPrices,
    accountAvailableCashByCurrency: availableCashByCurrency,
    datedFxData,
    dailyPnLPrefs: args.dailyPnLPrefs,
    corporateActionEvents: args.corporateActionEvents,
  });

  let totalValueInSAR = 0;
  let holdingsValueInSAR = 0;
  let totalGainLossSAR = 0;
  let dailyPnLSAR = 0;
  let totalInvestedSAR = 0;
  let totalWithdrawnSAR = 0;
  let netCapitalSAR = 0;
  let holdingsCostBasisSAR = 0;
  let depositsRecordedSAR = 0;
  let firstCapitalDepositYmd: string | null = null;
  let principalFullyRecoveredAll = true;
  let anyPrincipalRecovered = false;
  let fundedSleeves = 0;
  let incompleteSleeves = 0;
  let incompleteReturn = false;

  for (const p of portfolios) {
    const m = bundle.metricsByPortfolioId.get(p.id);
    if (!m) continue;
    totalValueInSAR += m.totalValueInSAR;
    holdingsValueInSAR += m.holdingsValueInSAR;
    totalGainLossSAR += m.totalGainLossSAR;
    dailyPnLSAR += m.dailyPnLSAR;
    totalInvestedSAR += m.totalInvestedSAR;
    totalWithdrawnSAR += m.totalWithdrawnSAR;
    netCapitalSAR += m.netCapitalSAR;
    if (m.roiQuality === 'incomplete') incompleteReturn = true;
    holdingsCostBasisSAR += m.holdingsCostBasisSAR ?? 0;
    depositsRecordedSAR += m.depositsRecordedSAR ?? 0;
    const ymd = m.firstCapitalDepositYmd ?? null;
    if (ymd && (!firstCapitalDepositYmd || ymd < firstCapitalDepositYmd)) firstCapitalDepositYmd = ymd;
    if (m.principalFullyRecovered) anyPrincipalRecovered = true;
    else principalFullyRecoveredAll = false;
    if ((m.depositsRecordedSAR ?? 0) > 0) fundedSleeves += 1;
    else if ((m.holdingsCostBasisSAR ?? 0) > 0 || m.netCapitalSAR > 0) {
      incompleteSleeves += 1;
    }
  }

  // Per-portfolio totals already partition idle cash by weight — sum is holdings + full broker cash.
  totalGainLossSAR = totalValueInSAR - netCapitalSAR;

  const capitalSource: InvestmentCapitalSource =
    fundedSleeves > 0 && incompleteSleeves > 0
      ? 'mixed'
      : fundedSleeves > 0
        ? 'deposits'
        : incompleteSleeves > 0
          ? 'cost_basis_fallback'
          : depositsRecordedSAR > 0
            ? 'deposits'
            : 'cost_basis_fallback';

  const principalFullyRecovered =
    depositsRecordedSAR > 0 &&
    netCapitalSAR <= 0 &&
    totalValueInSAR > 0 &&
    (principalFullyRecoveredAll || anyPrincipalRecovered);

  const roi = principalFullyRecovered ? 0 : netCapitalSAR > 0 ? (totalGainLossSAR / netCapitalSAR) * 100 : 0;
  const investmentAgeDays = investmentAgeDaysFromYmd(firstCapitalDepositYmd);

  const holdingsValue =
    platformCurrency === 'SAR'
      ? holdingsValueInSAR
      : platformCurrency === 'USD'
        ? holdingsValueInSAR / rate
        : holdingsValueInSAR;
  const totalValue =
    platformCurrency === 'SAR'
      ? totalValueInSAR
      : platformCurrency === 'USD'
        ? totalValueInSAR / rate
        : totalValueInSAR;
  const totalGainLoss =
    platformCurrency === 'SAR'
      ? totalGainLossSAR
      : platformCurrency === 'USD'
        ? totalGainLossSAR / rate
        : totalGainLossSAR;
  const totalInvested =
    platformCurrency === 'SAR'
      ? totalInvestedSAR
      : platformCurrency === 'USD'
        ? totalInvestedSAR / rate
        : totalInvestedSAR;
  const totalWithdrawn =
    platformCurrency === 'USD'
      ? rate > 0
        ? totalWithdrawnSAR / rate
        : totalWithdrawnSAR
      : totalWithdrawnSAR;
  const cashSAR = availableCashByCurrency.SAR ?? 0;
  const cashUSD = availableCashByCurrency.USD ?? 0;
  const totalAvailable =
    platformCurrency === 'SAR'
      ? cashSAR + cashUSD * rate
      : platformCurrency === 'USD'
        ? cashUSD + cashSAR / rate
        : cashSAR + cashUSD * rate;
  const dailyPnL =
    platformCurrency === 'SAR'
      ? dailyPnLSAR
      : platformCurrency === 'USD'
        ? dailyPnLSAR / rate
        : dailyPnLSAR;

  const out: PlatformCardMetrics = {
    totalValue,
    totalValueInSAR,
    holdingsValue,
    holdingsValueInSAR,
    totalGainLoss,
    dailyPnL,
    totalInvested,
    totalWithdrawn,
    roi,
    totalAvailable,
    totalGainLossSAR,
    dailyPnLSAR,
    totalInvestedSAR,
    totalWithdrawnSAR,
    netCapitalSAR,
    holdingsCostBasisSAR,
    unrealizedPnLBasis,
    firstCapitalDepositYmd,
    investmentAgeDays,
    principalFullyRecovered,
    depositsRecordedSAR,
    capitalSource,
    roiQuality: incompleteReturn ? 'incomplete' : 'estimated',
  };
  return sanitizeAndValidatePlatformMetrics(out, platformCurrency, rate, {
    unrealizedPnLBasis,
    preserveHybridNetCapital: true,
  });
}

/** One capital scope (single portfolio or legacy single-book platform). */
function computePlatformCardMetricsForSingleScope(args: ComputePlatformCardMetricsArgs): PlatformCardMetrics {
  const {
    portfolios,
    transactions,
    accounts: accList,
    allInvestments: invList,
    sarPerUsd: rate,
    availableCashByCurrency,
    simulatedPrices,
    platformCurrency,
    unrealizedPnLBasis = 'net_capital',
    asOf = new Date(),
    dailyPnLPrices,
    datedFxData = null,
  } = args;
  const pricesForDailyPnL = dailyPnLPrices ?? simulatedPrices;
  const txCashSar = (t: InvestmentTransaction) =>
    reviewedMarketCashAmount(t)??(isDividendReversal(t.type)?(sourceReversalSar(t)??Number.NaN):datedFxData
      ? investmentTransactionCashAmountSarDated({
          tx: t,
          accounts: accList,
          portfolios: invList,
          data: datedFxData,
          uiExchangeRate: rate,
        })
      : (() => {
          const c = inferInvestmentTransactionCurrency(t, accList, invList);
          const amt = getInvestmentTransactionCashAmount(t as any);
          return c === 'SAR' ? amt : toSAR(amt, 'USD', rate);
        })());

  /** One implementation for position market value: {@link effectiveHoldingValueInBookCurrency} (same as holdings table / Overview). */
  let holdingsValueInSAR = 0;
  portfolios.forEach((p) => {
    const cur = resolveInvestmentPortfolioCurrency(p);
    (p.holdings || []).forEach((h: Holding) => {
      const v = effectiveHoldingValueInBookCurrency(h, cur, simulatedPrices, rate);
      if (!Number.isFinite(v) || v <= 0) return;
      holdingsValueInSAR += toSAR(v, cur, rate);
    });
  });

  const cashInSar = tradableCashBucketToSAR(
    { SAR: availableCashByCurrency.SAR ?? 0, USD: availableCashByCurrency.USD ?? 0 },
    rate,
  );
  const totalValueInSAR = holdingsValueInSAR + cashInSar;
  const holdingsValue =
    platformCurrency === 'SAR'
      ? holdingsValueInSAR
      : platformCurrency === 'USD'
        ? holdingsValueInSAR / rate
        : holdingsValueInSAR;
  const totalValue =
    platformCurrency === 'SAR'
      ? totalValueInSAR
      : platformCurrency === 'USD'
        ? totalValueInSAR / rate
        : totalValueInSAR;
  const holdingsCostBasisSAR = portfolios.reduce((sum, p) => {
    const cur = resolveInvestmentPortfolioCurrency(p);
    const cost = (p.holdings || []).reduce((s: number, h: Holding) => {
      const qty = Number(h.quantity ?? 0);
      const avg = Number(h.avgCost ?? 0);
      if (!(qty > 0) || !(avg > 0)) return s;
      return s + (qty * avg);
    }, 0);
    return sum + toSAR(cost, cur, rate);
  }, 0);

  let invSAR = 0;
  let invUSD = 0;
  let wdrSAR = 0;
  let wdrUSD = 0;
  let buySAR = 0;
  let buyUSD = 0;
  let sellSAR = 0;
  let sellUSD = 0;
  let divSAR = 0;
  let divUSD = 0;
  let reversalSourceSar=0;
  let depositsRecordedSarDated = 0;
  let withdrawnSarDated = 0;
  /** Economic capital only — broker-cash Reconcile Balance rows stay out of invested/withdrawn. */
  transactions
    .filter((t) => isCapitalInvestmentDeposit(t))
    .forEach((t) => {
      const c = inferInvestmentTransactionCurrency(t, accList, invList);
      const amt = getInvestmentTransactionCashAmount(t as any);
      if (c === 'SAR') invSAR += amt;
      else invUSD += amt;
      depositsRecordedSarDated += txCashSar(t);
    });
  transactions
    .filter((t) => isCapitalInvestmentWithdrawal(t))
    .forEach((t) => {
      const c = inferInvestmentTransactionCurrency(t, accList, invList);
      const amt = getInvestmentTransactionCashAmount(t as any);
      if (c === 'SAR') wdrSAR += amt;
      else wdrUSD += amt;
      withdrawnSarDated += txCashSar(t);
    });
  transactions
    .filter((t) => isInvestmentTransactionType(t.type, 'buy'))
    .forEach((t) => {
      const reviewed=reviewedMarketCashAmount(t);if(reviewed!==undefined){buySAR+=reviewed;return;}
      const c = inferInvestmentTransactionCurrency(t, accList, invList);
      const amt = getInvestmentTransactionCashAmount(t as any);
      if (c === 'SAR') buySAR += amt;
      else buyUSD += amt;
    });
  transactions
    .filter((t) => isInvestmentTransactionType(t.type, 'sell'))
    .forEach((t) => {
      const reviewed=reviewedMarketCashAmount(t);if(reviewed!==undefined){sellSAR+=reviewed;return;}
      const c = inferInvestmentTransactionCurrency(t, accList, invList);
      const amt = getInvestmentTransactionCashAmount(t as any);
      if (c === 'SAR') sellSAR += amt;
      else sellUSD += amt;
    });
  transactions
    .filter((t) => isDividendMovement(t.type))
    .forEach((t) => {
      const c = inferInvestmentTransactionCurrency(t, accList, invList);
      if(isDividendReversal(t.type)){reversalSourceSar+=sourceReversalSar(t)??Number.NaN;return;}
      const amt = signedNativeDistributionAmount(t);
      if (c === 'SAR') divSAR += amt;
      else divUSD += amt;
    });

  /** Spot FX books (legacy display currency split). */
  const spotDepositsSAR = invSAR + invUSD * rate;
  const spotWithdrawnSAR = wdrSAR + wdrUSD * rate;
  /**
   * Prefer transaction-dated FX when `datedFxData` is set so USD mid-history capital
   * matches headline ROI / Recovery books (not today’s spot alone).
   */
  const totalInvestedSARRaw =
    datedFxData != null ? Math.max(0, depositsRecordedSarDated) : spotDepositsSAR;
  const withdrawnSAR =
    datedFxData != null ? Math.max(0, withdrawnSarDated) : spotWithdrawnSAR;
  const totalWithdrawn =
    platformCurrency === 'USD'
      ? rate > 0
        ? withdrawnSAR / rate
        : withdrawnSAR
      : withdrawnSAR;

  const inferredInvestedFromLedgerSAR = Math.max(
    0,
    (buySAR + buyUSD * rate) - (sellSAR + sellUSD * rate) - (divSAR + divUSD * rate+reversalSourceSar) + cashInSar + spotWithdrawnSAR,
  );
  const scoped = resolveScopedInvestmentCapitalSar({
    depositsRecordedSar: totalInvestedSARRaw,
    withdrawnSar: withdrawnSAR,
    holdingsCostBasisSar: holdingsCostBasisSAR,
    cashSar: cashInSar,
    buysSar: buySAR + buyUSD * rate,
    sellsSar: sellSAR + sellUSD * rate,
    dividendsSar: divSAR + divUSD * rate+reversalSourceSar,
  });
  void inferredInvestedFromLedgerSAR;
  const totalInvestedSAR = scoped.totalInvestedSar;
  const netCapitalSAR = scoped.netCapitalSar;
  const capitalSource = scoped.capitalSource;
  const totalGainLossSAR = totalValueInSAR - netCapitalSAR;
  const depositsRecordedSAR = totalInvestedSARRaw;
  const principalFullyRecovered =
    depositsRecordedSAR > 0 &&
    netCapitalSAR <= 0 &&
    totalValueInSAR > 0;
  const netCapital =
    platformCurrency === 'SAR'
      ? netCapitalSAR
      : platformCurrency === 'USD'
        ? netCapitalSAR / rate
        : netCapitalSAR;
  const totalGainLoss =
    platformCurrency === 'SAR'
      ? totalGainLossSAR
      : platformCurrency === 'USD'
        ? totalGainLossSAR / rate
        : totalGainLossSAR;
  const totalInvested =
    platformCurrency === 'SAR'
      ? totalInvestedSAR
      : platformCurrency === 'USD'
        ? totalInvestedSAR / rate
        : totalInvestedSAR;
  const roi = principalFullyRecovered ? 0 : netCapital > 0 ? (totalGainLoss / netCapital) * 100 : 0;
  const firstCapitalDepositYmd = earliestCapitalDepositYmd(transactions);
  const investmentAgeDays = investmentAgeDaysFromYmd(firstCapitalDepositYmd);

  const totalWithdrawnSAR = withdrawnSAR;

  let dailySar = 0;
  let dailyUsd = 0;
  const asOfYmd = appCalendarTodayYmd(asOf);
  const holdingsForCa = portfolios.flatMap((p) =>
    (p.holdings || []).map((h) => ({
      portfolioId: p.id,
      symbol: String(h.symbol ?? ''),
      quantity: Number(h.quantity) || 0,
    })),
  );
  const sameDayIndex = buildSameDayTradeIndex(transactions, asOfYmd, {
    corporateActionEvents: args.corporateActionEvents,
    holdingsForCa,
  });
  const includeRealized = args.dailyPnLPrefs?.includeRealizedFromSells === true;
  const zeroOutsideSession = args.dailyPnLPrefs?.zeroOutsideSession === true;
  portfolios.forEach((p) => {
    const cur = resolveInvestmentPortfolioCurrency(p);
    (p.holdings || []).forEach((h: Holding) => {
      if (!holdingUsesLiveQuote(h)) return;
      const qty = h.quantity ?? 0;
      // Full exits stay on the book at qty 0 so realized day P/L can still be included.
      if (qty <= 0 && !includeRealized) return;
      const d = computeHoldingDailyPnLInBookCurrency({
        holding: h,
        portfolioId: p.id,
        bookCurrency: cur,
        sarPerUsd: rate,
        simulatedPrices: pricesForDailyPnL,
        sameDayIndex,
        asOf,
        asOfYmd,
        includeRealizedFromSells: includeRealized,
        zeroOutsideSession,
      });
      if (cur === 'SAR') dailySar += d;
      else dailyUsd += d;
    });
  });
  const dailyPnLSAR = dailySar + dailyUsd * rate;
  const dailyPnL =
    platformCurrency === 'SAR'
      ? dailyPnLSAR
      : platformCurrency === 'USD'
        ? dailyUsd + dailySar / rate
        : dailyPnLSAR;

  const cashSAR = availableCashByCurrency.SAR ?? 0;
  const cashUSD = availableCashByCurrency.USD ?? 0;
  const totalAvailable =
    platformCurrency === 'SAR'
      ? cashSAR + cashUSD * rate
      : platformCurrency === 'USD'
        ? cashUSD + cashSAR / rate
        : cashSAR + cashUSD * rate;

  const out: PlatformCardMetrics = {
    totalValue,
    totalValueInSAR,
    holdingsValue,
    holdingsValueInSAR,
    totalGainLoss,
    dailyPnL,
    totalInvested,
    totalWithdrawn,
    roi,
    totalAvailable,
    totalGainLossSAR,
    dailyPnLSAR,
    totalInvestedSAR,
    totalWithdrawnSAR,
    netCapitalSAR,
    holdingsCostBasisSAR,
    unrealizedPnLBasis,
    firstCapitalDepositYmd,
    investmentAgeDays,
    principalFullyRecovered,
    depositsRecordedSAR,
    capitalSource,
  };
  return sanitizeAndValidatePlatformMetrics(out, platformCurrency, rate, { unrealizedPnLBasis });
}

/** Display labels for platform / portfolio ROI vs net invested (hybrid when books are incomplete). */
export function presentScopedInvestmentGrowth(m: PlatformCardMetrics): {
  roiDisplay: string;
  roiQuality: NonNullable<PlatformCardMetrics['roiQuality']>;
  growthSar: number | null;
  netInvestedSar: number | null;
  isGrowing: boolean;
  statusLabel: string;
  ageLabel: string | null;
  firstCapitalDepositYmd: string | null;
  principalFullyRecovered: boolean;
  capitalSource: InvestmentCapitalSource;
  netInvestedDefinition: string;
} {
  const principalFullyRecovered = m.principalFullyRecovered === true && m.roiQuality !== 'incomplete' && m.roiQuality !== 'estimated';
  const growthSar = m.roiQuality === 'incomplete' || !Number.isFinite(m.totalGainLossSAR) ? null : m.totalGainLossSAR;
  const capitalSource: InvestmentCapitalSource = m.capitalSource ?? 'deposits';
  return {
    roiQuality: m.roiQuality ?? 'estimated',
    roiDisplay: m.roiQuality === 'incomplete' ? 'N/A (incomplete)' : m.roiPct === null ? 'N/A' : (m.roiQuality === 'estimated' ? '~' : '') + `${(Number.isFinite(m.roi) ? m.roi : 0).toFixed(1)}%`,
    growthSar,
    netInvestedSar: m.roiQuality === 'incomplete' || !Number.isFinite(m.netCapitalSAR) ? null : m.netCapitalSAR,
    isGrowing: principalFullyRecovered || (growthSar !== null && growthSar >= 0),
    statusLabel: m.roiQuality === 'incomplete' ? 'Incomplete valuation or cashflow history' : m.roiQuality === 'estimated' ? 'Ledger-based estimate' : principalFullyRecovered
      ? 'Principal recovered'
      : (growthSar ?? 0) > 0.5
        ? 'Growing'
        : (growthSar ?? 0) < -0.5
          ? 'Shrinking'
          : 'Flat',
    ageLabel: formatInvestmentAgeLabel(m.investmentAgeDays ?? null),
    firstCapitalDepositYmd: m.firstCapitalDepositYmd ?? null,
    principalFullyRecovered,
    capitalSource,
    netInvestedDefinition: m.roiQuality === 'incomplete' ? (m.roiQualityReason ?? 'Incomplete valuation or cashflow history; gains and ROI cannot be verified.') : m.roiQuality === 'estimated' ? (m.roiQualityReason ?? 'Ledger-based estimate. ') + ' ' + describeInvestmentNetInvested(capitalSource) : describeInvestmentNetInvested(capitalSource),
  };
}

export type PortfolioMetricsBundle = {
  metricsByPortfolioId: Map<string, PlatformCardMetrics>;
  /**
   * Full account SAR/USD tradable buckets repeated per portfolio id (same values for every sibling).
   * Broker cash is one pooled ledger per platform — not split across portfolios.
   */
  allocatedCashByPortfolioId: Map<string, { SAR: number; USD: number }>;
};

function transactionPortfolioIdTrimmed(t: InvestmentTransaction): string {
  return String(t.portfolioId ?? (t as { portfolio_id?: string }).portfolio_id ?? '').trim();
}

export function getPortfolioAttributedTransactions(args: {
  portfolioId: string;
  portfolioIndex: number;
  siblingPortfolios: InvestmentPortfolio[];
  transactions: InvestmentTransaction[];
  sarPerUsd: number;
  simulatedPrices: SimulatedPriceMap;
}): InvestmentTransaction[] {
  const weights = portfolioSiblingAttributionWeights(
    args.siblingPortfolios,
    args.sarPerUsd,
    args.simulatedPrices,
  );
  return transactionsAttributedToPortfolioForKpis({
    portfolioId: args.portfolioId,
    portfolioIndex: args.portfolioIndex,
    transactions: args.transactions,
    weights,
    siblingPortfolios: args.siblingPortfolios,
  });
}

/** Account-level rows without `portfolioId` — allocate across siblings (capital deposits/withdrawals, trades, dividends, fees). */
function isOrphanPortfolioAttributedTx(t: InvestmentTransaction): boolean {
  if (transactionPortfolioIdTrimmed(t)) return false;
  if (isCapitalInvestmentDeposit(t) || isCapitalInvestmentWithdrawal(t)) return true;
  return (
    isInvestmentTransactionType(t.type, 'buy') ||
    isInvestmentTransactionType(t.type, 'sell') ||
    isDividendMovement(t.type) ||
    isInvestmentTransactionType(t.type, 'fee') ||
    isInvestmentTransactionType(t.type, 'vat')
  );
}

function isOrphanPortfolioCashFlowTx(t: InvestmentTransaction): boolean {
  if (transactionPortfolioIdTrimmed(t)) return false;
  return isCapitalInvestmentDeposit(t) || isCapitalInvestmentWithdrawal(t);
}

function orphanShareWeightForPortfolio(args: {
  tx: InvestmentTransaction;
  portfolioIndex: number;
  siblingPortfolios: InvestmentPortfolio[];
  weights: number[];
}): number {
  const { tx, portfolioIndex, siblingPortfolios, weights } = args;
  const sym = String(tx.symbol ?? '').trim().toUpperCase();
  if (sym && !isOrphanPortfolioCashFlowTx(tx)) {
    const qtyPerPortfolio = siblingPortfolios.map((p) =>
      (p.holdings ?? [])
        .filter((h) => String(h.symbol ?? '').trim().toUpperCase() === sym)
        .reduce((s, h) => s + Math.max(0, Number(h.quantity) || 0), 0),
    );
    const totalQty = qtyPerPortfolio.reduce((s, v) => s + v, 0);
    if (totalQty > 0) return qtyPerPortfolio[portfolioIndex] / totalQty;
  }
  return weights[portfolioIndex] ?? 0;
}

/**
 * Weights for splitting orphan cashflows: each portfolio’s live position value in SAR (same basis as holdings KPIs).
 */
export function portfolioSiblingAttributionWeights(
  siblingPortfolios: InvestmentPortfolio[],
  rate: number,
  simulatedPrices: SimulatedPriceMap,
): number[] {
  const sarEach = siblingPortfolios.map((p) => {
    const cur = resolveInvestmentPortfolioCurrency(p);
    let sumBook = 0;
    (p.holdings || []).forEach((h: Holding) => {
      const v = effectiveHoldingValueInBookCurrency(h, cur, simulatedPrices, rate);
      if (Number.isFinite(v) && v > 0) sumBook += v;
    });
    return toSAR(sumBook, cur, rate);
  });
  const total = sarEach.reduce((s, v) => s + v, 0);
  const n = Math.max(1, siblingPortfolios.length);
  if (!(total > 0)) return siblingPortfolios.map(() => 1 / n);
  return sarEach.map((v) => v / total);
}

/**
 * Ledger rows tagged to this portfolio + proportional share of orphan deposits/withdrawals (no `portfolioId`).
 */
function transactionsAttributedToPortfolioForKpis(args: {
  portfolioId: string;
  portfolioIndex: number;
  transactions: InvestmentTransaction[];
  weights: number[];
  siblingPortfolios?: InvestmentPortfolio[];
}): InvestmentTransaction[] {
  const { portfolioId, portfolioIndex, transactions, weights, siblingPortfolios = [] } = args;
  const w = weights[portfolioIndex] ?? 0;
  const out: InvestmentTransaction[] = [];

  for (const t of transactions) {
    const pid = transactionPortfolioIdTrimmed(t);
    if (pid === portfolioId) {
      out.push(t);
      continue;
    }
    if (pid) continue;

    if (!isOrphanPortfolioAttributedTx(t)) continue;
    const share =
      siblingPortfolios.length > 0
        ? orphanShareWeightForPortfolio({
            tx: t,
            portfolioIndex,
            siblingPortfolios,
            weights,
          })
        : w;
    if (!(share > 0)) continue;
    const base = getInvestmentTransactionCashAmount(t as any);
    if (!(base > 0)) continue;
    const scaled = base * share;
    if (!(scaled > 1e-12)) continue;
    const scaledQty =
      isInvestmentTransactionType(t.type, 'buy') || isInvestmentTransactionType(t.type, 'sell')
        ? Math.abs(Number(t.quantity) || 0) * share
        : Number(t.quantity) || 0;
    out.push({
      ...t,
      id: `${t.id}~kpiAlloc~${portfolioId}`,
      portfolioId,
      total: scaled,
      quantity: scaledQty,
    } as InvestmentTransaction);
  }

  return out;
}

/**
 * Per-portfolio KPIs for one platform row: same ledger rules as {@link computePlatformCardMetrics}.
 *
 * Present value = holdings + this portfolio’s share of idle broker cash.
 * Net invested = deposits − withdrawals tagged to the portfolio, plus a value-weighted share of
 * untagged capital transfers. ROI is always vs that net invested (never qty × avg cost).
 */
export function computePortfolioMetricsBundle(args: {
  /** Portfolios listed on this account row (siblings on the same broker). */
  siblingPortfolios: InvestmentPortfolio[];
  /** Investment transactions already scoped to this platform account (same as PlatformCard). */
  transactions: InvestmentTransaction[];
  accounts: Account[];
  allInvestments: InvestmentPortfolio[];
  sarPerUsd: number;
  simulatedPrices: SimulatedPriceMap;
  dailyPnLPrices?: SimulatedPriceMap;
  accountAvailableCashByCurrency: { SAR: number; USD: number };
  /** Same dated FX path as platform cards / headline ROI capital. */
  datedFxData?: FinancialData | null;
  dailyPnLPrefs?: DailyPnLPrefs | null;
  corporateActionEvents?: CorporateActionEvent[] | null;
}): PortfolioMetricsBundle {
  const {
    siblingPortfolios,
    transactions,
    accounts: accList,
    allInvestments: invList,
    sarPerUsd: rate,
    simulatedPrices,
    dailyPnLPrices,
    accountAvailableCashByCurrency,
    datedFxData = null,
    dailyPnLPrefs = null,
    corporateActionEvents = null,
  } = args;

  const metricsByPortfolioId = new Map<string, PlatformCardMetrics>();
  const allocatedCashByPortfolioId = new Map<string, { SAR: number; USD: number }>();

  const sarBucket = Math.max(0, accountAvailableCashByCurrency.SAR ?? 0);
  const usdBucket = Math.max(0, accountAvailableCashByCurrency.USD ?? 0);
  const sharedBuckets = { SAR: sarBucket, USD: usdBucket };

  if (siblingPortfolios.length === 1) {
    const p = siblingPortfolios[0];
    allocatedCashByPortfolioId.set(p.id, { ...sharedBuckets });
    const pc = resolveInvestmentPortfolioCurrency(p);
    metricsByPortfolioId.set(
      p.id,
      computePlatformCardMetrics({
        portfolios: [p],
        transactions,
        accounts: accList,
        allInvestments: invList,
        sarPerUsd: rate,
        availableCashByCurrency: accountAvailableCashByCurrency,
        simulatedPrices,
        dailyPnLPrices,
        platformCurrency: pc,
        unrealizedPnLBasis: 'net_capital',
        datedFxData,
        dailyPnLPrefs,
        corporateActionEvents,
      }),
    );
    return { metricsByPortfolioId, allocatedCashByPortfolioId };
  }

  const weights = portfolioSiblingAttributionWeights(siblingPortfolios, rate, simulatedPrices);

  for (let i = 0; i < siblingPortfolios.length; i++) {
    const p = siblingPortfolios[i];
    allocatedCashByPortfolioId.set(p.id, { ...sharedBuckets });

    const filtered = transactionsAttributedToPortfolioForKpis({
      portfolioId: p.id,
      portfolioIndex: i,
      transactions,
      weights,
      siblingPortfolios,
    });
    const pc = resolveInvestmentPortfolioCurrency(p);
    const w = weights[i] ?? 0;
    const cashShare = { SAR: sarBucket * w, USD: usdBucket * w };
    metricsByPortfolioId.set(
      p.id,
      computePlatformCardMetrics({
        portfolios: [p],
        transactions: filtered,
        accounts: accList,
        allInvestments: invList,
        sarPerUsd: rate,
        availableCashByCurrency: cashShare,
        simulatedPrices,
        dailyPnLPrices,
        platformCurrency: pc,
        unrealizedPnLBasis: 'net_capital',
        datedFxData,
        dailyPnLPrefs,
        corporateActionEvents,
      }),
    );
  }

  if (sarBucket > 0 || usdBucket > 0 || transactions.some(isOrphanPortfolioAttributedTx)) {
    for (const m of metricsByPortfolioId.values()) {
      if (m.roiQuality !== 'incomplete') { m.roiQuality = 'estimated'; m.roiQualityReason = 'Estimated shared cash and/or untagged ledger allocation across sibling portfolios; not independently statement-verified.'; }
    }
  }
  return { metricsByPortfolioId, allocatedCashByPortfolioId };
}

const RECONCILIATION_EPSILON = 1e-6;

function sanitizeFinite(value: number): number {
  return Number.isFinite(value) ? value : 0;
}

/** Strict arithmetic checks for platform KPI consistency. */
export function validatePlatformMetrics(
  metrics: PlatformCardMetrics,
  platformCurrency: TradeCurrency | undefined,
  sarPerUsd: number,
): PlatformMetricValidationResult {
  const issues: string[] = [];
  const rate = sanitizeFinite(sarPerUsd) > 0 ? sarPerUsd : 1;
  const m = metrics;

  for (const [k, v] of Object.entries(m)) {
    if (typeof v !== 'number') continue;
    if (!Number.isFinite(v)) issues.push(`${k} is not finite`);
  }

  if (m.unrealizedPnLBasis !== 'holdings_cost') {
    const derivedGain = m.totalValueInSAR - m.netCapitalSAR;
    if (Math.abs(derivedGain - m.totalGainLossSAR) > RECONCILIATION_EPSILON) {
      issues.push('totalGainLossSAR mismatch with totalValueInSAR - netCapitalSAR');
    }
  } else {
    const basis = m.holdingsCostBasisSAR ?? 0;
    const derivedUnreal = m.holdingsValueInSAR - basis;
    if (Math.abs(derivedUnreal - m.totalGainLossSAR) > RECONCILIATION_EPSILON) {
      issues.push('totalGainLossSAR mismatch with holdingsValueInSAR - holdingsCostBasisSAR');
    }
  }

  const derivedNetCapital = m.totalInvestedSAR - m.totalWithdrawnSAR;
  const cashSar = Math.max(0, m.totalValueInSAR - m.holdingsValueInSAR);
  const economicFloor = Math.max(0, (m.holdingsCostBasisSAR ?? 0) + cashSar);
  const hasDeposits =
    (m.depositsRecordedSAR != null && m.depositsRecordedSAR > 0) ||
    (m.depositsRecordedSAR == null && m.firstCapitalDepositYmd != null);
  /**
   * Hybrid platform aggregates may raise net above deposits−withdrawals when incomplete sibling
   * sleeves floor at cost + cash. Never allow net below the ledger identity.
   */
  if (m.netCapitalSAR + RECONCILIATION_EPSILON < derivedNetCapital) {
    issues.push('netCapitalSAR below deposits−withdrawals ledger identity');
  } else if (!hasDeposits) {
    const expectedNet = Math.max(derivedNetCapital, economicFloor);
    if (Math.abs(expectedNet - m.netCapitalSAR) > RECONCILIATION_EPSILON) {
      issues.push('netCapitalSAR mismatch with deposits−withdrawals (or incomplete-books floor)');
    }
  } else if (
    m.netCapitalSAR > derivedNetCapital + RECONCILIATION_EPSILON &&
    m.netCapitalSAR + RECONCILIATION_EPSILON < economicFloor
  ) {
    // Funded book with hybrid sibling floors can exceed ledger; still valid.
  }

  const expectedTotalValue =
    platformCurrency === 'USD' ? m.totalValueInSAR / rate
      : platformCurrency === 'SAR' ? m.totalValueInSAR
      : m.totalValueInSAR;
  if (Math.abs(expectedTotalValue - m.totalValue) > RECONCILIATION_EPSILON) {
    issues.push('totalValue mismatch with platformCurrency conversion');
  }

  return { ok: issues.length === 0, issues };
}

function sanitizeAndValidatePlatformMetrics(
  metrics: PlatformCardMetrics,
  platformCurrency: TradeCurrency | undefined,
  sarPerUsd: number,
  opts?: { unrealizedPnLBasis?: 'net_capital' | 'holdings_cost'; preserveHybridNetCapital?: boolean },
): PlatformCardMetrics {
  const rate = sanitizeFinite(sarPerUsd) > 0 ? sarPerUsd : 1;
  const basisMode = opts?.unrealizedPnLBasis ?? metrics.unrealizedPnLBasis ?? 'net_capital';
  const basisSAR = sanitizeFinite(metrics.holdingsCostBasisSAR ?? 0);
  const preserveHybrid = opts?.preserveHybridNetCapital === true;

  const safe: PlatformCardMetrics = {
    totalValue: sanitizeFinite(metrics.totalValue),
    totalValueInSAR: sanitizeFinite(metrics.totalValueInSAR),
    holdingsValue: sanitizeFinite(metrics.holdingsValue),
    holdingsValueInSAR: sanitizeFinite(metrics.holdingsValueInSAR),
    totalGainLoss: sanitizeFinite(metrics.totalGainLoss),
    dailyPnL: sanitizeFinite(metrics.dailyPnL),
    totalInvested: Math.max(0, sanitizeFinite(metrics.totalInvested)),
    totalWithdrawn: Math.max(0, sanitizeFinite(metrics.totalWithdrawn)),
    roi: sanitizeFinite(metrics.roi),
    totalAvailable: Math.max(0, sanitizeFinite(metrics.totalAvailable)),
    totalGainLossSAR: sanitizeFinite(metrics.totalGainLossSAR),
    dailyPnLSAR: sanitizeFinite(metrics.dailyPnLSAR),
    totalInvestedSAR: Math.max(0, sanitizeFinite(metrics.totalInvestedSAR)),
    totalWithdrawnSAR: Math.max(0, sanitizeFinite(metrics.totalWithdrawnSAR)),
    netCapitalSAR: sanitizeFinite(metrics.netCapitalSAR),
    holdingsCostBasisSAR: basisSAR,
    unrealizedPnLBasis: basisMode === 'holdings_cost' ? 'holdings_cost' : undefined,
    firstCapitalDepositYmd: metrics.firstCapitalDepositYmd ?? null,
    investmentAgeDays:
      metrics.investmentAgeDays != null && Number.isFinite(metrics.investmentAgeDays)
        ? Math.floor(metrics.investmentAgeDays)
        : null,
    principalFullyRecovered: metrics.principalFullyRecovered === true,
    depositsRecordedSAR: Math.max(0, sanitizeFinite(metrics.depositsRecordedSAR ?? 0)),
    capitalSource: metrics.capitalSource,
  };

  // Canonical derivations (single source of truth).
  const ledgerNet = safe.totalInvestedSAR - safe.totalWithdrawnSAR;
  const cashSar = Math.max(0, safe.totalValueInSAR - safe.holdingsValueInSAR);
  const economicDeployed = Math.max(0, basisSAR + cashSar);
  const hasDeposits = (safe.depositsRecordedSAR ?? 0) > 0;
  /**
   * Incomplete books (no deposit amounts): floor at cost + idle cash — same as headline.
   * Hybrid multi-portfolio aggregates may already include sibling cost floors above ledger net —
   * preserve that when `preserveHybridNetCapital` is set.
   */
  if (preserveHybrid && hasDeposits) {
    safe.netCapitalSAR = Math.max(ledgerNet, safe.netCapitalSAR);
  } else {
    safe.netCapitalSAR = hasDeposits ? ledgerNet : Math.max(ledgerNet, economicDeployed);
  }
  safe.principalFullyRecovered =
    hasDeposits &&
    safe.netCapitalSAR <= 0 &&
    safe.totalValueInSAR > 0;
  if (basisMode === 'holdings_cost') {
    safe.totalGainLossSAR = safe.holdingsValueInSAR - basisSAR;
    safe.roi = basisSAR > 1e-9 ? (safe.totalGainLossSAR / basisSAR) * 100 : 0;
  } else {
    safe.totalGainLossSAR = safe.totalValueInSAR - safe.netCapitalSAR;
    if (safe.principalFullyRecovered) {
      safe.roi = 0;
    } else {
      safe.roi =
        safe.netCapitalSAR > 0 ? (safe.totalGainLossSAR / safe.netCapitalSAR) * 100 : 0;
    }
  }
  safe.roiPct = basisMode === 'holdings_cost' ? (basisSAR > 0 ? safe.roi : null) : (safe.netCapitalSAR > 0 ? safe.roi : null);
  safe.roiQuality = metrics.roiQuality ?? 'estimated';
  if (safe.roiQuality === 'incomplete') safe.roiPct = null;
  safe.totalGainLoss =
    platformCurrency === 'USD' ? safe.totalGainLossSAR / rate
      : platformCurrency === 'SAR' ? safe.totalGainLossSAR
      : safe.totalGainLossSAR;
  safe.totalValue =
    platformCurrency === 'USD' ? safe.totalValueInSAR / rate
      : platformCurrency === 'SAR' ? safe.totalValueInSAR
      : safe.totalValueInSAR;
  safe.totalInvested =
    platformCurrency === 'USD' ? safe.totalInvestedSAR / rate
      : platformCurrency === 'SAR' ? safe.totalInvestedSAR
      : safe.totalInvestedSAR;
  safe.totalWithdrawn =
    platformCurrency === 'USD' ? safe.totalWithdrawnSAR / rate
      : platformCurrency === 'SAR' ? safe.totalWithdrawnSAR
      : safe.totalWithdrawnSAR;

  safe.holdingsValueInSAR = Math.max(0, sanitizeFinite(metrics.holdingsValueInSAR));
  safe.holdingsValue =
    platformCurrency === 'USD' ? safe.holdingsValueInSAR / rate
      : platformCurrency === 'SAR' ? safe.holdingsValueInSAR
      : safe.holdingsValueInSAR;

  return safe;
}

/** One investment platform row: personal portfolios on that account + ledger + cash (same rules as PlatformCard). */
export function computePersonalPlatformCardRow(
  account: Account,
  data: FinancialData,
  options: {
    sarPerUsd: number;
    simulatedPrices: SimulatedPriceMap;
    getAvailableCashForAccount: (accountId: string) => { SAR: number; USD: number };
  },
): PlatformCardMetrics {
  const accounts = data.accounts ?? [];
  const personalPorts = getPersonalInvestments(data);
  const portfoliosOnAccount = personalPorts.filter((p) => portfolioBelongsToAccount(p, account, accounts));
  const txRaw = data.investmentTransactions ?? [];
  const transactions = txRaw
    .filter((t) => {
      const txAccountId = resolveInvestmentTransactionAccountId(
        t as InvestmentTransaction & { account_id?: string; portfolio_id?: string },
        accounts,
        data.investments ?? [],
      );
      if (!txAccountId) return false;
      const canon = resolveCanonicalAccountId(txAccountId, accounts);
      return canon === account.id || txAccountId === account.id;
    })
    .sort((a, b) => new Date(b.date).getTime() - new Date(a.date).getTime());
  const currencies = [...new Set(portfoliosOnAccount.map((p) => resolveInvestmentPortfolioCurrency(p)))];
  const platformCurrency = currencies.length === 1 ? currencies[0] : undefined;
  return computePlatformCardMetrics({
    scopeAccountId: account.id,
    portfolios: portfoliosOnAccount,
    transactions,
    accounts,
    allInvestments: personalPorts,
    sarPerUsd: options.sarPerUsd,
    availableCashByCurrency: options.getAvailableCashForAccount(account.id),
    simulatedPrices: options.simulatedPrices,
    platformCurrency,
    datedFxData: data,
    dailyPnLPrefs: {
      includeRealizedFromSells: data.settings?.uiAcks?.dailyPnLPrefs?.includeRealizedFromSells === true,
      zeroOutsideSession: data.settings?.uiAcks?.dailyPnLPrefs?.zeroOutsideSession === true,
    },
    corporateActionEvents: data.corporateActionEvents ?? null,
  });
}

export function computePersonalCommoditiesContributionSAR(
  data: FinancialData,
  _sarPerUsd: number,
  simulatedPrices: SimulatedPriceMap,
  opts?: { asOf?: Date; zeroOutsideSession?: boolean },
): { valueSAR: number; dailyDeltaSAR: number } {
  const commodities = getPersonalCommodityHoldings(data);
  let valueSAR = 0;
  let dailyDeltaSAR = 0;
  for (const ch of commodities) {
    const sym = (ch.symbol || '').trim().toUpperCase();
    const px = lookupLiveQuoteForSymbol(simulatedPrices, sym);
    /**
     * Commodity prices/current values are stored in SAR in Finova (save flow + market refresh).
     * Do not apply USD→SAR conversion again here, otherwise values are overstated by FX.
     */
    const rawSar =
      px && Number.isFinite(px.price) ? px.price * (ch.quantity ?? 0) : (ch.currentValue ?? 0);
    valueSAR += Number.isFinite(rawSar) ? rawSar : 0;
    dailyDeltaSAR += computeCommodityDailyPnLSar({
      symbol: sym,
      quantity: ch.quantity ?? 0,
      quote: px,
      asOf: opts?.asOf,
      zeroOutsideSession: opts?.zeroOutsideSession,
    });
  }
  return { valueSAR, dailyDeltaSAR };
}

/** Sum of all personal investment platforms (holdings + tradable cash per platform). Excludes commodities. */
export function computePersonalPlatformsRollupSAR(
  data: FinancialData,
  sarPerUsd: number,
  simulatedPrices: SimulatedPriceMap,
  getAvailableCashForAccount: (accountId: string) => { SAR: number; USD: number },
): { subtotalSAR: number; dailyPnLSAR: number } {
  const invAccounts = getPersonalAccounts(data).filter((a) => a.type === 'Investment');
  let subtotalSAR = 0;
  let dailyPnLSAR = 0;
  for (const account of invAccounts) {
    const m = computePersonalPlatformCardRow(account, data, {
      sarPerUsd,
      simulatedPrices,
      getAvailableCashForAccount,
    });
    subtotalSAR += m.totalValueInSAR;
    dailyPnLSAR += m.dailyPnLSAR;
  }
  return { subtotalSAR, dailyPnLSAR };
}

/**
 * One investment platform row using **all** portfolios on the account (household-inclusive Analysis / managed split).
 * Same metrics engine as {@link computePersonalPlatformCardRow}, without personal-owner filter.
 */
export function computeAllScopePlatformCardRow(
  account: Account,
  data: FinancialData,
  options: {
    sarPerUsd: number;
    simulatedPrices: SimulatedPriceMap;
    getAvailableCashForAccount: (accountId: string) => { SAR: number; USD: number };
  },
): PlatformCardMetrics {
  const accounts = data.accounts ?? [];
  const allPorts = data.investments ?? [];
  const portfoliosOnAccount = allPorts.filter((p) => portfolioBelongsToAccount(p, account, accounts));
  const txRaw = data.investmentTransactions ?? [];
  const transactions = txRaw
    .filter((t) => {
      const txAccountId = resolveInvestmentTransactionAccountId(
        t as InvestmentTransaction & { account_id?: string; portfolio_id?: string },
        accounts,
        data.investments ?? [],
      );
      if (!txAccountId) return false;
      const canon = resolveCanonicalAccountId(txAccountId, accounts);
      return canon === account.id || txAccountId === account.id;
    })
    .sort((a, b) => new Date(b.date).getTime() - new Date(a.date).getTime());
  const currencies = [...new Set(portfoliosOnAccount.map((p) => resolveInvestmentPortfolioCurrency(p)))];
  const platformCurrency = currencies.length === 1 ? currencies[0] : undefined;
  return computePlatformCardMetrics({
    scopeAccountId: account.id,
    portfolios: portfoliosOnAccount,
    transactions,
    accounts,
    allInvestments: allPorts,
    sarPerUsd: options.sarPerUsd,
    availableCashByCurrency: options.getAvailableCashForAccount(account.id),
    simulatedPrices: options.simulatedPrices,
    platformCurrency,
    datedFxData: data,
    dailyPnLPrefs: {
      includeRealizedFromSells: data.settings?.uiAcks?.dailyPnLPrefs?.includeRealizedFromSells === true,
      zeroOutsideSession: data.settings?.uiAcks?.dailyPnLPrefs?.zeroOutsideSession === true,
    },
    corporateActionEvents: data.corporateActionEvents ?? null,
  });
}

/** Household-inclusive platforms rollup (all Investment accounts + all portfolios). */
export function computeAllPlatformsRollupSAR(
  data: FinancialData,
  sarPerUsd: number,
  simulatedPrices: SimulatedPriceMap,
  getAvailableCashForAccount: (accountId: string) => { SAR: number; USD: number },
): { subtotalSAR: number; dailyPnLSAR: number } {
  const invAccounts = (data.accounts ?? []).filter((a) => a.type === 'Investment');
  let subtotalSAR = 0;
  let dailyPnLSAR = 0;
  for (const account of invAccounts) {
    const m = computeAllScopePlatformCardRow(account, data, {
      sarPerUsd,
      simulatedPrices,
      getAvailableCashForAccount,
    });
    subtotalSAR += m.totalValueInSAR;
    dailyPnLSAR += m.dailyPnLSAR;
  }
  return { subtotalSAR, dailyPnLSAR };
}

/** Household-inclusive commodities with live quotes (same mark rules as personal). */
export function computeAllCommoditiesContributionSAR(
  data: FinancialData,
  _sarPerUsd: number,
  simulatedPrices: SimulatedPriceMap,
  opts?: { asOf?: Date; zeroOutsideSession?: boolean },
): { valueSAR: number; dailyDeltaSAR: number } {
  const commodities = data.commodityHoldings ?? [];
  let valueSAR = 0;
  let dailyDeltaSAR = 0;
  for (const ch of commodities) {
    const sym = (ch.symbol || '').trim().toUpperCase();
    const px = lookupLiveQuoteForSymbol(simulatedPrices, sym);
    const rawSar =
      px && Number.isFinite(px.price) ? px.price * (ch.quantity ?? 0) : (ch.currentValue ?? 0);
    valueSAR += Number.isFinite(rawSar) ? rawSar : 0;
    dailyDeltaSAR += computeCommodityDailyPnLSar({
      symbol: sym,
      quantity: ch.quantity ?? 0,
      quote: px,
      asOf: opts?.asOf,
      zeroOutsideSession: opts?.zeroOutsideSession,
    });
  }
  return { valueSAR, dailyDeltaSAR };
}
