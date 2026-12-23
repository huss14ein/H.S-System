import type { FinancialData } from '../types';
import {
  computeCanonicalFinancialMetrics,
  buildFastCanonicalFinancialMetrics,
  pickDashboardCanonicalMetrics,
  type CanonicalFinancialMetrics,
} from '../services/canonicalFinancialMetrics';
import type { SimulatedPriceMap } from '../services/investmentPlatformCardMetrics';
import {
  buildHeadlineInvestmentAllocationSlices,
  rescaleHeadlineInvestmentAllocation,
} from '../services/headlineInvestmentAllocation';

export type UseCanonicalFinancialMetricsResult = CanonicalFinancialMetrics & {
  data: FinancialData | null;
  exchangeRate: number;
  simulatedPrices: SimulatedPriceMap;
  getAvailableCashForAccount?: (accountId: string) => { SAR: number; USD: number };
  buckets: CanonicalFinancialMetrics['headline']['buckets'];
  platformsRollupSar: number;
  commoditiesValueSar: number;
  sukukPositionsValueSar: number;
  /** True once phase-2 wealth summary / allocation has been merged. */
  metricsExtendedReady: boolean;
};

function wrapMetricsResult(
  args: {
    data: FinancialData | null;
    exchangeRate: number;
    getAvailableCashForAccount?: (accountId: string) => { SAR: number; USD: number };
    debouncedPrices: SimulatedPriceMap;
    showHydrateBanner: boolean;
  },
  metrics: CanonicalFinancialMetrics,
  metricsExtendedReady: boolean,
): UseCanonicalFinancialMetricsResult {
  const { data, exchangeRate, getAvailableCashForAccount, debouncedPrices } = args;
  const parts = metrics.investmentExposure
    ? {
        totalExposureSar: metrics.investmentExposure.totalExposureSar,
        platformsRollupSar: metrics.investmentExposure.platformsRollupSar,
        commoditiesValueSar: metrics.investmentExposure.commoditiesValueSar,
        sukukPositionsValueSar: metrics.investmentExposure.sukukPositionsValueSar,
      }
    : metrics.headlineExposureParts;
  return {
    data,
    exchangeRate,
    simulatedPrices: debouncedPrices,
    getAvailableCashForAccount,
    ...metrics,
    buckets: metrics.headline.buckets,
    platformsRollupSar: parts.platformsRollupSar,
    commoditiesValueSar: parts.commoditiesValueSar,
    sukukPositionsValueSar: parts.sukukPositionsValueSar,
    metricsExtendedReady,
  };
}

export function buildFastCanonicalFinancialMetricsResult(args: {
  data: FinancialData | null;
  exchangeRate: number;
  getAvailableCashForAccount?: (accountId: string) => { SAR: number; USD: number };
  debouncedPrices: SimulatedPriceMap;
  showHydrateBanner: boolean;
}): UseCanonicalFinancialMetricsResult {
  const { data, exchangeRate, getAvailableCashForAccount, debouncedPrices, showHydrateBanner } = args;
  const metrics = buildFastCanonicalFinancialMetrics({
    data: showHydrateBanner ? null : data,
    exchangeRate,
    getAvailableCashForAccount: showHydrateBanner ? undefined : getAvailableCashForAccount,
    simulatedPrices: showHydrateBanner ? {} : debouncedPrices,
  });
  return wrapMetricsResult(args, metrics, false);
}

export function buildFromCanonicalMetrics(
  args: {
    data: FinancialData | null;
    exchangeRate: number;
    getAvailableCashForAccount?: (accountId: string) => { SAR: number; USD: number };
    debouncedPrices: SimulatedPriceMap;
    showHydrateBanner: boolean;
  },
  metrics: CanonicalFinancialMetrics,
  metricsExtendedReady: boolean,
): UseCanonicalFinancialMetricsResult {
  return wrapMetricsResult(args, metrics, metricsExtendedReady);
}

export function buildCanonicalFinancialMetricsResult(args: {
  data: FinancialData | null;
  exchangeRate: number;
  getAvailableCashForAccount?: (accountId: string) => { SAR: number; USD: number };
  debouncedPrices: SimulatedPriceMap;
  showHydrateBanner: boolean;
}): UseCanonicalFinancialMetricsResult {
  const { data, exchangeRate, getAvailableCashForAccount, debouncedPrices, showHydrateBanner } = args;
  const metrics = computeCanonicalFinancialMetrics({
    data: showHydrateBanner ? null : data,
    exchangeRate,
    getAvailableCashForAccount: showHydrateBanner ? undefined : getAvailableCashForAccount,
    simulatedPrices: showHydrateBanner ? {} : debouncedPrices,
  });
  return wrapMetricsResult(args, metrics, true);
}

/**
 * Phase-2 async metrics (wealth summary) can lag behind quote ticks.
 * Always overlay the fast sync tier so live prices reach every page.
 *
 * Allocation charts are rebuilt from live holdings + quotes (not merely rescaled).
 * Rescale-only left equity rows missing when phase-2 was built before holdings had
 * a markable value, then live quotes raised platforms rollup — Cash/Commodities/Sukuk
 * absorbed the stock share of the total across Overview, Dashboard, and Analytics.
 */
export function overlayLiveQuoteTierOntoExtendedMetrics(
  extended: UseCanonicalFinancialMetricsResult,
  live: UseCanonicalFinancialMetricsResult,
): UseCanonicalFinancialMetricsResult {
  const investmentExposure = live.investmentExposure ?? extended.investmentExposure;
  const headlineExposureParts = investmentExposure
    ? {
        totalExposureSar: investmentExposure.totalExposureSar,
        platformsRollupSar: investmentExposure.platformsRollupSar,
        commoditiesValueSar: investmentExposure.commoditiesValueSar,
        sukukPositionsValueSar: investmentExposure.sukukPositionsValueSar,
      }
    : live.headlineExposureParts;
  const hasExtendedAlloc =
    extended.investmentAllocation.portfolioAllocation.length > 0 ||
    extended.investmentAllocation.assetClassAllocation.length > 0;
  const investmentAllocation =
    live.data != null
      ? buildHeadlineInvestmentAllocationSlices(
          live.data,
          headlineExposureParts,
          live.sarPerUsd,
          live.investableCashTotalSar,
          live.simulatedPrices,
        )
      : hasExtendedAlloc
        ? rescaleHeadlineInvestmentAllocation(extended.investmentAllocation, headlineExposureParts)
        : live.investmentAllocation;
  // Phase 2 reports must never be compared or exported against a newer
  // phase 1 snapshot. In particular, a live mutable cash callback once
  // allowed the broker cash slice to differ while every other slice matched.
  const sameSnapshot = extended.metricsExtendedReady &&
    extended.data === live.data &&
    extended.exchangeRate === live.exchangeRate &&
    extended.getAvailableCashForAccount === live.getAvailableCashForAccount &&
    extended.simulatedPrices === live.simulatedPrices &&
    extended.netWorth === live.netWorth;
  return {
    ...extended,
    data: live.data,
    exchangeRate: live.exchangeRate,
    getAvailableCashForAccount: live.getAvailableCashForAccount,
    wealthSummary: sameSnapshot ? extended.wealthSummary : null,
    salaryInvestment: sameSnapshot ? extended.salaryInvestment : null,
    simulatedPrices: live.simulatedPrices,
    headline: live.headline,
    breakdown: live.breakdown,
    kpiSnapshot: live.kpiSnapshot,
    todaySnapshot: live.todaySnapshot,
    netWorth: live.netWorth,
    liquidCashSar: live.liquidCashSar,
    availableLiquiditySar: live.availableLiquiditySar,
    reservedLiquiditySar: live.reservedLiquiditySar,
    emergencyFundFloorSar: live.emergencyFundFloorSar,
    rewardsSar: live.rewardsSar,
    sarPerUsd: live.sarPerUsd,
    nwOptions: live.nwOptions,
    investmentExposure,
    investmentsTotalSar: investmentExposure?.totalExposureSar ?? live.investmentsTotalSar,
    headlineExposureParts,
    investmentAllocation,
    platformsRollupSar: headlineExposureParts.platformsRollupSar,
    commoditiesValueSar: headlineExposureParts.commoditiesValueSar,
    sukukPositionsValueSar: headlineExposureParts.sukukPositionsValueSar,
    buckets: live.buckets,
    metricsExtendedReady: sameSnapshot,
  };
}

/** Derive dashboard bundle from full canonical metrics (avoids duplicate headline/KPI compute). */
export function pickDashboardFromMetricsResult(
  full: UseCanonicalFinancialMetricsResult,
): ReturnType<typeof pickDashboardCanonicalMetrics> & {
  data: FinancialData | null;
  exchangeRate: number;
  simulatedPrices: SimulatedPriceMap;
  getAvailableCashForAccount?: UseCanonicalFinancialMetricsResult['getAvailableCashForAccount'];
} {
  return {
    ...pickDashboardCanonicalMetrics(full),
    data: full.data,
    exchangeRate: full.exchangeRate,
    simulatedPrices: full.simulatedPrices,
    getAvailableCashForAccount: full.getAvailableCashForAccount,
  };
}
