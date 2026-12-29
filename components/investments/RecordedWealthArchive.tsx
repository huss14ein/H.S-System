import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {riyadhToday} from '../../hooks/useCurrentActiveSalaryPlan';
import {archiveWindow,archiveSeries,mergeArchiveObservations,daysBetween,type WealthArchivePeriod,type WealthObservation} from '../../services/recordedWealthArchive';
const fmt=(v:bigint|null)=>v===null?'Unavailable':(v<0n?'-':'')+((v<0n?-v:v)/100n).toLocaleString('en-US')+'.'+String((v<0n?-v:v)%100n).padStart(2,'0')+' SAR';
const pct=(v:bigint|null)=>v===null?'Unavailable':(v<0n?'-':v>0n?'+':'')+((v<0n?-v:v)/100n).toString()+'.'+String((v<0n?-v:v)%100n).padStart(2,'0')+'%';
const periods:WealthArchivePeriod[]=['1D','1W','1M','3M','6M','YTD','1Y','ALL','CUSTOM'];
export default function RecordedWealthArchive(){
 const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();
 if(!auth?.user?.id||auth.isAdmin!==true||auth.isApproved!==true||maskSensitive)return null;
 return <Archive key={auth.user.id} uid={auth.user.id}/>;
}
function Archive({uid}:{uid:string}){
 const [status,setStatus]=useState<'idle'|'loading'|'available'|'held'>('idle'),[observations,setObservations]=useState<WealthObservation[]>([]),[ambiguous,setAmbiguous]=useState(0),[partial,setPartial]=useState(false),[period,setPeriod]=useState<WealthArchivePeriod>('1M'),[metric,setMetric]=useState<'netWorth'|'investments'>('netWorth'),[start,setStart]=useState(''),[end,setEnd]=useState(riyadhToday()),[nonce,setNonce]=useState(0),[visible,setVisible]=useState(12);
 useEffect(()=>{if(nonce===0)return;setStatus('loading');setObservations([]);setAmbiguous(0);let live=true;const client=supabase;if(!client){setStatus('held');return;}
  void(async()=>{try{
   const [original,revision]=await Promise.all([
    client.from('net_worth_snapshots').select('user_id,snapshot_day,captured_at,net_worth,buckets').eq('user_id',uid).order('snapshot_day',{ascending:false}).limit(1000),
    client.from('net_worth_snapshot_revisions').select('user_id,snapshot_day,captured_at,net_worth,buckets,revision').eq('user_id',uid).order('snapshot_day',{ascending:false}).order('revision',{ascending:false}).limit(1000)
   ]);
   if(!live)return;
   if(original.error||revision.error||!Array.isArray(original.data)||!Array.isArray(revision.data)){setStatus('held');return;}
   const incomplete=original.data.length>=1000||revision.data.length>=1000;
   // A truncated revision archive cannot establish the complete latest-day lineage.
   if(revision.data.length>=1000){setPartial(true);setStatus('held');return;}
   const result=mergeArchiveObservations(uid,original.data,revision.data);setObservations(result.observations);setAmbiguous(result.ambiguousDays.length);setPartial(incomplete);setStatus('available');
  }catch{if(live)setStatus('held');}})();return()=>{live=false;};
 },[uid,nonce]);
 const window=archiveWindow(period,riyadhToday(),start,end),series=window?archiveSeries(observations,window,metric):null;
 return <section aria-label="Recorded wealth history" className="section-card p-4 space-y-4 min-w-0">
 <header><h2 className="text-xl font-semibold">Recorded wealth history</h2><p className="text-sm text-slate-600">Dated stored observations and latest recorded revisions only. Historical references are not independently certified current net worth, and wealth changes include contributions, withdrawals and corrections—not investment return.</p></header>
 <button type="button" className="btn-outline" disabled={status==='loading'} onClick={()=>setNonce(n=>n+1)}>{status==='loading'?'Reading archive…':'Read / refresh recorded archive'}</button>
 {status==='held'&&<p role="alert" className="rounded-lg bg-amber-50 p-3 text-amber-950">Archive or correction history unavailable or incomplete; no substitute values shown.</p>}
 {status==='available'&&<><div className="flex flex-wrap gap-2">{periods.map(p=><button type="button" key={p} aria-pressed={period===p} className={period===p?'btn-primary':'btn-outline'} onClick={()=>{setPeriod(p);setVisible(12)}}>{p==='ALL'?'All':p==='CUSTOM'?'Custom':p}</button>)}</div>
 {period==='CUSTOM'&&<div className="grid grid-cols-1 sm:grid-cols-2 gap-2"><label>Start date<input className="input-base w-full" type="date" value={start} max={end} onChange={e=>setStart(e.target.value)}/></label><label>End date<input className="input-base w-full" type="date" value={end} max={riyadhToday()} onChange={e=>setEnd(e.target.value)}/></label></div>}
 <label className="block text-sm font-medium">Metric<select aria-label="Metric" className="input-base w-full" value={metric} onChange={e=>setMetric(e.target.value==='investments'?'investments':'netWorth')}><option value="netWorth">Recorded net worth</option><option value="investments">Recorded investment bucket</option></select></label>
 {partial&&<p className="text-amber-800 text-sm">Limited to the latest 1,000 stored observations; earlier dates may be outside this archive.</p>}
 {ambiguous>0&&<p className="text-amber-800 text-sm">{ambiguous} ambiguous days withheld from the archive.</p>}
 {!series?<p>Choose a valid date range ending no later than today.</p>:<><div className="grid grid-cols-1 sm:grid-cols-3 gap-2">{[['First recorded observation',series.first?series.first.day+' · '+fmt(series.first[metric]):'Unavailable'],['Last recorded observation',series.last?series.last.day+' · '+fmt(series.last[metric]):'Unavailable'],['Observed change',fmt(series.delta)+' · '+pct(series.changeBps)]].map(([a,b])=><article key={a} className="rounded-xl border p-3"><p className="text-xs text-slate-600">{a}</p><strong className="break-words">{b}</strong></article>)}</div>
 <p className="text-xs text-slate-600">{series.points.length} observed day(s) · {series.gaps===null?'missing days unknown':series.gaps+' days without this metric'}. {series.fullWindow?'Both window boundaries observed.':'Full-window change not certified; observed endpoints only.'} {!series.comparable?'Investment bucket definitions are not proven comparable; change withheld.':''}</p>
 <ArchivePlot points={series.points} metric={metric}/>
 <div className="grid gap-2">{[...series.rows].reverse().slice(0,visible).map(p=><article key={p.day} className="rounded-lg border p-2 flex flex-wrap gap-2 justify-between"><span>{p.day}{p.revision!==null?' · revision '+p.revision:''}</span><strong>{fmt(p[metric])}</strong></article>)}</div>{series.rows.length>visible&&<button type="button" className="btn-outline" onClick={()=>setVisible(n=>n+30)}>Show earlier observations</button>}{!series.rows.length&&<p>No dated observations in this window.</p>}</>}
 </>}
 </section>;
}
function ArchivePlot({points,metric}:{points:WealthObservation[];metric:'netWorth'|'investments'}){
 if(!points.length)return null;
 const min=points.reduce((v,p)=>p[metric]!<v?p[metric]!:v,points[0][metric]!),max=points.reduce((v,p)=>p[metric]!>v?p[metric]!:v,points[0][metric]!);
 const duration=Math.max(1,daysBetween(points[0].day,points[points.length-1].day)),diff=max-min;
 const coordinates=points.map(p=>({p,x:30+daysBetween(points[0].day,p.day)*540/duration,y:diff===0n?75:130-Number((p[metric]!-min)*1100n/diff)/10}));
 return <div className="rounded-lg border p-3 min-w-0"><div className="flex flex-wrap justify-between gap-1 text-xs text-slate-600"><span>Observed low {fmt(min)}</span><span>Observed high {fmt(max)}</span></div><svg role="img" aria-label="Recorded observations plot; gaps are not filled" viewBox="0 0 600 155" preserveAspectRatio="none" className="w-full h-40 sm:h-56"><line x1="30" x2="570" y1="132" y2="132" stroke="#94a3b8"/>{coordinates.map(({p,x,y},i)=><g key={p.day}>{i>0&&daysBetween(coordinates[i-1].p.day,p.day)===1&&(metric==='netWorth'||(p.bucketSchema!==null&&p.bucketSchema===coordinates[i-1].p.bucketSchema))&&<line x1={coordinates[i-1].x} y1={coordinates[i-1].y} x2={x} y2={y} stroke="#2563eb" strokeWidth="1.5" vectorEffect="non-scaling-stroke"/>}<circle cx={x} cy={y} r="5" fill="#2563eb"><title>{p.day+' '+fmt(p[metric])}</title></circle></g>)}</svg><p className="text-xs flex justify-between"><span>{points[0].day}</span><span>{points[points.length-1].day}</span></p></div>;
}
