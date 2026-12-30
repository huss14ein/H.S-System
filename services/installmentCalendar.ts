type Existing={id:string;provider:string;merchant:string;remaining_minor:string;due_date:string};
type Lifecycle={plan_id:string;provider:string;description:string;currency:string;imported_id:string|null;status:string;schedule:{id:string;sequence:number;due:string;remaining_minor:string}[]};
type Due={key:string;provider:string;description:string;currency:string;date:string;remaining:bigint;source:'existing snapshot'|'verified lifecycle'};
const validDate=(value:string)=>/^\d{4}-\d{2}-\d{2}$/.test(value)&&Number.isFinite(Date.parse(value+'T00:00:00Z'))&&new Date(value+'T00:00:00Z').toISOString().slice(0,10)===value;
const amount=(s:string):bigint|null=>typeof s==='string'&&/^\d+$/.test(s)?BigInt(s):null;
export function buildInstallmentCalendar(existing:Existing[],plans:Lifecycle[],asOf:string,through:string){
 if(!validDate(asOf)||!validDate(through)||asOf>through)return null;
 const out:Due[]=[];let held=0;const linked=new Set<string>(),keys=new Set<string>();
 const add=(r:Omit<Due,'remaining'>,raw:string)=>{const n=amount(raw);if(keys.has(r.key)||n===null||!validDate(r.date)||typeof r.currency!=='string'||!r.currency.match(/^[A-Z]{3}$/)){held++;return;}keys.add(r.key);if(n>0n)out.push({...r,remaining:n});};
 for(const p of plans){
  if(p.imported_id)linked.add(p.imported_id);
  if(p.status!=='verified_lifecycle'||!Array.isArray(p.schedule)){held++;continue;}
  for(const s of p.schedule)add({key:'plan:'+p.plan_id+':'+s.id,provider:p.provider,description:p.description,currency:p.currency,date:s.due,source:'verified lifecycle'},s.remaining_minor);
 }
 for(const r of existing)if(!linked.has(r.id))add({key:'import:'+r.id,provider:r.provider,description:r.merchant,currency:'SAR',date:r.due_date,source:'existing snapshot'},r.remaining_minor);
 const ordered=out.sort((a,b)=>a.date.localeCompare(b.date)||a.key.localeCompare(b.key));
 const overdue=ordered.filter(r=>r.date<asOf),upcoming=ordered.filter(r=>r.date>=asOf&&r.date<=through);
 const totals=(list:Due[])=>Object.entries(list.reduce<Record<string,bigint>>((acc,r)=>({...acc,[r.currency]:(acc[r.currency]??0n)+r.remaining}),{}));
 return {held,overdue,upcoming,overdueTotals:totals(overdue),upcomingTotals:totals(upcoming),laterCount:ordered.length-overdue.length-upcoming.length};
}
