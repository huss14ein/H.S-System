/** Arithmetic under explicitly supplied assumptions only; no ruling, payment instruction or market quote. */
import {validCashDate} from './sourceCashflowScenario';
import {exactWealthDecimal,exactWealthLabel,type Fraction} from './exactWealthRiskScenario';
const gcd=(a:bigint,b:bigint):bigint=>{a=a<0n?-a:a;b=b<0n?-b:b;while(b){const r=a%b;a=b;b=r}return a||1n};
const f=(n:bigint,d=1n):Fraction=>{if(d<=0n)throw Error('Invalid denominator');const g=gcd(n,d);return{n:n/g,d:d/g}},add=(a:Fraction,b:Fraction)=>f(a.n*b.d+b.n*a.d,a.d*b.d),sub=(a:Fraction,b:Fraction)=>add(a,f(-b.n,b.d)),mul=(a:Fraction,b:Fraction)=>f(a.n*b.n,a.d*b.d),cmp=(a:Fraction,b:Fraction)=>{const v=a.n*b.d-b.n*a.d;return v===0n?0:v>0n?1:-1},zero=f(0n);
const nonneg=(s:string|null)=>{const v=exactWealthDecimal(s);if(!v||v.n<0n)throw Error('Explicit exact nonnegative amount required');return v};
const sameDate=(s:string,cutoff:string)=>s===cutoff&&validCashDate(s);
const textOk=(s:string)=>!!s.trim()&&s.length<=300;
export type AssessmentLine={id:string;economicKey:string;label:string;kind:'asset'|'liability';classification:'eligible'|'deduct'|'excluded'|'held';hawl:'confirmed'|'not_met'|'not_applicable'|'held';eligibilityRef:string;currency:'SAR'|'USD';nativeAmount:string|null;valuationDate:string;sourceRef:string;fxRate:string;fxDate:string;fxRef:string};
export type PeriodPayment={id:string;date:string;amountSar:string;periodRef:string;receiptRef:string};
export type AssessmentInput={periodStart:string;cutoff:string;paymentThrough:string;periodRef:string;ruleRef:string;scopeRef:string;scopeComplete:boolean;ratePercent:string;thresholdMode:'sar'|'unit_price';thresholdSar:string;thresholdUnits:string;thresholdUnitPriceSar:string;thresholdDate:string;thresholdRef:string;lines:AssessmentLine[];payments:PeriodPayment[];paymentsComplete:boolean;};
export function computeExplicitZakatAssessment(x:AssessmentInput){
 if(!validCashDate(x.periodStart)||!validCashDate(x.cutoff)||!validCashDate(x.paymentThrough)||x.periodStart>x.cutoff||x.paymentThrough<x.cutoff||!textOk(x.periodRef)||!textOk(x.ruleRef)||!textOk(x.scopeRef)||!sameDate(x.thresholdDate,x.cutoff)||!textOk(x.thresholdRef)||!x.lines.length||x.lines.length>200||x.payments.length>100)throw Error('Explicit period, cutoff, threshold date, rule, source and scope required');
 const rate=nonneg(x.ratePercent);if(cmp(rate,f(100n))>0)throw Error('Rate must be entered as percent, 0–100');
 const threshold=x.thresholdMode==='sar'?nonneg(x.thresholdSar):x.thresholdMode==='unit_price'?mul(nonneg(x.thresholdUnits),nonneg(x.thresholdUnitPriceSar)):null;if(threshold===null||threshold.n<=0n)throw Error('Explicit positive threshold required');
 let assets=zero,liabilities=zero,paid=zero,held=false;const seen=new Set<string>(),keys=new Set<string>(),receipts=new Set<string>(),paymentIds=new Set<string>();
 const lines=x.lines.map(l=>{const k=l.economicKey.trim().toLowerCase();if(!textOk(l.id)||seen.has(l.id)||!textOk(l.economicKey)||keys.has(k)||!textOk(l.label)||!textOk(l.eligibilityRef)||!['asset','liability'].includes(l.kind)||!['eligible','deduct','excluded','held'].includes(l.classification)||!['confirmed','not_met','not_applicable','held'].includes(l.hawl)||!['SAR','USD'].includes(l.currency)||l.kind==='asset'&&l.classification==='deduct'||l.kind==='liability'&&l.classification==='eligible')throw Error('Unique economic asset/debt scope and explicit treatment required');seen.add(l.id);keys.add(k);
 if(l.classification==='held'||l.hawl==='held'){held=true;return{...l,sarValue:null};}
 if(l.kind==='asset'&&l.classification==='eligible'&&!['confirmed','not_applicable'].includes(l.hawl)||l.kind==='liability'&&l.hawl!=='not_applicable')throw Error('Eligibility and Hawl treatment conflict');
 // Explicit exclusion needs rule evidence, but no invented price when exempt.
 if(l.classification==='excluded'&&l.nativeAmount===null)return{...l,sarValue:null};
 if(!sameDate(l.valuationDate,x.cutoff)||!textOk(l.sourceRef))throw Error('Exact same-cutoff source valuation required');
 const native=nonneg(l.nativeAmount);let fx=f(1n);if(l.currency==='USD'){if(!sameDate(l.fxDate,x.cutoff)||!textOk(l.fxRef))throw Error('Explicit same-date FX source required');fx=nonneg(l.fxRate);if(fx.n<=0n)throw Error('FX must be positive');}else if(l.fxRate||l.fxDate||l.fxRef)throw Error('SAR native amount cannot include FX');
 const sarValue=mul(native,fx);if(l.classification==='eligible')assets=add(assets,sarValue);if(l.classification==='deduct')liabilities=add(liabilities,sarValue);return{...l,sarValue};
 });
 for(const p of x.payments){const k=p.receiptRef.trim().toLowerCase();if(!textOk(p.id)||paymentIds.has(p.id)||!textOk(p.receiptRef)||receipts.has(k)||p.periodRef!==x.periodRef||!validCashDate(p.date)||p.date<x.periodStart||p.date>x.paymentThrough)throw Error('Duplicate or out-of-period payment receipt');const a=nonneg(p.amountSar);if(a.n<=0n)throw Error('Receipt amount must be positive');paymentIds.add(p.id);receipts.add(k);paid=add(paid,a);}
 const knownNet=cmp(assets,liabilities)>=0?sub(assets,liabilities):zero,complete=x.scopeComplete&&!held,due=complete?(cmp(knownNet,threshold)>=0?mul(knownNet,mul(rate,f(1n,100n))):zero):null;
 const remaining=due&&x.paymentsComplete?(cmp(due,paid)>=0?sub(due,paid):zero):null,excess=due&&x.paymentsComplete?(cmp(paid,due)>0?sub(paid,due):zero):null;
 return{lines,eligibleAssets:assets,deductibleLiabilities:liabilities,knownNet,threshold,rate,due,periodPaid:paid,remaining,excess,complete,scopeHeld:!complete,paymentAllocationHeld:!x.paymentsComplete,actualLiability:false as const};
}
export const exactZakatLabel=(v:Fraction|null,currency=' SAR')=>exactWealthLabel(v,currency);
