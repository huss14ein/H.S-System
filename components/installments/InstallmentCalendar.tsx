import {useState} from 'react';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {buildInstallmentCalendar} from '../../services/installmentCalendar';
type Existing=Parameters<typeof buildInstallmentCalendar>[0];
type Lifecycle=Parameters<typeof buildInstallmentCalendar>[1];
const today=()=>new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Riyadh',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
const plus=(date:string,days:number)=>new Date(Date.parse(date+'T00:00:00Z')+days*86400000).toISOString().slice(0,10);
const native=(v:bigint,c:string)=>`${v/100n}.${String(v%100n).padStart(2,'0')} ${c}`;
export default function InstallmentCalendar({existing,plans,ready}:{existing:Existing;plans:Lifecycle;ready:boolean}){
 const {maskSensitive}=usePrivacyMask();const [days,setDays]=useState(30);
 const asOf=today(),through=plus(asOf,days-1);
 const result=ready?buildInstallmentCalendar(existing,plans,asOf,through):null;
 return <section aria-label="Installment payment calendar" className="rounded-lg border border-slate-200 p-3 space-y-3 min-w-0"><h3 className="font-semibold">Installment payment calendar</h3><p className="text-sm text-slate-600">Recorded source obligations only. Upcoming amounts are commitments, not paid bills or spendable cash. Wallet credit and pending refunds never offset the balance automatically.</p>
 <div className="flex flex-wrap gap-2">{[7,30,90].map(n=><button key={n} type="button" aria-pressed={n===days} className="btn-outline" onClick={()=>setDays(n)}>{n} days</button>)}</div>
 {!result||maskSensitive?<p role="status">Calendar unavailable until source read and privacy are ready.</p>:<><p className="text-sm">{asOf} to {through}, inclusive. {result.held>0?`${result.held} source entries held; totals are partial.`:'Only loaded source entries are included; not a full provider balance certification.'}</p>{([{label:'Past due dates',rows:result.overdue,totals:result.overdueTotals},{label:'Upcoming due dates',rows:result.upcoming,totals:result.upcomingTotals}]).map(({label,rows,totals})=><div key={label} className="border rounded p-2 space-y-2"><h4 className="font-medium">{label}</h4>{totals.map(([currency,v])=><p key={currency} className="font-semibold text-sm tabular-nums">{native(v,currency)}</p>)}{!rows.length?<p className="text-sm">No loaded eligible entries in this period.</p>:<ul className="space-y-1">{rows.map(r=><li key={r.key} className="flex flex-wrap justify-between gap-2 border-t pt-1 text-sm"><span>{r.date} · {r.provider} · {r.description} <span className="text-xs text-slate-500">({r.source})</span></span><strong>{native(r.remaining,r.currency)}</strong></li>)}</ul>}</div>)}<p className="text-xs">{result.laterCount} recorded commitments outside selected window.</p></>}
 </section>;
}
