// Source-reviewed USD execution / SAR cash settlement. Never infer or replace FX.
// Immutable database receipt is separately read; a generated FX key without matching
// source facts is HELD, not a native-dollar amount to reconvert.
import Decimal from 'decimal.js';
import type {InvestmentTransaction,ReviewedMarketSettlement,TradeCurrency} from '../types';
const D=Decimal.clone({precision:80});
const exact=(v:unknown):v is string=>typeof v==='string'&&/^-?\d{1,18}(\.\d{1,18})?$/.test(v);
const hash=(v:unknown):v is string=>typeof v==='string'&&/^[a-f0-9]{64}$/.test(v);
const safe=(v:string,minor=false):number=>{const d=new D(v),n=d.toNumber();return Number.isFinite(n)&&new D(String(n)).eq(d)&&(!minor||d.abs().times(100).lte(Number.MAX_SAFE_INTEGER))?n:Number.NaN;};
const date=(v:unknown):v is string=>typeof v==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(v);
export const isReviewedMarketFxKey=(t:Partial<InvestmentTransaction>&{idempotency_key?:string})=>String(t.idempotencyKey??t.idempotency_key??'').startsWith('source-market-fx-fill|');
function valid(v:unknown):v is ReviewedMarketSettlement{
 const f=v as ReviewedMarketSettlement;
 if(!f||f.authority!=='immutable_reviewed_market_settlement'||f.financial_posting!==false||f.nativeCurrency!=='USD'||f.settlementCurrency!=='SAR'||!['buy','sell'].includes(f.type)
 ||![f.transactionId,f.accountId,f.portfolioId,f.symbol,f.fxReference].every(x=>typeof x==='string'&&x.length>0)||!hash(f.sourceHash)||!hash(f.documentSha)||!date(f.date)||!date(f.executionDate)||!date(f.settlementDate)||f.date!==f.settlementDate||f.executionDate>f.settlementDate
 ||![f.nativeNet,f.gross,f.fee,f.tax,f.cashSigned,f.fxRate,f.fxResidual].every(exact)||!/^\d+$/.test(f.ordinal)||!/^\d+$/.test(f.page))return false;
 try{const net=new D(f.nativeNet),gross=new D(f.gross),fee=new D(f.fee),tax=new D(f.tax),cash=new D(f.cashSigned),fx=new D(f.fxRate),res=new D(f.fxResidual),buy=f.type==='buy';
  return net.gt(0)&&gross.gt(0)&&fee.gte(0)&&tax.gte(0)&&fx.gt(0)&&cash.decimalPlaces()<=2&&(buy?cash.lt(0):cash.gt(0))
   &&net.eq(buy?gross.plus(fee).plus(tax):gross.minus(fee).minus(tax))&&cash.eq(net.times(fx).times(buy?-1:1).plus(res))&&(res.eq(0)||typeof f.fxResidualReason==='string'&&f.fxResidualReason.trim().length>=3);
 }catch{return false;}
}
export function parseReviewedMarketSettlements(raw:unknown):ReviewedMarketSettlement[]|null{
 if(!Array.isArray(raw)||!raw.every(valid))return null;const rows=raw as ReviewedMarketSettlement[];
 return new Set(rows.map(f=>f.transactionId)).size===rows.length&&new Set(rows.map(f=>f.sourceHash)).size===rows.length?rows:null;
}
function matches(t:Partial<InvestmentTransaction>&{idempotency_key?:string;account_id?:string;portfolio_id?:string},f:ReviewedMarketSettlement):boolean{
 if(!valid(f)||String(t.idempotencyKey??t.idempotency_key)!=='source-market-fx-fill|'+f.sourceHash||t.id!==f.transactionId||(t.accountId??t.account_id)!==f.accountId||(t.portfolioId??t.portfolio_id)!==f.portfolioId||t.symbol!==f.symbol||t.type!==f.type||t.currency!==f.nativeCurrency||String(t.date??'').slice(0,10)!==f.date)return false;
 try{return new D(String(t.total)).eq(f.nativeNet)&&new D(String(t.quantity)).times(String(t.price)).eq(f.gross)&&new D(String(t.fees)).eq(new D(f.fee).plus(f.tax));}catch{return false;}
}
export function annotateReviewedMarketSettlements(rows:InvestmentTransaction[],facts:ReviewedMarketSettlement[]|null):InvestmentTransaction[]{
 const byId=new Map((facts??[]).map(f=>[f.transactionId,f]));
 return rows.map(t=>{if(!isReviewedMarketFxKey(t))return t;const f=byId.get(t.id);return {...t,reviewedMarketSettlement:f&&matches(t,f)?f:null};});
}
/** undefined only on non-FX rows; null means explicit source held. */
export function marketSettlement(t:Partial<InvestmentTransaction>&{idempotency_key?:string}):ReviewedMarketSettlement|null|undefined{
 if(!isReviewedMarketFxKey(t))return undefined;const f=t.reviewedMarketSettlement;return f&&matches(t,f)?f:null;
}
/** Exact source signed SAR cash. NaN means held and must not fall back to generic FX. */
export function reviewedMarketCashSarSigned(t:Partial<InvestmentTransaction>&{idempotency_key?:string}):number|undefined{
 const f=marketSettlement(t);return f===undefined?undefined:f===null?Number.NaN:safe(f.cashSigned,true);
}
export function reviewedMarketCashAmount(t:Partial<InvestmentTransaction>&{idempotency_key?:string},target:TradeCurrency='SAR'):number|undefined{
 const f=marketSettlement(t);return f===undefined?undefined:f===null?Number.NaN:Math.abs(safe(target==='SAR'?f.cashSigned:f.nativeNet,target==='SAR'));
}
export function hasHeldReviewedMarketSettlement(rows:readonly InvestmentTransaction[]|undefined|null):boolean{
 return (rows??[]).some(t=>{const f=marketSettlement(t);return f===null||f!==undefined&&(!Number.isFinite(safe(f.cashSigned,true))||!Number.isFinite(safe(f.nativeNet)));});
}
