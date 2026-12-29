import Decimal from 'decimal.js';
const D=Decimal.clone({precision:48,rounding:Decimal.ROUND_HALF_UP});
const dec=(v:string)=>/^\d{1,15}(?:\.\d{1,12})?$/.test(v.trim())?new D(v.trim()):null;
const positive=(v:Decimal|null):v is Decimal=>v!==null&&v.gt(0);
const nonnegative=(v:Decimal|null):v is Decimal=>v!==null&&v.gte(0);
const units=(v:string)=>/^\d{1,9}$/.test(v.trim())?new D(v.trim()):null;
export type HoldingRiskInput={currency:'USD'|'SAR';quantity:string;average:string;scenarioPrice:string;proposedQuantity:string;proposedPrice:string;fees:string;stressDeclinePercent:string;otherEquities:string;discretionarySar:string;protectedHouseSar:string;nativeToSar:string;fxDate:string;asOf:string;source:string};
function validDate(s:string,today:string){return /^\d{4}-\d{2}-\d{2}$/.test(s)&&s<=today&&Number.isFinite(Date.parse(s))&&new Date(s).toISOString().slice(0,10)===s;}
const money=(v:Decimal)=>v.toFixed(4);
export function assessResearchHoldingRisk(i:HoldingRiskInput,today:string){
 const q=units(i.quantity),a=dec(i.average),p=dec(i.scenarioPrice),add=units(i.proposedQuantity),buy=dec(i.proposedPrice),fee=dec(i.fees),stress=dec(i.stressDeclinePercent);
 if(!['SAR','USD'].includes(i.currency)||!positive(q)||!positive(a)||!positive(p)||!nonnegative(add)||!nonnegative(fee)||!nonnegative(stress)||stress.gt(100)||!validDate(i.asOf,today)||!i.source.trim()||/^\s*(javascript|data):/i.test(i.source)||(!add.isZero()&&!positive(buy))||(add.isZero()&&(!fee.isZero()||!buy?.isZero())))return {error:'Enter dated scenario evidence, valid whole units, positive basis/price and a 0–100% decline. For zero added units, enter zero buy price and fees.'} as const;
 const cost=add.mul(buy??0).add(fee),held=q.add(add),basis=q.mul(a).add(cost),value=held.mul(p),downPrice=p.mul(new D(1).sub(stress.div(100))),downValue=held.mul(downPrice),other=dec(i.otherEquities);
 const weights=nonnegative(other)?{before:q.mul(p).div(q.mul(p).add(other)).mul(100).toFixed(2),after:value.div(value.add(other)).mul(100).toFixed(2)}:null;
 const cash=dec(i.discretionarySar),house=dec(i.protectedHouseSar),fx=i.currency==='SAR'?new D(1):(i.fxDate===i.asOf?dec(i.nativeToSar):null);
 const houseImpact=nonnegative(cash)&&nonnegative(house)&&positive(fx)?{purchaseSar:money(cost.mul(fx)),cashAfterSar:money(cash.sub(cost.mul(fx))),bufferShortfallSar:money(Decimal.max(house.sub(cash.sub(cost.mul(fx))),0)),preservesProtectedHouse:cash.sub(cost.mul(fx)).gte(house)}:null;
 return {value:money(value),cost:money(cost),newAverage:money(basis.div(held)),stressPrice:money(downPrice),stressMarkLoss:money(value.sub(downValue)),stressBasisPnL:money(downValue.sub(basis)),weights,houseImpact} as const;
}
