import {useContext,useEffect,useRef,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {formatUnknownError} from '../../utils/formatUnknownError';
const uuid=(v:string)=>/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(v);
type Preview={symbol:string;cash_delta:string;old_date?:string;new_date?:string;old_gross_usd?:string;source_gross_usd?:string;exact_holding_avg_usd?:string};
export default function ExactSingletonInAppReview({domain}:{domain:'date'|'money'}){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),confirm=useConfirmAction(),admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const [mode,setMode]=useState<'apply'|'reverse'>('apply'),[commit,setCommit]=useState(''),[group,setGroup]=useState(''),[anchor,setAnchor]=useState(''),[correction,setCorrection]=useState(''),[reason,setReason]=useState(''),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),[proof,setProof]=useState<Preview>(),[cash,setCash]=useState(''),[lastCorrection,setLastCorrection]=useState('');
 // Exact raw PostgreSQL CAS text stays only in memory. No file, local storage,
 // console or copy control. A changed ID/role invalidates the review.
 const plan=useRef(''),preparedId=useRef(''),token=useRef(0);
 const invalidate=()=>{token.current++;plan.current='';preparedId.current='';setProof(undefined);setCash('');setChecked(false);setStatus('');setBusy(false);};
 useEffect(()=>{invalidate();setLastCorrection('');return()=>{token.current++;plan.current='';};},[auth?.user?.id,admin]);
 const change=(setter:(v:string)=>void)=>(v:string)=>{invalidate();setter(v);};
 const ready=uuid(anchor)&&(mode==='apply'?uuid(commit)&&uuid(group):uuid(correction)&&reason.trim().length>=8&&reason.trim().length<=500);
 const title=domain==='date'?'Unique source date correction':'Exact monetary singleton';
 const previewLabel=domain==='date'?'Preview unique date change':'Preview exact monetary change';
 const confirmLabel=domain==='date'?'Confirm reviewed date change':'Confirm exact monetary change';
 const applyLabel=domain==='date'?(mode==='reverse'?'Reverse unique date correction':'Apply unique date correction'):(mode==='reverse'?'Reverse exact monetary correction':'Apply exact monetary correction');
 const preview=async()=>{
  if(!admin||!ready||busy||!checked||!supabase)return;const t=++token.current;plan.current='';setProof(undefined);setCash('');setStatus('');setBusy(true);
  const id=crypto.randomUUID(),kind=domain+'_'+mode;
  try{const {data,error}=await supabase.rpc('prepare_exact_singleton_in_app',{p_kind:kind,p_request:id,p_anchor:anchor,p_commit:mode==='apply'?commit:null,p_group:mode==='apply'?group:null,p_correction:mode==='reverse'?correction:null,p_reason:mode==='reverse'?reason.trim():null});if(error)throw error;
   if(data?.ok!==true||data.kind!==kind||data.requestId!==id||data.financialMutation!==false||typeof data.planText!=='string'||typeof data.reviewedCash!=='string'||data.proof?.ok!==true||data.proof.cash_delta!=='0'||data.proof.symbol!==data.symbol)throw Error('Exact in-app review unavailable.');
   if(domain==='date'&&(!data.proof.old_date||!data.proof.new_date)||domain==='money'&&[data.proof.old_gross_usd,data.proof.source_gross_usd,data.proof.exact_holding_avg_usd].some(v=>typeof v!=='string'))throw Error('Exact source preview incomplete.');
   if(token.current!==t)return;plan.current=data.planText;preparedId.current=id;setCash(data.reviewedCash);setProof(data.proof);setStatus(domain==='date'?'Reviewed unique date change. No financial rows changed.':'Reviewed exact monetary correction. No financial rows changed.');
  }catch(e){if(token.current===t)setStatus(formatUnknownError(e));}finally{if(token.current===t)setBusy(false);}
 };
 const apply=async()=>{
  if(!admin||!checked||!proof||!plan.current||busy||!supabase)return;const raw=plan.current,requestId=preparedId.current,p=proof,t=token.current;setBusy(true);
  try{const yes=await confirm({title:applyLabel+'?',message:'Only reviewed same-ID correction; quantity, current cash, capital and market mark unchanged. No inferred fees. Existing source and audit remain immutable.',details:[domain==='date'?p.symbol+': '+p.old_date+' → '+p.new_date:p.symbol+': '+p.old_gross_usd+' → '+p.source_gross_usd+' USD'],confirmLabel:applyLabel});if(!yes||t!==token.current||plan.current!==raw)return;
   const rpc=domain==='date'?(mode==='apply'?'commit_exact_group_singleton_date_text':'reverse_exact_group_singleton_date_correction'):(mode==='apply'?'commit_exact_open_group_singleton_monetary':'reverse_exact_open_group_singleton_monetary');
   // Only date reversal accepts JSONB, whose plan contains IDs and strings
   // exclusively; all financial CAS text is passed verbatim to existing RPCs.
   const {data,error}=await supabase.rpc(rpc,domain==='date'&&mode==='reverse'?{p:JSON.parse(raw)}:{p_text:raw});if(error)throw error;
   if(data?.ok!==true||data.cash_delta!=='0'||(domain==='date'?(mode==='apply'?data.ledger_date_corrected!==true&&data.already_recorded!==true:data.ledger_date_reversed!==true&&data.already_reversed!==true):mode==='apply'?data.source_claim_retained!==true||data.source_gross_usd!==p.source_gross_usd||data.exact_holding_avg_usd!==p.exact_holding_avg_usd:data.source_only_restored!==true&&data.already_reversed!==true))throw Error('Exact correction acknowledgement not verified; refresh before retry.');
   if(t===token.current){invalidate();if(mode==='apply'&&uuid(requestId))setLastCorrection(requestId);else if(mode==='reverse')setLastCorrection('');setStatus(domain==='date'?(mode==='apply'?'Unique date corrected. Cash and capital unchanged.':'Unique date reversal complete. Source-only evidence retained; cash and capital unchanged.'):(mode==='apply'?'Exact monetary correction applied. Cash and capital unchanged.':'Exact monetary reversal complete. Cash and capital unchanged.'));void ctx?.refreshData?.();}
  }catch(e){if(t===token.current)setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 if(!admin)return null;
 const field=(label:string,v:string,set:(v:string)=>void)=><label className="block text-xs min-w-0">{label}<input aria-label={label} className="block w-full border rounded px-2 py-1" value={v} disabled={busy} autoComplete="off" onChange={e=>change(set)(e.target.value)}/></label>;
 return <section aria-label={domain==='date'?'Exact singleton date correction test':'Exact monetary singleton test'} className="border rounded p-3 text-sm min-w-0 space-y-2 break-words"><h3 className="font-semibold">{title}</h3><p className="text-xs">Review current owner-scoped source IDs in Finova. No statement or financial JSON upload. Exact reviewed data stays in memory until confirmation or any change.</p>
 <label className="block text-xs">Action<select className="w-full border" value={mode} disabled={busy} onChange={e=>{invalidate();setMode(e.target.value as 'apply'|'reverse');}}><option value="apply">Correct</option><option value="reverse">Reverse</option></select></label>
 {mode==='apply'?<>{field('Source commit ID',commit,setCommit)}{field('Source group ID',group,setGroup)}</>:<>{field('Correction ID',correction,setCorrection)}{field('Reversal reason',reason,setReason)}</>}{field('Current cash anchor ID',anchor,setAnchor)}
 <label className="block text-xs"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{plan.current='';preparedId.current='';setProof(undefined);setCash('');setChecked(e.target.checked);}}/>I reviewed the source scope and current independent cash anchor.</label>
 <button type="button" className="btn-secondary" disabled={!ready||!checked||busy} onClick={()=>void preview()}>{previewLabel}</button>
 {proof&&<><p>{proof.symbol}: {domain==='date'?proof.old_date+' → '+proof.new_date:proof.old_gross_usd+' → '+proof.source_gross_usd+' USD; exact WAC '+proof.exact_holding_avg_usd}. Current independently anchored cash {cash} SAR; cash delta: 0.</p><button type="button" className="btn-primary" disabled={busy||!checked} onClick={()=>void apply()}>{confirmLabel}</button></>}
 {status&&<p role="status" className="text-xs">{status}</p>}{lastCorrection&&<p className="text-xs break-all">Correction reference: {lastCorrection}</p>}</section>;
}
