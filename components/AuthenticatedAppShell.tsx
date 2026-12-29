import {SourceHeldWealthContent} from './SourceInvestmentAuthorityPanel';
import React, { useState, useCallback, useEffect, useRef, startTransition } from 'react';
import Layout from './Layout';
import { Page } from '../types';
import { DataProvider } from '../context/DataContext';
import { CurrencyProvider } from '../context/CurrencyContext';
import ExchangeRateSync from './ExchangeRateSync';
import { MarketDataProvider } from '../context/MarketDataContext';
import { NotificationsProvider } from '../context/NotificationsContext';
import { TodosProvider } from '../context/TodosContext';
import MarketSimulator from './MarketSimulator';
import { AiProvider } from '../context/AiContext';
import AppErrorBoundary from './AppErrorBoundary';
import PageRouteSuspense from './PageRouteSuspense';
import { StatementProcessingProvider } from '../context/StatementProcessingContext';
import { AIProvider } from '../context/TransactionAIContext';
import { ReconciliationProvider } from '../context/ReconciliationContext';
import { MultiBankProvider } from '../context/MultiBankContext';
import { PrivacyProvider } from '../context/PrivacyContext';
import { ToastProvider } from '../context/ToastContext';
import { ConfirmActionProvider } from '../hooks/useConfirmAction';
import { SelfLearningProvider } from '../context/SelfLearningContext';
import { PAGE_DISPLAY_NAMES, INVESTMENT_SUB_NAV_PAGE_NAMES } from '../constants';
import { PAGE_MODULES, prefetchCommonPagesIdle, prefetchPage, resolveShellPage } from '../utils/lazyPages';
import { pauseBackgroundWork, NAV_TRANSITION_PAUSE_MS } from '../utils/backgroundWorkGate';
import { scheduleIdleWork } from '../utils/runWhenIdle';
import { resumeQuoteRefreshAfterNav } from '../utils/navigationBridge';
import { CanonicalFinancialMetricsProvider } from '../context/CanonicalFinancialMetricsContext';
import { AnalyticsWorkspaceProvider } from '../context/AnalyticsWorkspaceContext';
import { MetricPassportProvider } from '../context/MetricPassportContext';
import { LanguageProvider } from '../context/LanguageContext';
import { PerformanceProvider } from '../context/PerformanceContext';

const VALID_PAGES: Page[] = [
  'Dashboard', 'Summary', 'Wealth Analytics', 'Accounts', 'Goals', 'Liabilities', 'Transactions',
  'Budgets', 'Analysis', 'Forecast', 'Zakat', 'Notifications', 'Settings',
  'Investments', 'Plan', 'Wealth Ultra', 'Market Events', 'Recovery Plan',
  'Investment Plan', 'Dividend Tracker', 'AI Rebalancer', 'Watchlist',
  'Assets', 'System & APIs Health', 'Statement Upload', 'Statement History', 'Commodities',
  'Engines & Tools', 'Installments', 'Rewards', 'Documents', 'Subscriptions', 'Estate',
];

function decodeHashPage(): string {
  if (typeof window === 'undefined') return '';
  try {
    const hash = window.location.hash.slice(1);
    return hash ? decodeURIComponent(hash) : '';
  } catch (_) {
    return '';
  }
}

/** Hash anchors that denote a section on System Health (not standalone page names). */
function isSystemHealthSectionHash(decoded: string): boolean {
  return (
    decoded === 'data-reconciliation' ||
    decoded === 'investment-kpi-reconciliation' ||
    decoded === 'reconciliation-audit-log' ||
    decoded === 'developer'
  );
}

function getPageFromHash(): Page | null {
  const decoded = decodeHashPage();
  if (!decoded) return null;
  if (isSystemHealthSectionHash(decoded)) return 'System & APIs Health';
  if (INVESTMENT_SUB_NAV_PAGE_NAMES.includes(decoded as Page)) return 'Investments';
  if (VALID_PAGES.includes(decoded as Page)) return decoded as Page;
  return null;
}

function getInitialPageActionFromHash(): string | null {
  const decoded = decodeHashPage();
  if (INVESTMENT_SUB_NAV_PAGE_NAMES.includes(decoded as Page)) return `investment-tab:${decoded}`;
  return null;
}

function getInitialPage(): Page {
  const fromHash = getPageFromHash();
  if (fromHash) return fromHash;
  return 'Dashboard';
}

function investmentTabAction(page: Page): string | null {
  return INVESTMENT_SUB_NAV_PAGE_NAMES.includes(page) ? `investment-tab:${page}` : null;
}

type AppRouteHostProps = {
  activePage: Page;
  pageAction: string | null;
  setActivePage: (page: Page) => void;
  triggerPageAction: (page: Page, action: string) => void;
  clearPageAction: () => void;
};

const AppRouteHost: React.FC<AppRouteHostProps> = ({
  activePage,
  pageAction,
  setActivePage,
  triggerPageAction,
  clearPageAction,
}) => {
  const renderPage = () => {
    const shell = resolveShellPage(activePage);
    const Lazy = PAGE_MODULES[shell]?.Lazy ?? PAGE_MODULES.Dashboard!.Lazy;
    /**
     * Stable key by shell only. Including `pageAction` remounts the page when
     * `clearPageAction()` runs after consume — wiping Transactions budget filters
     * (and other in-page state) immediately after drill-down applies them.
     * Pages re-apply actions via `useEffect([pageAction])` prop updates instead.
     */
    const routeKey = shell;
    /** Prefer explicit pageAction (e.g. open-trade-modal) over any derived tab action. */
    const tabAction = investmentTabAction(activePage);
    const effectivePageAction = pageAction ?? tabAction;
    const actionProps = { pageAction: effectivePageAction, clearPageAction };
    const nav = { setActivePage, triggerPageAction };

    switch (shell) {
      case 'Dashboard':
        return <Lazy key={routeKey} {...nav} {...actionProps} />;
      case 'Summary':
        return <SourceHeldWealthContent title={'Summary'} onAccounts={()=>setActivePage('Accounts')}><Lazy key={routeKey} {...nav} {...actionProps} /></SourceHeldWealthContent>;
      case 'Wealth Analytics':
        return <SourceHeldWealthContent title={'Wealth Analytics'} onAccounts={()=>setActivePage('Accounts')}><Lazy key={routeKey} {...nav} {...actionProps} /></SourceHeldWealthContent>;
      case 'Accounts':
        return <Lazy key={routeKey} setActivePage={setActivePage} {...actionProps} />;
      case 'Liabilities':
        return <Lazy key={routeKey} setActivePage={setActivePage} triggerPageAction={triggerPageAction} {...actionProps} />;
      case 'Transactions':
        return <Lazy key={routeKey} {...actionProps} {...nav} />;
      case 'Budgets':
        return <Lazy key={routeKey} {...actionProps} triggerPageAction={triggerPageAction} setActivePage={setActivePage} />;
      case 'Goals':
        return <Lazy key={routeKey} setActivePage={setActivePage} pageAction={pageAction} clearPageAction={clearPageAction} triggerPageAction={triggerPageAction} />;
      case 'Forecast':
        return <SourceHeldWealthContent title={'Forecast'} onAccounts={()=>setActivePage('Accounts')}><Lazy key={routeKey} setActivePage={setActivePage} triggerPageAction={triggerPageAction}/></SourceHeldWealthContent>;
      case 'Analysis':
        return <SourceHeldWealthContent title={'Analysis'} onAccounts={()=>setActivePage('Accounts')}><Lazy key={routeKey} setActivePage={setActivePage} triggerPageAction={triggerPageAction} /></SourceHeldWealthContent>;
      case 'Zakat':
        return <Lazy key={routeKey} setActivePage={setActivePage} />;
      case 'Notifications':
        return <Lazy key={routeKey} setActivePage={setActivePage} {...actionProps} triggerPageAction={triggerPageAction} />;
      case 'Settings':
        return <Lazy key={routeKey} setActivePage={setActivePage} triggerPageAction={triggerPageAction} {...actionProps} />;
      case 'Investments':
        return <Lazy key={routeKey} {...actionProps} {...nav} />;
      case 'Plan':
        return <Lazy key={routeKey} {...nav} />;
      case 'Assets':
        return <Lazy key={routeKey} {...actionProps} setActivePage={setActivePage} />;
      case 'Commodities':
        return <Lazy key={routeKey} setActivePage={setActivePage} {...actionProps} />;
      case 'Statement Upload':
        return <Lazy key={routeKey} setActivePage={setActivePage} triggerPageAction={triggerPageAction} {...actionProps} />;
      case 'Statement History':
        return <Lazy key={routeKey} setActivePage={setActivePage} />;
      case 'Market Events':
        return <Lazy key={routeKey} setActivePage={setActivePage} />;
      case 'System & APIs Health':
        return <Lazy key={routeKey} setActivePage={setActivePage} triggerPageAction={triggerPageAction} />;
      case 'Wealth Ultra':
        return <SourceHeldWealthContent title={'Wealth Ultra'} onAccounts={()=>setActivePage('Accounts')}><Lazy key={routeKey} {...nav} /></SourceHeldWealthContent>;
      case 'Engines & Tools':
        return <Lazy key={routeKey} {...nav} {...actionProps} />;
      case 'Installments':
        return <Lazy key={routeKey} setActivePage={setActivePage} />;
      case 'Rewards':
        return <Lazy key={routeKey} setActivePage={setActivePage} {...actionProps} />;
      case 'Documents':
      case 'Subscriptions':
      case 'Estate':
        return <Lazy key={routeKey} setActivePage={setActivePage} />;
      default:
        return <Lazy key={routeKey} {...nav} />;
    }
  };

  return (
    <AppErrorBoundary pageLabel={activePage} onRecover={() => setActivePage('Dashboard')}>
      <PageRouteSuspense activePage={activePage}><div className="contents" data-finova-route={resolveShellPage(activePage)}>{renderPage()}</div></PageRouteSuspense>
    </AppErrorBoundary>
  );
};

const AuthenticatedAppShell: React.FC = () => {
  const [activePage, setActivePageState] = useState<Page>(getInitialPage);
  const [pageAction, setPageAction] = useState<string | null>(getInitialPageActionFromHash);
  const suppressNextHashChangeRef = useRef(false);

  const navigatePage = useCallback((page: Page) => {
    pauseBackgroundWork(NAV_TRANSITION_PAUSE_MS);
    resumeQuoteRefreshAfterNav();
    prefetchPage(page);
    startTransition(() => {
      if (INVESTMENT_SUB_NAV_PAGE_NAMES.includes(page)) {
        setActivePageState('Investments');
        setPageAction(`investment-tab:${page}`);
        try {
          const hash = '#' + encodeURIComponent('Investments');
          if (window.location.hash !== hash) {
            suppressNextHashChangeRef.current = true;
            window.location.hash = hash;
          }
        } catch (_) {}
        return;
      }
      setActivePageState(page);
      setPageAction(null);
      try {
        const hash = '#' + encodeURIComponent(page);
        if (window.location.hash !== hash) {
          suppressNextHashChangeRef.current = true;
          window.location.hash = hash;
        }
      } catch (_) {}
    });
  }, []);

  const setActivePage = navigatePage;

  useEffect(() => {
    const base = 'Finova';
    const displayName = PAGE_DISPLAY_NAMES[activePage] ?? activePage;
    document.title = activePage === 'Dashboard' ? base : `${base} – ${displayName}`;
    return () => { document.title = base; };
  }, [activePage]);

  useEffect(() => {
    prefetchPage(getInitialPage());
    const cancel = scheduleIdleWork(() => prefetchCommonPagesIdle(), 6000);
    return cancel;
  }, []);

  useEffect(() => {
    if (typeof window === 'undefined') return;
    const onHashChange = () => {
      if (suppressNextHashChangeRef.current) {
        suppressNextHashChangeRef.current = false;
        return;
      }
      pauseBackgroundWork(NAV_TRANSITION_PAUSE_MS);
      resumeQuoteRefreshAfterNav();
      startTransition(() => {
        const decoded = decodeHashPage();
        if (INVESTMENT_SUB_NAV_PAGE_NAMES.includes(decoded as Page)) {
          prefetchPage(decoded as Page);
          setActivePageState('Investments');
          setPageAction(`investment-tab:${decoded}`);
          return;
        }
        setPageAction(null);
        const page = getPageFromHash();
        if (page) prefetchPage(page);
        setActivePageState(page ?? 'Dashboard');
      });
    };
    window.addEventListener('hashchange', onHashChange);
    if (!window.location.hash) window.location.replace('#Dashboard');
    return () => window.removeEventListener('hashchange', onHashChange);
  }, []);

  const triggerPageAction = useCallback((page: Page, action: string) => {
    pauseBackgroundWork(NAV_TRANSITION_PAUSE_MS);
    resumeQuoteRefreshAfterNav();
    prefetchPage(page);
    startTransition(() => {
      setActivePageState(resolveShellPage(page));
      setPageAction((prev) => {
        // Re-fire when the same action is already set (e.g. Log a Trade while already on Investments).
        if (prev === action) {
          queueMicrotask(() => setPageAction(action));
          return null;
        }
        return action;
      });
      try {
        const hash = '#' + encodeURIComponent(resolveShellPage(page));
        if (window.location.hash !== hash) {
          suppressNextHashChangeRef.current = true;
          window.location.hash = hash;
        }
      } catch (_) {}
    });
  }, []);
  const clearPageAction = () => setPageAction(null);

  return (
    <ToastProvider>
      <ConfirmActionProvider>
      <SelfLearningProvider>
        <AiProvider>
          <LanguageProvider>
            <DataProvider>
              <CurrencyProvider>
                <ExchangeRateSync />
                <MarketDataProvider>
                  <PerformanceProvider>
                  <CanonicalFinancialMetricsProvider>
                  <MetricPassportProvider>
                  <AnalyticsWorkspaceProvider>
                  <TodosProvider>
                    <NotificationsProvider>
                      <StatementProcessingProvider>
                        <AIProvider>
                          <ReconciliationProvider>
                            <MultiBankProvider>
                              <PrivacyProvider>
                                <MarketSimulator />
                                <Layout
                                    // Period Financial Report modal (+ CommandPalette / LiveAdvisor) is hosted here.
                                  activePage={activePage}
                                  setActivePage={setActivePage}
                                  triggerPageAction={triggerPageAction}
                                  triggerPageActionPair={triggerPageAction}
                                  contentMaxClass={
                                    activePage === 'Dashboard' || activePage === 'Summary' ? 'max-w-screen-2xl' : 'max-w-7xl'
                                  }
                                >
                                  <AppRouteHost
                                    activePage={activePage}
                                    pageAction={pageAction}
                                    setActivePage={setActivePage}
                                    triggerPageAction={triggerPageAction}
                                    clearPageAction={clearPageAction}
                                  />
                                </Layout>
                              </PrivacyProvider>
                            </MultiBankProvider>
                          </ReconciliationProvider>
                        </AIProvider>
                      </StatementProcessingProvider>
                    </NotificationsProvider>
                  </TodosProvider>
                  </AnalyticsWorkspaceProvider>
                  </MetricPassportProvider>
                  </CanonicalFinancialMetricsProvider>
                  </PerformanceProvider>
                </MarketDataProvider>
              </CurrencyProvider>
            </DataProvider>
          </LanguageProvider>
        </AiProvider>
      </SelfLearningProvider>
      </ConfirmActionProvider>
    </ToastProvider>
  );
};

export default AuthenticatedAppShell;
