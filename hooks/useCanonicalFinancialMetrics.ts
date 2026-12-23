import { useContext, useMemo } from 'react';
import { DataContext } from '../context/DataContext';
import { useCurrency } from '../context/CurrencyContext';
import { useMarketPrices } from '../context/MarketDataContext';
import { useCanonicalFinancialMetricsContext } from '../context/CanonicalFinancialMetricsContext';
import type { FinancialData } from '../types';
import { createBrokerCashSnapshotLookup } from '../services/investmentCashLedger';
import { resolveSarPerUsd } from '../utils/currencyMath';
import { useDebouncedValue } from './useDebouncedValue';
import { useHydrateSarPerUsdDailySeries } from './useHydrateSarPerUsdDailySeries';
import type { DashboardCanonicalMetrics } from '../services/canonicalFinancialMetrics';
import { pickDashboardCanonicalMetrics } from '../services/canonicalFinancialMetrics';
import type { SimulatedPriceMap } from '../services/investmentPlatformCardMetrics';
import {
  buildCanonicalFinancialMetricsResult,
  type UseCanonicalFinancialMetricsResult,
} from './canonicalFinancialMetricsBundle';

export type { CanonicalFinancialMetrics } from '../services/canonicalFinancialMetrics';
export type { UseCanonicalFinancialMetricsResult } from './canonicalFinancialMetricsBundle';
export { buildCanonicalFinancialMetricsResult } from './canonicalFinancialMetricsBundle';
export {
  headlineInvestmentsBucketSar,
  pickHeadlineInvestmentsExposureSar,
  pickHeadlineInvestmentExposure,
  hasHeadlineInvestmentKpis,
  buildInvestmentsHeadlineKpiRow,
  presentHeadlineInvestmentGrowth,
  headlineKpiMathIsConsistent,
  pickDashboardRoiDecimal,
  pickInvestmentsTotalSar,
  pickCommoditiesValueSar,
  pickSukukPositionsValueSar,
  pickSukukAssetsValueSar,
  pickPlatformsRollupSar,
  pickInvestableCashTotalSar,
  pickWealthSummary,
} from '../services/extendedMetricsPresentation';

/**
 * Quote map used for headline KPIs, exports, and reconciliation — same 250ms debounce as
 * `CanonicalFinancialMetricsProvider` (not raw live ticks). Use `useLiveQuotePrices()` for holdings cells.
 * Always call the same hooks (Rules of Hooks) — prefer shell map when the provider is mounted.
 */
export function useCanonicalSimulatedPrices(): SimulatedPriceMap {
  const shell = useCanonicalFinancialMetricsContext();
  const { simulatedPrices } = useMarketPrices();
  const debounced = useDebouncedValue(simulatedPrices, 250);
  return shell?.full.simulatedPrices ?? debounced;
}

/** Alias — KPI quote map from the canonical metrics bundle. */
export function useKpiQuotePrices(): SimulatedPriceMap {
  return useCanonicalSimulatedPrices();
}

/**
 * Headline SAR/USD spot only (hydrates daily FX series). Use in Header / notifications
 * instead of the full canonical bundle so quote ticks do not block the UI thread.
 */
export function useCanonicalSpotFx(): number {
  const ctx = useContext(DataContext);
  const data = ctx?.data ?? null;
  const { exchangeRate } = useCurrency();
  useHydrateSarPerUsdDailySeries(data, exchangeRate);
  return useMemo(() => {
    if (!data) return exchangeRate;
    return resolveSarPerUsd(data, exchangeRate);
  }, [data, exchangeRate]);
}

/** Isolated renders / unit tests without AuthenticatedAppShell. */
export function useCanonicalFinancialMetricsLocal(options?: {
  /** When true, skip expensive compute (shell provider already owns the bundle). */
  skip?: boolean;
}): UseCanonicalFinancialMetricsResult {
  const skip = options?.skip === true;
  const ctx = useContext(DataContext);
  const data = skip ? null : (ctx?.data ?? null);
  const showHydrateBanner = skip ? true : (ctx?.showHydrateBanner ?? false);
  const getAvailableCashForAccount = useMemo(() => data ? createBrokerCashSnapshotLookup(data.accounts ?? []) : undefined, [data]);
  const { exchangeRate } = useCurrency();
  const { simulatedPrices } = useMarketPrices();
  const debouncedPrices = useDebouncedValue(simulatedPrices, 250);
  useHydrateSarPerUsdDailySeries(data, exchangeRate);

  return useMemo(
    () =>
      buildCanonicalFinancialMetricsResult({
        data,
        exchangeRate,
        getAvailableCashForAccount,
        debouncedPrices,
        showHydrateBanner,
      }),
    [data, exchangeRate, getAvailableCashForAccount, debouncedPrices, showHydrateBanner],
  );
}

/** Canonical personal NW + KPI — reads shell provider (one compute per quote tick). */
export function useCanonicalFinancialMetrics(): UseCanonicalFinancialMetricsResult {
  const shell = useCanonicalFinancialMetricsContext();
  const local = useCanonicalFinancialMetricsLocal({ skip: !!shell });
  return shell?.full ?? local;
}

/** Isolated dashboard metrics without shell provider. */
export function useDashboardCanonicalMetricsLocal(options?: {
  skip?: boolean;
}): DashboardCanonicalMetrics & {
  data: FinancialData | null;
  exchangeRate: number;
  simulatedPrices: Record<string, { price: number; change?: number; changePercent?: number }>;
  getAvailableCashForAccount?: (accountId: string) => { SAR: number; USD: number };
} {
  const skip = options?.skip === true;
  const ctx = useContext(DataContext);
  const data = skip ? null : (ctx?.data ?? null);
  const showHydrateBanner = skip ? true : (ctx?.showHydrateBanner ?? false);
  const getAvailableCashForAccount = useMemo(() => data ? createBrokerCashSnapshotLookup(data.accounts ?? []) : undefined, [data]);
  const { exchangeRate } = useCurrency();
  const { simulatedPrices } = useMarketPrices();
  const debouncedPrices = useDebouncedValue(simulatedPrices, 250);
  useHydrateSarPerUsdDailySeries(data, exchangeRate);

  return useMemo(() => {
    const full = buildCanonicalFinancialMetricsResult({
      data,
      exchangeRate,
      getAvailableCashForAccount,
      debouncedPrices,
      showHydrateBanner,
    });
    return {
      data,
      exchangeRate,
      simulatedPrices: debouncedPrices,
      getAvailableCashForAccount,
      ...pickDashboardCanonicalMetrics(full),
    };
  }, [data, exchangeRate, getAvailableCashForAccount, debouncedPrices, showHydrateBanner]);
}

/** Dashboard-weight metrics — reads shell provider when available. */
export function useDashboardCanonicalMetrics(): DashboardCanonicalMetrics & {
  data: FinancialData | null;
  exchangeRate: number;
  simulatedPrices: Record<string, { price: number; change?: number; changePercent?: number }>;
  getAvailableCashForAccount?: (accountId: string) => { SAR: number; USD: number };
} {
  const shell = useCanonicalFinancialMetricsContext();
  const local = useDashboardCanonicalMetricsLocal({ skip: !!shell });
  return shell?.dashboard ?? local;
}

/** True when phase-2 wealth summary, allocation, and live investment ROI are merged. */
export function useExtendedMetricsReady(): boolean {
  const ctx = useContext(DataContext);
  const metrics = useCanonicalFinancialMetrics();
  return metrics.metricsExtendedReady && !(ctx?.showHydrateBanner) && !!ctx?.data;
}

/** Canonical bundle + consistent extended/hydrate gates for wealth surfaces. */
export function useExtendedCanonicalMetrics(): UseCanonicalFinancialMetricsResult & {
  extendedReady: boolean;
  showHydrateBanner: boolean;
} {
  const ctx = useContext(DataContext);
  const metrics = useCanonicalFinancialMetrics();
  const showHydrateBanner = ctx?.showHydrateBanner ?? false;
  const extendedReady = metrics.metricsExtendedReady && !showHydrateBanner && !!ctx?.data;
  return { ...metrics, extendedReady, showHydrateBanner };
}
