import { describe,it,expect } from 'vitest';
import { excludeBalancedHistoricalDividendPairs, isCapitalInvestmentWithdrawal,
  isHistoricalDividendRestorationRow, isLockedHistoricalInvestmentRow, investmentLedgerTypeLabel } from '../services/reconciliation/cashDelta';
import { computeAvailableCashByAccountMap } from '../services/investmentCashLedger';
import type { Account,InvestmentTransaction } from '../types';
const account:Account={id:'a',name:'Broker',type:'Investment',balance:2000,currency:'SAR'};
const base={accountId:'a',portfolioId:'p',quantity:0,price:0,currency:'USD' as const};
const dividend:InvestmentTransaction={...base,id:'div',date:'2025-04-01',type:'dividend',symbol:'TST',total:4.37,
  historicalDividendRestorationId:'audit',note:'historical_statement: verified dividend; current cash already anchored'};
const basis:InvestmentTransaction={...base,id:'basis',date:'2026-12-22',type:'withdrawal',symbol:'CASH',total:4.37,
 historicalDividendRestorationId:'audit',note:'reconciliation:historical_basis: statement restoration; NOT an actual withdrawal'};
describe('verified dividend restore pair',()=>{
 it('preserves dividend as dividend and labels basis as noncapital',()=>{
   expect(isHistoricalDividendRestorationRow(dividend)).toBe(true);
   expect(isLockedHistoricalInvestmentRow(dividend)).toBe(true);
   expect(isLockedHistoricalInvestmentRow(basis)).toBe(true);
   expect(investmentLedgerTypeLabel(dividend)).toBe('DIVIDEND');
   expect(investmentLedgerTypeLabel(basis)).toBe('HISTORY BASIS');
   expect(isCapitalInvestmentWithdrawal(basis)).toBe(false);
 });
 it('does not alter cash buckets on history restore for either pair order, including historical negative cash',()=>{
   const old:InvestmentTransaction[]=[{...base,id:'old',date:'2025-01-01',type:'withdrawal',symbol:'CASH',total:8},
     {...base,id:'sar',currency:'SAR',date:'2025-01-02',type:'deposit',symbol:'CASH',total:50}];
   const calc=(investmentTransactions:InvestmentTransaction[])=>computeAvailableCashByAccountMap({accounts:[account],investments:[],investmentTransactions});
   expect(calc([...old,dividend,basis])).toEqual(calc(old));
   expect(calc([...old,basis,dividend])).toEqual(calc(old));
 });
 it('retains original dividend when only the earlier period is being reviewed',()=>{
   expect(excludeBalancedHistoricalDividendPairs([dividend])).toEqual([dividend]);
 });
 it('does not hide unmatched amount, different currencies, accounts, dates or extra rows',()=>{
   for(const changed of [{...basis,total:4},{...basis,currency:'SAR' as const},{...basis,accountId:'other'},
    {...basis,portfolioId:'other'},{...basis,date:'2025-03-01'}]) {
      expect(excludeBalancedHistoricalDividendPairs([dividend,changed])).toHaveLength(2);
   }
   expect(excludeBalancedHistoricalDividendPairs([dividend,basis,{...basis,id:'extra'}])).toHaveLength(3);
 });
});

import {eligibleDividendHistoryAnchors,parseStatementDividendRows} from '../services/reconciliation/historicalDividendRestoration';
import type {InvestmentPortfolio, ReconciliationAdjustmentRecord} from '../types';
describe('restore preview',()=>{
 const pf:InvestmentPortfolio={id:'p',name:'Portfolio',accountId:'a',holdings:[]};
 const anchor:ReconciliationAdjustmentRecord={id:'anchor',mechanism:'reconcile_balance',entityType:'account',
 entityId:'a',effectiveDate:'2026-12-22',currency:'SAR',beforeValue:1990,actualValue:2000,delta:10,reason:'statement',idempotencyKey:'x',status:'applied'};
 it('only accepts a same-day matched anchor for a portfolio on the account',()=>{
   expect(eligibleDividendHistoryAnchors([account],[pf],[anchor],'2026-12-22')).toHaveLength(1);
   expect(eligibleDividendHistoryAnchors([account],[pf],[anchor],'2026-12-23')).toHaveLength(0);
   expect(eligibleDividendHistoryAnchors([{...account,balance:2001}],[pf],[anchor],'2026-12-22')).toHaveLength(0);
   expect(eligibleDividendHistoryAnchors([account],[pf],[{...anchor,status:'reversed'}],'2026-12-22')).toHaveLength(0);
 });
 const row={source_hash:'a'.repeat(64),posted_date:'2025-05-03',symbol:'TST',currency:'USD',amount:4.37};
 it('preserves source currency and precision and rejects duplicate or invalid rows',()=>{
   expect(parseStatementDividendRows(JSON.stringify([row]),'2026-12-22')).toEqual([row]);
   for(const rows of [[row,row],[{...row,amount:-1}],[{...row,posted_date:'2025-02-30'}],
     [{...row,posted_date:'2027-01-01'}],[{...row,source_hash:'not-a-hash'}]]) {
       expect(()=>parseStatementDividendRows(JSON.stringify(rows),'2026-12-22')).toThrow();
   }
 });
});
import {externalPortfolioCashFlowsInSAR} from '../services/portfolioXirr';
import type {FinancialData} from '../types';
describe('whole-account money-weighted return',()=>{
 it('counts external cash only, never a restored dividend, actual dividend, trade, basis, or an internal transfer twice',()=>{
   const second:Account={...account,id:'b'};
   const data={accounts:[account,second],investments:[],
     investmentTransactions:[
       {...base,id:'external',type:'deposit',symbol:'CASH',date:'2025-01-01',currency:'SAR',total:1000},
       {...dividend,id:'normal',historicalDividendRestorationId:undefined,note:undefined},
       dividend,basis,{...base,id:'buy',date:'2025-01-03',type:'buy',symbol:'TST',total:100},
       {...base,id:'sell',date:'2025-01-04',type:'sell',symbol:'TST',total:120},
       {...base,id:'int',type:'withdrawal',date:'2025-01-04',symbol:'CASH',currency:'SAR',linkedCashAccountId:'b',total:50},
       {...base,id:'int2',accountId:'b',type:'deposit',date:'2025-01-04',symbol:'CASH',currency:'SAR',linkedCashAccountId:'a',total:50},
       {...base,id:'external2',type:'withdrawal',date:'2025-02-01',symbol:'CASH',currency:'SAR',total:10},
     ]} as unknown as FinancialData;
   expect(externalPortfolioCashFlowsInSAR(data,['a','b'],3.75)).toEqual([{date:'2025-01-01',amount:-1000},{date:'2025-02-01',amount:10}]);
 });
});
