import {useState,useContext} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {recoveryExitScenario} from '../../services/recoveryExitScenario';
type Props={symbol:string;currency:string;quantity:string|number;average:string|number;reference?:string};
export default function RecoveryExitScenarioPanel(p:Props){
 const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();
 if(!auth?.isAdmin||auth.isApproved!==true||maskSensitive)return null;
 return <Scenario key={p.symbol+':'+p.quantity+':'+p.average+':'+p.currency} {...p}/>;
}
function Scenario({symbol,currency,quantity,average,reference}:Props){
 const [held,setHeld]=useState(String(quantity)),[avg,setAvg]=useState(String(average)),[exit,setExit]=useState(String(quantity)),[fee,setFee]=useState('0'),[profit,setProfit]=useState('0'),[step,setStep]=useState('0.01'),[price,setPrice]=useState('');
 const r=recoveryExitScenario({held,average:avg,exitUnits:exit,fee,targetProfit:profit,priceStep:step,hypotheticalPrice:price});
 const input=(label:string,value:string,change:(s:string)=>void)=><label className="block text-sm font-medium min-w-0">{label}<input aria-label={label} className="input-base w-full mt-1" inputMode="decimal" value={value} onChange={e=>change(e.target.value)}/></label>;
 return <section className="rounded-xl border bg-white p-4 space-y-3 min-w-0" aria-label="Recovery and exit scenario"><header><h3 className="font-semibold text-lg">Recovery & exit scenario · {symbol}</h3><p className="text-sm text-slate-600">{reference??'Recorded book assumptions, not live or independently certified values.'} Model a no-loss exit or a chosen target profit in {currency}, after an entered fee. This is average-book-basis math, not exact FIFO realized tax profit, a price forecast, or an order.</p></header>
 <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-2">{input('Recorded held units',held,setHeld)}{input('Recorded average basis',avg,setAvg)}{input('Hypothetical exit quantity',exit,setExit)}{input('Estimated total exit fee',fee,setFee)}{input('Desired minimum net profit (%)',profit,setProfit)}{input('Assumed broker price increment',step,setStep)}{input('Optional hypothetical market price',price,setPrice)}</div>
 {!r?<p className="text-amber-800 text-sm">Check positive quantity, basis, exact price increment and fee. Exit size cannot exceed entered held units.</p>:<div role="status" className="space-y-3"><div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-3 gap-2">{[['Break-even exit price',r.breakEven],['Minimum target exit price',r.minimumTarget],['Net proceeds at target',r.targetNetProceeds]].map(([label,v])=><article key={label} className="rounded-lg bg-slate-50 p-3"><p className="text-xs text-slate-600">{label}</p><strong className="break-words">{v} {currency}</strong></article>)}</div>
 {r.hypotheticalNetGain!==null&&<p>At entered price: hypothetical net change <strong>{r.hypotheticalNetGain} {currency}</strong> ({r.hypotheticalReturn}%). {r.meetsTarget?'Entered price meets the scenario target.':r.hypotheticalBreakEven?'No-loss threshold met, profit target not met.':'Below no-loss threshold.'}</p>}
 <p className="text-xs text-slate-600">Required prices are rounded upward only to the entered price increment. Verify broker quantity rules, current cost basis and actual fees separately. No automatic sale, trigger or recommendation.</p></div>}
 </section>;
}
