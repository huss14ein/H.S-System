import {useContext,useEffect,useMemo,useRef,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {DataContext} from '../context/DataContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {supabase} from '../services/supabaseClient';
import {resolveMonthStartDayFromData} from '../utils/financialMonth';
import {salaryFiscalYearOfDate} from '../services/salaryFiscalYear';
import {fiscalCloseWindow,type FiscalCloseKind} from '../services/fiscalCloseWindow';
import {riyadhToday} from '../hooks/useCurrentActiveSalaryPlan';
type Period={fiscal_year:number;period_kind:FiscalCloseKind;period_no:number;starts_on:string;ends_on:string;state:'closed'|'reopened';revision:number;evidence:{reason?:string;source_reference?:string;cash_rows?:number;investment_rows?:number}};
type Event={id:string;fiscal_year:number;period_kind:FiscalCloseKind;period_no:number;revision:number;action:'close'|'reopen';event_at:string;evidence:Period['evidence']};
type Scope={periods:Period[];events:Event[]};
export default function FiscalPeriodClosing(){
 const auth=useContext(AuthContext),data=useContext(DataContext)?.data,{maskSensitive}=usePrivacyMask(),uid=auth?.user?.id,owner=!!uid&&auth?.isAdmin===true,day=resolveMonthStartDayFromData(data);
 const currentYear=salaryFiscalYearOfDate(riyadhToday(),day);
 const [year,setYear]=useState(currentYear),[kind,setKind]=useState<FiscalCloseKind>('month'),[period,setPeriod]=useState(1),[scope,setScope]=useState<{uid:string;value:Scope}|null>(null),[error,setError]=useState(''),[reason,setReason]=useState(''),[reference,setReference]=useState(''),[confirmed,setConfirmed]=useState(false),[busy,setBusy]=useState(false),[nonce,setNonce]=useState(0),[message,setMessage]=useState('');
 const generation=useRef(0);
 useEffect(()=>{setYear(currentYear);setPeriod(1);setKind('month')},[uid,currentYear,day]);
 useEffect(()=>{setReason('');setReference('');setConfirmed(false);setMessage('')},[uid,year,kind,period,maskSensitive]);
 useEffect(()=>{let alive=true;setScope(null);setError('');setBusy(false);generation.current++;
 if(owner&&uid&&!maskSensitive&&supabase)void supabase.rpc('read_my_fiscal_closes').then(r=>{if(!alive)return;if(r.error||!Array.isArray(r.data?.periods)||!Array.isArray(r.data?.events)){setError('Closing register unavailable. No closure can be confirmed.');return}setScope({uid,value:r.data as Scope})});
 return()=>{alive=false;generation.current++}
 },[owner,uid,maskSensitive,nonce]);
 const selection=useMemo(()=>{try{return fiscalCloseWindow(year,kind,period,day)}catch{return null}},[year,kind,period,day]);
 if(!owner||!uid||maskSensitive)return null;
 const saved=scope?.uid===uid?scope.value:null;
 const row=saved?.periods.find(p=>p.fiscal_year===year&&p.period_kind===kind&&p.period_no===period);
 const action=row?.state==='closed'?'reopen':'close';
 const completed=!!selection&&selection.end<riyadhToday();
 const valid=!!saved&&!!selection&&!busy&&confirmed&&reason.trim().length>=5&&(action==='reopen'||completed&&reference.trim().length>=5);
 const doChange=async()=>{
 if(!valid||!supabase||!selection)return;
 const gen=generation.current;
 setBusy(true);setError('');setMessage('');
 try{
 const result=await supabase.rpc('change_my_fiscal_close',{y:year,k:kind,n:period,action_n:action,expected_revision:row?.revision??0,confirmed:true,source_reference:reference.trim(),reason_n:reason.trim()});
 if(generation.current!==gen)return;
 if(result.error||result.data?.financial_posting!==false||result.data?.starts_on!==selection.start||result.data?.ends_on!==selection.end||result.data?.status!==(action==='close'?'closed':'reopened'))throw Error(result.error?.message??'Change not verified; reload register before retry.');
 const readback=await supabase.rpc('read_my_fiscal_closes');
 if(generation.current!==gen)return;
 if(readback.error||!Array.isArray(readback.data?.periods)||!Array.isArray(readback.data?.events)||!readback.data.periods.some((p:Period)=>p.fiscal_year===year&&p.period_kind===kind&&p.period_no===period&&p.state===result.data.status&&p.revision===result.data.revision))throw Error('Readback not confirmed; reload the register before retrying.');
 setScope({uid,value:readback.data as Scope});setConfirmed(false);setReason('');setReference('');setMessage(action==='close'?'Period closed and read back. Dated ledger edits are locked.':'Period reopened and read back. Documented corrections may now proceed.');
 }catch(e){if(generation.current===gen){setError(e instanceof Error?e.message:'No verified result.');setScope(null);setConfirmed(false)}}finally{if(generation.current===gen)setBusy(false)}
 };
 return <section aria-label="Financial period closing" className="rounded-xl border border-slate-200 bg-white p-4 space-y-3">
 <div><p className="text-xs font-semibold uppercase tracking-wide text-blue-700">Financial controls</p><h3 className="text-lg font-bold text-slate-900">Financial period closing</h3><p className="text-sm text-slate-600">Monthly close, quarterly review and annual close follow your salary-cycle calendar. Closing locks dated cash and investment ledger entries; it does not create transactions, change balances, or independently certify statements. Reopen with a recorded reason before corrections.</p></div>
 <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
 <label className="text-sm font-medium">Fiscal year<input type="number" min="1901" max="9998" className="input-base w-full" value={year} disabled={busy} onChange={e=>setYear(Number(e.target.value))}/></label>
 <label className="text-sm font-medium">Period<select className="input-base w-full" value={kind} disabled={busy} onChange={e=>{setKind(e.target.value as FiscalCloseKind);setPeriod(1)}}><option value="month">Month</option><option value="quarter">Quarter</option><option value="year">Year</option></select></label>
 <label className="text-sm font-medium">Period number<select className="input-base w-full" disabled={busy} value={period} onChange={e=>setPeriod(Number(e.target.value))}>{Array.from({length:kind==='month'?12:kind==='quarter'?4:1},(_,i)=><option value={i+1} key={i+1}>{kind==='month'?'Month':kind==='quarter'?'Quarter':'Year'} {i+1}</option>)}</select></label>
 </div>
 {selection&&<div className="rounded-lg bg-slate-50 border p-3 text-sm"><p className="font-semibold tabular-nums">{selection.start} to {selection.end}</p><p>{!saved?'Unverified':row?.state==='closed'?'Closed':row?.state==='reopened'?'Reopened':'Open'}{row? ' · Revision '+row.revision:''}</p>{row?.evidence?.reason&&<p className="break-words text-slate-600">{row.evidence.reason}</p>}</div>}
 {saved&&selection&&<div className="space-y-2">
 {action==='close'&&<><label className="block text-sm font-medium">Reviewed source reference<input className="input-base w-full" maxLength={500} disabled={busy} value={reference} onChange={e=>setReference(e.target.value)} placeholder="Statement or reconciliation review identifier"/></label>{!completed&&<p className="text-sm text-amber-700">This period is still in progress.</p>}</>}
 <label className="block text-sm font-medium">{action==='close'?'Closing review note':'Reason for reopening'}<textarea className="input-base w-full" maxLength={500} disabled={busy} value={reason} onChange={e=>setReason(e.target.value)}/></label>
 <label className="flex items-start gap-2 text-sm"><input type="checkbox" checked={confirmed} disabled={busy} onChange={e=>setConfirmed(e.target.checked)}/>{action==='close'?'I reviewed source coverage and outstanding exceptions; I authorize closing this period.':'I authorize reopening this period for an audited correction.'}</label>
 <button className="btn-primary" type="button" disabled={!valid} onClick={()=>void doChange()}>{busy?'Verifying…':action==='close'?'Close financial period':'Reopen financial period'}</button>
 </div>}
 {error&&<p role="alert" className="text-sm text-red-700 break-words">{error}</p>}{message&&<p role="status" className="text-sm text-green-700">{message}</p>}
 <button type="button" className="btn-outline text-sm" disabled={busy} onClick={()=>setNonce(n=>n+1)}>Refresh register</button>
 {saved&&<details><summary className="font-semibold text-sm cursor-pointer">Audit history ({saved.events.length})</summary><ul className="mt-2 space-y-2 text-sm">{saved.events.slice(0,30).map(e=><li key={e.id} className="rounded border p-2 break-words"><strong>{e.action==='close'?'Closed':'Reopened'} · FY {e.fiscal_year} {e.period_kind} {e.period_no} · r{e.revision}</strong><p className="text-slate-600">{e.event_at} · {e.evidence.reason}</p>{e.evidence.source_reference&&<p>Source: {e.evidence.source_reference}</p>}</li>)}</ul>{saved.events.length>30&&<p className="text-xs text-slate-600">Latest 30 events shown.</p>}</details>}
 </section>
}
