import {scenarioUnits} from './targetAverageScenario';
const S=100000000n,ceil=(a:bigint,b:bigint)=>(a+b-1n)/b;
const render=(n:bigint,d:bigint,digits=6)=>{const sign=n<0n?'-':'',v=n<0n?-n:n,k=10n**BigInt(digits),r=(v*k+d/2n)/d;return sign+(r/k).toLocaleString('en-US')+'.'+String(r%k).padStart(digits,'0');};
export function recoveryExitScenario(args:{held:string;average:string;exitUnits:string;fee:string;targetProfit:string;priceStep:string;hypotheticalPrice:string}){
 const h=scenarioUnits(args.held),a=scenarioUnits(args.average),q=scenarioUnits(args.exitUnits),f=scenarioUnits(args.fee),profit=scenarioUnits(args.targetProfit),step=scenarioUnits(args.priceStep),price=args.hypotheticalPrice===''?null:scenarioUnits(args.hypotheticalPrice);
 if(h===null||a===null||q===null||f===null||profit===null||step===null||h<=0n||a<=0n||q<=0n||q>h||step<=0n||profit>1000n*S||(args.hypotheticalPrice!==''&&(price===null||price<=0n)))return null;
 const basis=q*a,den=100n*S;
 const targetNumerator=basis*(den+profit)+f*S*den;
 const targetTicks=ceil(targetNumerator,q*den*step),target=targetTicks*step;
 const breakEven=ceil(basis+f*S,q*step)*step;
 const atPrice=price===null?null:q*price-f*S-basis;
 return {breakEven:render(breakEven,S,8),minimumTarget:render(target,S,8),bookBasis:render(basis,S*S,8),targetNetProceeds:render(q*target-f*S,S*S,8),targetGrossProceeds:render(q*target,S*S,8),hypotheticalNetGain:atPrice===null?null:render(atPrice,S*S,8),hypotheticalReturn:atPrice===null?null:render(atPrice*100n,basis,4),hypotheticalBreakEven:atPrice===null?null:atPrice>=0n,meetsTarget:atPrice===null?null:atPrice*den>=basis*profit};
}
