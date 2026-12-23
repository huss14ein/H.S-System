import {expect,it} from 'vitest';
import {auditStatementDividends,auditStatementTradeFees} from '../services/verifiedNonTradeStatementAudit';
const hash=(n:number)=>String(n).padStart(64,'0');
it('separates exact, unique date shift and fractional amount difference without posting anything',()=>{
 const s=[{sourceHash:hash(1),symbol:'EX1',postedDate:'2023-05-10',amountSar:'52.12500'},{sourceHash:hash(2),symbol:'EX2',postedDate:'2023-06-15',amountSar:'4.68750'},{sourceHash:hash(3),symbol:'EX3',postedDate:'2023-08-02',amountSar:'20.66250'}];
 const b=[{id:'a',symbol:'EX1',date:'2023-05-12',amount:'13.90',currency:'USD' as const,sarPerUsd:'3.75'},{id:'b',symbol:'EX2',date:'2023-06-16',amount:'1.2499',currency:'USD' as const,sarPerUsd:'3.75'},{id:'c',symbol:'EX3',date:'2023-08-02',amount:'5.50',currency:'USD' as const,sarPerUsd:'3.75'}];
 const result=auditStatementDividends(s,b);
 expect(result.matches.map(r=>r.kind)).toEqual(['date_only','amount_review','amount_review']);
 expect(result.amountReviewDeltaSar).toBe('0.037875');expect(result.eligibleForDirectWrite).toBe(false);
});
it('rejects ambiguous duplicate rows or rate unknown',()=>{
 const s=[{sourceHash:hash(1),symbol:'EX1',postedDate:'2023-05-10',amountSar:'10'}];
 const b={id:'a',symbol:'EX1',date:'2023-05-10',amount:'10',currency:'SAR' as const};
 expect(auditStatementDividends(s,[b,{...b,id:'b'}]).matches[0].kind).toBe('missing_or_ambiguous');
 expect(auditStatementDividends(s,[{...b,currency:'USD'}]).matches[0].kind).toBe('missing_or_ambiguous');
});
it('recognizes explicitly verified fee plus VAT on gross trade without modifying contribution',()=>{
 const fee={orderRef:'order-a',postedDate:'2023-01-15',symbol:'EX1',feeSar:'1.23456',vatSar:'0.12345'};
 const trade={orderRef:'order-a',postedDate:'2023-01-15',symbol:'EX1',grossSar:'87.65',bookGrossSar:'87.65',side:'buy' as const};
 const result=auditStatementTradeFees([fee],[trade]);
 expect(result.totalVerifiedFeesSar).toBe('1.358010');expect(result.rows[0].brokerNetSar).toBe('89.008010');expect(result.eligibleForDirectWrite).toBe(false);
 expect(auditStatementTradeFees([fee,fee],[trade]).totalVerifiedFeesSar).toBe('0.000000');
 expect(auditStatementTradeFees([fee],[{...trade,bookGrossSar:'89.00801'}]).rows[0].status).toBe('review');
});

import {isHistoricalDividendRestorationRow,isCapitalInvestmentDeposit,isCapitalInvestmentWithdrawal,excludeBalancedHistoricalDividendPairs} from '../services/reconciliation/cashDelta';
import type {InvestmentTransaction} from '../types';
it('locks verified date corrections without treating the dividend as capital or suppressing real income',()=>{
 const row={id:'fixture-dividend',type:'dividend',date:'2023-04-11',symbol:'FIXTURE',currency:'USD',total:8.123,quantity:0,price:0,note:'historical_statement: verified dividend date; exact amount retained'} as InvestmentTransaction;
 expect(isHistoricalDividendRestorationRow(row)).toBe(true);
 expect(isCapitalInvestmentDeposit(row)).toBe(false);
 expect(isCapitalInvestmentWithdrawal(row)).toBe(false);
 expect(excludeBalancedHistoricalDividendPairs([row])).toEqual([row]);
});
