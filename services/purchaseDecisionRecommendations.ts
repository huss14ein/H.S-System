/** Exact hypothetical alternatives; actual scope must be verified independently.
 * No recommendation of spending from unverified source, protected goals or cash. */
type Input={purchaseMinor:number;refundableMinor:number;alternativeMinor?:number|null;monthlyRemaining:number|null;annualRemaining:number|null;requiresMonthly:boolean;availableUnprotectedCash:number|null;futureCycleMinor?:number|null};
export type PurchaseOption={code:'original'|'alternative'|'lower_cost'|'defer';expenseMinor:number|null;liquidityMinor:number|null;monthlyAfter:number|null;annualAfter:number|null;cashAfter:number|null;verdict:'within_verified_caps'|'over_budget'|'cash_shortfall'|'held'|'future_review'};
const exact=(v:unknown):v is number=>typeof v==='number'&&Number.isSafeInteger(v);
const nonneg=(v:unknown):v is number=>exact(v)&&v>=0;
export function parsePurchaseMoney(v:string):number|null{
 const s=v.trim();if(!/^\d+(\.\d{1,2})?$/.test(s))return null;
 const [whole,fraction='']=s.split('.');const n=Number(whole)*100+Number(fraction.padEnd(2,'0'));return nonneg(n)?n:null;
}
export function evaluatePurchaseAlternatives(i:Input){
 if(!nonneg(i.purchaseMinor)||!nonneg(i.refundableMinor)||!exact(i.purchaseMinor+i.refundableMinor))throw Error('Exact nonnegative amount required');
 const month=exact(i.monthlyRemaining)?i.monthlyRemaining:null,annual=exact(i.annualRemaining)?i.annualRemaining:null,cash=nonneg(i.availableUnprotectedCash)?i.availableUnprotectedCash:null;
 const cap=(amount:number,code:PurchaseOption['code']):PurchaseOption=>{
  const liquidity=amount+i.refundableMinor;if(!exact(liquidity))throw Error('Exact cash limit exceeded');
  const monthlyAfter=month===null?null:month-amount,annualAfter=annual===null?null:annual-amount,cashAfter=cash===null?null:cash-liquidity;
  const verdict=(i.requiresMonthly&&monthlyAfter!==null&&monthlyAfter<0||annualAfter!==null&&annualAfter<0)?'over_budget':cashAfter!==null&&cashAfter<0?'cash_shortfall':(i.requiresMonthly&&month===null||annual===null||cash===null)?'held':'within_verified_caps';
  return{code,expenseMinor:amount,liquidityMinor:liquidity,monthlyAfter,annualAfter,cashAfter,verdict};
 };
 const rows=[cap(i.purchaseMinor,'original')];
 if(nonneg(i.alternativeMinor)&&i.alternativeMinor<i.purchaseMinor)rows.push(cap(i.alternativeMinor,'alternative'));
 const ceilings=[annual,i.requiresMonthly?month:annual,cash===null?null:cash-i.refundableMinor];
 const verifiedMax=ceilings.every(exact)?Math.min(...ceilings as number[]):null;
 const maxNow=verifiedMax!==null&&verifiedMax>=0?verifiedMax:null;
 if(maxNow!==null&&maxNow<i.purchaseMinor)rows.push(cap(maxNow,'lower_cost'));
 // Fresh monthly funding is not an actual available future balance; annual spending never resets here.
 if(i.requiresMonthly&&nonneg(i.futureCycleMinor)&&i.purchaseMinor<=i.futureCycleMinor&&rows[0].verdict!=='within_verified_caps'&&(annual===null||annual>=i.purchaseMinor))rows.push({code:'defer',expenseMinor:i.purchaseMinor,liquidityMinor:i.purchaseMinor+i.refundableMinor,monthlyAfter:i.futureCycleMinor-i.purchaseMinor,annualAfter:annual===null?null:annual-i.purchaseMinor,cashAfter:null,verdict:'future_review'});
 return{rows,maxNow,budgetVerified:annual!==null&&(!i.requiresMonthly||month!==null),liquidityVerified:cash!==null};
}
