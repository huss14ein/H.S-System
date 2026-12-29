

import React, { useState, useEffect, useRef, useContext } from 'react';
import Header from './Header';
import { Page } from '../types';
import QuickActionsSidebar from './QuickActionsSidebar';
import CommandPalette from './CommandPalette';
import LiveAdvisorModal from './LiveAdvisorModal';
import PeriodFinancialReportModal from './reports/PeriodFinancialReportModal';
import { PERIOD_FINANCIAL_REPORT_EVENT } from '../utils/periodFinancialReportOpen';
import { OPEN_LIVE_ADVISOR_EVENT } from '../utils/openLiveAdvisor';
import { registerAiActionNavigator } from '../services/aiActionNavigate';
import { useTrackPageVisit } from '../context/SelfLearningContext';
import { useFinancialEnginesIntegration } from '../hooks/useFinancialEnginesIntegration';
import CrossEngineAlertsBanner from './CrossEngineAlertsBanner';
import FinancialDataHydrateBanner from './FinancialDataHydrateBanner';
import CanonicalMetricsExtendedBanner from './shared/CanonicalMetricsExtendedBanner';
import { DataContext } from '../context/DataContext';
import { AuthContext } from '../context/AuthContext';
import { useCurrency } from '../context/CurrencyContext';
import { useMarketQuoteMeta } from '../hooks/useMarketQuoteMeta';
import { supabase } from '../services/supabaseClient';
import { runAutoNetWorthSnapshotIfDue } from '../services/scheduledNetWorthSnapshot';
import { canAutoCaptureNetWorthSnapshot } from '../services/netWorthSnapshotReadiness';
import { useExtendedCanonicalMetrics } from '../hooks/useCanonicalFinancialMetrics';
import { useLiveQuotePrices } from '../hooks/useLiveQuotePrices';
import { scheduleIdleWork } from '../utils/runWhenIdle';
import { registerQuoteRefreshResume } from '../utils/navigationBridge';
import { NAV_TRANSITION_PAUSE_MS } from '../utils/backgroundWorkGate';
import { useBackgroundWorkInputPause } from '../hooks/useBackgroundWorkInputPause';
import { PageDeferredDataProvider } from '../context/PageDeferredDataContext';
import DeployFreshnessBanner from './DeployFreshnessBanner';
import DataLoadWarningBanner from './DataLoadWarningBanner';
import { APP_VERSION, getBuildSha } from '../utils/buildInfo';
import { useConsolidatedSourceHold } from './SourceInvestmentAuthorityPanel';

interface LayoutProps {
  children: React.ReactNode;
  activePage: Page;
  setActivePage: (page: Page) => void;
  triggerPageAction: (page: Page, action: string) => void;
  /** Deep-link into a page (e.g. Notifications → tasks tab) */
  triggerPageActionPair?: (page: Page, action: string) => void;
  /** Main column max width (Tailwind classes). Wider on data-heavy pages (Dashboard / Summary). */
  contentMaxClass?: string;
}

const Layout: React.FC<LayoutProps> = ({
  children,
  activePage,
  setActivePage,
  triggerPageAction,
  triggerPageActionPair,
  contentMaxClass = 'max-w-7xl',
}) => {
  useTrackPageVisit(activePage);
  useBackgroundWorkInputPause();
  const dataCtx = useContext(DataContext);
  const auth = useContext(AuthContext);
  const { held: sourceHeld } = useConsolidatedSourceHold();
  const aggregateHeld = sourceHeld || !dataCtx?.data || dataCtx.data.accounts.some(a=>a.currency!=='SAR');
  const { exchangeRate } = useCurrency();
  const {
    isRefreshing,
    hasQueuedPriceRefresh,
    notifyQueuedPriceRefresh,
    isManualRefreshSession,
    symbolQuoteUpdatedAt,
    isLive,
  } = useMarketQuoteMeta();

  const quoteMetaRef = useRef({
    isRefreshing,
    hasQueuedPriceRefresh,
    notifyQueuedPriceRefresh,
    isManualRefreshSession,
  });
  quoteMetaRef.current = {
    isRefreshing,
    hasQueuedPriceRefresh,
    notifyQueuedPriceRefresh,
    isManualRefreshSession,
  };

  useEffect(() => {
    registerQuoteRefreshResume(() => {
      setTimeout(() => {
        const m = quoteMetaRef.current;
        if (m.isRefreshing || m.hasQueuedPriceRefresh() || m.isManualRefreshSession()) {
          m.notifyQueuedPriceRefresh();
        }
      }, NAV_TRANSITION_PAUSE_MS + 32);
    });
    return () => registerQuoteRefreshResume(null);
  }, []);

  const [isCommandPaletteOpen, setIsCommandPaletteOpen] = useState(false);
  const [isLiveAdvisorOpen, setIsLiveAdvisorOpen] = useState(false);
  const [isPeriodReportOpen, setIsPeriodReportOpen] = useState(false);
  const mainContentRef = useRef<HTMLElement>(null);
  const { ready, analysis, actionQueue } = useFinancialEnginesIntegration({ eager: false });
  const { headline, extendedReady } = useExtendedCanonicalMetrics();

  useEffect(() => {
    const open = () => setIsPeriodReportOpen(true);
    window.addEventListener(PERIOD_FINANCIAL_REPORT_EVENT, open);
    return () => window.removeEventListener(PERIOD_FINANCIAL_REPORT_EVENT, open);
  }, []);

  useEffect(() => {
    const open = () => setIsLiveAdvisorOpen(true);
    window.addEventListener(OPEN_LIVE_ADVISOR_EVENT, open);
    return () => window.removeEventListener(OPEN_LIVE_ADVISOR_EVENT, open);
  }, []);

  useEffect(() => {
    registerAiActionNavigator({ setActivePage, triggerPageAction });
    return () => registerAiActionNavigator(null);
  }, [setActivePage, triggerPageAction]);

  const liveQuotePrices = useLiveQuotePrices();

  const skipToMainContent = () => {
    mainContentRef.current?.focus();
    mainContentRef.current?.scrollIntoView({ block: 'start' });
  };

  useEffect(() => {
    const uid = auth?.user?.id;
    const data = dataCtx?.data;
    if (!uid || !auth?.isAdmin || aggregateHeld || !data || !dataCtx.getAvailableCashForAccount) return;

    const snapshotReady = canAutoCaptureNetWorthSnapshot({
      showHydrateBanner: dataCtx.showHydrateBanner,
      isRefreshing,
      hasQueuedPriceRefresh,
      symbolQuoteUpdatedAt,
      isLive,
      data,
      metricsExtendedReady: extendedReady,
      getAvailableCashForAccount: dataCtx.getAvailableCashForAccount,
    });
    if (!snapshotReady) return;

    return scheduleIdleWork(() => {
      void runAutoNetWorthSnapshotIfDue({
        userId: uid,
        data,
        headline,
        exchangeRate: headline?.sarPerUsd ?? exchangeRate,
        getAvailableCashForAccount: dataCtx.getAvailableCashForAccount,
        simulatedPrices: liveQuotePrices,
        supabase,
        metricsExtendedReady: extendedReady,
        snapshotReadiness: {
          showHydrateBanner: dataCtx.showHydrateBanner,
          isRefreshing,
          hasQueuedPriceRefresh,
          symbolQuoteUpdatedAt,
          isLive,
          metricsExtendedReady: extendedReady,
          getAvailableCashForAccount: dataCtx.getAvailableCashForAccount,
        },
      });
    }, 500);
  }, [
    auth?.user?.id,
    auth?.isAdmin,
    aggregateHeld,
    dataCtx?.showHydrateBanner,
    dataCtx?.data,
    dataCtx?.getAvailableCashForAccount,
    exchangeRate,
    liveQuotePrices,
    headline,
    extendedReady,
    isRefreshing,
    hasQueuedPriceRefresh,
    symbolQuoteUpdatedAt,
    isLive,
  ]);

  useEffect(() => {
    const handleKeyDown = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key === 'k') {
        event.preventDefault();
        setIsCommandPaletteOpen((prev) => !prev);
      }
    };

    window.addEventListener('keydown', handleKeyDown);
    return () => {
      window.removeEventListener('keydown', handleKeyDown);
    };
  }, []);

  return (
    <div className="min-h-screen bg-gradient-to-b from-slate-50 to-slate-100/60 text-gray-800 flex flex-col">
      <a
        href="#main-content"
        onClick={(event) => {
          event.preventDefault();
          skipToMainContent();
        }}
        className="sr-only focus:not-sr-only focus:absolute focus:left-4 focus:top-4 focus:z-50 bg-white border border-slate-300 px-3 py-2 rounded-lg text-sm"
      >
        Skip to main content
      </a>
      <Header
        activePage={activePage}
        setActivePage={setActivePage}
        onOpenLiveAdvisor={() => setIsLiveAdvisorOpen(true)}
        onOpenCommandPalette={() => setIsCommandPaletteOpen(true)}
        triggerPageActionPair={triggerPageActionPair}
      />

      <main
        ref={mainContentRef}
        id="main-content"
        tabIndex={-1}
        aria-label="Main content"
        className="flex-1 overflow-y-auto overflow-x-hidden p-3 sm:p-6 lg:p-8 w-full"
      >
        <div className={`${contentMaxClass} mx-auto w-full animate-fadeIn min-w-0`}>
          <FinancialDataHydrateBanner />
          {!aggregateHeld && <CanonicalMetricsExtendedBanner />}
          <DeployFreshnessBanner />
          <DataLoadWarningBanner />
          {aggregateHeld ? <div role="status" className="mb-4 rounded-xl border border-amber-200 bg-amber-50 py-2.5 px-4 text-sm text-amber-950">Combined financial signals are held until source coverage and currency are verified. Reviewed account and source tools remain available.</div> : ready && (
            <CrossEngineAlertsBanner
              ready={ready}
              analysis={analysis ?? undefined}
              actionQueue={actionQueue}
              setActivePage={setActivePage}
              triggerPageAction={triggerPageAction}
            />
          )}
          <PageDeferredDataProvider>{children}</PageDeferredDataProvider>
          <p className="mt-10 pt-4 border-t border-slate-200/80 text-[10px] text-slate-400 text-center" aria-hidden>
            Finova {APP_VERSION} · build {getBuildSha()}
          </p>
        </div>
      </main>

      <QuickActionsSidebar onAction={triggerPageAction} />

      <CommandPalette
        isOpen={isCommandPaletteOpen}
        setIsOpen={setIsCommandPaletteOpen}
        setActivePage={setActivePage}
        triggerPageAction={triggerPageAction}
        onOpenLiveAdvisor={() => {
          setIsCommandPaletteOpen(false);
          setIsLiveAdvisorOpen(true);
        }}
        onOpenPeriodFinancialReport={() => {
          setIsCommandPaletteOpen(false);
          setIsPeriodReportOpen(true);
        }}
      />

      <LiveAdvisorModal
        isOpen={isLiveAdvisorOpen}
        onClose={() => setIsLiveAdvisorOpen(false)}
      />

      <PeriodFinancialReportModal
        isOpen={isPeriodReportOpen}
        onClose={() => setIsPeriodReportOpen(false)}
        onNavigate={(page, action) => {
          setIsPeriodReportOpen(false);
          setActivePage(page as Page);
          if (action) triggerPageAction(page as Page, action);
        }}
      />
    </div>
  );
};

export default Layout;
