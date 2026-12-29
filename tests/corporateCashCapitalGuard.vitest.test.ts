import {describe,it,expect,vi,afterEach} from 'vitest';
import {isCorporateCashDispositionCandidate,isCapitalInvestmentDeposit,isCapitalInvestmentWithdrawal,investmentLedgerTypeLabel,isInvestmentLedgerTypeCapitalInflow,isInvestmentLedgerTypeCapitalOutflow,isLockedHistoricalInvestmentRow} from '../services/reconciliation/cashDelta';
import {flowsFromInvestmentTransactions,flowsFromInvestmentTransactionsInSAR,flowsFromInvestmentTransactionsInSARWithDatedFx,externalPortfolioCashFlowsInSAR} from '../services/portfolioXirr';
import {goalMonthlyInvestmentContributionSar} from '../services/goalProjectionFunding';
import {computeSalaryInvestmentKpis} from '../services/salaryInvestmentKpis';
import {projectExactHistoricalSettlement} from '../services/exactHistoricalSettlement';
import {effectiveInvestmentFundingAccountId} from '../services/recoveredBankBrokerRoutes';
import {deriveLedgerCashBucketsFromInvestmentTransactions} from '../services/investmentAccountKpiScope';
import type {FinancialData,InvestmentTransaction} from '../types';
const account={id:'a',type:'Investment',currency:'SAR',balance:1205.25,name:'Synthetic broker'} as any;
const portfolio={id:'p',accountId:'a',currency:'SAR',goalId:'g',name:'Synthetic',holdings:[]} as any;
const dep={id:'ordinary',accountId:'a',portfolioId:'p',date:'2026-07-10',type:'deposit',symbol:'CASH',quantity:0,price:0,total:1200,currency:'SAR',linkedCashAccountId:'salary'} as InvestmentTransaction;
const corp={...dep,id:'corp',symbol:'TEST',total:5.25,idempotencyKey:'cash-in-lieu|exact-source-possible'} as InvestmentTransaction;
const rev={...corp,id:'rev',type:'withdrawal',idempotencyKey:'reverse-split-fraction|conflicting-reversal'} as InvestmentTransaction;
const data=(txs:InvestmentTransaction[])=>({accounts:[account,{id:'salary',name:'Salary',type:'Checking',currency:'SAR',balance:1,accountRole:'salary_receiving'}],investments:[portfolio],investmentTransactions:txs,transactions:[{id:'salary-tx',accountId:'salary',amount:5000,type:'income',category:'Salary',date:'2026-07-01'}],settings:{monthStartDay:1,salaryInvestmentTargets:{salarySourceAccountId:'salary',monthlyInvestTargetSar:1000,salaryIncomeCategories:['salary']}},goals:[{id:'g',name:'Synthetic goal',targetAmount:10000,currentAmount:0}],budgets:[]} as unknown as FinancialData);
describe('corporate cash disposition candidate, not external capital',()=>{
 afterEach(()=>vi.useRealTimers());
 it('requires explicit internal marker, protects both receipt and reversal, ordinary deposits unaffected',()=>{
  expect(isCorporateCashDispositionCandidate(corp)).toBe(true);expect(isCorporateCashDispositionCandidate({...corp,idempotencyKey:undefined,idempotency_key:'reverse-split-fraction|x'})).toBe(true);
  expect(isCapitalInvestmentDeposit(corp)).toBe(false);expect(isCapitalInvestmentWithdrawal(rev)).toBe(false);expect(isCapitalInvestmentDeposit(dep)).toBe(true);
  expect(isCapitalInvestmentDeposit({...dep,description:'cash in lieu unknown'})).toBe(true); // text alone does not infer authority
  expect(isInvestmentLedgerTypeCapitalInflow(corp)).toBe(false);expect(isInvestmentLedgerTypeCapitalOutflow(rev)).toBe(false);
  expect(investmentLedgerTypeLabel(corp)).toBe('CORPORATE CASH – REVIEW');expect(isLockedHistoricalInvestmentRow(corp)).toBe(true);
  expect(effectiveInvestmentFundingAccountId(corp)).toBeUndefined();expect(effectiveInvestmentFundingAccountId(dep)).toBe('salary');
 });
 it('cash unchanged in ledger but no XIRR external flow or salary or goal contribution',()=>{
  vi.useFakeTimers();vi.setSystemTime(new Date('2026-07-20T12:00:00Z'));const withCorp=data([dep,corp]),without=data([dep]);
  expect(deriveLedgerCashBucketsFromInvestmentTransactions({transactions:[dep,corp],accounts:[account],allInvestments:[portfolio]}).SAR).toBe(1205.25);
  expect(flowsFromInvestmentTransactions([dep,corp,rev] as any)).toEqual(flowsFromInvestmentTransactions([dep] as any));
  expect(flowsFromInvestmentTransactionsInSAR([dep,corp,rev] as any,3.75)).toEqual(flowsFromInvestmentTransactionsInSAR([dep] as any,3.75));
  expect(flowsFromInvestmentTransactionsInSARWithDatedFx([dep,corp,rev] as any,withCorp,3.75)).toEqual(flowsFromInvestmentTransactionsInSARWithDatedFx([dep] as any,without,3.75));
  expect(externalPortfolioCashFlowsInSAR(withCorp,['a'],3.75)).toEqual(externalPortfolioCashFlowsInSAR(without,['a'],3.75));
  const salaryA=computeSalaryInvestmentKpis(withCorp,3.75),salaryB=computeSalaryInvestmentKpis(without,3.75);expect(salaryA?.investedTotalSarMonth).toBe(1200);expect(salaryA?.investedFromSalarySarMonth).toBe(salaryB?.investedFromSalarySarMonth);
  expect(goalMonthlyInvestmentContributionSar('g',withCorp,3.75)).toBe(goalMonthlyInvestmentContributionSar('g',without,3.75));
 });
 it('generic native deposit source cannot masquerade as a verified corporate allocation or external funding',()=>{
  const facts=[{transactionId:dep.id,accountId:'a',portfolioId:'p',date:dep.date,sourceHash:'a'.repeat(64),type:'deposit' as const,currency:'SAR' as const,signedAmount:'1200',authority:'immutable_statement_cash_event' as const},{transactionId:corp.id,accountId:'a',portfolioId:'p',date:corp.date,sourceHash:'b'.repeat(64),type:'deposit' as const,currency:'SAR' as const,signedAmount:'5.25',authority:'immutable_statement_cash_event' as const}];
  const r=projectExactHistoricalSettlement({accountId:'a',transactions:[dep,corp],tradeScopes:[],nonTradeFacts:facts});expect(r.verifiedExternalCapitalSubtotal?.SAR).toEqual({numerator:'1200',denominator:'1'});expect(r.missingRowIds).toEqual(['corp']);expect(r.coverage).toBe('partial');expect(r.completeReturnedMovement).toBeNull();
 });
});
