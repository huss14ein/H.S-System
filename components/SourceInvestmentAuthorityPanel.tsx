import HeldGoalForecastScenario from './dashboard/HeldGoalForecastScenario';
import ReportCoverageOverview from './reports/ReportCoverageOverview';
import RecordedExpenseComparisonPanel from './dashboard/RecordedExpenseComparisonPanel';
import RecordedWealthArchive from './investments/RecordedWealthArchive';
import ConsolidatedRoiSourcePanel from './investments/ConsolidatedRoiSourcePanel';
import ReviewedSukukLifecyclePanel from './investments/ReviewedSukukLifecyclePanel';
import ManagedLifecyclePanel from './investments/ManagedLifecyclePanel';
import NativeFundLifecyclePanel from './investments/NativeFundLifecyclePanel';
import ManagedPortalSourcePanel from './investments/ManagedPortalSourcePanel';
import ManagedExternalFlowSourcePanel from './investments/ManagedExternalFlowSourcePanel';
import GlobalRouteExceptionSourcePanel from './investments/GlobalRouteExceptionSourcePanel';
import BrokerCashDisplaySourcePanel from './investments/BrokerCashDisplaySourcePanel';
import CrossScopeRefundAuthorityPanel from './CrossScopeRefundAuthorityPanel';
import {isUnquotedAssetType} from '../services/unquotedValuation';
import ExactWealthRiskPanel from './investments/ExactWealthRiskPanel';
import RetirementProviderPanel from './investments/RetirementProviderPanel';
import RefundAttributionSummary from './RefundAttributionSummary';
import {hasOriginalRefundAccounting} from '../services/originalRefundAttribution';
import {useExceptionEconomicHold} from '../hooks/useExceptionEconomicHold';
import VerifiedSourceActivityExplorer from './VerifiedSourceActivityExplorer';
import {useContext,type ReactNode} from 'react';
import {AuthContext} from '../context/AuthContext';
import {DataContext} from '../context/DataContext';
import {useSourceNativeRecovery,sourceRecoveryHeld,type SourceRecoveryReport} from '../hooks/useSourceNativeRecovery';
import {SourceNativeRecoveryPanel} from './SourceNativeRecoveryPanel';
import RecoveredEffectiveBrokerLedgerPanel from './investments/RecoveredEffectiveBrokerLedgerPanel';
import RecoveredQuarterlyBrokerLedgerPanel from './investments/RecoveredQuarterlyBrokerLedgerPanel';
import RecoveredProviderNativeObservationPanel from './investments/RecoveredProviderNativeObservationPanel';
import type {FinancialData} from '../types';

/** Empty evidence is not an assertion of complete investment scope. No consolidated same-cutoff authority exists yet. */
export function hasUnverifiedInvestmentScope(data:FinancialData|undefined):boolean {
 if(!data)return true;
 return Boolean(data.retirementProviderScopeHeld||data.accounts?.some(a=>a.type==='Investment')||data.investments?.length||data.investmentTransactions?.length||data.sukukPositions?.length||data.pensionAccounts?.length||data.commodityHoldings?.length||data.assets?.some(a=>isUnquotedAssetType(a.type)&&!a.owner));
}

/** Evidence index, never an aggregate. Individual readers revalidate their own authority and cutoff. */
export function SourceInvestmentAuthorityPanel({reports}:{reports:SourceRecoveryReport[]}){
 const uid=useContext(AuthContext)?.user?.id;
 if(!uid)return null;
 return <div key={uid} className="space-y-6 min-w-0" aria-label="Dated investment source evidence">
  <header className="section-card border-l-4 border-blue-500 p-4" id="investment-source-reviews">
   <p className="text-xs uppercase tracking-widest font-semibold text-blue-600 dark:text-blue-300">Finova · Source evidence</p>
   <h2 className="font-bold text-lg">Dated investment source evidence</h2>
   <p className="text-sm text-slate-600 dark:text-slate-300">Separate dated evidence, not additive values. Current broker cash is not added to old equity valuations; source funding, fees and shared cash are not inferred. Consolidated investment ROI, present value and net worth are unavailable until all material investment classes have compatible verified cutoffs and economic flows.</p>
   <div className="flex flex-wrap gap-2 mt-3"><a className="btn-outline text-sm" href="#source-broker-evidence" onClick={e=>{e.preventDefault();document.getElementById('source-broker-evidence')?.scrollIntoView({behavior:'smooth'});}}>Brokerage</a><a className="btn-outline text-sm" href="#source-managed-evidence" onClick={e=>{e.preventDefault();document.getElementById('source-managed-evidence')?.scrollIntoView({behavior:'smooth'});}}>Managed portfolios</a><a className="btn-outline text-sm" href="#source-funds-retirement" onClick={e=>{e.preventDefault();document.getElementById('source-funds-retirement')?.scrollIntoView({behavior:'smooth'});}}>Funds & retirement</a></div>
  </header>
  <section id="source-broker-evidence" className="space-y-3 scroll-mt-4"><h3 className="text-base font-semibold text-blue-700 dark:text-blue-300">01 · Brokerage and recorded cash</h3><RecoveredEffectiveBrokerLedgerPanel/><RecoveredQuarterlyBrokerLedgerPanel/><SourceNativeRecoveryPanel reports={reports}/><RecoveredProviderNativeObservationPanel/><BrokerCashDisplaySourcePanel/><GlobalRouteExceptionSourcePanel/></section>
  <section id="source-managed-evidence" className="space-y-3 scroll-mt-4"><h3 className="text-base font-semibold text-blue-700 dark:text-blue-300">02 · Managed portfolios and investment return evidence</h3><ManagedPortalSourcePanel/><ManagedExternalFlowSourcePanel/><ManagedLifecyclePanel allowEdit={false}/><ConsolidatedRoiSourcePanel allowEdit={false}/></section>
  <section id="source-funds-retirement" className="space-y-3 scroll-mt-4"><h3 className="text-base font-semibold text-blue-700 dark:text-blue-300">03 · Funds, Sukuk and retirement</h3><ReviewedSukukLifecyclePanel allowEdit={false}/><RetirementProviderPanel allowEdit={false}/><NativeFundLifecyclePanel allowReview={false}/></section>
 </div>;
}
export function useConsolidatedSourceHold(){
 const auth=useContext(AuthContext);const context=useContext(DataContext);const state=useSourceNativeRecovery(auth?.user?.id);const exceptionalHeld=useExceptionEconomicHold(auth?.user?.id,context?.data);
 return {state,held:hasOriginalRefundAccounting(context?.data)||exceptionalHeld||sourceRecoveryHeld(state)||!context||context.loading||context.isBackgroundSyncing||hasUnverifiedInvestmentScope(context.data)};
}
export function HeldWealthEvidence({title,reports,onAccounts}:{title:string;reports:SourceRecoveryReport[];onAccounts?:()=>void}){
 return <div className="space-y-5 min-w-0">
  <header className="rounded-xl border border-blue-200 bg-gradient-to-br from-blue-50 via-white to-slate-50 p-4 sm:p-6 text-slate-900"><p className="text-xs font-semibold uppercase tracking-widest text-blue-700">Finova · Financial overview</p><h1 className="text-2xl font-bold">{title}</h1><p className="mt-1 text-sm text-slate-700">Reconciliation and verified source review</p></header>
  <section role="status" className="rounded-xl border border-amber-200 bg-amber-50 p-4 text-amber-950">
   <div className="flex flex-wrap gap-2 items-center justify-between"><h2 className="font-semibold">Reconciliation held</h2><span className="rounded-full bg-amber-100 px-3 py-1 text-xs font-semibold">Source review required</span></div><p className="text-sm mt-1">Combined net worth, investment ROI and consolidated report exports are unavailable. Recorded-evidence reports remain separate. Current valuation and combined liquid cash: N/A. Legacy aggregate calculations and snapshots are held; any original-purchase refund attribution requires separate signed cashflow/report verification.</p>
   <div className="grid grid-cols-2 sm:grid-cols-4 gap-2 mt-3">{['Net worth','Investment ROI','Current valuation','Combined liquid cash'].map(label=><div key={label} className="rounded-lg bg-white border border-amber-200 p-3 min-w-0"><div className="text-xs">{label}</div><strong className="block text-xl tabular-nums">N/A</strong></div>)}</div>
   {onAccounts&&<button type="button" className="btn-outline mt-3 text-sm" onClick={onAccounts}>Open accounts</button>}
   <button type="button" className="btn-outline ml-2 mt-3 text-sm" onClick={()=>document.getElementById('investment-source-reviews')?.scrollIntoView({behavior:'smooth'})}>Review source evidence</button>
  </section>
  <ReportCoverageOverview reports={reports} allowOpenReport={title!=='Verified source evidence'}/>
  {['Wealth Analytics','Summary','Analysis'].includes(title)&&<RecordedExpenseComparisonPanel/>}
  {title==='Forecast'&&<HeldGoalForecastScenario/>}
  {(title==='Wealth Analytics'||title==='Wealth Ultra')&&<RecordedWealthArchive/>}
  <RefundAttributionSummary/>
  <CrossScopeRefundAuthorityPanel/>
  <VerifiedSourceActivityExplorer/>
  <SourceInvestmentAuthorityPanel reports={reports}/>{(title==='Wealth Analytics'||title==='Wealth Ultra')&&<ExactWealthRiskPanel/>}
 </div>;
}
/** Guard legacy calculators, generation actions and side effects before mounting them. */
export function SourceHeldWealthContent({title,children,onAccounts}:{title:string;children:ReactNode;onAccounts?:()=>void}){
 const {held,state}=useConsolidatedSourceHold();
 return held?<HeldWealthEvidence title={title} reports={state.ready&&!state.error?state.reports:[]} onAccounts={onAccounts}/>:<>{['Wealth Analytics','Summary','Analysis'].includes(title)&&<RecordedExpenseComparisonPanel/>}{(title==='Wealth Analytics'||title==='Wealth Ultra')&&<><RecordedWealthArchive/><ExactWealthRiskPanel/></>}{children}</>;
}
