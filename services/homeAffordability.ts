import {sarMinor} from './sourceCashflowScenario';
export type HomeAssumptions={property:string;cash:string;emergencyReserve:string;down:string;purchaseFees:string;financeCashFees:string;financeAddedFees:string;annualRate:string;stressRate:string;term:string;horizon:string;ageYears:string;ageMonths:string;retirementYears:string;retirementMonths:string;monthlyNet:string;fixedLiving:string;variableLiving:string;otherMonthlyDebt:string;annualCosts:string;protectedSavings:string;ownerFixed:string;ownerVariable:string;rent:string;rentFees:string;rentDeposit:string;delayMonths:string;delayPrice:string;delayFees:string;delaySavings:string;incomeStress:string;costStress:string;rateKind:'fixed'|'variable'};
const cents=(s:string)=>{const v=sarMinor(s);if(v===null)throw Error('Every amount and percentage needs an explicit exact nonnegative number (including zero if intended).');return BigInt(v)};
const whole=(s:string,min:number,max:number)=>{if(!/^\d{1,3}$/.test(s)||Number(s)<min||Number(s)>max)throw Error('Enter valid whole months or ages within the displayed ranges.');return Number(s)};
const ceil=(n:bigint,d:bigint)=>(n+d-1n)/d;
const max0=(n:bigint)=>n<0n?0n:n;
const percentage=(s:string,max=10000n)=>{const v=cents(s);if(v>max)throw Error('Percentage outside supported 0–100% range.');return v};
export type LoanPayment={month:number;interest:bigint;principal:bigint;payment:bigint;balance:bigint};
/** Hypothetical fixed nominal-rate annuity. Exact integer halala policy explicitly chosen by owner: ceil regular payment, half-up interest per month, final adjusted. */
export function amortizeHome(principal:bigint,annualBasisPoints:bigint,months:number){
 if(principal<=0n||annualBasisPoints<0n||annualBasisPoints>10000n||!Number.isInteger(months)||months<1||months>480)throw Error('Valid positive financing principal, rate and 1–480 month term required.');
 const d=120000n,n=annualBasisPoints;const payment=n===0n?ceil(principal,BigInt(months)):ceil(principal*n*(d+n)**BigInt(months),d*((d+n)**BigInt(months)-d**BigInt(months)));
 let balance=principal,total=0n,totalInterest=0n;const rows:LoanPayment[]=[];
 for(let i=1;i<=months&&balance>0n;i++){
  const interest=(balance*n+d/2n)/d;const due=balance+interest;const actual=i===months||due<payment?due:payment;const principalPart=actual-interest;
  if(principalPart<0n)throw Error('Scenario payment would increase principal; unsupported terms.');
  balance-=principalPart;total+=actual;totalInterest+=interest;rows.push({month:i,interest,principal:principalPart,payment:actual,balance});
 }
 if(balance!==0n||total!==principal+totalInterest)throw Error('Scenario principal reconciliation failed.');
 return{payment,total,totalInterest,rows,monthsPaid:rows.length,lastPayment:rows[rows.length-1]!.payment,peakPayment:rows.reduce((m,x)=>x.payment>m?x.payment:m,0n)};
}
export function homeAffordability(i:HomeAssumptions,source:{floor:bigint|null,knownDue:bigint,coverageHeld:boolean}){
 const price=cents(i.property),cash=cents(i.cash),reserve=cents(i.emergencyReserve),down=cents(i.down),buyFee=cents(i.purchaseFees),cashFinanceFee=cents(i.financeCashFees),addedFinanceFee=cents(i.financeAddedFees),net=cents(i.monthlyNet),fixed=cents(i.fixedLiving),variable=cents(i.variableLiving),debt=cents(i.otherMonthlyDebt),annual=cents(i.annualCosts),protect=cents(i.protectedSavings),ownerFixed=cents(i.ownerFixed),ownerVariable=cents(i.ownerVariable),rent=cents(i.rent),rentFees=cents(i.rentFees),deposit=cents(i.rentDeposit),delayedPrice=cents(i.delayPrice),delayFee=cents(i.delayFees),delaySavings=cents(i.delaySavings);
 const term=whole(i.term,1,480),horizon=whole(i.horizon,1,480),delay=whole(i.delayMonths,1,horizon),age=whole(i.ageYears,18,120)*12+whole(i.ageMonths,0,11),retirement=whole(i.retirementYears,18,120)*12+whole(i.retirementMonths,0,11);
 if(price<=0n||delayedPrice<=0n||down>=price||net<=0n||source.knownDue<0n||!['fixed','variable'].includes(i.rateKind))throw Error('Positive property price and income, and down payment less than price are required.');
 if(source.floor!==null&&protect<source.floor)throw Error('Scenario cannot reduce the configured protected savings floor.');
 const rate=percentage(i.annualRate),shockRate=percentage(i.stressRate),incomeShock=percentage(i.incomeStress),costShock=percentage(i.costStress);
 if(shockRate<rate)throw Error('Stress rate must be at least the base rate; enter same rate for no rate shock.');
 const annualReserve=ceil(annual,12n),roundReserve=annualReserve*12n-annual,spendable=max0(cash-reserve),reserveGap=max0(reserve-cash);
 const p=price-down+addedFinanceFee,loan=amortizeHome(p,rate,term),stress=amortizeHome(p,shockRate,term);
 const own=ownerFixed+ownerVariable,monthlyBase=net-fixed-variable-debt-annualReserve-protect;
 const stressedNet=net*(10000n-incomeShock)/10000n,up=(x:bigint)=>ceil(x*(10000n+costShock),10000n),stressBase=stressedNet-fixed-up(variable)-debt-ceil(up(annual),12n)-protect,stressOwn=ownerFixed+up(ownerVariable),stressRent=up(rent);
 const first=(n:bigint)=>n-source.knownDue;const upfrontCash=price+buyFee,upfrontFinance=down+buyFee+cashFinanceFee,rentUpfront=rentFees+deposit;
 const delayExtra=max0(delaySavings-protect),cashAtDelay=max0(cash-rentUpfront+delaySavings*BigInt(delay)-reserve);
 const loanHorizon=loan.rows.slice(0,horizon).reduce((n,x)=>n+x.payment,0n),remaining=loan.rows[Math.min(loan.rows.length,horizon)-1]!.balance;
 const options=[
  {key:'cash',label:'Cash purchase now',initialCash:upfrontCash,upfrontGap:max0(upfrontCash-spendable),monthlyHousing:own,monthlyAfter:monthlyBase-own,knownCycleAfter:first(monthlyBase-own),stressAfter:stressBase-stressOwn,commonOutlay:upfrontCash+own*BigInt(horizon),finalAge:age},
  {key:'finance',label:'Down payment and financing',initialCash:upfrontFinance,upfrontGap:max0(upfrontFinance-spendable),monthlyHousing:own+loan.payment,monthlyAfter:monthlyBase-own-loan.payment,knownCycleAfter:first(monthlyBase-own-loan.payment),stressAfter:stressBase-stressOwn-stress.payment,commonOutlay:upfrontFinance+own*BigInt(horizon)+loanHorizon,finalAge:age+loan.monthsPaid},
  {key:'delay',label:'Delay and save while renting',initialCash:rentUpfront,upfrontGap:max0(rentUpfront-spendable),monthlyHousing:rent,monthlyAfter:monthlyBase-rent-delayExtra,knownCycleAfter:first(monthlyBase-rent-delayExtra),stressAfter:stressBase-stressRent-delayExtra,commonOutlay:rentFees+rent*BigInt(delay)+delayedPrice+delayFee+own*BigInt(horizon-delay),finalAge:age+delay},
  {key:'rent',label:'Continue renting',initialCash:rentUpfront,upfrontGap:max0(rentUpfront-spendable),monthlyHousing:rent,monthlyAfter:monthlyBase-rent,knownCycleAfter:first(monthlyBase-rent),stressAfter:stressBase-stressRent,commonOutlay:rentFees+rent*BigInt(horizon),finalAge:null}
 ];
 return{options,loan,stress,peakFinanceAfter:monthlyBase-own-loan.peakPayment,peakStressFinanceAfter:stressBase-stressOwn-stress.peakPayment,delayFeasibleUnderEnteredCashflow:reserveGap===0n&&max0(rentUpfront-spendable)===0n&&monthlyBase-rent-delayExtra>=0n&&first(monthlyBase-rent-delayExtra)>=0n,principal:p,monthlyBase,annualReserve,roundReserve,spendable,reserveGap,emergencyReserve:reserve,retirementAge:retirement,financeAfterRetirement:age+loan.monthsPaid>retirement,delayAfterRetirement:age+delay>retirement,totalFinancePaid:upfrontFinance+loan.total,remainingLoanAtHorizon:remaining,delayPurchaseGap:max0(delayedPrice+delayFee-cashAtDelay),cashAtDelay,delayExtra,delayAfterPurchase:monthlyBase-own,delayStressAfterPurchase:stressBase-stressOwn,sourceCoverageHeld:source.coverageHeld,knownDue:source.knownDue,commonHorizon:horizon,refundableDeposit:deposit,scenarioOnly:true as const};
}
