import {salaryFiscalYearRange} from './salaryFiscalYear';
import {financialMonthRangeFromKey} from '../utils/financialMonth';

export type PlanItemKind = 'monthly_living'|'annual_envelope'|'protected_savings'|'retirement'|'emergency_reserve';
export type PlanCommitment={date:string;minor:number;basis:'planning_checkpoint'|'owner_readiness'|'confirmed_due';flexibilityNote?:string};
export type PlanItem={key:string;label:string;kind:PlanItemKind;minor:number;provisional?:boolean;dues?:PlanCommitment[]};
export type InvestmentPlanContribution={key:string;label:string;minorUsd:number};
export type ReferenceCashSnapshot={minor:number;asOf:string;basis:'owner_accepted_recorded_balance';unpostedMovements:true};
export type SalaryBudgetPlan={referenceCash?:ReferenceCashSnapshot;year:number;monthStartDay:number;salaryMinor:number;items:PlanItem[];investments:InvestmentPlanContribution[];planningSarPerUsdHundredths:number;salaryProvisional:boolean;};
const exactMinor=(v:unknown):v is number=>typeof v==='number'&&Number.isSafeInteger(v)&&v>=0;
export function validateSalaryBudgetPlan(p:SalaryBudgetPlan):void {
 if(!p||!Number.isInteger(p.year)||p.year<1900||p.year>9998||!Number.isInteger(p.monthStartDay)||p.monthStartDay<1||p.monthStartDay>31||!exactMinor(p.salaryMinor)||typeof p.salaryProvisional!=='boolean'||!Array.isArray(p.items)||!Array.isArray(p.investments)||!exactMinor(p.planningSarPerUsdHundredths)||p.planningSarPerUsdHundredths===0)throw Error('Invalid plan input');
 if(p.referenceCash){const r=p.referenceCash,d=new Date(r.asOf+'T12:00:00Z');if(!exactMinor(r.minor)||!/^\d{4}-\d{2}-\d{2}$/.test(r.asOf)||!Number.isFinite(d.getTime())||d.toISOString().slice(0,10)!==r.asOf||r.basis!=='owner_accepted_recorded_balance'||r.unpostedMovements!==true)throw Error('Invalid provisional recorded cash reference');}
 const keys=new Set<string>();
 for(const item of [...p.items,...p.investments]){
  if(!item.key||!item.label||keys.has(item.key))throw Error('Duplicate or missing plan key');keys.add(item.key);
  if('kind' in item){
   if(!['monthly_living','annual_envelope','protected_savings','retirement','emergency_reserve'].includes(item.kind)||!exactMinor(item.minor))throw Error('Invalid budget item');
   if(item.dues){
    if(!Array.isArray(item.dues)||item.kind!=='annual_envelope')throw Error('Invalid commitment');
    const seenDates=new Set<string>();
    for(const due of item.dues){
     const d=new Date(due.date+'T12:00:00Z');
     if(!/^\d{4}-\d{2}-\d{2}$/.test(due.date)||!Number.isFinite(d.getTime())||d.toISOString().slice(0,10)!==due.date||!exactMinor(due.minor)||!['planning_checkpoint','owner_readiness','confirmed_due'].includes(due.basis)||seenDates.has(due.date))throw Error('Invalid due date or amount');
     seenDates.add(due.date);
    }
    if(item.dues.reduce((a,b)=>a+b.minor,0)>item.minor)throw Error('Commitments exceed annual authorization');
   }
  }else if(!exactMinor(item.minorUsd))throw Error('Invalid USD contribution');
 }
}
export function distributeAnnualMinor(amount:number):number[]{
 if(!exactMinor(amount))throw Error('Invalid annual funding');
 const each=Math.floor(amount/12),extra=amount%12;
 return Array.from({length:12},(_,i)=>each+(i<extra?1:0));
}
const iso=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
const sum=(v:number[])=>{const n=v.reduce((a,b)=>a+b,0);if(!Number.isSafeInteger(n))throw Error('Plan amount exceeds precision');return n};
export function projectSalaryBudgetPlan(p:SalaryBudgetPlan){
 validateSalaryBudgetPlan(p);
 const {start,end,keys}=salaryFiscalYearRange(p.year,p.monthStartDay);
 if(p.items.some(a=>a.dues?.some(d=>d.date<iso(start)||d.date>iso(end))))throw Error('Commitment date outside financial year');
 const periods=keys.map(key=>{const r=financialMonthRangeFromKey(key,p.monthStartDay);return {key,start:iso(r.start),end:iso(r.end)};});
 const allocations=p.items.map(item=>({...item,monthlyMinor:item.kind==='annual_envelope'?distributeAnnualMinor(item.minor):Array(12).fill(item.minor) as number[]}));
 const investUsdMinor=sum(p.investments.map(i=>i.minorUsd));
 // Rounded to half up halala only for planning rate; actual settlements require received FX and fees.
 const product=BigInt(investUsdMinor)*BigInt(p.planningSarPerUsdHundredths);
 const investSarMinor=Number((product+50n)/100n);
 if(!Number.isSafeInteger(investSarMinor))throw Error('Planned investment exceeds precision');
 const months=periods.map((period,i)=>{
  const living=sum(allocations.filter(a=>a.kind==='monthly_living').map(a=>a.monthlyMinor[i]));
  const annual=sum(allocations.filter(a=>a.kind==='annual_envelope').map(a=>a.monthlyMinor[i]));
  const savings=sum(allocations.filter(a=>a.kind!=='annual_envelope'&&a.kind!=='monthly_living').map(a=>a.monthlyMinor[i]));
  const total=sum([living,annual,savings,investSarMinor]);
  return {...period,livingMinor:living,annualFundingMinor:annual,savingsMinor:savings,investSarMinor,totalMinor:total,conditionalRemainderMinor:p.salaryMinor-total};
 });
 const commitments=allocations.flatMap(a=>{
  let cumulativeDue=0;
  return [...(a.dues??[])].sort((x,y)=>x.date.localeCompare(y.date)).map(due=>{
   cumulativeDue=sum([cumulativeDue,due.minor]);
   const funded=sum(a.monthlyMinor.filter((_,i)=>periods[i].start<=due.date));
   return {key:a.key+':'+due.date,allocationKey:a.key,label:a.label,dueDate:due.date,basis:due.basis,flexibilityNote:due.flexibilityNote??null,plannedDueMinor:due.minor,cumulativeDueMinor:cumulativeDue,scheduledFundingThroughDateMinor:funded,requiredOpeningOrOtherFundingMinor:Math.max(0,cumulativeDue-funded),actualAvailableMinor:null,provisional:a.provisional===true};
  });
 });
 const openingByEnvelope=allocations.map(a=>Math.max(0,...commitments.filter(c=>c.allocationKey===a.key).map(c=>c.requiredOpeningOrOtherFundingMinor)));
 const openingFundingMinor=sum(openingByEnvelope);
 const referenceCash=p.referenceCash?{...p.referenceCash,requiredOpeningOrOtherFundingMinor:openingFundingMinor,conditionalReferenceAfterOpeningFundingMinor:p.referenceCash.minor-openingFundingMinor,actualAvailableMinor:null}:null;
 return {referenceCash,year:p.year,start:iso(start),end:iso(end),allocations,months,annualLivingMinor:sum(months.map(m=>m.livingMinor)),annualEnvelopeMinor:sum(months.map(m=>m.annualFundingMinor)),annualTotalMinor:sum(months.map(m=>m.totalMinor)),annualConditionalRemainderMinor:sum(months.map(m=>m.conditionalRemainderMinor)),commitments,investUsdMinor,investSarMinor,actualFreeCashMinor:null};
}
