import React from 'react';
import {createRoot} from 'react-dom/client';
import {ExecutiveKpiGrid} from '../../components/analytics/ExecutiveKpiGrid';
import {CurrencyProvider} from '../../context/CurrencyContext';
import {LanguageProvider} from '../../context/LanguageContext';
import {computeDashboardKpiSnapshot} from '../../services/dashboardKpiSnapshot';
import type {FinancialData,Holding} from '../../types';
const holding:Holding={id:'manual',holdingType:'manual_fund',symbol:'RETIRE1',quantity:2,currentValue:10800,currentPrice:5400,avgCost:5000,priceUpdatedAt:'2026-12-21T21:00:00Z',zakahClass:'Zakatable',realizedPnL:0};
function grid(h:Holding){
 const data={accounts:[{id:'a',type:'Investment',name:'Fixture',balance:0,currency:'SAR'}],investments:[{id:'p',name:'Fixture fund',currency:'SAR',accountId:'a',holdings:[h]}],investmentTransactions:[{id:'d',accountId:'a',portfolioId:'p',type:'deposit',symbol:'CASH',quantity:0,price:0,total:10000,currency:'SAR',date:'2025-01-01'}],transactions:[],budgets:[],goals:[],assets:[],liabilities:[],commodityHoldings:[]} as unknown as FinancialData;
 const kpi=computeDashboardKpiSnapshot(data,3.75,()=>({SAR:0,USD:0}),{RETIRE1:{price:100}});
 if(!kpi)throw new Error('Fixture must compute KPI');
 return <ExecutiveKpiGrid headline={{netWorth:kpi.netWorth} as any} kpiSnapshot={kpi} emergencyFundMonths={0} hideWeeklyPnL/>;
}
createRoot(document.getElementById('root')!).render(<LanguageProvider><CurrencyProvider><section data-testid="dated">{grid(holding)}</section><section data-testid="unknown">{grid({...holding,priceUpdatedAt:undefined})}</section></CurrencyProvider></LanguageProvider>);
