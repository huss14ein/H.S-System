import type {InvestmentTransaction} from '../types';
import {buildExactVerifiedRealizedProjection,decimalRational,exactFraction,addR,rational,renderDisplay,type ExactAuditedScope,type Rational} from './exactVerifiedRealizedProjection';
import type {ExplicitSourceTradeCostComponent} from './verifiedNativeNontrade';
import {isInvestmentReconciliationCashAdjustment,isCorporateCashDispositionCandidate} from './reconciliation/cashDelta';
/** Immutable, server-validated portfolio execution source contract. Never a quote or FX estimate. */
export type VerifiedTradeSettlementScope={accountId:string;scope:ExactAuditedScope};
/** Non-trade evidence must be emitted by an independently verified server reader.
 * Do not manufacture these from a book amount, reference FX or UI import. */
export type VerifiedNonTradeSettlementFact={transactionId:string;accountId:string;portfolioId:string|null;date:string;sourceHash:string;type:'deposit'|'withdrawal'|'dividend'|'dividend_reversal'|'fee'|'tax'|'refund';currency:'SAR'|'USD';signedAmount:string;authority:'immutable_statement_cash_event';reviewedSourceBasis?:{id:string;bookDate:string;symbol:string}};
/** Costs are not duplicate ledger transactions: only distinct explicit components
 * bound to an already-proven exact gross source trade may enter the subtotal. */
/** Future native SAR source reader emits an exact unique source-to-legacy member.
 * It is not derived from the legacy USD trade or reference FX. */
export type VerifiedNativeSarTradeSettlementFact={sourceId:string;legacyId:string;sourceHash:string;accountId:string;portfolioId:string;symbol:string;date:string;type:'buy'|'sell';quantity:string;cashAmount:string;cashCurrency:'SAR';grossPriceBasisSar:string;authority:'immutable_native_sar_source'};
export type VerifiedExplicitTradeCostScope={accountId:string;portfolioId:string;component:ExplicitSourceTradeCostComponent};
type ProvenFact={transactionId:string;accountId:string;portfolioId:string|null;date:string;sourceHash:string;type:string;currency:'SAR'|'USD';signedAmount:Rational;sourceSymbol?:string;sourceQuantity?:Rational;sourceGrossSar?:Rational;reviewedSourceBasis?:{id:string;bookDate:string;symbol:string}};
type ScopeTx=InvestmentTransaction&{account_id?:string;portfolio_id?:string};
const ZERO=rational(0n);
const validDate=(x:string)=>/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x+'T00:00:00Z'))&&new Date(x+'T00:00:00Z').toISOString().slice(0,10)===x;
const signFor=(type:string)=>['deposit','sell','dividend','refund'].includes(type)?1:['withdrawal','buy','fee','tax','dividend_reversal'].includes(type)?-1:0;
const addNative=(a:{SAR:Rational;USD:Rational},fact:ProvenFact)=>{a[fact.currency]=addR(a[fact.currency],fact.signedAmount);};
const formatted=(a:{SAR:Rational;USD:Rational})=>({SAR:exactFraction(a.SAR),USD:exactFraction(a.USD)});
const display=(a:{SAR:Rational;USD:Rational})=>({SAR:renderDisplay(a.SAR),USD:renderDisplay(a.USD)});
/**
 * Historical settlement movement, not account cash or ROI. Only exact source
 * cash flows enter native buckets. No quantity×price fallback, inferred fee,
 * reference conversion, synthetic cash-basis corrections or intermediate rounding.
 * Incomplete evidence exposes a clearly labeled verified subtotal and missing
 * identities. Full movement remains unavailable unless every actual row is proven;
 * no closing balance is asserted without independent complete cutoff/opening proof.
 */
export function projectExactHistoricalSettlement(args:{accountId:string;transactions:readonly ScopeTx[];tradeScopes:readonly VerifiedTradeSettlementScope[];nonTradeFacts?:readonly VerifiedNonTradeSettlementFact[];explicitCosts?:readonly VerifiedExplicitTradeCostScope[];nativeTradeFacts?:readonly VerifiedNativeSarTradeSettlementFact[]}){
 const facts:ProvenFact[]=[];
 for(const item of args.tradeScopes){
  if(item.accountId!==args.accountId)continue;
  const projection=buildExactVerifiedRealizedProjection(item.scope);
  for(const s of item.scope.symbols){
   if(s.exactBasisSource==='verified_split_adjusted_source_facts'||projection.rows.filter(r=>r.symbol===s.symbol&&r.status==='verified_gross_basis').length!==1)continue;
   for(const e of s.executionRows??[]){
    const amount=decimalRational(e.sourceReportedCashSar);
    if(amount.n<=0n)continue;
    facts.push({transactionId:e.id,accountId:item.accountId,portfolioId:item.scope.portfolioId,date:e.date,sourceHash:e.sourceHash,type:e.type,currency:'SAR',signedAmount:rational(e.type==='buy'?-amount.n:amount.n,amount.d)});
   }
  }
 }
 for(const e of args.nativeTradeFacts??[]){
  if(e.accountId!==args.accountId||e.authority!=='immutable_native_sar_source'||e.cashCurrency!=='SAR'||!validDate(e.date)||!e.sourceId||!e.legacyId||!(/^[a-f0-9]{64}$/).test(e.sourceHash)||!['buy','sell'].includes(e.type))continue;
  try{const amount=decimalRational(e.cashAmount),qty=decimalRational(e.quantity),gross=decimalRational(e.grossPriceBasisSar);if(amount.n<=0n||qty.n<=0n||gross.n<=0n)continue;
   facts.push({transactionId:e.legacyId,accountId:e.accountId,portfolioId:e.portfolioId,date:e.date,sourceHash:e.sourceHash,type:e.type,currency:'SAR',signedAmount:rational(e.type==='buy'?-amount.n:amount.n,amount.d),sourceSymbol:e.symbol,sourceQuantity:qty,sourceGrossSar:gross});
  }catch{/* invalid source never substituted */}
 }
 for(const e of args.nonTradeFacts??[]){
  if(e.accountId!==args.accountId||e.authority!=='immutable_statement_cash_event'||!validDate(e.date)||!(/^[a-f0-9]{64}$/).test(e.sourceHash)||!['SAR','USD'].includes(e.currency))continue;
  if(e.reviewedSourceBasis&&(e.type!=='dividend'||e.currency!=='SAR'||!validDate(e.reviewedSourceBasis.bookDate)||!(/^[0-9a-f-]{36}$/).test(e.reviewedSourceBasis.id)||!e.reviewedSourceBasis.symbol))continue;
  try{const amount=decimalRational(e.signedAmount),sign=signFor(e.type);if(sign&&amount.n!==0n&&((amount.n>0n)===(sign>0)))facts.push({...e,signedAmount:amount});}catch{/* invalid source never substituted */}
 }
 const ids=new Map<string,number>(),hashes=new Map<string,number>(),txIds=new Map<string,number>();
 for(const f of facts){ids.set(f.transactionId,(ids.get(f.transactionId)??0)+1);hashes.set(f.sourceHash,(hashes.get(f.sourceHash)??0)+1);}
 for(const t of args.transactions)txIds.set(t.id,(txIds.get(t.id)??0)+1);
 const total={SAR:ZERO,USD:ZERO},external={SAR:ZERO,USD:ZERO},trading={SAR:ZERO,USD:ZERO},other={SAR:ZERO,USD:ZERO};
 const missing:string[]=[],excluded:string[]=[],verified:string[]=[];const matchedFacts=new Map<string,ProvenFact>();let externalCount=0,tradeCount=0,otherCount=0;
 for(const t of args.transactions){
  const aid=t.accountId??t.account_id??'',pid=t.portfolioId??t.portfolio_id??null,type=String(t.type??'').toLowerCase();
  if(aid!==args.accountId){missing.push(t.id);continue;}
  if(isCorporateCashDispositionCandidate(t)){missing.push(t.id);continue;} // source-specific custody needed; never external capital
  if(isInvestmentReconciliationCashAdjustment(t)){excluded.push(t.id);continue;}
  const matches=facts.filter(f=>f.transactionId===t.id);
  const f=matches[0];
  if(matches.length!==1||!f||ids.get(f.transactionId)!==1||hashes.get(f.sourceHash)!==1||txIds.get(t.id)!==1||f.portfolioId!==pid||(f.reviewedSourceBasis?f.reviewedSourceBasis.bookDate!==String(t.date).slice(0,10)||f.reviewedSourceBasis.symbol!==t.symbol:f.date!==String(t.date).slice(0,10))||f.type!==type||(f.sourceSymbol!==undefined&&f.sourceSymbol!==t.symbol)||(f.sourceQuantity!==undefined&&(()=>{try{const q=decimalRational(String(t.quantity??''));return q.n*f.sourceQuantity!.d!==f.sourceQuantity!.n*q.d;}catch{return true;}})())){missing.push(t.id);continue;}
  verified.push(t.id);matchedFacts.set(t.id,f);addNative(total,f);
  if(type==='deposit'||type==='withdrawal'){addNative(external,f);externalCount++;}
  else if(type==='buy'||type==='sell'){addNative(trading,f);tradeCount++;}
  else{addNative(other,f);otherCount++;}
 }
 // The explicit source fee/VAT component is a separate signed cash movement, not
 // a second trade or another ledger row. It may compose only with an already
 // counted gross amount exactly matching independent source identity and basis.
 const candidates=(args.explicitCosts??[]).filter(x=>x.accountId===args.accountId),componentIds=new Map<string,number>(),costClaims=new Map<string,number>();
 const usedComponents=new Set<string>(),pendingComponents:string[]=[];const explicit={SAR:ZERO,USD:ZERO};
 for(const x of candidates){const c=x.component,key=x.portfolioId+'|'+c.linkedTradeId+'|'+c.tradeSourceHash+'|'+c.type;componentIds.set(c.componentIdentity,(componentIds.get(c.componentIdentity)??0)+1);costClaims.set(key,(costClaims.get(key)??0)+1);}
 for(const x of candidates){
  const c=x.component,key=x.portfolioId+'|'+c.linkedTradeId+'|'+c.tradeSourceHash+'|'+c.type;const f=matchedFacts.get(c.linkedTradeId);
  try{
   const amount=decimalRational(c.signedAmount),gross=decimalRational(c.sourceGrossSar);
   const validHash=(v:string)=>/^[a-f0-9]{64}$/.test(v);
   if(c.authority!=='explicit_separate_statement_cost'||c.tradeCashBasis!=='gross_excludes_separate_fee_vat'||c.currency!=='SAR'||!['fee','tax'].includes(c.type)||!validDate(c.date)||!validHash(c.componentIdentity)||!validHash(c.orderSourceHash)||!validHash(c.tradeSourceHash)||c.orderSourceHash===c.tradeSourceHash||c.componentIdentity===c.orderSourceHash||c.componentIdentity===c.tradeSourceHash||componentIds.get(c.componentIdentity)!==1||costClaims.get(key)!==1||hashes.has(c.componentIdentity)||hashes.has(c.orderSourceHash)||usedComponents.has(c.componentIdentity)||amount.n>=0n||gross.n<=0n||!f||f.accountId!==x.accountId||f.portfolioId!==x.portfolioId||f.sourceHash!==c.tradeSourceHash||f.date!==c.date||!['buy','sell'].includes(f.type)||f.currency!=='SAR'||(f.signedAmount.n<0n?-f.signedAmount.n:f.signedAmount.n)*gross.d!==gross.n*f.signedAmount.d||(f.sourceGrossSar!==undefined&&f.sourceGrossSar.n*gross.d!==gross.n*f.sourceGrossSar.d)||args.transactions.some(t=>['fee','vat','tax'].includes(String(t.type).toLowerCase())&&(t.portfolioId??t.portfolio_id??null)===x.portfolioId&&String(t.date).slice(0,10)===c.date))throw Error('Unverified exact gross or duplicate cost source');
   usedComponents.add(c.componentIdentity);explicit.SAR=addR(explicit.SAR,amount);total.SAR=addR(total.SAR,amount);other.SAR=addR(other.SAR,amount);
  }catch{pendingComponents.push(c.componentIdentity);}
 }
 const covered=verified.length,complete=covered>0&&!missing.length&&!pendingComponents.length;
 return {accountId:args.accountId,coverage:covered===0?'unavailable' as const:complete?'complete_returned_transactions' as const:'partial' as const,verifiedRowCount:covered,missingRowIds:missing,excludedBasisRowIds:excluded,
  verifiedNativeSubtotal:covered?formatted(total):null,verifiedNativeSubtotalDisplay:covered?display(total):null,
  verifiedExternalCapitalSubtotal:externalCount?formatted(external):null,verifiedTradeSettlementSubtotal:tradeCount?formatted(trading):null,verifiedNonTradeSubtotal:otherCount||usedComponents.size?formatted(other):null,verifiedExplicitCostCount:usedComponents.size,pendingExplicitCostComponentIds:pendingComponents,verifiedExplicitCostSubtotal:usedComponents.size?formatted(explicit):null,
  completeReturnedMovement:complete?formatted(total):null,closingBalance:'unavailable_without_independent_complete_cutoff' as const,notPortfolioRoi:true as const};
}
