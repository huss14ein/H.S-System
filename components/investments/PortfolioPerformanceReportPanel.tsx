import {useContext,useEffect,useMemo,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {resolveMonthStartDayFromData} from '../../utils/financialMonth';
import {openHtmlForPrint} from '../../services/reportingEngine';
import {buildPortfolioPerformanceReport,performanceReportHtml,performanceReportCsv,portfolioReportChoices,periodFor,type PeriodKind,type StatementMark} from '../../services/portfolioPerformanceReport';
export default function PortfolioPerformanceReportPanel(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),{maskSensitive}=usePrivacyMask();
 const uid=auth?.user?.id,owner=String(auth?.userRole??'').toLowerCase()==='admin',data=ctx?.data;
 const today=new Date(),msd=data?resolveMonthStartDayFromData(data):28;
 const [pdfState,setPdfState]=useState<'idle'|'busy'|'error'>('idle');
 const [show,setShow]=useState(false),[kind,setKind]=useState<PeriodKind>('year'),[year,setYear]=useState(today.getFullYear()),[month,setMonth]=useState(1),[selected,setSelected]=useState('all'),[custom,setCustom]=useState(()=>periodFor('year',today.getFullYear(),msd)),[marks,setMarks]=useState<StatementMark[]>([]),[status,setStatus]=useState<'idle'|'loading'|'ready'|'error'>('idle');
 useEffect(()=>{
  setMarks([]);setStatus('idle');
  if(!show||!uid||!owner||maskSensitive||!supabase)return;
  let active=true;setStatus('loading');
  void (async()=>{
   try{
    const all:StatementMark[]=[];
    for(let i=0;;i+=500){
     const {data:page,error}=await supabase!.from('broker_statement_snapshots').select('id,account_id,portfolio_id,currency,as_of_date,exact_cutoff_at,equities_value,broker_cash,gross_deposits,gross_withdrawals,total_value,net_capital,gain_loss,roi_percent,mark_source,supersedes_id').eq('user_id',uid).order('id').range(i,i+499);
     if(error)throw error;all.push(...((page??[]) as StatementMark[]));if(!page||page.length<500)break;
    }
    if(active){setMarks(all);setStatus('ready')}
   }catch{if(active)setStatus('error')}
  })();
  return()=>{active=false};
 },[show,uid,owner,maskSensitive]);
 const dates=kind==='custom'?custom:periodFor(kind,year,msd,month);
 const report=useMemo(()=>owner&&uid&&data&&status==='ready'&&!maskSensitive?buildPortfolioPerformanceReport(data,uid,marks,dates.start,dates.end,selected):null,[owner,uid,data,status,maskSensitive,marks,dates.start,dates.end,selected]);
 const portfolios=data&&uid?portfolioReportChoices(data,uid):[];
 if(!owner||!uid)return null;
 return <section className="rounded-2xl border border-indigo-200 bg-white p-4 sm:p-5 shadow-sm space-y-3" aria-label="Portfolio performance report">
  <div className="flex flex-wrap items-center justify-between gap-3"><div><h2 className="font-bold text-lg">Portfolio Performance Report</h2><p className="text-sm text-slate-600">Review investments by period, with historical source evidence and explicit gaps.</p></div><button className="btn-outline" type="button" onClick={()=>setShow(x=>!x)}>{show?'Close report':'Open report'}</button></div>
  {show&&(maskSensitive?<p>Disable privacy mask to review or export sensitive investment amounts.</p>:<>
   <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-3">
    <label>Period<select aria-label="Period" className="input-base w-full" value={kind} onChange={e=>setKind(e.target.value as PeriodKind)}><option value="month">Financial month</option><option value="quarter">Financial quarter</option><option value="year">Financial year</option><option value="custom">Custom dates</option></select></label>
    {kind==='custom'?<><label>Start<input aria-label="Start" type="date" className="input-base w-full" value={custom.start} onChange={e=>setCustom(x=>({...x,start:e.target.value}))}/></label><label>End<input aria-label="End" type="date" className="input-base w-full" value={custom.end} onChange={e=>setCustom(x=>({...x,end:e.target.value}))}/></label></>:<><label>Financial year<input aria-label="Financial year" type="number" min="1900" max="2100" className="input-base w-full" value={year} onChange={e=>setYear(Number(e.target.value))}/></label>{kind!=='year'&&<label>{kind==='quarter'?'Quarter':'Ending month'}<select aria-label={kind==='quarter'?'Quarter':'Ending month'} className="input-base w-full" value={kind==='quarter'?Math.floor((month-1)/3)*3+1:month} onChange={e=>setMonth(Number(e.target.value))}>{(kind==='quarter'?[1,4,7,10]:Array.from({length:12},(_,i)=>i+1)).map(n=><option key={n} value={n}>{kind==='quarter'?'Q'+(Math.floor((n-1)/3)+1):new Date(2024,n-1).toLocaleString('en-US',{month:'long'})}</option>)}</select></label>}</>}
    <label>Portfolio<select aria-label="Portfolio" className="input-base w-full" value={selected} onChange={e=>setSelected(e.target.value)}><option value="all">All my portfolios</option>{portfolios.map(p=><option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
   </div>
   <p className="text-sm font-semibold">{dates.start} through {dates.end}</p>
   {status==='loading'&&<p role="status">Reading dated statement evidence…</p>}{status==='error'&&<p role="alert">Source unavailable. Reopen to retry; no report will be generated from incomplete fetch.</p>}
   {report&&<><p className="text-sm">Complete boundary evidence: {report.rows.filter(r=>r.period).length} of {report.rows.length} portfolios. Incomplete coverage stays unavailable rather than zero.</p><div className="grid gap-2">{report.rows.map(r=><article key={r.id} className="rounded-xl border border-slate-200 p-3"><strong>{r.name}</strong><p className="text-sm">{r.latest?'Latest historical mark '+r.latest.as_of_date+': '+r.latest.total_value+' '+r.latest.currency:'No eligible statement snapshot'}</p><p className="text-sm">{r.period?'Period gain/loss: '+r.period.change+' '+r.period.currency:'Period performance unavailable'}</p></article>)}</div><div className="flex flex-wrap gap-2"><button type="button" className="btn-primary" disabled={pdfState==='busy'} onClick={async()=>{setPdfState('busy');try{const pdf=await import('../../services/portfolioPerformancePdf');pdf.downloadPortfolioPerformancePdf(await pdf.generatePortfolioPerformancePdf(report),report);setPdfState('idle')}catch{setPdfState('error')}}}>{pdfState==='busy'?'Generating PDF…':'Download PDF'}</button><button type="button" className="btn-outline" onClick={()=>openHtmlForPrint(performanceReportHtml(report))}>Print / Save as PDF</button><button type="button" className="btn-outline" onClick={()=>{const url=URL.createObjectURL(new Blob([performanceReportCsv(report)],{type:'text/csv;charset=utf-8'}));const a=document.createElement('a');a.href=url;a.download='portfolio-performance-'+report.start+'-'+report.end+'.csv';a.click();window.setTimeout(()=>URL.revokeObjectURL(url),1000)}}>Download CSV</button>{pdfState==='error'&&<p role="alert">PDF could not be generated. Use Print / Save as PDF instead.</p>}</div></>}
  </>)}
 </section>;
}
