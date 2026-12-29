import type {FinancialData,Transaction} from '../types';
import {bookedMinorUnits,resolveTransactionBudgetAllocationEvidence} from './transactionBudgetAllocations';
export const VERIFIED_MERCHANT_REFUND='Verified merchant expense refund';
export const isVerifiedMerchantRefund=(t:{category?:string})=>String(t.category??'').trim().toLowerCase()===VERIFIED_MERCHANT_REFUND.toLowerCase();
export type OriginalRefundAttribution={review_id:string;digest:string;status:'reviewed'|'applied'|'reversed'|'stale';purchase_id:string;receipt_id:string;purchase_event:string;receipt_event:string;purchase_minor:string;receipt_minor:string;allocations:Record<string,string>;purchase_date:string;receipt_date:string;purchase_cycle:string;receipt_cycle:string;original_period_locked:boolean;currency:'SAR';cash_date_unchanged:true;purchase_date_unchanged:true;earned_income:false;new_cash_posting:false;applied_at:string|null;reversed_at:string|null};
const minor=(x:unknown):bigint|null=>typeof x==='string'&&/^\d{1,15}$/.test(x)?BigInt(x):null;
export function parseOriginalRefundAttributions(raw:unknown):OriginalRefundAttribution[]|null{
 if(!Array.isArray(raw))return null;
 const ids=new Set<string>(),receipts=new Set<string>();
 for(const r of raw){if(!r||typeof r!=='object'||!['reviewed','applied','reversed','stale'].includes(r.status)||typeof r.review_id!=='string'||ids.has(r.review_id)||typeof r.purchase_id!=='string'||typeof r.receipt_id!=='string'||typeof r.digest!=='string'||r.currency!=='SAR'||r.cash_date_unchanged!==true||r.purchase_date_unchanged!==true||r.earned_income!==false||r.new_cash_posting!==false||!/^\d{4}-\d\d-\d\d$/.test(r.purchase_date)||!/^\d{4}-\d\d-\d\d$/.test(r.receipt_date)||r.purchase_date>r.receipt_date||minor(r.purchase_minor)==null||minor(r.receipt_minor)==null||!r.allocations||typeof r.allocations!=='object'||Array.isArray(r.allocations))return null;
 const values=Object.values(r.allocations).map(minor);if(values.some(v=>v==null||v<=0n)||values.reduce<bigint>((a,b)=>a+(b??0n),0n)!==minor(r.receipt_minor))return null;ids.add(r.review_id);
 if(r.status==='applied'){if(receipts.has(r.receipt_id))return null;receipts.add(r.receipt_id);}
 }
 return raw as OriginalRefundAttribution[];
}
type Projected=Transaction&{originalBudgetRefundProjection?:true};
export function projectOriginalRefundBudgets(rows:Transaction[],data:Pick<FinancialData,'transactions'|'originalRefundAttributions'|'crossScopeRefundAuthorityHold'|'settings'>|null|undefined):{transactions:Transaction[];complete:boolean;activeCount:number}{
 const all=data?.transactions??rows, facts=data?.originalRefundAttributions, marked=all.filter(isVerifiedMerchantRefund), active=facts?.filter(r=>r.status==='applied')??[];
 if(data?.crossScopeRefundAuthorityHold?.held)return {transactions:rows,complete:false,activeCount:active.length};
 if(!marked.length&&!active.length&&!facts?.some(r=>r.status==='stale'))return {transactions:rows,complete:true,activeCount:0};
 if(!facts||facts.some(r=>r.status==='stale')||Number(data?.settings?.monthStartDay??28)!==28||active.length!==marked.length)return {transactions:rows,complete:false,activeCount:active.length};
 const byId=new Map(all.map(t=>[t.id,t])), offsets=new Map<string,Map<string,bigint>>(), receiptIds=new Set<string>();
 for(const f of active){const t=byId.get(f.purchase_id),r=byId.get(f.receipt_id);if(!t||!r||receiptIds.has(r.id)||!isVerifiedMerchantRefund(r)||t.type!=='expense'||r.type!=='income'||t.date.slice(0,10)!==f.purchase_date||r.date.slice(0,10)!==f.receipt_date||BigInt(bookedMinorUnits(t.amount)??0)!==-BigInt(f.purchase_minor)||BigInt(bookedMinorUnits(r.amount)??0)!==BigInt(f.receipt_minor))return {transactions:rows,complete:false,activeCount:active.length};
 receiptIds.add(r.id);const map=offsets.get(t.id)??new Map();for(const [k,v] of Object.entries(f.allocations))map.set(k,(map.get(k)??0n)+BigInt(v));offsets.set(t.id,map);}
 if(marked.some(t=>!receiptIds.has(t.id)))return {transactions:rows,complete:false,activeCount:active.length};
 const replacements=new Map<string,Projected>();
 for(const [id,offset] of offsets){const tx=byId.get(id)!,ev=resolveTransactionBudgetAllocationEvidence(tx,'SAR');if(!ev.complete)return {transactions:rows,complete:false,activeCount:active.length};
 const amounts=new Map<string,bigint>();for(const l of ev.allocations){const n=bookedMinorUnits(l.amount);if(n==null)return {transactions:rows,complete:false,activeCount:active.length};amounts.set(l.category,(amounts.get(l.category)??0n)+BigInt(n));}
 for(const [k,v] of offset){const a=amounts.get(k);if(a==null||a<v)return {transactions:rows,complete:false,activeCount:active.length};amounts.set(k,a-v);}
 const total=[...amounts.values()].reduce((a,b)=>a+b,0n);if(total>BigInt(Number.MAX_SAFE_INTEGER))return {transactions:rows,complete:false,activeCount:active.length};
 replacements.set(id,{...tx,amount:-Number(total)/100,...(Array.isArray(tx.splitLines)?{splitLines:[...amounts].map(([category,n])=>({category,amount:Number(n)/100}))}:{}),originalBudgetRefundProjection:true});
 }
 return {transactions:rows.map(t=>(t as Projected).originalBudgetRefundProjection?t:replacements.get(t.id)??t),complete:true,activeCount:active.length};
}
/** Legacy combined cash-flow/report paths not yet independently signed are held.
 * Neither a raw original purchase nor a receipt is changed in this read model. */
export function hasOriginalRefundAccounting(data:FinancialData|null|undefined):boolean{return data?.crossScopeRefundAuthorityHold?.held===true||!!data?.transactions?.some(isVerifiedMerchantRefund)||!!data?.originalRefundAttributions?.some(r=>r.status==='applied'||r.status==='stale');}
