import {parseExactExecutionEvidencePlan,type ExactEvidencePlan} from './exactExecutionEvidencePlan';
const obj=(x:unknown):x is Record<string,unknown>=>!!x&&typeof x==='object'&&!Array.isArray(x);
const keys=(x:Record<string,unknown>,ks:string[])=>Object.keys(x).length===ks.length&&ks.every(k=>Object.prototype.hasOwnProperty.call(x,k));
const uuid=(x:unknown):x is string=>typeof x==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(x);
const number=(x:unknown,negative=true):x is string=>typeof x==='string'&&(negative?/^-?\d{1,20}(\.\d{1,28})?$/:/^\d{1,20}(\.\d{1,28})?$/).test(x);
const ymd=(x:unknown)=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x+'T00:00:00Z'))&&new Date(x+'T00:00:00Z').toISOString().slice(0,10)===x;
const symbol=(x:unknown)=>typeof x==='string'&&/^[A-Z0-9.\-]{1,20}$/.test(x);
export type ExactClosedMonetaryPlan=ExactEvidencePlan&{expected_changes:{id:string;old_price:string;old_gross:string;new_price:string;new_gross:string}[];expected_lots:{id:string;source_transaction_id:string;quantity_remaining:string;cost_per_share:string;acquisition_date:string}[];expected_old_realized:string};
export type ExactClosedMonetaryBatch={batch_id:string;plans:ExactClosedMonetaryPlan[]};
export type ExactClosedMonetaryReversal={batch_id:string;reversal_id:string;anchor_id:string;expected_cash:string;expected_symbols:string[]};
export function parseExactClosedMonetaryBatch(raw:string):ExactClosedMonetaryBatch{
 if(raw.length>2000000)throw Error('Reviewed plan too large.');
 const v:unknown=JSON.parse(raw);
 if(!obj(v)||!keys(v,['batch_id','plans'])||!uuid(v.batch_id)||!Array.isArray(v.plans))throw Error('Complete reviewed closed monetary batch required.');
 const core:unknown[]=[],allChanges=new Set<string>(),allLots=new Set<string>();
 for(const p of v.plans){
  if(!obj(p))throw Error('Invalid closed monetary scope.');
  const {expected_changes,expected_lots,expected_old_realized,...evidence}=p;
  if(!Array.isArray(expected_changes)||!expected_changes.length||!Array.isArray(expected_lots)||!number(expected_old_realized)||!Array.isArray(evidence.events))throw Error('Exact reviewed monetary and lot values required.');
  const eventIds=new Set(evidence.events.filter(obj).map(e=>e.id));
  for(const c of expected_changes){
   if(!obj(c)||!keys(c,['id','old_price','old_gross','new_price','new_gross'])||!uuid(c.id)||!eventIds.has(c.id)||allChanges.has(c.id)||!number(c.old_price)||!number(c.old_gross)||!number(c.new_price,false)||!number(c.new_gross,false))throw Error('Invalid or duplicate reviewed monetary change.');
   allChanges.add(c.id);
  }
  for(const l of expected_lots){
   if(!obj(l)||!keys(l,['id','source_transaction_id','quantity_remaining','cost_per_share','acquisition_date'])||!uuid(l.id)||!uuid(l.source_transaction_id)||!eventIds.has(l.source_transaction_id)||allLots.has(l.id)||!number(l.quantity_remaining,false)||!number(l.cost_per_share,false)||!ymd(l.acquisition_date))throw Error('Invalid or duplicate reviewed lot lineage.');
   allLots.add(l.id);
  }
  core.push(evidence);
 }
 const evidence=parseExactExecutionEvidencePlan(JSON.stringify(core));if(evidence.some(p=>p.id===v.batch_id))throw Error('Batch identity must be distinct.');
 return v as unknown as ExactClosedMonetaryBatch;
}
export function parseExactClosedMonetaryReversal(raw:string):ExactClosedMonetaryReversal{
 if(raw.length>2000000)throw Error('Reviewed reversal too large.');
 const v:unknown=JSON.parse(raw);
 if(!obj(v)||!keys(v,['batch_id','reversal_id','anchor_id','expected_cash','expected_symbols'])||!uuid(v.batch_id)||!uuid(v.reversal_id)||v.batch_id===v.reversal_id||!uuid(v.anchor_id)||!number(v.expected_cash)||!Array.isArray(v.expected_symbols)||!v.expected_symbols.length||v.expected_symbols.length>25||!v.expected_symbols.every(symbol)||new Set(v.expected_symbols).size!==v.expected_symbols.length)throw Error('Complete exact reviewed reversal required.');
 return v as unknown as ExactClosedMonetaryReversal;
}
