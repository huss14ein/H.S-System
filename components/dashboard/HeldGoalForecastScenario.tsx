import {useContext,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {projectGoalForecastScenario,type GoalForecastScenario} from '../../services/goalForecastScenario';
const today=()=>{const parts=new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Riyadh',year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts(new Date());return ['year','month','day'].map(t=>parts.find(p=>p.type===t)?.value).join('-');};
export default function HeldGoalForecastScenario(){
 const a=useContext(AuthContext),{maskSensitive}=usePrivacyMask();
 if(!a?.isAdmin||a.isApproved!==true||!a.user||maskSensitive)return null;
 return <ForecastWorkspace key={a.user.id}/>;
}
function ForecastWorkspace(){
 const now=today();
 const [form,setForm]=useState<GoalForecastScenario>({asOf:now,target:'',initial:'',monthly:'',annualExtra:'0',extraMonth:'1',horizonYears:'5',annualReturnPercent:'0'}),[show,setShow]=useState(false);
 const result=show?projectGoalForecastScenario(form,now):null;
 return <section className="section-card p-4 space-y-3" aria-label="Independent goal forecast scenario"><h2 className="text-xl font-semibold">Goal forecast · independent what-if</h2><p className="text-sm text-slate-600">Model a target using explicitly entered dedicated savings only. Actual current wealth and progress remain held; this scenario does not use unverified balances, investment losses or expected returns as facts. Monthly savings and annual extra are added at month-end from the month after your anchor. Nothing is booked.</p>
 <div className="grid sm:grid-cols-2 gap-2">{([['asOf','Starting balance as of','date'],['target','Target amount (SAR)','text'],['initial','Dedicated starting amount (SAR)','text'],['monthly','Monthly contribution (SAR)','text'],['annualExtra','Additional yearly contribution (SAR)','text'],['extraMonth','Annual extra month (1–12)','text'],['horizonYears','Years to simulate (1–30)','text'],['annualReturnPercent','Alternative annual return assumption (%)','text']] as const).map(([key,label,type])=><label key={key} className="block text-sm">{label}<input className="input-base w-full" type={type} value={form[key]} onChange={e=>{setForm(f=>({...f,[key]:e.target.value}));setShow(false)}}/></label>)}</div>
 <button className="btn-primary" type="button" onClick={()=>setShow(true)}>Compare goal forecasts</button>
 {result?.error&&<p role="alert" className="text-amber-800">{result.error}</p>}
 {result&&result.cases.length>0&&<div className="grid grid-cols-1 sm:grid-cols-2 gap-3" role="region" aria-label="Goal forecast scenario results">{result.cases.map(c=><article className="rounded-xl border p-3 bg-slate-50 min-w-0" key={c.label}><h3 className="font-semibold">{c.label}</h3><dl className="space-y-2 mt-2 text-sm">{[['Hypothetical target date',c.reached??'Not within selected horizon'],['After 12 months',c.balance12+' SAR'],['At horizon end',c.endBalance+' SAR'],['Contributions over horizon',c.totalContributions+' SAR'],['Assumed return over horizon',c.assumedReturn+' SAR']].map(([k,v])=><div key={k}><dt className="text-xs text-slate-600">{k}</dt><dd className="tabular-nums font-semibold break-words">{v}</dd></div>)}</dl></article>)}</div>}
 </section>;
}
