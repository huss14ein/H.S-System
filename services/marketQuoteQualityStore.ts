import {useSyncExternalStore} from 'react';
import {inspectMarketQuoteQuality,type MarketObservation,type MarketQuoteQuality} from './verifiedQuoteAlerts';
import {canonicalQuoteLookupKey} from './finnhubService';
import type {LiveQuoteRow} from './finnhubService';
type Snapshot={owner:string|null;rows:MarketQuoteQuality[]};
const EMPTY:Snapshot={owner:null,rows:[]};
let snapshot=EMPTY;
const subs=new Set<()=>void>();
const read=()=>snapshot;
function sub(fn:()=>void){subs.add(fn);return ()=>subs.delete(fn);}
export function publishMarketQuoteQuality(owner:string|null,symbols:string[],direct:Record<string,LiveQuoteRow>,session:MarketObservation|null,now:number){
 if(!owner){snapshot=EMPTY;}else{
 const rows=[...new Set(symbols.map(canonicalQuoteLookupKey))].map(s=>{
 const candidates=Object.entries(direct).filter(([k])=>canonicalQuoteLookupKey(k)===s).map(([,r])=>inspectMarketQuoteQuality(s,r,session,now));
 const first=candidates[0]??inspectMarketQuoteQuality(s,undefined,session,now);
 if(candidates.some(r=>r.price!==first.price||r.sourceAt!==first.sourceAt||r.state!==first.state))return {...first,currency:null,provider:null,price:null,sourceAt:null,session:null,state:'conflicting_or_future' as const};
 return first;
 });snapshot={owner,rows};
 }
 for(const fn of subs)fn();
}
export function useMarketQuoteQuality(owner:string|null){const s=useSyncExternalStore(sub,read,()=>EMPTY);return s.owner===owner?s.rows:EMPTY.rows;}
