import Decimal from 'decimal.js';
const D=Decimal.clone({precision:40,rounding:Decimal.ROUND_HALF_UP});
const amount=(x:string)=>/^\d{1,12}(?:\.\d{1,2})?$/.test(x.trim())?new D(x.trim()):null;
const date=(x:string)=>/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x))&&new Date(x).toISOString().slice(0,10)===x;
export type GoalForecastScenario={asOf:string;target:string;initial:string;monthly:string;annualExtra:string;extraMonth:string;horizonYears:string;annualReturnPercent:string};
export type GoalForecastCase={label:string;reached:string|null;balance12:string;endBalance:string;totalContributions:string;assumedReturn:string;};
export function projectGoalForecastScenario(i:GoalForecastScenario,today:string):{cases:GoalForecastCase[];error?:string}{
 const fail=(error:string)=>({cases:[],error});
 const target=amount(i.target),initial=amount(i.initial),monthly=amount(i.monthly),extra=amount(i.annualExtra);
 if(!target?.gt(0)||initial===null||monthly===null||extra===null||!date(i.asOf)||i.asOf>today||!/^([1-9]|[12]\d|30)$/.test(i.horizonYears)||!/^([1-9]|1[0-2])$/.test(i.extraMonth)||!/^[-]?\d{1,2}(?:\.\d{1,3})?$/.test(i.annualReturnPercent))return fail('Enter a valid observation date, positive target, SAR amounts, 1–30 years and an explicit annual return assumption.');
 const ret=new D(i.annualReturnPercent);if(ret.lte(-100)||ret.gt(50))return fail('Return assumption must be above −100% and at most 50% annually.');
 const n=Number(i.horizonYears)*12,year=Number(i.asOf.slice(0,4)),month=Number(i.asOf.slice(5,7))-1;
 const run=(annual:Decimal,label:string):GoalForecastCase=>{
  const rate=annual.div(100).add(1).pow(new D(1).div(12)).minus(1);
  let balance=new D(initial),contribution=new D(0),reached=balance.gte(target)?i.asOf:null,balance12='';
  for(let k=1;k<=n;k++){
   const time=new Date(Date.UTC(year,month+k+1,0)),monthlyDate=time.toISOString().slice(0,10);
   balance=balance.mul(rate.add(1));const add=monthly.add((time.getUTCMonth()+1)===Number(i.extraMonth)?extra:0);
   contribution=contribution.add(add);balance=balance.add(add);
   if(!reached&&balance.gte(target))reached=monthlyDate;
   if(k===12)balance12=balance.toFixed(2);
  }
  return{label,reached,balance12,endBalance:balance.toFixed(2),totalContributions:contribution.toFixed(2),assumedReturn:balance.sub(initial).sub(contribution).toFixed(2)};
 };
 return {cases:[run(new D(0),'No-return baseline'),run(ret,'Entered-return scenario')]};
}
