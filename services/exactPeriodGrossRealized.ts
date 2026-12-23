import {addR,rational,exactFraction,renderDisplay,buildExactVerifiedRealizedProjection,type ExactAuditedScope,type ExactFraction} from './exactVerifiedRealizedProjection';

function day(s:string):boolean {
 return /^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(Date.parse(s+'T00:00:00Z'))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s;
}
const fraction=(v:ExactFraction)=>rational(BigInt(v.numerator),BigInt(v.denominator));
/**
 * Period source-price gross FIFO, NOT net realized and NOT ROI.
 * Full source replay precedes interval filtering so opening lots remain exact.
 * Only verified returned symbols are counted; no rounded legacy cache fallback.
 * A complete returned scope is not proof of all portfolio funding or settlement.
 */
export function exactPeriodGrossRealized(scope:ExactAuditedScope,start:string,end:string){
 if(!day(start)||!day(end)||start>end)throw Error('Valid inclusive date window required.');
 const projection=buildExactVerifiedRealizedProjection(scope);
 let sum=rational(0n),verifiedCount=0,saleCount=0;
 const rows=projection.rows.map(row=>{
  if(row.status!=='verified_gross_basis')return {symbol:row.symbol,status:'unavailable' as const,reason:row.reason};
  const sales=row.saleRows.filter(s=>s.date>=start&&s.date<=end);
  const exact=sales.reduce((n,s)=>addR(n,fraction(s.grossFifoUsd)),rational(0n));
  sum=addR(sum,exact);verifiedCount++;saleCount+=sales.length;
  return {symbol:row.symbol,status:'verified_gross_basis' as const,saleCount:sales.length,grossFifoUsd:exactFraction(exact),displayUsd:sales.length?renderDisplay(exact):null};
 });
 const coverage=verifiedCount===0?'unavailable' as const:verifiedCount===projection.totalSymbols?'complete_returned_scope' as const:'partial' as const;
 return {portfolioId:projection.portfolioId,start,end,coverage,verifiedCount,totalSymbols:projection.totalSymbols,saleCount,rows,
   grossVerifiedSubtotalUsd:saleCount?exactFraction(sum):null,
   grossVerifiedSubtotalDisplayUsd:saleCount?renderDisplay(sum):null,
   periodCompleteness:'unavailable_without_statement_cutoff' as const,
   netRealized:'unavailable' as const,portfolioRoi:'not_derived' as const};
}
