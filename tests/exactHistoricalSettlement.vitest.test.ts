import {describe,it,expect} from 'vitest';
import {computeExactHistoricalSettlementByAccountMap,computeBrokerCashByAccountMap} from '../services/investmentCashLedger';
import {deriveExactScopedHistoricalSettlement} from '../services/investmentAccountKpiScope';
import type {VerifiedNonTradeSettlementFact,VerifiedTradeSettlementScope} from '../services/exactHistoricalSettlement';
import type {Account,InvestmentPortfolio,InvestmentTransaction} from '../types';
const acc={id:'A',name:'Synthetic broker',type:'Investment',currency:'SAR',balance:42.75} as Account;
const pf={id:'P',accountId:'A',name:'Personal',currency:'USD',holdings:[]} as InvestmentPortfolio;
const managed={id:'M',accountId:'A',name:'Managed',owner:'Managed',currency:'USD',holdings:[]} as InvestmentPortfolio;
const tx=(id:string,type:string,total:number,portfolioId='P',note?:string)=>({id,accountId:'A',portfolioId,date:'2023-05-03',type,total,currency:'USD',symbol:'FIXA',quantity:1,price:total,note} as InvestmentTransaction);
const e=(id:string,type:'buy'|'sell',price:string,cash:string,rank:number)=>({id,sourceHash:String(rank+1).repeat(64),date:'2023-05-03',time:'10:00:0'+rank,rank,type,quantity:'1',displayedPriceUsd:price,sourceReportedCashSar:cash});
const scope:VerifiedTradeSettlementScope={accountId:'A',scope:{portfolioId:'P',referenceFxSarPerUsd:'3.75',referenceFxKind:'finova_reference_not_execution_fx',symbols:[{symbol:'FIXA',state:'verified_gross_basis',auditId:'fixture',fifoRealizedExactUsd:'-0.005',finalQuantity:'0',executionRows:[e('buy','buy','10.005','37.51875',0),e('sell','sell','10','37.500001',1)]}]}};
const nz=(id:string,type:VerifiedNonTradeSettlementFact['type'],signedAmount:string,hash:string):VerifiedNonTradeSettlementFact=>({transactionId:id,accountId:'A',portfolioId:'P',date:'2023-05-03',sourceHash:hash.repeat(64),type,currency:'SAR',signedAmount,authority:'immutable_statement_cash_event'});
const facts=[nz('deposit','deposit','100','a'),nz('withdraw','withdrawal','-20','b'),nz('dividend','dividend','0.1','c'),nz('fee','fee','-0.007','d')];
const common=[tx('deposit','deposit',100),tx('withdraw','withdrawal',20),tx('dividend','dividend',0.1),tx('fee','fee',0.007),tx('basis','deposit',100,'P','reconciliation:historical_trade_basis: no activity')];
const old=[tx('buy','buy',10.005),tx('sell','sell',10.0000002666667),...common],corrected=[tx('buy','buy',10.005),tx('sell','sell',10),...common];
const read=(transactions:InvestmentTransaction[],s=[scope],f=facts)=>computeExactHistoricalSettlementByAccountMap({accounts:[acc],investmentTransactions:transactions,tradeScopes:s,nonTradeFacts:f}).A;
describe('verified native historical settlement, never gross-price cash',()=>{
 it('keeps exact settlement and external principal across gross correction and separate source fee/dividend',()=>{
  const a=read(old),b=read(corrected);expect(a).toEqual(b);
  expect(a.verifiedTradeSettlementSubtotal?.SAR).toEqual({numerator:'-18749',denominator:'1000000'});
  expect(a.verifiedExternalCapitalSubtotal?.SAR).toEqual({numerator:'80',denominator:'1'});
  expect(a.verifiedNativeSubtotal?.SAR).toEqual({numerator:'80074251',denominator:'1000000'});
  expect(a.excludedBasisRowIds).toEqual(['basis']);
  expect(a.closingBalance).toBe('unavailable_without_independent_complete_cutoff');
  expect(a.notPortfolioRoi).toBe(true);
  expect(computeBrokerCashByAccountMap([acc],3.75).A.SAR).toBe(42.75);
 });
 it('missing, duplicate, stale or wrong-scope source cash is unavailable, not zero or price-derived',()=>{
  const partial=read([...corrected,tx('missing','buy',999)]);expect(partial.coverage).toBe('partial');expect(partial.completeReturnedMovement).toBeNull();expect(partial.missingRowIds).toContain('missing');
  expect(read(corrected,[],[]).verifiedNativeSubtotal).toBeNull();
  expect(read(corrected,[scope,scope],facts).missingRowIds).toEqual(['buy','sell']);
  expect(read(corrected.map(t=>t.id==='sell'?{...t,date:'2023-05-04'}:t)).missingRowIds).toContain('sell');
  expect(read(corrected,[{...scope,accountId:'OTHER'}],facts).missingRowIds).toContain('buy');
  expect(read(corrected,[scope],[]).verifiedExternalCapitalSubtotal).toBeNull();
 });
 it('mixed-owner exact scope cannot use managed flows or a partial subtotal as available cash',()=>{
  const scopes=[scope,{...scope,scope:{...scope.scope,portfolioId:'M'}}];
  const result=deriveExactScopedHistoricalSettlement({account:acc,personalPortfolios:[pf],allInvestments:[pf,managed],accounts:[acc],accountTransactions:[...corrected,tx('managed','sell',500,'M'),tx('missing','buy',999)],tradeScopes:scopes,nonTradeFacts:facts});
  expect(result.coverage).toBe('partial');expect(result.missingRowIds).toEqual(['missing']);expect(result.completeReturnedMovement).toBeNull();
  expect(result.verifiedTradeSettlementSubtotal?.SAR).toEqual({numerator:'-18749',denominator:'1000000'});
 });
});
