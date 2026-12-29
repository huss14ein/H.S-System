import RecoveryExitScenarioPanel from './RecoveryExitScenarioPanel';
import TargetAverageScenarioPanel from './TargetAverageScenarioPanel';
import {scenarioUnits} from '../../services/targetAverageScenario';
import DecisionHistoricalReplayPanel from './DecisionHistoricalReplayPanel';
import {useState,useEffect} from 'react';
import {useAuth} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {parseDecisionSources,projectBuySellScenario,type DecisionSource,type HypotheticalBand,type HypotheticalLimits} from '../../services/buySellDecisionSimulator';
const emptyBands=():HypotheticalBand[]=>[['Buy 1','buy'],['Buy 2','buy'],['Sell 1','sell'],['Sell 2','sell']].map(([label,side])=>({label,side:side as 'buy'|'sell',enabled:false,low:'',high:'',execution:'',quantity:'',fee:'',tax:''}));
const emptyLimits=():HypotheticalLimits=>({maxQuantity:'',maxConcentrationPercent:'',maxNativeBuyCost:''});
const fieldList=[['low','Band lower price'],['high','Band upper price'],['execution','Hypothetical execution price'],['quantity','Hypothetical quantity'],['fee','Hypothetical native fee'],['tax','Hypothetical native tax']] as const;
export default function BuySellDecisionSimulatorPanel(){const a=useAuth();return a.user&&a.isAdmin?<OwnerSimulator key={a.user.id}/>:null;}
function OwnerSimulator(){
 const {maskSensitive,maskBalance}=usePrivacyMask(),[rows,setRows]=useState<DecisionSource[]|null>(null),[selected,setSelected]=useState(''),[mode,setMode]=useState<'current'|'historical'>('current'),[bands,setBands]=useState(emptyBands),[limits,setLimits]=useState(emptyLimits),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),[now,setNow]=useState(Date.now());
 // Read the local clock only so a formerly fresh source expires visibly. No market fetch or alert scheduling.
 useEffect(()=>{if(!selected)return;const tick=setInterval(()=>setNow(Date.now()),1000);return()=>clearInterval(tick)},[selected]);
 const load=async()=>{if(!supabase||busy)return;setBusy(true);setStatus('');try{const response=await supabase.rpc('read_my_finova_decision_sources');const parsed=response.error?null:parseDecisionSources(response.data);if(!parsed){setRows(null);setSelected('');throw Error()}setNow(Date.now());setRows(parsed);setSelected(old=>parsed.some(s=>s.id===old)?old:'');}catch{setStatus('Independently reviewed position/quote source unavailable. Current price, quantity, average and decision output are N/A.');}finally{setBusy(false)}};
 const source=rows?.find(s=>s.id===selected)??null,m=source?.manifest,projection=projectBuySellScenario(source,bands,limits,mode,now),fresh=projection.state==='hypothetical_only',history=projection.state==='historical_only';
 const money=(v:string|undefined|null)=>v==null||v==='N/A'?'N/A':maskBalance(v),privateText=(v:string)=>maskSensitive?'••••':v;
 const update=(i:number,k:keyof HypotheticalBand,v:string|boolean)=>setBands(b=>b.map((row,index)=>index===i?{...row,[k]:v}:row));
 const changeSource=(id:string)=>{setSelected(id);setMode('current');setBands(emptyBands());setLimits(emptyLimits());setNow(Date.now())};
 return <section aria-label="Buy sell decision simulator" className="rounded-xl border border-slate-200 p-3 space-y-3 min-w-0 break-words text-sm">
  <h3 className="font-semibold text-lg">Buy / sell decision simulator</h3>
  <p>Optional staged bands for private what-if review only. Nothing is saved to your investment plan, alert rules or orders. No live trigger, automated averaging down, recommendation or execution. Source holding quantity, average and quote must be independently reviewed; cached/simulated prices never qualify.</p>
  <button type="button" className="btn-outline whitespace-normal" disabled={busy} onClick={()=>void load()}>Read verified decision sources</button>
  {status&&<p role="status">{status}</p>}{rows?.length===0&&<p role="status">No independently reviewed listed-equity decision source. Current figures N/A. No source prices or cost basis inferred.</p>}
  {!!rows?.length&&<label className="block">Choose reviewed position and quote<select className="select-base w-full" value={selected} onChange={e=>changeSource(e.target.value)}><option value="">Choose source snapshot</option>{rows.map(s=><option key={s.id} value={s.id}>{privateText(s.manifest.symbol)} · {s.manifest.currency} · {s.manifest.quote.source_at}</option>)}</select></label>}
  {m&&source&&<>
   <div className="rounded-lg border p-3 space-y-2">
    <p className="font-semibold">{privateText(m.symbol)} · {m.currency} · source ID {privateText(m.security_id)}</p>
    <div className="flex flex-wrap gap-2"><button type="button" aria-pressed={mode==='current'} className="btn-outline whitespace-normal" onClick={()=>{setMode('current');setNow(Date.now())}}>Current verified source</button><button type="button" aria-pressed={mode==='historical'} className="btn-outline whitespace-normal" onClick={()=>setMode('historical')}>Historical as-of scenario</button></div>
    <p>Current verified quote {projection.state==='current_source_stale'||!fresh?'N/A':money(m.quote.price)+' '+m.currency} · source time {m.quote.source_at} · {privateText(m.quote.provider)} · {m.quote.session}.</p>
    {history&&<p role="status">Historical as-of price {money(m.quote.price)} {m.currency} (not current). Source position is dated {m.position.as_of}. No look-ahead, assumed historical fill or backtest return. Historical performance requires separately verified chronological observations and executions.</p>}
    {!fresh&&!history&&<p role="status">Current source stale, closed or book changed. Current position, average and scenario output N/A. Refresh a verified source or explicitly choose its historical as-of scenario.</p>}
    {(fresh||history)&&<><p>Verified source quantity {money(m.position.quantity)} · gross native weighted average {money(m.position.average)} {m.currency} · selected source value {money(projection.sourceValue)} {m.currency} · concentration {money(projection.sourceConcentration)}{projection.sourceConcentration!=='N/A'?'%':''} of verified complete native equities only.</p>
    <p>Fundamentals: {m.fundamentals.status.replace(/_/g,' ')}{m.fundamentals.as_of&&<> · reviewed {m.fundamentals.as_of}, valid until {m.fundamentals.valid_until} · {privateText(m.fundamentals.review_summary??'')}</>}. A dated assessment is not a recommendation. Missing/adverse/expired review holds buy and sell review.</p>
    <p>Exact FIFO lots {m.complete_lots?'independently reviewed':'N/A — sale realized profit held'} · quantity step {money(m.quantity_step)}.</p>
    <p>Prior source fee/tax reference {m.fee_reference?<>{money(m.fee_reference.fee)} / {money(m.fee_reference.tax)} {m.fee_reference.currency} · {m.fee_reference.as_of} (observed, not future fees)</>:'N/A; enter explicit hypothetical fees/tax for each selected band.'}</p>
    <p>{m.fx?<>Dated FX reference {money(m.fx.rate)} SAR/USD · {m.fx.as_of}; optional mathematical SAR translation only, not future settlement FX or cash.</>:m.currency==='USD'?'FX source unavailable; hypothetical SAR translation N/A.':'Native SAR; no FX conversion.'}</p></>}
   </div>
   {(fresh||history)&&!maskSensitive&&(()=>{const step=scenarioUnits(String(m.quantity_step??''));return step!==null&&step>0n&&100000000n%step===0n?<TargetAverageScenarioPanel key={source.id+':'+mode} symbol={m.symbol} currency={m.currency} quantity={m.position.quantity} average={m.position.average} reference={'Dated source reference '+m.position.as_of+' ('+(history?'historical only':'reviewed source')+'). Any edited input is only a scenario.'}/>:<p className="text-sm">Whole-share target scenario unavailable until a compatible quantity step is reviewed.</p>})()}
   {(fresh||history)&&!maskSensitive&&<RecoveryExitScenarioPanel symbol={m.symbol} currency={m.currency} quantity={m.position.quantity} average={m.position.average} reference={'Dated source reference '+m.position.as_of+'; editable scenario values, not broker-confirmed exit accounting.'}/>}
   {(fresh||history)&&(!maskSensitive?<div className="space-y-3">
    <fieldset className="border rounded-lg p-3"><legend className="font-semibold">Hypothetical risk limits (not actual cash or saved settings)</legend><div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
     <label>Maximum resulting quantity<input inputMode="decimal" value={limits.maxQuantity} className="input-base w-full" onChange={e=>setLimits(v=>({...v,maxQuantity:e.target.value}))}/></label>
     <label>Maximum concentration %<input inputMode="decimal" value={limits.maxConcentrationPercent} className="input-base w-full" onChange={e=>setLimits(v=>({...v,maxConcentrationPercent:e.target.value}))}/></label>
     <label>Maximum cumulative buy cost ({m.currency})<input inputMode="decimal" value={limits.maxNativeBuyCost} className="input-base w-full" onChange={e=>setLimits(v=>({...v,maxNativeBuyCost:e.target.value}))}/></label>
    </div><p className="mt-2 text-slate-600">Sell scenario gate: no loss including average-cost protection, and at least 20% net FIFO profit after native fees/tax. This does not set or activate an alert.</p></fieldset>
    <div className="grid grid-cols-1 lg:grid-cols-2 gap-3">{bands.map((b,i)=><fieldset key={b.label} className="border rounded-lg p-3 space-y-2 min-w-0"><legend className="font-semibold">{b.label}</legend>
     <label className="flex items-center gap-2"><input type="checkbox" checked={b.enabled} onChange={e=>update(i,'enabled',e.target.checked)}/>Enable {b.label} hypothetical band</label>
     {b.enabled&&<div className="grid grid-cols-1 sm:grid-cols-2 gap-2">{fieldList.map(([k,label])=><label key={k}>{b.label} {label}<input inputMode="decimal" className="input-base w-full" value={b[k]} onChange={e=>update(i,k,e.target.value)} /></label>)}</div>}
    </fieldset>)}</div><button type="button" className="btn-outline" onClick={()=>{setBands(emptyBands());setLimits(emptyLimits())}}>Reset hypothetical inputs</button>
   </div>:<p role="status">Hypothetical financial inputs are hidden while privacy mask is active. Unmask to edit.</p>)}
   {(fresh||history)&&<div aria-live="polite" className="space-y-2">
    <p className="font-medium">{projection.note} Equity concentration assumes other same-cutoff native equity values are unchanged. No available-cash or external funding assumption.</p>
    {projection.stages.length===0&&<p>No hypothetical band enabled.</p>}
    {projection.stages.map(s=><article key={s.label} className="rounded-lg border p-3 space-y-1 break-all">
      <h4 className="font-semibold">{s.label} · {s.state.replace(/_/g,' ')}</h4><p>{s.reason}</p>
      <p>Source quote within band: {s.sourceWithinBand===null?'N/A':s.sourceWithinBand?'Yes (observation only)':'No'}.</p>
      <p>Resulting quantity {money(s.quantityAfter)} · resulting average {money(s.averageAfter)} {m.currency} · {s.averageDirection}.</p>
      <p>Signed hypothetical native cash {money(s.cashNative)} {m.currency} · translated reference {money(s.referenceSar)} SAR · gross weighted position basis {money(s.nativeBasis)} {m.currency}.</p>
      <p>Hypothetical net FIFO sale P/L {money(s.fifoNetProfit)} {m.currency} · net return {money(s.fifoReturnPct)}{s.fifoReturnPct==='N/A'?'':'%'} · remaining gross unrealized at stage price {money(s.remainingGrossUnrealized)} {m.currency}.</p>
      <p>Scenario concentration {money(s.concentrationPct)}{s.concentrationPct==='N/A'?'':'%'} (not aggregate portfolio ROI).</p>
    </article>)}
   </div>}
   {history&&<DecisionHistoricalReplayPanel key={source.id} source={source} bands={bands} limits={limits}/>}
  </>}
 </section>
}
