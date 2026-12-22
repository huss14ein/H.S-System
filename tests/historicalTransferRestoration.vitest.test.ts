import {describe,it,expect} from 'vitest';
import type {Account,InvestmentTransaction,ReconciliationAdjustmentRecord,Transaction} from '../types';
import {excludeBalancedHistoricalTransferPairs,isHistoricalTransferRestorationRow,matchedTransferAnchors,validateHistoricalTransferSelection} from '../services/reconciliation/historicalTransferRestoration';
import {isCapitalInvestmentDeposit,isCapitalInvestmentWithdrawal,isLockedHistoricalInvestmentRow,investmentLedgerTypeLabel} from '../services/reconciliation/cashDelta';
import {computeAvailableCashByAccountMap} from '../services/investmentCashLedger';
import {countsAsExpenseForCashflowKpi,countsAsIncomeForCashflowKpi} from '../services/transactionFilters';
import {aggregateCreditCardStatementActivity} from '../services/creditCardLedger';

const bank:Account={id:'bank',name:'Fixture bank',type:'Checking',balance:730.41,currency:'SAR'};
const card:Account={id:'card',name:'Fixture card',type:'Credit',balance:-126.82,currency:'SAR'};
const invest:Account={id:'invest',name:'Fixture broker',type:'Investment',balance:196.17,currency:'SAR'};
const base={accountId:'invest',portfolioId:'pf',quantity:0,price:0,currency:'SAR' as const,total:72.43,historicalTransferRestorationId:'verified-pair'};
const principal:InvestmentTransaction={...base,id:'principal',type:'deposit',symbol:'CASH',date:'2025-03-12',linkedCashAccountId:'bank',note:'historical_statement: corroborated transfer'};
const basis:InvestmentTransaction={...base,id:'basis',type:'withdrawal',symbol:'CASH',date:'2026-04-20',note:'reconciliation:historical_transfer_basis: NOT a cash movement'};

describe('restored historical transfers',()=>{
 it('keeps bank principal transfer and basis out of budgets; card principal is a payment, not purchase',()=>{
   const group:Transaction[]=[
     {id:'a',date:'2025-02-11',accountId:'bank',amount:-61.23,type:'expense',category:'Transfer',description:'principal',transferRole:'principal_out',historicalTransferRestorationId:'fixture'},
     {id:'b',date:'2025-02-12',accountId:'card',amount:61.23,type:'income',category:'Transfer',description:'principal',transferRole:'principal_in',historicalTransferRestorationId:'fixture'},
     {id:'c',date:'2026-04-20',accountId:'bank',amount:61.23,type:'income',category:'Reconciliation Adjustment',description:'basis',historicalTransferRestorationId:'fixture'},
     {id:'d',date:'2026-04-20',accountId:'card',amount:-61.23,type:'expense',category:'Reconciliation Adjustment',description:'basis',historicalTransferRestorationId:'fixture'}
   ];
   expect(group.every(t=>isHistoricalTransferRestorationRow(t)&&!countsAsExpenseForCashflowKpi(t)&&!countsAsIncomeForCashflowKpi(t))).toBe(true);
   expect(aggregateCreditCardStatementActivity(group,'card','2025-01-01','2026-12-31')).toEqual({purchaseFlow:0,refundFlow:0,paymentPrincipalIn:61.23,interestAndFees:0});
 });
 it('counts a restored broker deposit as economic capital once, never basis as withdrawal, and reports no current bucket delta',()=>{
   expect(isCapitalInvestmentDeposit(principal)).toBe(true);
   expect(isCapitalInvestmentWithdrawal(basis)).toBe(false);
   expect(isLockedHistoricalInvestmentRow(principal)).toBe(true);
   expect(investmentLedgerTypeLabel(basis)).toBe('HISTORY BASIS');
   const old:InvestmentTransaction[]=[{...base,id:'ordinary',historicalTransferRestorationId:undefined,type:'deposit',symbol:'CASH',date:'2025-02-01',total:100}];
   const calc=(investmentTransactions:InvestmentTransaction[])=>computeAvailableCashByAccountMap({accounts:[invest],investments:[],investmentTransactions});
   expect(calc([...old,basis,principal])).toEqual(calc(old));
   expect(excludeBalancedHistoricalTransferPairs([principal])).toEqual([principal]);
   expect(excludeBalancedHistoricalTransferPairs([principal,{...basis,total:1}])).toHaveLength(2);
 });
 it('requires two independent source references, matched current anchors, eligible route and compatible original dates',()=>{
   const mk=(a:Account):ReconciliationAdjustmentRecord=>({id:a.id+'-anchor',entityType:'account',entityId:a.id,mechanism:'reconcile_balance',
     status:'applied',effectiveDate:'2026-04-20',currency:'SAR',beforeValue:Number(a.balance),actualValue:Number(a.balance),delta:0,reason:'fixture',idempotencyKey:'x'});
   const [d,c]=matchedTransferAnchors([bank,card],[mk(bank),mk(card)],'2026-04-20');
   expect(matchedTransferAnchors([bank,card],[mk(bank),{...mk(card),status:'reversed'}],'2026-04-20')).toHaveLength(1);
   const args={debit:d,credit:c,debitDate:'2025-02-11',creditDate:'2025-02-12',debitHash:'a'.repeat(64),creditHash:'b'.repeat(64),amount:'61.23',portfolio:undefined,bothSourcesVerified:true};
   expect(validateHistoricalTransferSelection(args)).toMatchObject({p_debit_account:'bank',p_credit_account:'card',p_amount:61.23,p_debit_date:'2025-02-11',p_credit_date:'2025-02-12'});
   for(const changed of [{bothSourcesVerified:false},{credit:d},{debitHash:'bad'},{creditDate:'2025-06-01'},{amount:'1.234'},{amount:'0'}])
     expect(()=>validateHistoricalTransferSelection({...args,...changed})).toThrow();
 });
});

describe('reclassified false historical transfer',()=>{
 it('removes false economic withdrawal and receipt without changing cash replay',()=>{
   const falseWithdrawal:InvestmentTransaction={...base,id:'original-investment',type:'withdrawal',symbol:'CASH',date:'2025-09-15',total:27.89,historicalTransferRestorationId:undefined,note:undefined};
   const correctedWithdrawal={...falseWithdrawal,note:'reconciliation:historical_transfer_basis: verified historical cash correction, not a withdrawal'};
   const oldBankReceipt:Transaction={id:'original-bank',date:'2025-09-15',accountId:'bank',amount:27.89,type:'income',category:'Transfer',description:'Legacy receipt',transferRole:'principal_in'};
   const correctedBankReceipt:Transaction={...oldBankReceipt,date:'2026-04-20',category:'Reconciliation Adjustment',transferRole:undefined,note:'reconciliation:historical_transfer_basis: no external receipt; balance basis only'};
   expect(isCapitalInvestmentWithdrawal(falseWithdrawal)).toBe(true);
   expect(isCapitalInvestmentWithdrawal(correctedWithdrawal)).toBe(false);
   expect(isLockedHistoricalInvestmentRow(correctedWithdrawal)).toBe(true);
   expect(investmentLedgerTypeLabel(correctedWithdrawal)).toBe('HISTORY BASIS');
   expect(isHistoricalTransferRestorationRow(correctedBankReceipt)).toBe(true);
   expect(countsAsIncomeForCashflowKpi(correctedBankReceipt)).toBe(false);
   expect(countsAsExpenseForCashflowKpi(correctedBankReceipt)).toBe(false);
   const calc=(investmentTransactions:InvestmentTransaction[])=>computeAvailableCashByAccountMap({accounts:[invest],investments:[],investmentTransactions});
   expect(calc([falseWithdrawal])).toEqual(calc([correctedWithdrawal]));
   expect(excludeBalancedHistoricalTransferPairs([correctedWithdrawal])).toEqual([correctedWithdrawal]);
 });
});
