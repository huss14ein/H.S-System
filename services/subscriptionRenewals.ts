import type {SubscriptionRecord} from '../types';
const dateValid=(s:unknown):s is string=>typeof s==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(Date.parse(s+'T00:00:00Z'))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s;
export const parseSubscriptionMinor=(s:string):bigint|null=>{
 if(!/^\d{1,10}(?:\.\d{1,2})?$/.test(s.trim()))return null;
 const [whole,frac='']=s.trim().split('.');const n=BigInt(whole)*100n+BigInt(frac.padEnd(2,'0'));return n>0n?n:null;
};
export const nativeSubscriptionAmount=(v:bigint,c:string)=>`${v/100n}.${String(v%100n).padStart(2,'0')} ${c}`;
export function renewalDateValid(s:string){return dateValid(s);}
export function buildSubscriptionRenewals(rows:SubscriptionRecord[],from:string,through:string){
 if(!dateValid(from)||!dateValid(through)||from>through)return null;
 let held=0,unknownDate=0;const known=[] as {id:string;name:string;date:string;currency:string;amount:bigint}[];
 const nativeAnnual=new Map<string,bigint>();
 const seen=new Set<string>();
 for(const r of rows){
  if(r.status!=='active'){if(!['paused','cancelled'].includes(r.status))held++;continue;}
  const n=parseSubscriptionMinor(String(r.amount));const currency=r.currency;
  if(!r.id||seen.has(r.id)||n===null||(currency!=='SAR'&&currency!=='USD')||!['monthly','yearly','weekly'].includes(r.cadence)){held++;continue;}
  seen.add(r.id);nativeAnnual.set(currency,(nativeAnnual.get(currency)??0n)+n*BigInt(r.cadence==='yearly'?1:r.cadence==='monthly'?12:52));
  if(!dateValid(r.nextRenewalDate)){unknownDate++;continue;}
  known.push({id:r.id,name:r.name,date:r.nextRenewalDate,currency,amount:n});
 }
 known.sort((a,b)=>a.date.localeCompare(b.date)||a.id.localeCompare(b.id));
 const past=known.filter(r=>r.date<from),next=known.filter(r=>r.date>=from&&r.date<=through);
 const totals=new Map<string,bigint>();for(const r of next)totals.set(r.currency,(totals.get(r.currency)??0n)+r.amount);
 return {past,next,totals:[...totals],nativeAnnual:[...nativeAnnual],held,unknownDate};
}
