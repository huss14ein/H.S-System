import {nativeEvidenceCsv} from '../../services/reportEvidenceCsv';
import {useContext,useEffect,useMemo,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {buildRecordedNativePeriodReport,nativePeriodReportHtml,nativeReportGroups,nativePurposePresentation,nativeBasisLabel,nativeEvidenceView,type NativeEvidenceFilter} from '../../services/recordedNativePeriodReport';
import {openHtmlForPrint} from '../../services/reportingEngine';
import {salaryFiscalYearOfDate,salaryFiscalYearRange,salaryFiscalYearToDate} from '../../services/salaryFiscalYear';
import {resolveMonthStartDayFromData} from '../../utils/financialMonth';
const local=(d:Date)=>`${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`;
const defaults=(day:number)=>{const now=new Date(),r=salaryFiscalYearToDate(now,day);return {from:local(r.start),to:local(r.end)};};
/** Intentionally separate from the consolidated report: source gaps can never be converted into a zero or a made-up total. */
export default function RecordedNativePeriodReport(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),{maskSensitive}=usePrivacyMask();
 const uid=auth?.user?.id,owner=!!uid&&auth?.isAdmin===true;
 const day=resolveMonthStartDayFromData(ctx?.data);
 const [range,setRange]=useState(()=>defaults(day)),[error,setError]=useState(''),[filter,setFilter]=useState<NativeEvidenceFilter>({scope:'all',kind:'all',search:'',sort:'category'});
 useEffect(()=>{setRange(defaults(day));setError('');setFilter({scope:'all',kind:'all',search:'',sort:'category'});},[uid,day]);
 const selectYear=(basis:'fiscal'|'calendar',previous:boolean)=>{
  const now=new Date(),day=resolveMonthStartDayFromData(ctx?.data);
  const year=(basis==='fiscal'?salaryFiscalYearOfDate(now,day):now.getFullYear())-(previous?1:0);
  const bounds=basis==='fiscal'?salaryFiscalYearRange(year,day):{start:new Date(year,0,1),end:new Date(year,11,31,23,59,59,999)};
  setRange({from:local(bounds.start),to:local(bounds.end<now?bounds.end:now)});setError('');
 };
 const available=owner&&auth?.isApproved===true&&!maskSensitive&&!!ctx?.data&&!ctx.loading&&!ctx.isBackgroundSyncing;
 const report=useMemo(()=>available&&ctx?.data&&uid?buildRecordedNativePeriodReport(ctx.data,uid,range.from,range.to):null,[available,ctx?.data,uid,range.from,range.to]);
 if(!owner||auth?.isApproved!==true)return null;
 const download=()=>{if(!report||!available)return;setError('');const url=URL.createObjectURL(new Blob([JSON.stringify(report,null,2)],{type:'application/json'})),a=document.createElement('a');a.href=url;a.download=`finova-native-recorded-${report.start}_${report.end}.json`;a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);};
 const csv=(filtered=false)=>{if(!report||!available)return;const url=URL.createObjectURL(new Blob(['\uFEFF',nativeEvidenceCsv(report,filtered?filter:undefined)],{type:'text/csv;charset=utf-8'})),a=document.createElement('a');a.href=url;a.download='finova-native-evidence-'+(filtered?'filtered-':'')+report.start+'_'+report.end+'.csv';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);};
 const print=(filtered=false)=>{if(!report||!available)return;if(!openHtmlForPrint(nativePeriodReportHtml(report,filtered?filter:undefined)))setError('Print window blocked. Allow pop-ups and retry.');};
 const view=report?nativeEvidenceView(report,filter):[];
 const groupOptions=report?nativeReportGroups(report):[];
 const color={income:'bg-emerald-100 text-emerald-900',expense:'bg-rose-100 text-rose-900',transfer:'bg-blue-100 text-blue-900',neutral:'bg-amber-100 text-amber-900'};
 return <section className="section-card p-4 space-y-4 min-w-0 break-words" aria-label="Native recorded ledger evidence report">
  <header className="border-t-4 border-blue-500 pt-3">
   <p className="text-xs font-semibold uppercase tracking-widest text-blue-600 dark:text-blue-300">Finova · Financial reports</p>
   <h2 className="font-bold text-xl mt-1">Native recorded ledger evidence report</h2>
   <p className="text-sm mt-1">Recorded approved owner movements, separated by exact native currency, account basis and category.</p>
  </header>
  {maskSensitive?<p>Private amounts and report exports hidden in privacy mode.</p>:<>
   <div className="flex flex-wrap gap-2" aria-label="Financial report year ranges">
    <button type="button" className="btn-outline" onClick={()=>selectYear('fiscal',false)}>Financial year to date</button>
    <button type="button" className="btn-outline" onClick={()=>selectYear('fiscal',true)}>Previous financial year</button>
    <button type="button" className="btn-outline" onClick={()=>selectYear('calendar',false)}>Calendar year to date</button>
    <button type="button" className="btn-outline" onClick={()=>selectYear('calendar',true)}>Previous calendar year</button>
   </div>
   <p className="text-xs text-slate-600">Financial years follow salary cycles and are named by their ending year. Calendar years use January 1 through December 31. Select one range; do not combine overlapping reports.</p>
   <div className="grid grid-cols-1 sm:grid-cols-2 gap-3"><label className="text-sm font-medium">Evidence from<input className="input-base w-full" type="date" value={range.from} onChange={e=>setRange(r=>({...r,from:e.target.value}))}/></label><label className="text-sm font-medium">Evidence through<input className="input-base w-full" type="date" value={range.to} onChange={e=>setRange(r=>({...r,to:e.target.value}))}/></label></div>
   {!report?<p role="status">No export: data loading or invalid evidence window.</p>:<>
    <div className="grid grid-cols-3 gap-2" role="status">
     <div className="rounded-xl bg-blue-50 border border-blue-200 p-2 text-blue-950"><strong className="block text-xl tabular-nums">{report.lines.reduce((n,l)=>n+l.count,0)}</strong><span className="text-xs" title="Recorded occurrences">Recorded</span></div>
     <div className="rounded-xl bg-amber-50 border border-amber-200 p-2 text-amber-950"><strong className="block text-xl tabular-nums">{report.held}</strong><span className="text-xs" title="Held / unresolved occurrences">Held / review</span></div>
     <div className="rounded-xl bg-slate-100 border border-slate-200 p-2 text-slate-900"><strong className="block text-xl tabular-nums">{report.excluded}</strong><span className="text-xs">Excluded</span></div>
    </div>
    <div className="bg-amber-50 border-l-4 border-amber-500 rounded-lg p-3 text-amber-950 text-xs"><strong>Evidence scope only.</strong> This is not an assertion of source completeness. No conversion between currencies, no summed cash and card liability, no assumed source or final financial total. Net worth, annual budget headroom and investment ROI remain N/A.</div>
    <div className="rounded-lg border p-3 space-y-2"><h3 className="font-semibold text-sm">Report explorer</h3><div className="grid grid-cols-1 sm:grid-cols-2 gap-2"><label className="block text-sm">Native scope<select aria-label="Native scope" className="input-base w-full" value={filter.scope} onChange={e=>setFilter(f=>({...f,scope:e.target.value}))}><option value="all">All separate scopes</option>{filter.scope!=='all'&&!groupOptions.some(g=>g.currency+'|'+g.basis===filter.scope)&&<option value={filter.scope}>Previously selected scope (no rows)</option>}{groupOptions.map(g=><option key={g.currency+'|'+g.basis} value={g.currency+'|'+g.basis}>{g.currency} · {nativeBasisLabel(g.basis)}</option>)}</select></label><label className="block text-sm">Purpose<select aria-label="Purpose" className="input-base w-full" value={filter.kind} onChange={e=>setFilter(f=>({...f,kind:e.target.value}))}><option value="all">All purposes</option>{Object.entries(nativePurposePresentation).map(([k,v])=><option key={k} value={k}>{v.label}</option>)}</select></label><label className="block text-sm">Find category<input className="input-base w-full" value={filter.search} onChange={e=>setFilter(f=>({...f,search:e.target.value}))}/></label><label className="block text-sm">Sort display<select aria-label="Sort display" className="input-base w-full" value={filter.sort} onChange={e=>setFilter(f=>({...f,sort:e.target.value as NativeEvidenceFilter['sort']}))}><option value="category">Category A–Z</option><option value="debit">Largest debit</option><option value="credit">Largest credit</option></select></label></div><p className="text-xs text-slate-600">{view.length} of {report.lines.length} recorded category-purpose lines; held and excluded counts above cover the full window.</p><div className="flex flex-wrap gap-2"><button type="button" className="btn-outline text-sm" disabled={!view.length} onClick={()=>print(true)}>Print filtered evidence</button><button type="button" className="btn-outline text-sm" disabled={!view.length} onClick={()=>csv(true)}>Download filtered CSV</button><button type="button" className="btn-outline text-sm" onClick={()=>setFilter({scope:'all',kind:'all',search:'',sort:'category'})}>Clear report filters</button></div></div>
    {nativeReportGroups({...report,lines:view}).map(g=><section key={g.currency+g.basis} className="space-y-2">
     <h3 className="font-semibold text-sm flex flex-wrap gap-2 items-center"><span className="rounded-md bg-blue-100 text-blue-900 px-2 py-1 text-xs">{g.currency}</span>{nativeBasisLabel(g.basis)}<span className="text-xs font-normal">· {g.count} recorded occurrences</span></h3>
     <div className="rounded-lg bg-slate-50 p-2 text-xs tabular-nums break-words">Recorded credits {g.creditTotal} · recorded debits {g.debitTotal} {g.currency}. Not account balance.</div><div className="grid grid-cols-1 md:grid-cols-2 gap-2">{g.lines.map(l=><article key={JSON.stringify([l.category,l.kind])} className="border border-slate-300 dark:border-slate-700 rounded-xl p-3 min-w-0">
       <h4 className="font-semibold text-sm">{l.category} · {l.currency}</h4>
       <span className={'inline-flex rounded-md px-2 py-1 mt-1 text-xs font-medium '+color[nativePurposePresentation[l.kind].tone as keyof typeof color]}>{nativePurposePresentation[l.kind].symbol} {nativePurposePresentation[l.kind].label}</span>
       <dl className="grid grid-cols-2 gap-2 mt-3"><div><dt className="text-xs">Credits</dt><dd className="font-semibold tabular-nums break-all">{l.credit}</dd></div><div><dt className="text-xs">Debits</dt><dd className="font-semibold tabular-nums break-all">{l.debit}</dd></div></dl><p className="text-xs mt-2">{l.count} occurrences</p>
     </article>)}</div>
    </section>)}
    {!view.length&&<p>No eligible recorded movements in the selected view.</p>}
    <div className="flex flex-wrap gap-2"><button type="button" className="btn-outline" onClick={download}>Export native evidence JSON</button><button type="button" className="btn-outline" onClick={()=>csv(false)}>Export native evidence CSV</button><button type="button" className="btn-primary" onClick={()=>print(false)}>Print native evidence only</button></div>{error&&<p role="alert">{error}</p>}
   </>}</>}
 </section>;
}
