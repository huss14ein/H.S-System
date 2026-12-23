// Historical provider statement history only. Never a ledger or ROI calculation.
type RecordValue = Record<string, unknown>;
export type CorporateCashHistorySummary = {
 id:string;symbol:string;source_through:string;raw_trade_count:number;reversal_count:number;unmatched_legacy_count:number;
 source_buy_debits_sar:string;source_sell_credits_sar:string;source_reversal_debits_sar:string;source_net_cash_sar:string;
 source_only:true;fifo:'unavailable';net_realized:'unavailable';roi:'unavailable';fresh?:boolean;revoked?:boolean;
};
export type CorporateCashHistoryEvent = {sequence:number;source_date:string;source_time:string;kind:'buy'|'sell'|'corporate_reversal_cash';signed_sar:string;quantity?:string;price_usd?:string};
export type CorporateCashHistory = {events:CorporateCashHistoryEvent[];unmatchedCount:number};
const object=(v:unknown):v is RecordValue=>!!v&&typeof v==='object'&&!Array.isArray(v);
const decimal=(v:unknown):v is string=>typeof v==='string'&&/^-?\d{1,18}(\.\d{1,18})?$/.test(v);
// Compare source decimals with exact common scale, not JS Number or a reference FX rate.
const units=(v:string)=>{const neg=v.startsWith('-');const [a,b='']= (neg?v.slice(1):v).split('.');return BigInt(a+b.padEnd(18,'0'))*(neg?-1n:1n);};
const id=(v:unknown):v is string=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
export function readCorporateCashSourceHistory(summary:CorporateCashHistorySummary, row:unknown):CorporateCashHistory|null {
 if(summary.fresh!==true||summary.revoked!==false||summary.source_only!==true||summary.fifo!=='unavailable'||summary.net_realized!=='unavailable'||summary.roi!=='unavailable'||!object(row)||row.id!==summary.id||!Array.isArray(row.source_events)||!Array.isArray(row.unmatched_legacy_ids))return null;
 const sums=[summary.source_buy_debits_sar,summary.source_sell_credits_sar,summary.source_reversal_debits_sar,summary.source_net_cash_sar];
 if(!sums.every(decimal))return null;
 const unmatched=row.unmatched_legacy_ids;
 if(!unmatched.every(id)||new Set(unmatched).size!==unmatched.length||unmatched.length!==summary.unmatched_legacy_count)return null;
 let buy=0n,sell=0n,reversal=0n,seq=0,tradeCount=0,reversalCount=0,lastDate='';
 const hashes=new Set<string>(),linked=new Set<string>(),events:CorporateCashHistoryEvent[]=[];
 for(const e of row.source_events){
  if(!object(e)||typeof e.source_hash!=='string'||!/^([0-9a-f]{64})$/.test(e.source_hash)||hashes.has(e.source_hash)||typeof e.sequence!=='number'||!Number.isSafeInteger(e.sequence)||e.sequence<=seq||typeof e.source_date!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(e.source_date)||e.source_date<lastDate||typeof e.source_time!=='string'||!/^\d{2}:\d{2}:\d{2}$/.test(e.source_time)||!decimal(e.signed_sar)||!decimal(e.opening_sar)||!decimal(e.closing_sar))return null;
  const amount=units(e.signed_sar);
  if(!amount||units(e.opening_sar)+amount!==units(e.closing_sar))return null;
  hashes.add(e.source_hash);seq=e.sequence;lastDate=e.source_date;
  const base={sequence:seq,source_date:e.source_date,source_time:e.source_time,signed_sar:e.signed_sar};
  if(e.kind==='buy'||e.kind==='sell'){
   if(!id(e.legacy_id)||linked.has(e.legacy_id)||unmatched.includes(e.legacy_id)||!decimal(e.quantity)||units(e.quantity)<=0n||!decimal(e.price_usd)||units(e.price_usd)<=0n||(e.kind==='buy'?amount>=0n:amount<=0n))return null;
   linked.add(e.legacy_id);tradeCount++;
   if(e.kind==='buy')buy-=amount;else sell+=amount;
   events.push({...base,kind:e.kind,quantity:e.quantity,price_usd:e.price_usd});
  }else if(e.kind==='corporate_reversal_cash'){
   if(amount>=0n||'quantity'in e||'price_usd'in e||'legacy_id'in e)return null;
   reversalCount++;reversal-=amount;
   events.push({...base,kind:e.kind});
  }else return null;
 }
 if(lastDate!==summary.source_through||tradeCount!==summary.raw_trade_count||reversalCount!==summary.reversal_count||tradeCount===0||reversalCount===0||buy!==units(sums[0])||sell!==units(sums[1])||reversal!==units(sums[2])||sell-buy-reversal!==units(sums[3]))return null;
 return {events,unmatchedCount:unmatched.length};
}
