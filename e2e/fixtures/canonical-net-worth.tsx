import React, {useMemo,useState} from 'react';
import {createRoot} from 'react-dom/client';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
import BrokerStatementSnapshotPanel from '../../components/investments/BrokerStatementSnapshotPanel';
import {CurrencyProvider} from '../../context/CurrencyContext';
import {LanguageProvider} from '../../context/LanguageContext';
import {MarketPricesContext} from '../../context/MarketDataContext';
import {CanonicalFinancialMetricsProvider} from '../../context/CanonicalFinancialMetricsContext';
import DashboardKpiQualityPanel from '../../components/DashboardKpiQualityPanel';
import {useExtendedCanonicalMetrics} from '../../hooks/useCanonicalFinancialMetrics';
import {getPersonalWealthData} from '../../utils/wealthScope';
import type {FinancialData} from '../../types';
const prices={TEST:{price:50}};
function fixture(cash:number): FinancialData {
 const d={accounts:[{id:'checking',name:'Checking',type:'Checking',balance:1000,currency:'SAR'},{id:'broker',name:'Broker',type:'Investment',balance:cash,currency:'SAR'}],investments:[{id:'stock',accountId:'broker',name:'Stocks',currency:'USD',holdings:[{id:'h',symbol:'TEST',quantity:2,avgCost:40,currentValue:100,holdingType:'ticker'}]}],transactions:[],investmentTransactions:[],assets:[],liabilities:[],budgets:[],goals:[],commodityHoldings:[]} as unknown as FinancialData;
 return {...d,...getPersonalWealthData(d)};
}
function Headline(){
 const m=useExtendedCanonicalMetrics();
 return <section><div data-testid="dashboard-headline">{m.kpiSnapshot?.netWorth}</div><div data-testid="summary-headline">{m.wealthSummary?.financialMetricsWithEf.netWorth ?? 'syncing'}</div><DashboardKpiQualityPanel/><BrokerStatementSnapshotPanel readOnly/></section>;
}
function Fixture(){
 const [balance,setBalance]=useState(750);
 const data=useMemo(()=>fixture(balance),[balance]);
 // Deliberately return a different cash generation via the legacy trade callback.
 // Report path must use its immutable data snapshot instead of this mutable read.
 const ctx={data,showHydrateBanner:false,getAvailableCashForAccount:()=>({SAR:balance,USD:0})} as unknown as React.ContextType<typeof DataContext>;
 return <AuthContext.Provider value={{userRole:'Admin',user:{id:'11111111-1111-1111-1111-111111111111'}} as React.ContextType<typeof AuthContext>}><ConfirmActionProvider><DataContext.Provider value={ctx}><MarketPricesContext.Provider value={{simulatedPrices:prices,setSimulatedPrices:()=>{}}}><CanonicalFinancialMetricsProvider><button onClick={()=>setBalance(0)}>Change broker balance</button><Headline/></CanonicalFinancialMetricsProvider></MarketPricesContext.Provider></DataContext.Provider></ConfirmActionProvider></AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<LanguageProvider><CurrencyProvider><Fixture/></CurrencyProvider></LanguageProvider>);
