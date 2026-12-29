/** View a reimbursement from already booked, source-confirmed transactions.
 * Matching allocations carry their own evidence; do not infer from amount or timing.
 * No financial posting is created by this projection. */
export type EducationInvoice={id:string;sourceId:string;postedOn:string;paidMinor:number;eligibleMinor:number|null;reviewOn?:string;servicePeriodStart?:string|null;servicePeriodEnd?:string|null;servicePeriodProofId?:string|null};
export type EducationReceipt={id:string;sourceId:string;postedOn:string;receivedMinor:number;allocations:{invoiceId:string;minor:number;proofId:string}[];confirmedExcessMinor:number|null;excessProofId?:string};
const exactDate=(s:unknown):s is string=>typeof s==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(new Date(s+'T12:00:00Z').getTime())&&new Date(s+'T12:00:00Z').toISOString().slice(0,10)===s;
const minor=(v:unknown):v is number=>typeof v==='number'&&Number.isSafeInteger(v)&&v>=0;
const add=(a:number,b:number)=>{const total=a+b;if(!Number.isSafeInteger(total))throw Error('Amount precision overflow');return total;};
export function reviewEducationReimbursement(invoices:EducationInvoice[],receipts:EducationReceipt[]){
 const sources=new Set<string>(),ids=new Set<string>(),proofs=new Set<string>();
 const take=(set:Set<string>,key:string)=>{if(!key||set.has(key))throw Error('Duplicate or missing source identity');set.add(key);};
 const linked=new Map<string,number>();
 for(const i of invoices){take(ids,i.id);take(sources,i.sourceId);if(!minor(i.paidMinor)||i.paidMinor===0||i.eligibleMinor!==null&&(!minor(i.eligibleMinor)||i.eligibleMinor>i.paidMinor))throw Error('Invalid invoice amounts');if(i.servicePeriodStart||i.servicePeriodEnd||i.servicePeriodProofId){if(!exactDate(i.servicePeriodStart)||!exactDate(i.servicePeriodEnd)||i.servicePeriodStart>i.servicePeriodEnd||!i.servicePeriodProofId)throw Error('Exact service period evidence required');take(proofs,i.servicePeriodProofId);}
 linked.set(i.id,0);}
 let received=0,matched=0,confirmedExcess=0,unallocated=0;
 for(const r of receipts){
  take(ids,r.id);take(sources,r.sourceId);if(!minor(r.receivedMinor)||r.receivedMinor===0||!Array.isArray(r.allocations))throw Error('Invalid receipt amount');received=add(received,r.receivedMinor);
  let applied=0;
  for(const a of r.allocations){
   take(proofs,a.proofId);const invoice=invoices.find(i=>i.id===a.invoiceId);
   if(!invoice||invoice.eligibleMinor===null||!minor(a.minor)||a.minor===0)throw Error('Missing eligible invoice evidence');
   const total=add(linked.get(invoice.id)!,a.minor);
   if(total>invoice.eligibleMinor)throw Error('Reimbursement allocation exceeds eligible invoice');
   linked.set(invoice.id,total);applied=add(applied,a.minor);
  }
  if(applied>r.receivedMinor)throw Error('Receipt allocated more than once');
  const remainder=r.receivedMinor-applied,excess=r.confirmedExcessMinor??0;
  if(r.confirmedExcessMinor!==null&&(!minor(excess)||excess>remainder||excess>0&&!r.excessProofId))throw Error('Excess allowance needs independent evidence');
  if(excess>0)take(proofs,r.excessProofId!);
  matched=add(matched,applied);confirmedExcess=add(confirmedExcess,excess);unallocated=add(unallocated,remainder-excess);
 }
 const rows=invoices.map(i=>({...i,matchedMinor:linked.get(i.id)!,pendingMinor:i.eligibleMinor===null?null:i.eligibleMinor-linked.get(i.id)!}));
 const paid=rows.reduce((n,i)=>add(n,i.paidMinor),0),pending=rows.some(i=>i.pendingMinor===null)?null:rows.reduce((n,i)=>add(n,i.pendingMinor!),0);
 return {paidMinor:paid,receivedMinor:received,matchedMinor:matched,pendingMinor:pending,confirmedExcessAllowanceMinor:confirmedExcess,unallocatedReceiptMinor:unallocated,
  netCashOutflowMinor:paid-received,rows,earnedIncomeFromMatchedMinor:0,newFinancialPostings:0};
}

/** Service-period view only; never subtract from actual payment cashflow or add to income. */
export function projectEducationServicePeriod(invoices:EducationInvoice[],periodStart:string,periodEnd:string){
 if(!exactDate(periodStart)||!exactDate(periodEnd)||periodEnd<periodStart)throw Error('Invalid date window');
 let allocated=0,held=0;const included:string[]=[];
 for(const i of invoices){if(!minor(i.paidMinor)||i.paidMinor===0)throw Error('Invalid paid amount');if(!i.servicePeriodStart&&!i.servicePeriodEnd&&!i.servicePeriodProofId)continue;if(!exactDate(i.servicePeriodStart)||!exactDate(i.servicePeriodEnd)||i.servicePeriodEnd<i.servicePeriodStart||!i.servicePeriodProofId)throw Error('Unverified service period');if(i.servicePeriodEnd<periodStart||i.servicePeriodStart>periodEnd)continue;if(i.servicePeriodStart>=periodStart&&i.servicePeriodEnd<=periodEnd){allocated=add(allocated,i.paidMinor);included.push(i.id);}else held=add(held,i.paidMinor);}
 return {periodStart,periodEnd,allocatedServiceMinor:allocated,overlappingUnallocatedMinor:held,includedIds:included,newCashPosting:false};
}
