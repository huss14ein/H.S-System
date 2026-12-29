import {useContext,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {scenarioUnits,targetAverageScenario} from '../../services/targetAverageScenario';
type Props={symbol:string;currency:string;quantity:number|string;average:number|string;reference?:string};
export default function TargetAverageScenarioPanel(p:Props){
 const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();
 if(!auth?.isAdmin||auth.isApproved!==true||maskSensitive)return null;
 return <Scenario key={p.symbol+':'+p.currency+':'+p.quantity+':'+p.average} {...p}/>;
}
function Scenario({symbol,currency,quantity,average,reference}:Props){
 const [q,setQ]=useState((scenarioUnits(String(quantity))??0n)>0n?String(quantity):''),[a,setA]=useState((scenarioUnits(String(average))??0n)>0n?String(average):''),[price,setPrice]=useState(''),[target,setTarget]=useState(''),[fee,setFee]=useState('0');
 const result=targetAverageScenario(q,a,price,target,fee);
 const input=(label:string,value:string,set:(v:string)=>void)=><label className="block min-w-0 text-sm font-medium">{label}<input aria-label={label} className="input-base w-full mt-1" inputMode="decimal" value={value} onChange={e=>set(e.target.value)}/></label>;
 return <section className="rounded-xl border bg-white p-4 space-y-3 min-w-0" aria-label="Target Average Calculator">
 <header><h3 className="font-semibold text-lg">Target Average Calculator · {symbol}</h3><p className="text-sm text-slate-600">Hypothetical whole-share purchases in {currency}. {reference??"Recorded book reference; review or correct before using it."} Enter assumed price and total one-order fee; no current quote, actual cost basis, trade or recommendation is certified here.</p></header>
 <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-3">{input('Current quantity',q,setQ)}{input('Current average ('+currency+')',a,setA)}{input('Proposed buy price ('+currency+')',price,setPrice)}{input('Target fee-inclusive average ('+currency+')',target,setTarget)}{input('Whole order fee ('+currency+')',fee,setFee)}</div>
 {result&&<div className="space-y-3 border-t pt-3" role="status">
 <p className="font-semibold">{result.reason==='already_met'?'Target already met without buying.':result.minimum===null?'Target cannot be reached at this buy price and fee.':'Minimum whole shares: '+result.minimum}</p>
 <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">{[result.one,result.two,...(result.targetScenario&&result.minimum!=='0'&&result.minimum!=='1'&&result.minimum!=='2'?[result.targetScenario]:[])].map(s=><article key={s.shares} className="rounded-lg bg-slate-50 p-3 min-w-0"><h4 className="font-semibold break-words">{s.shares} share(s)</h4><p>Cost {s.cost} {currency}</p><p>Gross average {s.grossAverage} {currency}</p><p>Fee-inclusive average {s.average} {currency}</p><p>{s.meetsTarget?'Meets target':'Above target'}</p></article>)}</div>
 <p className="text-xs text-slate-600">Target is evaluated on fee-inclusive scenario average; gross broker-book average is shown separately. Arithmetic is exact for the entered decimals; display is rounded. Broker fees and actual available cash remain unverified. No purchase or order is created.</p></div>}
 </section>;
}
