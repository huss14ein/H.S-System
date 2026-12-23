import React from 'react';
import {createRoot} from 'react-dom/client';
import {RecordTradeModal} from '../../pages/Investments';
import {DataContext} from '../../context/DataContext';
import {CurrencyProvider} from '../../context/CurrencyContext';
import {MarketDebouncedPricesContext} from '../../context/MarketDataContext';
import {SelfLearningProvider} from '../../context/SelfLearningContext';
import type {Account, InvestmentPortfolio} from '../../types';
const accounts = [{id:'test-acc',name:'Fixture broker',type:'Investment',balance:9.74,currency:'SAR'}] as Account[];
const portfolios = [{id:'test-pf',accountId:'test-acc',currency:'SAR',name:'Fixture fund portfolio',holdings:[{id:'test-fund',symbol:'SYNTHFUND',name:'Fixture fund',assetClass:'Mutual Fund',quantity:2.345678,avgCost:7.8912,currentValue:18.51,realizedPnL:0,zakahClass:'Zakatable'}]}] as InvestmentPortfolio[];
const initialData = {tradeType:'buy' as const,accountId:'test-acc',portfolioId:'test-pf',tradeCurrency:'SAR' as const,symbol:'SYNTHFUND',name:'Fixture fund'};
const data = {accounts, investments:portfolios, transactions:[], investmentTransactions:[], goals:[]};
function App(){return <CurrencyProvider><SelfLearningProvider><MarketDebouncedPricesContext.Provider value={{debouncedPrices:{}} as any}><DataContext.Provider value={{data,getAvailableCashForAccount:()=>({SAR:9.74,USD:0})} as any}><RecordTradeModal isOpen onClose={()=>{}} onSave={(trade)=>{document.body.dataset.saved=JSON.stringify(trade)}} investmentAccounts={accounts} portfolios={portfolios} runwayMonthsForBuyPolicy={20} initialData={initialData}/></DataContext.Provider></MarketDebouncedPricesContext.Provider></SelfLearningProvider></CurrencyProvider>}
createRoot(document.getElementById('root')!).render(<App/>);
