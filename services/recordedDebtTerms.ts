import type {Liability} from '../types';
type Terms={id:string;name:string;type:string;balance:number;annualRatePct:number;monthlyPayment:number};
const valid=(v:unknown):v is number=>typeof v==='number'&&Number.isFinite(v)&&v>=0;
export function recordedDebtTerms(rows:Liability[]){
 const active=rows.filter(r=>r.type!=='Receivable'&&(r.status??'Active')==='Active'&&r.amount<0);
 const items:Terms[]=[],unknown:Liability[]=[];const seen=new Set<string>();
 for(const l of active){
  if(!l.id||seen.has(l.id)||!valid(l.apr)||!valid(l.minPayment)||l.minPayment<=0||!/^\d{1,10}(?:\.\d{1,2})?$/.test(String(l.minPayment))||!Number.isFinite(l.amount)){unknown.push(l);continue;}
  seen.add(l.id);items.push({id:l.id,name:l.name,type:l.type,balance:Math.abs(l.amount),annualRatePct:l.apr,monthlyPayment:l.minPayment});
 }
 const complete=unknown.length===0;
 return {activeCount:active.length,complete,unknown,items,monthlyPayments:complete?items.reduce((a,b)=>a+Math.round(b.monthlyPayment*100),0)/100:null,payoffOrder:complete?[...items].sort((a,b)=>b.annualRatePct-a.annualRatePct||a.balance-b.balance||a.id.localeCompare(b.id)):[]};
}
