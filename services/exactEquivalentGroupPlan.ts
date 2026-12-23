import {type ExactSourceEvent} from './exactExecutionEvidencePlan';
export type EquivalentGroupPlan={id:string;account_id:string;portfolio_id:string;anchor_id:string;expected_cash:string;symbol:string;events:ExactSourceEvent[];expected_versions:Record<string,string>;reference_fx:'3.75';statement_evidence_hash:string;groups:{id:string;source_ids:string[];legacy_ids:string[]}[]};
const object=(x:unknown):x is Record<string,unknown>=>!!x&&typeof x==='object'&&!Array.isArray(x);
const hasKeys=(x:Record<string,unknown>,k:string[])=>Object.keys(x).length===k.length&&k.every(a=>Object.prototype.hasOwnProperty.call(x,a));
const uuid=(x:unknown):x is string=>typeof x==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(x);
const sha=(x:unknown):x is string=>typeof x==='string'&&/^[a-f0-9]{64}$/.test(x);
const decimal=(x:unknown)=>typeof x==='string'&&/^\d{1,18}(\.\d{1,18})?$/.test(x)&&/[1-9]/.test(x);
const version=(x:unknown)=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}:\d{2})$/.test(x)&&Number.isFinite(Date.parse(x));
export function parseEquivalentGroupPlan(raw:string):EquivalentGroupPlan[]{
 if(raw.length>2000000)throw Error('Plan too large.');
 const plans:unknown=JSON.parse(raw);
 if(!Array.isArray(plans)||plans.length<1||plans.length>25)throw Error('Reviewed group batch required.');
 const globalSource=new Set<string>(),globalHashes=new Set<string>(),globalLegacy=new Set<string>(),globalGroups=new Set<string>();
 for(const p of plans){
  if(!object(p)||!hasKeys(p,['id','account_id','portfolio_id','anchor_id','expected_cash','symbol','events','expected_versions','reference_fx','statement_evidence_hash','groups'])||![p.id,p.account_id,p.portfolio_id,p.anchor_id].every(uuid)||typeof p.expected_cash!=='string'||!/^[-]?\d{1,18}(\.\d{1,18})?$/.test(p.expected_cash)||typeof p.symbol!=='string'||!(/^[A-Z][A-Z0-9.\-]{0,19}$/).test(p.symbol)||p.reference_fx!=='3.75'||!sha(p.statement_evidence_hash)||!object(p.expected_versions)||!Array.isArray(p.events)||p.events.length<2||p.events.length>5000||!Array.isArray(p.groups)||!p.groups.length)throw Error('Invalid exact group plan.');
  const sources=new Set<string>(),legacy=new Set<string>();
  for(const e of p.events){
   if(!object(e)||!hasKeys(e,['id','trade_date','trade_time','rank','type','quantity','price','cash_sar','source_hash'])||!uuid(e.id)||typeof e.trade_date!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(e.trade_date)||typeof e.trade_time!=='string'||!/^\d{2}:\d{2}:\d{2}(\.\d{1,6})?$/.test(e.trade_time)||typeof e.rank!=='number'||!Number.isSafeInteger(e.rank)||e.rank<0||!['buy','sell'].includes(String(e.type))||!decimal(e.quantity)||!decimal(e.price)||!decimal(e.cash_sar)||!sha(e.source_hash)||globalSource.has(e.id)||globalHashes.has(e.source_hash))throw Error('Invalid or repeated exact source execution.');
   sources.add(e.id);globalSource.add(e.id);globalHashes.add(e.source_hash);
  }
  for(const [id,v] of Object.entries(p.expected_versions)){if(!uuid(id)||!version(v)||globalLegacy.has(id)||globalSource.has(id))throw Error('Invalid separate legacy version identity.');legacy.add(id);globalLegacy.add(id);}
  let multiple=false;const usedSource=new Set<string>(),usedLegacy=new Set<string>();
  for(const g of p.groups){
   if(!object(g)||!hasKeys(g,['id','source_ids','legacy_ids'])||!uuid(g.id)||globalGroups.has(g.id)||!Array.isArray(g.source_ids)||!Array.isArray(g.legacy_ids)||!g.source_ids.length||g.source_ids.length!==g.legacy_ids.length)throw Error('Invalid equivalent group multiplicity.');
   globalGroups.add(g.id);if(g.source_ids.length>1)multiple=true;
   for(const id of g.source_ids){if(!uuid(id)||!sources.has(id)||usedSource.has(id))throw Error('Incomplete or repeated source member.');usedSource.add(id);}
   for(const id of g.legacy_ids){if(!uuid(id)||!legacy.has(id)||usedLegacy.has(id))throw Error('Incomplete or repeated legacy member.');usedLegacy.add(id);}
  }
  if(!multiple||usedSource.size!==sources.size||usedLegacy.size!==legacy.size||sources.size!==legacy.size)throw Error('Complete equivalent group coverage required.');
 }
 if([...globalSource].some(x=>globalLegacy.has(x)))throw Error('Source evidence IDs must be separate from legacy IDs.');
 const result=plans as EquivalentGroupPlan[],first=result[0];
 if(new Set(result.map(p=>p.symbol)).size!==result.length||new Set(result.map(p=>p.id)).size!==result.length||result.some(p=>p.account_id!==first.account_id||p.portfolio_id!==first.portfolio_id||p.anchor_id!==first.anchor_id||p.expected_cash!==first.expected_cash))throw Error('One owned account, portfolio and anchor required.');
 return result;
}
