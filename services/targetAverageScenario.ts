const SCALE=100000000n;
export function scenarioUnits(input:string):bigint|null{
 if(!/^\d{1,10}(?:\.\d{1,8})?$/.test(input))return null;
 const [whole,frac='']=input.split('.');
 return BigInt(whole)*SCALE+BigInt((frac+'00000000').slice(0,8));
}
function decimalScaled(units:bigint,digits=4){
 const div=10n**BigInt(8-digits),rounded=(units+div/2n)/div,base=10n**BigInt(digits);
 return (rounded/base).toLocaleString('en-US')+'.'+String(rounded%base).padStart(digits,'0');
}
export function targetAverageScenario(quantity:string,average:string,price:string,target:string,fee:string){
 const q=scenarioUnits(quantity),a=scenarioUnits(average),p=scenarioUnits(price),t=scenarioUnits(target),f=scenarioUnits(fee);
 if(q===null||a===null||p===null||t===null||f===null||q<=0n||a<=0n||p<=0n||t<=0n)return null;
 const requirement=q*(a-t)+f*SCALE,improvement=SCALE*(t-p);
 const already=a<=t;
 const minimum=already?0n:improvement<=0n?null:(requirement+improvement-1n)/improvement;
 const comparison=(whole:bigint)=>{
   const totalQ=q+whole*SCALE,added=whole*p+(whole>0n?f:0n),totalCost=q*a+added*SCALE;
   const averageScaled=(totalCost+totalQ/2n)/totalQ;
   const grossBasis=q*a+whole*p*SCALE,grossAverage=(grossBasis+totalQ/2n)/totalQ;
   return {shares:whole.toString(),cost:decimalScaled(added,8),average:decimalScaled(averageScaled,6),grossAverage:decimalScaled(grossAverage,6),meetsTarget:totalCost<=totalQ*t};
 };
 return {minimum:minimum===null?null:minimum.toString(),reason:already?'already_met':minimum===null?'unreachable':'exact_whole_shares',targetScenario:minimum===null?null:comparison(minimum),one:comparison(1n),two:comparison(2n)} as const;
}
