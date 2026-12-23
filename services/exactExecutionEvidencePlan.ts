export type ExactSourceEvent={id:string;trade_date:string;trade_time:string;rank:number;type:'buy'|'sell';quantity:string;price:string;cash_sar:string;source_hash:string};
export type ExactEvidencePlan={id:string;account_id:string;portfolio_id:string;anchor_id:string;expected_cash:string;symbol:string;events:ExactSourceEvent[];expected_versions:Record<string,string>;reference_fx:'3.75';statement_evidence_hash:string;prior_audit_id:null};
const obj=(x:unknown):x is Record<string,unknown>=>!!x&&typeof x==='object'&&!Array.isArray(x);
const keys=(x:Record<string,unknown>,k:string[])=>Object.keys(x).length===k.length&&k.every(a=>Object.prototype.hasOwnProperty.call(x,a));
const uuid=(x:unknown):x is string=>typeof x==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(x);
const hash=(x:unknown)=>typeof x==='string'&&/^[a-f0-9]{64}$/.test(x);
const decimal=(x:unknown)=>typeof x==='string'&&/^\d{1,18}(\.\d{1,18})?$/.test(x)&&/[1-9]/.test(x);
const version=(x:unknown)=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}:\d{2})$/.test(x)&&Number.isFinite(Date.parse(x));
export function parseExactExecutionEvidencePlan(raw:string):ExactEvidencePlan[]{
 if(raw.length>2000000)throw Error('Plan too large.');
 const plans:unknown=JSON.parse(raw);
 if(!Array.isArray(plans)||plans.length<1||plans.length>25)throw Error('Complete reviewed symbol plans required.');
 const allIds=new Set<string>(),allHashes=new Set<string>();
 for(const p of plans){
  if(!obj(p)||!keys(p,['id','account_id','portfolio_id','anchor_id','expected_cash','symbol','events','expected_versions','reference_fx','statement_evidence_hash','prior_audit_id'])||![p.id,p.account_id,p.portfolio_id,p.anchor_id].every(uuid)||typeof p.expected_cash!=='string'||!/^[-]?\d{1,18}(\.\d{1,18})?$/.test(p.expected_cash)||typeof p.symbol!=='string'||!(/^[A-Z0-9.\-]{1,20}$/).test(p.symbol)||p.reference_fx!=='3.75'||!hash(p.statement_evidence_hash)||p.prior_audit_id!==null||!obj(p.expected_versions)||!Array.isArray(p.events)||p.events.length<1||p.events.length>5000)throw Error('Invalid exact source-only plan.');
  const ids=new Set<string>();
  for(const e of p.events){
   if(!obj(e)||!keys(e,['id','trade_date','trade_time','rank','type','quantity','price','cash_sar','source_hash'])||!uuid(e.id)||typeof e.trade_date!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(e.trade_date)||typeof e.trade_time!=='string'||!/^\d{2}:\d{2}:\d{2}(\.\d{1,6})?$/.test(e.trade_time)||typeof e.rank!=='number'||!Number.isSafeInteger(e.rank)||e.rank<0||!['buy','sell'].includes(String(e.type))||!decimal(e.quantity)||!decimal(e.price)||!decimal(e.cash_sar)||!hash(e.source_hash)||!version(p.expected_versions[e.id])||allIds.has(e.id)||allHashes.has(String(e.source_hash)))throw Error('Invalid or duplicate precise source execution.');
   ids.add(e.id);allIds.add(e.id);allHashes.add(String(e.source_hash));
  }
  if(Object.keys(p.expected_versions).length!==ids.size)throw Error('Incomplete exact timestamp map.');
 }
 const ps=plans as ExactEvidencePlan[],f=ps[0];
 if(new Set(ps.map(x=>x.symbol)).size!==ps.length||new Set(ps.map(x=>x.id)).size!==ps.length||ps.some(x=>x.account_id!==f.account_id||x.portfolio_id!==f.portfolio_id||x.anchor_id!==f.anchor_id||x.expected_cash!==f.expected_cash))throw Error('One account, portfolio, anchor and distinct symbols required.');
 return ps;
}
