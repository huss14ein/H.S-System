import {cashflowPeriods,sarMinor,validCashDate} from './sourceCashflowScenario';
import {activityForPeriod,type SourceBankActivity} from './verifiedBankActivity';
export const allocationBuckets=['Essentials','Savings','Emergency','Investment','Discretionary','Charity'] as const;
export type AllocationBucket=typeof allocationBuckets[number];
export const allocationTemplate:Record<AllocationBucket,string>={Essentials:'50',Savings:'25',Emergency:'10',Investment:'5',Discretionary:'5',Charity:'5'};
const integer=(v:unknown):bigint|null=>typeof v==='string'&&/^-?(0|[1-9]\d{0,16})$/.test(v)?BigInt(v):null;
/** Exact source account observation, not an assertion of household income. */
export function sourceRegularIncome(source:SourceBankActivity,first:string){
 const [{from,to}]=cashflowPeriods(first,1),p=activityForPeriod(source,from,to);
 const positive=p.rows.filter(r=>BigInt(r.amount_minor)>0n);
 const payroll=positive.filter(r=>r.type==='income'&&r.category.trim().toLowerCase()==='salary'&&!r.has_split);
 const irregular=positive.filter(r=>r.type==='income'&&r.category.trim().toLowerCase()==='other income'&&!r.has_split);
 const ambiguousPayroll=positive.some(r=>r.type==='income'&&r.category.trim().toLowerCase()==='salary'&&r.has_split);
 const selected=new Set([...payroll,...irregular].map(x=>x.id));
 const sum=(r:typeof positive)=>r.reduce((n,x)=>n+BigInt(x.amount_minor),0n);
 return{from,to,coverage:p.coverage,regular:p.coverage==='full'&&payroll.length&&!ambiguousPayroll?sum(payroll):null,observedRegular:p.coverage==='unavailable'?null:sum(payroll),irregularObserved:p.coverage==='unavailable'?null:sum(irregular),otherObserved:p.coverage==='unavailable'?null:sum(positive.filter(x=>!selected.has(x.id))),payroll,irregular,accountId:source.account_id,accountName:source.account_name,cutoff:source.owner_cutoff};
}
export type SmartBudgetRow={id:string,category:string,monthly_cap_minor:string|null,annual_cap_minor:string|null,month_actual_minor:string|null,annual_actual_minor:string|null,annual_plan_complete:boolean,protected:boolean};
export type SmartBudgetScope={status:string,period_start:string,period_end:string,through:string,rows:SmartBudgetRow[]};
export function validSmartBudgetScope(v:unknown):SmartBudgetScope|null{
 if(!v||typeof v!=='object')return null;const x=v as SmartBudgetScope;
 if(!['verified','actual_verified_commitments_held','held'].includes(x.status)||!Array.isArray(x.rows)||!validCashDate(x.period_start)||!validCashDate(x.period_end)||!validCashDate(x.through)||x.period_start>x.through||x.through>x.period_end)return null;
 const keys=new Set<string>(),ids=new Set<string>();for(const r of x.rows){if(typeof r.id!=='string'||!r.id||typeof r.category!=='string'||!r.category.trim()||keys.has(r.category.trim().toLowerCase())||ids.has(r.id)||typeof r.annual_plan_complete!=='boolean'||typeof r.protected!=='boolean'||[r.monthly_cap_minor,r.annual_cap_minor,r.month_actual_minor,r.annual_actual_minor].some(y=>y!==null&&integer(y)===null)||[r.monthly_cap_minor,r.annual_cap_minor].some(y=>y!==null&&BigInt(y)<0n))return null;keys.add(r.category.trim().toLowerCase());ids.add(r.id);}
 return x;
}
export function allocateIncome(income:bigint,percent:Record<AllocationBucket,string>){
 if(income<=0n)throw Error('Enter positive exact hypothetical monthly net regular income.');
 const p=allocationBuckets.map(k=>{const s=sarMinor(percent[k]);if(s===null||BigInt(s)>10000n)throw Error('Each allocation percentage must be 0–100, up to two decimals.');return{k,point:BigInt(s)}});
 if(p.reduce((n,x)=>n+x.point,0n)!==10000n)throw Error('Allocation percentages must total exactly 100%.');
 const rows=p.map((x,i)=>({...x,i,amount:income*x.point/10000n,residual:income*x.point%10000n}));
 let left=income-rows.reduce((n,x)=>n+x.amount,0n);
 for(const row of [...rows].sort((a,b)=>a.residual===b.residual?a.i-b.i:a.residual>b.residual?-1:1)){if(left===0n)break;row.amount+=1n;left--;}
 return rows;
}
export function compareSmartBudget(scope:SmartBudgetScope|null,map:Record<string,AllocationBucket|''>,allowActual:boolean){
 const known=scope?.rows??[],complete=!!scope&&known.length>0&&known.every(r=>allocationBuckets.includes(map[r.id] as AllocationBucket));
 const actual=allowActual&&!!scope&&['verified','actual_verified_commitments_held'].includes(scope.status);
 const result=allocationBuckets.map(k=>{
  const group=known.filter(r=>map[r.id]===k);
  const total=(key:'monthly_cap_minor'|'annual_cap_minor'|'month_actual_minor'|'annual_actual_minor',allowed:boolean)=>{
   if(!allowed||!group.length||group.some(r=>integer(r[key])===null||(key==='annual_cap_minor'&&!r.annual_plan_complete)))return null;
   return group.reduce((n,r)=>n+integer(r[key])!,0n);
  };
  return {bucket:k,group,monthApproved:total('monthly_cap_minor',true),annualApproved:total('annual_cap_minor',true),monthActual:total('month_actual_minor',actual),annualActual:total('annual_actual_minor',actual)};
 });
 return {result,complete,actual,through:scope?.through??null,unmapped:known.filter(r=>!allocationBuckets.includes(map[r.id] as AllocationBucket))};
}
export function budgetScenarioChecks(alloc:ReturnType<typeof allocateIncome>,floor:bigint|null,knownCommitments:bigint,otherEssentials:bigint|null,essentialPlan:bigint|null,verifiedClosedEssentials:bigint|null){
 const v=(k:AllocationBucket)=>alloc.find(x=>x.k===k)!.amount;
 const essentialMinimum=otherEssentials===null?null:knownCommitments+otherEssentials;
 return {protectedShortfall:floor===null?null:(floor>v('Savings')?floor-v('Savings'):0n),essentialMinimum,essentialShortfall:essentialMinimum===null?null:(essentialMinimum>v('Essentials')?essentialMinimum-v('Essentials'):0n),emergencyApproved:essentialPlan===null?null:{min:essentialPlan*3n,max:essentialPlan*6n},emergencyActual:verifiedClosedEssentials===null||verifiedClosedEssentials<0n?null:{min:verifiedClosedEssentials*3n,max:verifiedClosedEssentials*6n}};
}
