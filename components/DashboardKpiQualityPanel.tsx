import React, { useContext, useMemo, useEffect, useState } from 'react';
import SectionCard from './SectionCard';
import { DataContext } from '../context/DataContext';
import { AuthContext } from '../context/AuthContext';
import { useFormatCurrency } from '../hooks/useFormatCurrency';
import { useEmergencyFund } from '../hooks/useEmergencyFund';
import { reconcileDashboardVsSummaryKpis } from '../services/kpiReconciliation';
import { useExtendedCanonicalMetrics, pickWealthSummary } from '../hooks/useCanonicalFinancialMetrics';
import { ExtendedMetricGate } from './shared/ExtendedMetricGate';
import { computeDashboardValidationWarnings } from '../services/dashboardKpiSnapshot';
import { listRecentKpiReconciliationDrift, type KpiDriftEvent } from '../services/kpiDriftTelemetry';
import { useDashboardReconciliationPrefs } from '../hooks/useDashboardReconciliationPrefs';
import { portfolioUsesFifoLedger } from '../services/portfolioPeriodPnL';

/**
 * Dashboard validation, KPI reconciliation, and drift diagnostics — shown on System & APIs Health.
 */
const DashboardKpiQualityPanel: React.FC = () => {
    const { data } = useContext(DataContext)!;
    const auth = useContext(AuthContext);
    const { formatCurrencyString } = useFormatCurrency();
    const emergencyFund = useEmergencyFund(data);
    const { strictReconciliationMode, setStrictReconciliationMode, hardBlockOnMismatch, setHardBlockOnMismatch } =
        useDashboardReconciliationPrefs(auth?.user?.id);

    const metrics = useExtendedCanonicalMetrics();
    const { kpiSnapshot, extendedReady } = metrics;
    const summaryModelForReconciliation = pickWealthSummary(metrics, extendedReady);

    const dashboardValidationWarnings = useMemo(
        () => computeDashboardValidationWarnings(data, kpiSnapshot),
        [data, kpiSnapshot],
    );

    const summaryMonthlyKpisForReconciliation = useMemo(() => {
        if (!summaryModelForReconciliation) return null;
        return summaryModelForReconciliation.monthlyReportFinancialKpis;
    }, [summaryModelForReconciliation]);

    const kpiReconciliation = useMemo(() => {
        if (!summaryModelForReconciliation || !summaryMonthlyKpisForReconciliation || !kpiSnapshot) return null;
        return reconcileDashboardVsSummaryKpis({
            dashboard: {
                netWorth: kpiSnapshot.netWorth,
                monthlyPnL: kpiSnapshot.monthlyPnL,
                budgetVariance: kpiSnapshot.budgetVariance,
                roi: kpiSnapshot.headlineInvestmentExposure?.roiDecimal ?? null,
                roiQuality: kpiSnapshot.headlineInvestmentExposure?.roiQuality,
                emergencyFundMonths: Number(emergencyFund.monthsCovered ?? 0),
            },
            summaryMetrics: summaryModelForReconciliation.financialMetricsWithEf,
            summaryMonthlyExtras: summaryMonthlyKpisForReconciliation,
        });
    }, [summaryModelForReconciliation, summaryMonthlyKpisForReconciliation, kpiSnapshot, emergencyFund.monthsCovered]);

    const [recentDriftEvents, setRecentDriftEvents] = useState<KpiDriftEvent[]>([]);
    const [isDriftEventsLoading, setIsDriftEventsLoading] = useState(false);

    useEffect(() => {
        let cancelled = false;
        const loadDriftEvents = async () => {
            setIsDriftEventsLoading(true);
            const events = await listRecentKpiReconciliationDrift(6);
            if (!cancelled) {
                setRecentDriftEvents(events);
                setIsDriftEventsLoading(false);
            }
        };
        void loadDriftEvents();
        const timer = window.setInterval(() => {
            void loadDriftEvents();
        }, 60000);
        return () => {
            cancelled = true;
            window.clearInterval(timer);
        };
    }, [auth?.user?.id, strictReconciliationMode, hardBlockOnMismatch, kpiReconciliation?.mismatchCount]);

    const fifoLedgerDiagnostics = useMemo(() => {
        const lots = data?.investmentCostLots ?? [];
        const portfolios = data?.personalInvestments ?? data?.investments ?? [];
        const fifoCount = portfolios.filter((p) => portfolioUsesFifoLedger(lots, p.id)).length;
        return { fifoCount, portfolioCount: portfolios.length, lotCount: lots.length };
    }, [data?.investmentCostLots, data?.personalInvestments, data?.investments]);

    if (!data) return null;

    return (
        <div className="space-y-4">
            <h2 className="text-lg font-semibold text-slate-800">Dashboard data quality and KPI checks</h2>
            <p className="text-xs text-slate-600">
                Validation and reconciliation tools were moved here so the main dashboard stays focused on decisions. Strict mode and hard-block
                prefs still apply to KPI cards on the Dashboard.
            </p>

            {dashboardValidationWarnings.length > 0 && (
                <SectionCard title="Dashboard validation checks" collapsible collapsibleSummary="Data quality and wiring checks" defaultExpanded>
                    <ul className="space-y-1 text-xs text-amber-800">
                        {dashboardValidationWarnings.slice(0, 12).map((w, i) => (
                            <li key={`warn-${i}`}>- {w}</li>
                        ))}
                    </ul>
                </SectionCard>
            )}

            <div
                className={`rounded-xl border p-3 ${strictReconciliationMode && kpiReconciliation && !kpiReconciliation.ok ? 'border-red-300 bg-red-50' : 'border-slate-200 bg-slate-50'}`}
            >
                <div className="flex flex-wrap items-center justify-between gap-2">
                    <div>
                        <p className="text-sm font-semibold text-slate-900">KPI reconciliation mode</p>
                        <p className="text-xs text-slate-600">Strict cross-check: Dashboard vs Summary for shared KPI formulas.</p>
                    </div>
                    <label className="inline-flex items-center gap-2 text-xs text-slate-700 cursor-pointer">
                        <input
                            type="checkbox"
                            checked={strictReconciliationMode}
                            onChange={(e) => setStrictReconciliationMode(e.target.checked)}
                            className="rounded border-slate-300 text-primary focus:ring-primary"
                        />
                        Strict mode
                    </label>
                    <label className="inline-flex items-center gap-2 text-xs text-slate-700 cursor-pointer">
                        <input
                            type="checkbox"
                            checked={hardBlockOnMismatch}
                            onChange={(e) => setHardBlockOnMismatch(e.target.checked)}
                            className="rounded border-slate-300 text-primary focus:ring-primary"
                        />
                        Hard block on mismatch
                    </label>
                </div>
                {extendedReady && kpiReconciliation && (
                    <>
                        <p className={`mt-2 text-xs font-medium ${kpiReconciliation.ok ? 'text-emerald-700' : 'text-red-700'}`}>
                            {kpiReconciliation.ok
                                ? (kpiReconciliation.unavailableCount ? 'Available KPIs are within thresholds; investment ROI unavailable.' : 'All reconciled KPIs are within thresholds.')
                                : `${kpiReconciliation.mismatchCount} KPI mismatch(es) detected automatically.`}
                        </p>
                        <div className="mt-2 space-y-1.5">
                            {kpiReconciliation.rows.map((r) => (
                                <div
                                    key={r.key}
                                    className={`rounded-md border px-2.5 py-1.5 text-xs ${r.withinThreshold ? 'border-emerald-200 bg-emerald-50 text-emerald-800' : 'border-red-200 bg-red-50 text-red-800'}`}
                                >
                                    <span className="font-semibold">{r.label}:</span>{' '}
                                    Dashboard{' '}
                                    {r.key === 'investmentRoi'
                                        ? `${(r.dashboardValue * 100).toFixed(2)}%`
                                        : r.key === 'emergencyFundMonths'
                                          ? `${r.dashboardValue.toFixed(2)} mo`
                                          : formatCurrencyString(r.dashboardValue, { digits: 2 })}{' '}
                                    vs Summary{' '}
                                    {r.key === 'investmentRoi'
                                        ? `${(r.summaryValue * 100).toFixed(2)}%`
                                        : r.key === 'emergencyFundMonths'
                                          ? `${r.summaryValue.toFixed(2)} mo`
                                          : formatCurrencyString(r.summaryValue, { digits: 2 })}{' '}
                                    (delta{' '}
                                    {r.key === 'investmentRoi'
                                        ? `${(r.deltaAbs * 100).toFixed(2)}%`
                                        : r.key === 'emergencyFundMonths'
                                          ? `${r.deltaAbs.toFixed(2)} mo`
                                          : formatCurrencyString(r.deltaAbs, { digits: 2 })}
                                    , {(r.deltaPct * 100).toFixed(2)}%)
                                </div>
                            ))}
                        </div>
                    </>
                )}
                {!extendedReady && (
                    <ExtendedMetricGate ready={false} compact className="mt-2 border-0 bg-transparent" />
                )}
            </div>

            <div className="rounded-xl border border-slate-200 bg-white p-3">
                <div className="flex items-center justify-between gap-2">
                    <div>
                        <p className="text-sm font-semibold text-slate-900">KPI reconciliation drift (Dashboard)</p>
                        <p className="text-xs text-slate-600">Recent telemetry when strict mode finds mismatches</p>
                    </div>
                    {recentDriftEvents.length > 0 && (
                        <span
                            className={`text-xs font-semibold px-2 py-1 rounded-full ${recentDriftEvents.some((e) => e.mismatchCount > 0) ? 'bg-amber-100 text-amber-800' : 'bg-emerald-100 text-emerald-800'}`}
                        >
                            {recentDriftEvents.some((e) => e.mismatchCount > 0) ? 'Attention' : 'Healthy'}
                        </span>
                    )}
                </div>
                {isDriftEventsLoading ? (
                    <p className="mt-2 text-xs text-slate-500">Loading diagnostics…</p>
                ) : recentDriftEvents.length === 0 ? (
                    <p className="mt-2 text-xs text-slate-500">No recent drift events logged.</p>
                ) : (
                    <div className="mt-2 space-y-1.5">
                        {recentDriftEvents.map((event, idx) => (
                            <div
                                key={`${event.at}-${idx}`}
                                className={`rounded-md border px-2.5 py-1.5 text-xs ${event.mismatchCount > 0 ? 'border-amber-200 bg-amber-50 text-amber-900' : 'border-emerald-200 bg-emerald-50 text-emerald-900'}`}
                            >
                                <div className="flex flex-wrap items-center justify-between gap-2">
                                    <span className="font-medium">
                                        {new Date(event.at).toLocaleString()} • {event.page}
                                    </span>
                                    <span>
                                        mismatches: <strong>{event.mismatchCount}</strong>
                                    </span>
                                </div>
                                <div className="mt-0.5 text-[11px]">
                                    mode: {event.strictMode ? 'strict' : 'normal'} / {event.hardBlock ? 'hard-block' : 'warn-only'}
                                    {event.keys.length > 0 ? ` • keys: ${event.keys.join(', ')}` : ''}
                                </div>
                            </div>
                        ))}
                    </div>
                )}
            </div>

            <div className="rounded-xl border border-slate-200 bg-white p-3">
                <p className="text-sm font-semibold text-slate-900">Portfolio period P/L — FIFO ledger</p>
                <p className="mt-1 text-xs text-slate-600">
                    Realized sell P/L uses FIFO cost lots when{' '}
                    <code className="text-[11px]">investment_cost_lots</code> exist; otherwise weighted-average replay.
                </p>
                <p className="mt-2 text-xs text-slate-700">
                    {fifoLedgerDiagnostics.fifoCount} of {fifoLedgerDiagnostics.portfolioCount} portfolio(s) on FIFO path
                    ({fifoLedgerDiagnostics.lotCount} open lot row(s) hydrated).
                </p>
            </div>

        </div>
    );
};

export default DashboardKpiQualityPanel;
