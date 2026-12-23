import {type ExactSourceEvent} from './exactExecutionEvidencePlan';
export type NativeSarPlan={id:string;account_id:string;portfolio_id:string;anchor_id:string;expected_cash:string;symbol:string;events:ExactSourceEvent[];expected_versions:Record<string,string>;statement_hash:string;identity_hash:string;isin:string;venue:'SAUDI_EXCHANGE';price_currency:'SAR';cash_currency:'SAR';legacy_links:{source_id:string;legacy_id:string}[]};
const object=(x:unknown):x is Record<string,unknown>=>!!x&&typeof x==='object'&&!Array.isArray(x);
const hasKeys=(x:Record<string,unknown>,k:string[])=>Object.keys(x).length===k.length&&k.every(a=>Object.prototype.hasOwnProperty.call(x,a));
const uuid=(x:unknown):x is string=>typeof x==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(x);
const sha=(x:unknown):x is string=>typeof x==='string'&&/^[a-f0-9]{64}$/.test(x);
const decimal=(x:unknown)=>typeof x==='string'&&/^\d{1,18}(\.\d{1,18})?$/.test(x)&&/[1-9]/.test(x);
const version=(x:unknown)=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}:\d{2})$/.test(x)&&Number.isFinite(Date.parse(x));
export function parseNativeSarPlan(raw:string):NativeSarPlan{
 if(raw.length>2000000)throw Error('Plan too large.');
 const p:unknown=JSON.parse(raw);
 if(!object(p)||!hasKeys(p,['id','account_id','portfolio_id','anchor_id','expected_cash','symbol','events','expected_versions','statement_hash','identity_hash','isin','venue','price_currency','cash_currency','legacy_links'])||![p.id,p.account_id,p.portfolio_id,p.anchor_id].every(uuid)||typeof p.expected_cash!=='string'||!/^[-]?\d{1,18}(\.\d{1,18})?$/.test(p.expected_cash)||typeof p.symbol!=='string'||!/^[0-9]{4,6}$/.test(p.symbol)||p.venue!=='SAUDI_EXCHANGE'||p.price_currency!=='SAR'||p.cash_currency!=='SAR'||typeof p.isin!=='string'||!/^SA[A-Z0-9]{10}$/.test(p.isin)||!sha(p.statement_hash)||!sha(p.identity_hash)||!object(p.expected_versions)||!Array.isArray(p.events)||!p.events.length||p.events.length>5000||!Array.isArray(p.legacy_links))throw Error('Exact native SAR source and identity required.');
 const sources=new Set<string>(),hashes=new Set<string>(),legacy=new Set<string>();
 for(const e of p.events){
  if(!object(e)||!hasKeys(e,['id','trade_date','trade_time','rank','type','quantity','price','cash_sar','source_hash'])||!uuid(e.id)||typeof e.trade_date!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(e.trade_date)||typeof e.trade_time!=='string'||!/^\d{2}:\d{2}:\d{2}(\.\d{1,6})?$/.test(e.trade_time)||typeof e.rank!=='number'||!Number.isSafeInteger(e.rank)||e.rank<0||!['buy','sell'].includes(String(e.type))||!decimal(e.quantity)||!decimal(e.price)||!decimal(e.cash_sar)||!sha(e.source_hash)||sources.has(e.id)||hashes.has(e.source_hash))throw Error('Invalid or repeated native source fact.');
  sources.add(e.id);hashes.add(e.source_hash);
 }
 for(const [id,v] of Object.entries(p.expected_versions)){if(!uuid(id)||!version(v)||sources.has(id))throw Error('Separate legacy identity/version required.');legacy.add(id);}
 const usedSource=new Set<string>(),usedLegacy=new Set<string>();
 for(const link of p.legacy_links){if(!object(link)||!hasKeys(link,['source_id','legacy_id'])||!uuid(link.source_id)||!uuid(link.legacy_id)||!sources.has(link.source_id)||!legacy.has(link.legacy_id)||usedSource.has(link.source_id)||usedLegacy.has(link.legacy_id))throw Error('Native source link incomplete or ambiguous.');usedSource.add(link.source_id);usedLegacy.add(link.legacy_id);}
 if(usedSource.size!==sources.size||usedLegacy.size!==legacy.size||sources.size!==legacy.size)throw Error('Complete native source and legacy coverage required.');
 return p as NativeSarPlan;
}
