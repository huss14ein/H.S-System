import type {FinancialData,Transaction} from '../types';
import {bookedMinorUnits} from './transactionBudgetAllocations';
export type MixedRetirementAllocation={kind:'protection'|'provider_fee';category:string;minor:string};
export type MixedRetirementFact={event_id:string;plan_id:string;transaction_id:string;posted_date:string;payment_minor:string;principal_minor:string;protection_minor:string;fee_minor:string;expense_minor:string;allocations:MixedRetirementAllocation[];currency:'SAR';status:'ready_mapping'|'applied'|'reversed'|'stale';financial_posting:false;raw_book_unchanged:true};
type Input=Pick<FinancialData,'transactions'|'retirementProviderScopeHeld'|'retirementMixedBudgetFacts'>|null|undefined;
const minor=(v:unknown):bigint|null=>typeof v==='string'&&/^\d{1,15}$/.test(v)?BigInt(v):null;
export function parseRetirementMixedBudgetFacts(raw:unknown):MixedRetirementFact[]|null{
 if(!Array.isArray(raw))return null;const seen=new Set<string>(),txids=new Set<string>();
 for(const f of raw){if(!f||typeof f.event_id!=='string'||seen.has(f.event_id)||typeof f.transaction_id!=='string'||typeof f.plan_id!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(f.posted_date)||f.currency!=='SAR'||!['ready_mapping','applied','reversed','stale'].includes(f.status)||f.financial_posting!==false||f.raw_book_unchanged!==true||!Array.isArray(f.allocations))return null;
 const vals=[f.payment_minor,f.principal_minor,f.protection_minor,f.fee_minor,f.expense_minor].map(minor);if(vals.some(n=>n===null))return null;const [payment,principal,protection,fee,expense]=vals as bigint[];
 if(principal<=0n||expense<=0n||protection+fee!==expense||principal+expense!==payment)return null;
 if(f.status!=='ready_mapping'){const ks=new Set<string>();for(const a of f.allocations){if(!a||!['protection','provider_fee'].includes(a.kind)||ks.has(a.kind)||typeof a.category!=='string'||!a.category.trim()||minor(a.minor)!==(a.kind==='protection'?protection:fee)||minor(a.minor)===0n)return null;ks.add(a.kind);}if((protection>0n)!==ks.has('protection')||(fee>0n)!==ks.has('provider_fee'))return null;}
 if(f.status==='applied'){if(txids.has(f.transaction_id))return null;txids.add(f.transaction_id);}seen.add(f.event_id);
 }
 return raw as MixedRetirementFact[];
}
/** Only transient copies; no category, date, amount or other raw transaction row is persisted. */
type MixedProjectedTransaction=Transaction&{retirementMixedBudgetExcluded?:boolean;retirementMixedBudgetProjection?:boolean};
export const isRetirementMixedRaw=(t:{retirementMixedBudgetExcluded?:boolean})=>t.retirementMixedBudgetExcluded===true;
/** Generic cashflow/expense consumers must not count the full source charge as expense. */
export function annotateRetirementMixedTransactions(rows:Transaction[],data:Input):Transaction[]{
 const ids=new Set((data?.retirementMixedBudgetFacts??[]).filter(f=>f.status==='applied').map(f=>f.transaction_id));
 return rows.map(t=>ids.has(t.id)&&!(t as MixedProjectedTransaction).retirementMixedBudgetProjection?{...t,retirementMixedBudgetExcluded:true}:t);
}
export function hasRetirementMixedAccounting(data:Input):boolean{return !!data?.retirementMixedBudgetFacts?.some(f=>f.status==='applied'||f.status==='stale'||f.status==='ready_mapping')||!!(data?.retirementProviderScopeHeld&&data.retirementMixedBudgetFacts==null);}
export function projectRetirementMixedBudget(rows:Transaction[],data:Input):{transactions:Transaction[];complete:boolean}{
 const facts=data?.retirementMixedBudgetFacts;
 if(data?.retirementProviderScopeHeld&&facts==null||facts?.some(f=>f.status==='stale'||f.status==='ready_mapping'))return {transactions:rows,complete:false};
 const active=facts?.filter(f=>f.status==='applied')??[];if(!active.length)return {transactions:rows,complete:true};
 const source=new Map((data?.transactions??rows).map(t=>[t.id,t])),patches=new Map<string,MixedProjectedTransaction>();
 for(const f of active){const raw=source.get(f.transaction_id);if(!raw||raw.type!=='expense'||raw.status!=='Approved'||raw.date.slice(0,10)!==f.posted_date||BigInt(bookedMinorUnits(raw.amount)??0)!==-BigInt(f.payment_minor))return {transactions:rows,complete:false};
  const categories=new Map<string,bigint>();for(const l of f.allocations)categories.set(l.category,(categories.get(l.category)??0n)+BigInt(l.minor));
  const total=[...categories.values()].reduce((a,b)=>a+b,0n);
  if(total!==BigInt(f.expense_minor)||total>BigInt(Number.MAX_SAFE_INTEGER)||!categories.size)return {transactions:rows,complete:false};
  patches.set(raw.id,{...raw,amount:-Number(total)/100,category:'Retirement protection / provider fee expense allocation',budgetCategory:[...categories.keys()][0],splitLines:[...categories].map(([category,n])=>({category,amount:Number(n)/100})),retirementMixedBudgetProjection:true,retirementMixedBudgetExcluded:false});
 }
 return {transactions:rows.map(t=>(t as MixedProjectedTransaction).retirementMixedBudgetProjection?t:patches.get(t.id)??t),complete:true};
}
