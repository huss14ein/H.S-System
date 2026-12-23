import Decimal from 'decimal.js';
import type { InvestmentTransaction,InvestmentCostLot } from '../types';
const D=Decimal.clone({precision:50,rounding:Decimal.ROUND_HALF_UP});
/** Numeric SQL round(x,2) uses half-away-from-zero, not JS Math.round for negative ties. */
export function roundFifoRealizedPnL(n:number):number {
 if(!Number.isFinite(n))throw Error('Invalid realized P/L');
 return new D(n).toDecimalPlaces(2,Decimal.ROUND_HALF_UP).toNumber();
}
export function isVerifiedTrade(t:InvestmentTransaction):boolean {
 return Boolean(t.verifiedTradeHistoryRepairId)||t.verifiedExecutionRank!==undefined||String(t.note??'').startsWith('historical_statement: verified trade history');
}
/** Exact decimal FIFO on already chronological, same-symbol no-corporate-action ledger. */
export function replayVerifiedFifo(txs:readonly InvestmentTransaction[],bookCurrency:'SAR'|'USD'){
 const lots:{q:Decimal;price:Decimal}[]=[];const byTransaction=new Map<string,number>();
 let total=new D(0);
 for(const t of txs){
  if(t.type!=='buy'&&t.type!=='sell')continue;
  if(t.currency!==bookCurrency||!Number.isFinite(t.quantity)||!Number.isFinite(t.price)||!Number.isFinite(t.total))return null;
  const q=new D(t.quantity),gross=new D(t.total),p=new D(t.price);
  if(!q.gt(0)||!p.gt(0)||!gross.gt(0))return null;
  // Verified gross must not have lost its original four/six-place execution precision.
  if(isVerifiedTrade(t)&&!gross.eq(q.mul(p)))return null;
  const px=isVerifiedTrade(t)?p:gross.div(q);
  if(t.type==='buy'){lots.push({q,price:px});continue;}
  let left=q,realized=new D(0);
  for(const lot of lots){if(left.isZero())break;const take=Decimal.min(left,lot.q);realized=realized.plus(px.minus(lot.price).mul(take));lot.q=lot.q.minus(take);left=left.minus(take);}
  if(!left.isZero())return null;
  while(lots[0]?.q.isZero())lots.shift();
  total=total.plus(realized);byTransaction.set(t.id,realized.toNumber());
 }
 return {raw:total.toNumber(),rounded:total.toDecimalPlaces(2,Decimal.ROUND_HALF_UP).toNumber(),byTransaction};
}
/** On an actual touched-symbol replay, retain existing audited source-lot identity even if quantity changes. */
export function retainVerifiedLotIds(next:readonly InvestmentCostLot[],existing:readonly InvestmentCostLot[]):InvestmentCostLot[]{
 const key=(l:InvestmentCostLot)=>JSON.stringify([l.portfolioId,l.symbol,l.acquisitionDate,l.bookCurrency,l.costPerShare,l.sourceTransactionId,l.verifiedAcquisitionRank]);
 const map=new Map<string,InvestmentCostLot>();const ambiguous=new Set<string>();
 for(const l of existing)if(l.sourceTransactionId&&l.verifiedAcquisitionRank!==undefined){const k=key(l);if(map.has(k))ambiguous.add(k);map.set(k,l);}
 const nextCounts=new Map<string,number>();for(const l of next){const k=key(l);nextCounts.set(k,(nextCounts.get(k)??0)+1);}
 return next.map(l=>{const k=key(l),old=map.get(k);return old&&!ambiguous.has(k)&&nextCounts.get(k)===1&&l.verifiedAcquisitionRank!==undefined&&l.sourceTransactionId?{...l,id:old.id}:l;});
}
