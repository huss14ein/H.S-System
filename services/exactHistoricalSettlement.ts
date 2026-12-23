import type {InvestmentTransaction} from '../types';
import {buildExactVerifiedRealizedProjection,decimalRational,exactFraction,addR,rational,renderDisplay,type ExactAuditedScope,type Rational} from './exactVerifiedRealizedProjection';
import {isInvestmentReconciliationCashAdjustment} from './reconciliation/cashDelta';
/** Immutable, server-validated portfolio execution source contract. Never a quote or FX estimate. */
export type VerifiedTradeSettlementScope={accountId:string;scope:ExactAuditedScope};
/** Non-trade evidence must be emitted by an independently verified server reader.
 * Do not manufacture these from a book amount, reference FX or UI import. */
export type VerifiedNonTradeSettlementFact={transactionId:string;accountId:string;portfolioId:string|null;date:string;sourceHash:string;type:'deposit'|'withdrawal'|'dividend'|'fee'|'tax'|'refund';currency:'SAR'|'USD';signedAmount:string;authority:'immutable_statement_cash_event'};
type ProvenFact={transactionId:string;accountId:string;portfolioId:string|null;date:string;sourceHash:string;type:string;currency:'SAR'|'USD';signedAmount:Rational};
type ScopeTx=InvestmentTransaction&{account_id?:string;portfolio_id?:string};
const ZERO=rational(0n);
const validDate=(x:string)=>/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x+'T00:00:00Z'))&&new Date(x+'T00:00:00Z').toISOString().slice(0,10)===x;
const signFor=(type:string)=>['deposit','sell','dividend','refund'].includes(type)?1:['withdrawal','buy','fee','tax'].includes(type)?-1:0;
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
export function projectExactHistoricalSettlement(args:{accountId:string;transactions:readonly ScopeTx[];tradeScopes:readonly VerifiedTradeSettlementScope[];nonTradeFacts?:readonly VerifiedNonTradeSettlementFact[]}){
 const facts:ProvenFact[]=[];
 for(const item of args.tradeScopes){
  if(item.accountId!==args.accountId)continue;
  const projection=buildExactVerifiedRealizedProjection(item.scope);
  for(const s of item.scope.symbols){
   if(projection.rows.filter(r=>r.symbol===s.symbol&&r.status==='verified_gross_basis').length!==1)continue;
   for(const e of s.executionRows??[]){
    const amount=decimalRational(e.sourceReportedCashSar);
    if(amount.n<=0n)continue;
    facts.push({transactionId:e.id,accountId:item.accountId,portfolioId:item.scope.portfolioId,date:e.date,sourceHash:e.sourceHash,type:e.type,currency:'SAR',signedAmount:rational(e.type==='buy'?-amount.n:amount.n,amount.d)});
   }
  }
 }
 for(const e of args.nonTradeFacts??[]){
  if(e.accountId!==args.accountId||e.authority!=='immutable_statement_cash_event'||!validDate(e.date)||!(/^[a-f0-9]{64}$/).test(e.sourceHash)||!['SAR','USD'].includes(e.currency))continue;
  try{const amount=decimalRational(e.signedAmount),sign=signFor(e.type);if(sign&&amount.n!==0n&&((amount.n>0n)===(sign>0)))facts.push({...e,signedAmount:amount});}catch{/* invalid source never substituted */}
 }
 const ids=new Map<string,number>(),hashes=new Map<string,number>(),txIds=new Map<string,number>();
 for(const f of facts){ids.set(f.transactionId,(ids.get(f.transactionId)??0)+1);hashes.set(f.sourceHash,(hashes.get(f.sourceHash)??0)+1);}
 for(const t of args.transactions)txIds.set(t.id,(txIds.get(t.id)??0)+1);
 const total={SAR:ZERO,USD:ZERO},external={SAR:ZERO,USD:ZERO},trading={SAR:ZERO,USD:ZERO},other={SAR:ZERO,USD:ZERO};
 const missing:string[]=[],excluded:string[]=[],verified:string[]=[];let externalCount=0,tradeCount=0,otherCount=0;
 for(const t of args.transactions){
  const aid=t.accountId??t.account_id??'',pid=t.portfolioId??t.portfolio_id??null,type=String(t.type??'').toLowerCase();
  if(aid!==args.accountId){missing.push(t.id);continue;}
  if(isInvestmentReconciliationCashAdjustment(t)){excluded.push(t.id);continue;}
  const matches=facts.filter(f=>f.transactionId===t.id);
  const f=matches[0];
  if(matches.length!==1||!f||ids.get(f.transactionId)!==1||hashes.get(f.sourceHash)!==1||txIds.get(t.id)!==1||f.portfolioId!==pid||f.date!==String(t.date).slice(0,10)||f.type!==type){missing.push(t.id);continue;}
  verified.push(t.id);addNative(total,f);
  if(type==='deposit'||type==='withdrawal'){addNative(external,f);externalCount++;}
  else if(type==='buy'||type==='sell'){addNative(trading,f);tradeCount++;}
  else{addNative(other,f);otherCount++;}
 }
 const covered=verified.length,complete=covered>0&&!missing.length;
 return {accountId:args.accountId,coverage:covered===0?'unavailable' as const:complete?'complete_returned_transactions' as const:'partial' as const,verifiedRowCount:covered,missingRowIds:missing,excludedBasisRowIds:excluded,
  verifiedNativeSubtotal:covered?formatted(total):null,verifiedNativeSubtotalDisplay:covered?display(total):null,
  verifiedExternalCapitalSubtotal:externalCount?formatted(external):null,verifiedTradeSettlementSubtotal:tradeCount?formatted(trading):null,verifiedNonTradeSubtotal:otherCount?formatted(other):null,
  completeReturnedMovement:complete?formatted(total):null,closingBalance:'unavailable_without_independent_complete_cutoff' as const,notPortfolioRoi:true as const};
}
