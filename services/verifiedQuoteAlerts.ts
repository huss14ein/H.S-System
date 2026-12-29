import type { PriceAlert } from '../types';
import { canonicalQuoteLookupKey, type LiveQuoteRow } from './finnhubService';
import { isUsEquityQuoteSymbol } from './marketQuoteRouting';

/** Source evidence is deliberately process-local; cache/AI/manual/simulated values cannot acquire it. */
type Evidence={symbol:string;currency:'USD';source:'finnhub';sourceAt:number;price:number};
const evidence = new WeakMap<object,Evidence>();
export const VERIFIED_QUOTE_AGE_MS=120_000;
const MAX_GAP_MS=15*60_000;
export function attachFinnhubQuoteEvidence(quote:LiveQuoteRow, requested:string, providerSymbol:string, raw:{c?:unknown;t?:unknown}):void {
  const symbol=canonicalQuoteLookupKey(requested);
  if(!isUsEquityQuoteSymbol(requested)||!isUsEquityQuoteSymbol(providerSymbol)||canonicalQuoteLookupKey(providerSymbol)!==symbol||
      typeof raw.c!=='number'||!Number.isFinite(raw.c)||raw.c<=0||raw.c!==quote.price||typeof raw.t!=='number'||!Number.isSafeInteger(raw.t)||raw.t<=0)return;
  evidence.set(quote,{symbol,currency:'USD',source:'finnhub',sourceAt:raw.t*1000,price:raw.c});
}
export type MarketObservation={exchange:'US';session:'regular'|'pre-market'|'post-market';observedAt:number};
export function verifiedUsMarketObservation(raw:unknown, now:number):MarketObservation|null{
  if(!raw||typeof raw!=='object')return null;
  const r=raw as Record<string,unknown>;
  if(r.exchange!=='US'||r.isOpen!==true||!Object.prototype.hasOwnProperty.call(r,'holiday')||
      !(r.holiday===null||r.holiday===false||r.holiday==='')||
      !['regular','pre-market','post-market'].includes(String(r.session)))return null;
  return {exchange:'US',session:r.session as MarketObservation['session'],observedAt:now};
}
export type MarketQuoteQuality={symbol:string;currency:'USD'|'SAR'|null;provider:'finnhub'|null;price:number|null;sourceAt:number|null;session:string|null;observedAt:number;state:'verified_open_session'|'dated_session_held'|'stale'|'missing_source'|'conflicting_or_future'};
/** Source-specific quality, not the browser retrieval timestamp. Missing Saudi or alternative provider provenance is explicitly held. */
export function inspectMarketQuoteQuality(symbol:string,row:LiveQuoteRow|undefined,market:MarketObservation|null,now:number):MarketQuoteQuality{
 const key=canonicalQuoteLookupKey(symbol),e=row?evidence.get(row):undefined,base={symbol:key,currency:e?.currency??null,provider:e?.source??null,price:null,sourceAt:e?.sourceAt??null,session:market?.session??null,observedAt:now};
 if(!e)return {...base,session:null,state:'missing_source'};
 if(!row||e.symbol!==key||e.price!==row.price||now<e.sourceAt)return {...base,provider:null,currency:null,session:null,sourceAt:null,state:'conflicting_or_future'};
 if(now-e.sourceAt>VERIFIED_QUOTE_AGE_MS)return {...base,state:'stale',price:e.price};
 if(!market||market.observedAt>now||now-market.observedAt>VERIFIED_QUOTE_AGE_MS||nyDay(e.sourceAt)!==nyDay(market.observedAt))return {...base,state:'dated_session_held',price:e.price};
 return {...base,state:'verified_open_session',price:e.price};
}
export type AlertSample=Evidence&{session:string;target:number;owner:string;observedAt:number};
export type AlertCrossingState=Map<string,AlertSample>;
export type VerifiedAlertReceipt={alert_id:string;symbol:string;currency:'USD';provider:'finnhub';exchange:'US';session:string;prior_price:string;price:string;target:string;prior_source_at:string;prior_observed_at:string;source_at:string;observed_at:string};
const nyDay=(ms:number)=>new Intl.DateTimeFormat('en-CA',{timeZone:'America/New_York',year:'numeric',month:'2-digit',day:'2-digit'}).format(ms);
/** Two ordered, fresh observations in the same explicit provider session; a restart initializes silently. */
export function evaluateVerifiedQuoteAlerts(alerts:PriceAlert[], rows:Record<string,LiveQuoteRow>, prior:AlertCrossingState,
    owner:string|null, market:MarketObservation|null, now:number):{state:AlertCrossingState;triggered:PriceAlert[];receipts:VerifiedAlertReceipt[]}{
  const state:AlertCrossingState=new Map(),triggered:PriceAlert[]=[],receipts:VerifiedAlertReceipt[]=[];
  if(!owner||!market||now-market.observedAt<0||now-market.observedAt>VERIFIED_QUOTE_AGE_MS)return {state,triggered,receipts};
  const valid=new Map<string,Evidence>(), conflicts=new Set<string>();
  for(const [key,row] of Object.entries(rows)){
    if(!row)continue;
    const e=evidence.get(row);
    if(!e||!isUsEquityQuoteSymbol(key)||canonicalQuoteLookupKey(key)!==e.symbol||e.price!==row.price||
      now-e.sourceAt<0||now-e.sourceAt>VERIFIED_QUOTE_AGE_MS||nyDay(e.sourceAt)!==nyDay(market.observedAt))continue;
    const p=valid.get(e.symbol);
    if(p&&(p.price!==e.price||p.sourceAt!==e.sourceAt))conflicts.add(e.symbol);
    valid.set(e.symbol,e);
  }
  const ids=new Set<string>();for(const a of alerts){
    if(ids.has(a.id)){state.delete(a.id);const i=triggered.findIndex(x=>x.id===a.id);if(i>=0){triggered.splice(i,1);receipts.splice(i,1);}continue;}ids.add(a.id);
    if(a.status!=='active'||a.user_id!==owner||a.currency!=='USD'||!isUsEquityQuoteSymbol(a.symbol)||!Number.isFinite(a.targetPrice)||a.targetPrice<=0)continue;
    const symbol=canonicalQuoteLookupKey(a.symbol),e=valid.get(symbol),p=prior.get(a.id);
    if(conflicts.has(symbol))continue;
    // Missing or conflicting source resets the silent baseline; never infer a crossing through a gap.
    if(!e)continue;
    const sample={...e,session:market.session,target:a.targetPrice,owner,observedAt:market.observedAt};
    if(p&&p.owner===owner&&p.symbol===symbol&&p.target===sample.target&&p.session===sample.session&&
      e.sourceAt>p.sourceAt&&e.sourceAt-p.sourceAt<=MAX_GAP_MS&&nyDay(p.sourceAt)===nyDay(e.sourceAt)&&
      ((p.price<sample.target&&e.price>=sample.target)||(p.price>sample.target&&e.price<=sample.target))){
      triggered.push({...a,status:'triggered'});
      receipts.push({alert_id:a.id,symbol:a.symbol,currency:'USD',provider:'finnhub',exchange:'US',session:sample.session,prior_price:String(p.price),price:String(e.price),target:String(a.targetPrice),prior_source_at:new Date(p.sourceAt).toISOString(),prior_observed_at:new Date(p.observedAt).toISOString(),source_at:new Date(e.sourceAt).toISOString(),observed_at:new Date(market.observedAt).toISOString()});continue;
    }
    if(p&&p.owner===owner&&p.symbol===symbol&&p.target===sample.target&&p.session===sample.session&&p.sourceAt>=e.sourceAt)state.set(a.id,p);
    else state.set(a.id,sample);
  }
  return {state,triggered,receipts};
}
