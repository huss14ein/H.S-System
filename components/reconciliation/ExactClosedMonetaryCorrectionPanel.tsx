import {useContext,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {formatUnknownError} from '../../utils/formatUnknownError';
import {parseExactClosedMonetaryBatch,parseExactClosedMonetaryReversal,type ExactClosedMonetaryBatch,type ExactClosedMonetaryReversal} from '../../services/exactClosedMonetaryPlan';
type ReviewRow={id:string;symbol:string;executions:number;monetary_changes:number;lot_closures:number;cash_before:string;capital_before:string;old_realized:string;new_realized:string;source_settlement_sar:string;reference_difference_sar:string};
type Preview={ok:true;preview:true;rows:number;cash_delta:0;capital_delta:0;results:ReviewRow[]};
const zero=(data:any)=>data?.ok===true&&data?.cash_delta===0&&data?.capital_delta===0;
export default function ExactClosedMonetaryCorrectionPanel(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),confirm=useConfirmAction(),{maskBalance}=usePrivacyMask();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const [batch,setBatch]=useState<ExactClosedMonetaryBatch|null>(null),[reversal,setReversal]=useState<ExactClosedMonetaryReversal|null>(null),[preview,setPreview]=useState<Preview|null>(null),[revPreview,setRevPreview]=useState(false),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState('');
 const ready=admin&&!!supabase&&!busy&&checked;
 const load=async(f:File,undo:boolean)=>{setBatch(null);setReversal(null);setPreview(null);setRevPreview(false);setChecked(false);setStatus('');setBusy(true);try{if(f.size>2000000)throw Error('Reviewed file too large.');const raw=await f.text();if(undo)setReversal(parseExactClosedMonetaryReversal(raw));else setBatch(parseExactClosedMonetaryBatch(raw));}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const review=async()=>{if(!ready||!batch||!supabase)return;setBusy(true);setPreview(null);setStatus('');try{
 const {data,error}=await supabase.rpc('preview_exact_closed_monetary_batch',{p_batch:batch.batch_id,p_plans:batch.plans});
 if(error)throw error;
 if(!zero(data)||data.preview!==true||data.rows!==batch.plans.length||!Array.isArray(data.results)||data.results.length!==batch.plans.length||batch.plans.some(p=>!data.results.some((r:ReviewRow)=>r.id===p.id&&r.symbol===p.symbol&&r.executions===p.events.length&&r.monetary_changes===p.expected_changes.length&&r.lot_closures===p.expected_lots.length&&typeof r.cash_before==='string'&&typeof r.capital_before==='string'&&typeof r.old_realized==='string'&&typeof r.new_realized==='string'&&typeof r.source_settlement_sar==='string'&&typeof r.reference_difference_sar==='string')))throw Error('Exact preview scope not verified.');
 setPreview(data);setStatus('Exact source and current ledger reviewed. No data changed.');
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const apply=async()=>{if(!ready||!batch||!preview||!supabase)return;setBusy(true);try{
 if(!await confirm({title:'Apply exact closed trade correction?',message:'Only reviewed historical price/gross fields, fully consumed lot remaining quantity and exact closed realized basis may change. Current broker cash, external capital, share quantities, unrelated financial data and source-native settlement remain unchanged. Full historical cash and net realized remain unavailable.',details:preview.results.map(x=>x.symbol+': '+x.executions+' executions, '+x.monetary_changes+' monetary fields, '+x.lot_closures+' lot closures'),confirmLabel:'Apply exact monetary correction'}))return;
 const {data,error}=await supabase.rpc('apply_exact_closed_monetary_batch',{p_batch:batch.batch_id,p_plans:batch.plans});if(error)throw error;
 if(!zero(data)||data.preview!==false||data.rows!==batch.plans.length||!Array.isArray(data.results)||data.results.length!==batch.plans.length||batch.plans.some(p=>!data.results.some((r:{id:string;ok:boolean;cash_delta:number;capital_delta:number})=>r.id===p.id&&r.ok===true&&r.cash_delta===0&&r.capital_delta===0)))throw Error('Application response not verified. Keep the same reviewed batch; check audit before retry.');
 setStatus('Verified closed correction applied. Current cash and capital unchanged. Refresh verified gross and historical settlement reports.');setBatch(null);setPreview(null);setChecked(false);try{await ctx?.refreshData();}catch{/* committed result remains explicit */}
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const reverseArgs=()=>({p_reversal:reversal!.reversal_id,p_original_batch:reversal!.batch_id,p_anchor:reversal!.anchor_id,p_balance:reversal!.expected_cash});
 const reviewReverse=async()=>{if(!ready||!reversal||!supabase)return;setBusy(true);setRevPreview(false);try{
 const {data,error}=await supabase.rpc('preview_reverse_exact_closed_monetary_batch',reverseArgs());if(error)throw error;
 if(!zero(data)||data.preview!==true||data.rows!==reversal.expected_symbols.length||!Array.isArray(data.symbols)||JSON.stringify([...data.symbols].sort())!==JSON.stringify([...reversal.expected_symbols].sort()))throw Error('Exact reversal scope not verified.');
 setRevPreview(true);setStatus('Reviewed exact reversal matches corrected state. No data changed.');
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const reverse=async()=>{if(!ready||!reversal||!revPreview||!supabase)return;setBusy(true);try{
 if(!await confirm({title:'Reverse exact closed correction?',message:'Restore archived monetary fields and lot remaining quantities. The source evidence is revoked by append-only audit. Current broker cash and capital remain unchanged. This is a separate financial action.',details:reversal.expected_symbols,confirmLabel:'Reverse exact closed correction'}))return;
 const {data,error}=await supabase.rpc('reverse_exact_closed_monetary_batch',reverseArgs());if(error)throw error;
 if(!zero(data)||data.preview!==false||data.rows!==reversal.expected_symbols.length)throw Error('Reversal not verified. Keep the same reviewed reversal and inspect audit before retry.');
 setStatus('Exact reviewed reversal applied; archived financial fields restored. Current cash and capital unchanged.');setReversal(null);setRevPreview(false);setChecked(false);try{await ctx?.refreshData();}catch{/* committed result remains explicit */}
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 if(!admin)return null;
 return <details className="border rounded p-3 mt-2 text-sm"><summary className="font-medium">Correct independently verified closed trades</summary>
 <p className="text-xs my-2">Private reviewed JSON only, not a statement. Exact source-native broker cash is separate from gross price and reference FX. A stale or unverified row aborts the entire correction.</p>
 <label className="block text-xs">Load exact reviewed closed correction plan<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f,false);}}/></label>
 <label className="block text-xs mt-2">Load separately reviewed reversal plan<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f,true);}}/></label>
 {(batch||reversal)&&<label className="block text-xs mt-2"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setPreview(null);setRevPreview(false);}}/> I verified source facts, full ledger scope and private backup.</label>}
 {batch&&<div className="text-xs mt-2"><p>{batch.plans.length} symbols · {batch.plans.reduce((n,p)=>n+p.events.length,0)} executions · {batch.plans.reduce((n,p)=>n+p.expected_changes.length,0)} reviewed monetary rows · {batch.plans.reduce((n,p)=>n+p.expected_lots.length,0)} lot closures</p>
 <button type="button" className="btn-secondary mt-1" disabled={!ready||!!preview} onClick={()=>void review()}>Preview exact closed correction</button>
 {preview&&<><p className="mt-2">Current cash {maskBalance(preview.results[0].cash_before+' SAR')} · capital {maskBalance(preview.results[0].capital_before+' SAR')} · both unchanged</p>
 <ul className="space-y-2">{preview.results.map(r=><li key={r.id} className="border rounded p-2 break-words"><strong>{r.symbol}: {r.executions} executions, {r.monetary_changes} monetary rows, {r.lot_closures} lot closures</strong><p>Exact realized basis {maskBalance(r.old_realized+' → '+r.new_realized+' USD')}</p><p>Source-native settlement {maskBalance(r.source_settlement_sar+' SAR')} · separate reference difference {maskBalance(r.reference_difference_sar+' SAR')}</p><details><summary>Reviewed changed fields</summary><ul>{batch.plans.find(p=>p.id===r.id)?.expected_changes.map(c=><li key={c.id}>Price {maskBalance(c.old_price+' → '+c.new_price+' USD')}; gross {maskBalance(c.old_gross+' → '+c.new_gross+' USD')}</li>)}</ul></details></li>)}</ul>
 <p>Historical full closing cash and net realized remain unavailable until independently verified.</p><button type="button" className="btn-primary mt-2" disabled={!ready} onClick={()=>void apply()}>Apply reviewed exact closed correction</button></>}
 </div>}
 {reversal&&<div className="text-xs mt-2"><p>Review reversal of {reversal.expected_symbols.length} closed symbols. Current cash remains {maskBalance(reversal.expected_cash+' SAR')}.</p><button className="btn-secondary" type="button" disabled={!ready||revPreview} onClick={()=>void reviewReverse()}>Preview exact closed reversal</button>{revPreview&&<><p>{reversal.expected_symbols.join(', ')}</p><button className="btn-primary" type="button" disabled={!ready} onClick={()=>void reverse()}>Apply reviewed exact closed reversal</button></>}</div>}
 {status&&<p role="status" className="text-xs mt-2">{status}</p>}</details>;
}
