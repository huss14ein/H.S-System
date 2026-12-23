import {useContext,useEffect,useMemo,useRef,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {DataContext} from '../context/DataContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {supabase} from '../services/supabaseClient';
import {parseNativeNontradePlan,parseNativeNontradeRevocation,type NativeNontradePlan,type NativeNontradeRevocation} from '../services/nativeNontradePlan';
import {useConfirmAction} from '../hooks/useConfirmAction';
import {projectVerifiedNativeNontrade} from '../services/verifiedNativeNontrade';
import VerifiedNativeDividendBasisPanel from './VerifiedNativeDividendBasisPanel';
type Json=Record<string,unknown>;
type Projection=ReturnType<typeof projectVerifiedNativeNontrade>;
const obj=(v:unknown):Json=>v!==null&&typeof v==='object'&&!Array.isArray(v)?v as Json:{};
const str=(v:unknown)=>typeof v==='string'?v:'Unavailable';
const list=(v:unknown):Json[]=>Array.isArray(v)?v.map(obj):[];
const positive=(v:unknown)=>typeof v==='string'&&/^[0-9]+(\.\d+)?$/.test(v)&&/[1-9]/.test(v);
const whole=(v:unknown)=>typeof v==='number'&&Number.isSafeInteger(v)&&v>=0?v:0;
function ScopeRows({rows,masked,maskBalance}:{rows:Json[];masked:boolean;maskBalance:(v:string)=>string}){
 const display=(v:unknown)=>(masked?'••••':str(v));
 return <div className="space-y-1 max-h-96 overflow-y-auto" aria-label="Source and legacy evidence rows">
 {rows.map((f,i)=><details key={str(f.source_hash)+':'+i} className="border rounded p-2 text-xs min-w-0">
 <summary>{display(f.symbol)} · {f.kind==='dividend_receipt'?'Dividend source receipt':'Explicit trade costs'} · {f.row_freshness==='stale_requires_review'?'Stale, excluded':f.quality==='source_receipt_divergence_review'?(f.basis_reviewed===true?'Reviewed native source basis; legacy divergence retained':'Divergence, review required'):f.kind==='dividend_receipt'?'Source and reference matched':'Separate gross-trade costs'}</summary>
 <p>Source date: {display(f.source_date)} · Legacy date: {display(f.expected_date)}</p>
 <p>Legacy book: {maskBalance(str(f.expected_total)+' '+str(f.expected_currency))}</p>
 {f.kind==='dividend_receipt'?<>
 <p>Native receipt: {maskBalance(str(f.source_receipt_sar)+' SAR')} · Legacy reference: {maskBalance(str(f.legacy_reference_sar)+' SAR')}</p>
 <p>Source minus legacy reference: {maskBalance(str(f.source_minus_legacy_reference_sar)+' SAR')}</p>
 <p>Gross dividend entitlement / withholding: unavailable, not inferred.</p></>:<>
 <p>Source gross trade cash: {maskBalance(str(f.source_gross_sar)+' SAR')} · Source net signed cash including explicit costs: {maskBalance(str(f.source_net_signed_sar)+' SAR')}</p>
 {positive(f.source_fee_sar)&&<p className="break-all">Fee component {display(f.fee_component_identity)}: {maskBalance(str(f.source_fee_sar)+' SAR')}</p>}
 {positive(f.source_vat_sar)&&<p className="break-all">VAT component {display(f.vat_component_identity)}: {maskBalance(str(f.source_vat_sar)+' SAR')}</p>}
 <p>Fee/VAT identities are separate from the gross trade and are not new ledger transactions.</p></>}
 </details>)}
 </div>;
}
/** Authenticated reviewed source-only preview/commit/revocation; never posts financial transactions. */
export default function VerifiedNativeNontradePanel(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),data=ctx?.data,{maskSensitive,maskBalance}=usePrivacyMask(),confirm=useConfirmAction();
 const uid=auth?.user?.id,admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!uid;
 const scopes=useMemo(()=> (data?.investments??[]).flatMap(p=>{
  const a=data?.accounts.find(x=>x.id===p.accountId);
  return a&&a.type==='Investment'&&a.currency==='SAR'&&!String(a.owner??'').trim()&&!String(p.owner??'').trim()&&(!a.user_id||a.user_id===uid)&&(!p.user_id||p.user_id===uid)?[{id:p.id,accountId:a.id,name:a.name+' / '+p.name}]:[];
 }),[data?.investments,data?.accounts,uid]);
 const [selected,setSelected]=useState(''),[plan,setPlan]=useState<NativeNontradePlan|null>(null),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),[preview,setPreview]=useState<Json|null>(null),[report,setReport]=useState<Projection|null>(null),[reportedRows,setReportedRows]=useState<Json[]>([]);
 const [revokePlan,setRevokePlan]=useState<NativeNontradeRevocation|null>(null),[revokePreview,setRevokePreview]=useState<Json|null>(null);
 const seq=useRef(0);
 const scope=scopes.find(s=>s.id===selected);
 const reset=()=>{seq.current++;setRevokePlan(null);setRevokePreview(null);setPlan(null);setChecked(false);setBusy(false);setStatus('');setPreview(null);setReport(null);setReportedRows([]);};
 useEffect(()=>{reset();setSelected('');},[uid,admin]);
 if(!admin)return null;
 const load=async(f:File)=>{
  const token=++seq.current;setRevokePlan(null);setRevokePreview(null);setPlan(null);setChecked(false);setPreview(null);setReport(null);setReportedRows([]);setStatus('');setBusy(true);
  try{
   if(f.size>2_000_000)throw Error('Plan size');
   const parsed=parseNativeNontradePlan(await f.text());
   if(!scope||parsed.account_id!==scope.accountId||parsed.portfolio_id!==scope.id)throw Error('Plan scope');
   if(token===seq.current)setPlan(parsed);
  }catch{if(token===seq.current)setStatus('Invalid or mismatched sanitized source-only plan. Raw statements and extra metadata are not accepted.');}
  finally{if(token===seq.current)setBusy(false);}
 };
 const verifyPreview=async()=>{
  if(!supabase||!scope||!plan||!checked||busy)return;
  const token=++seq.current;setBusy(true);setPreview(null);setReport(null);setReportedRows([]);setStatus('');
  try{
   const {data:result,error}=await supabase.rpc('preview_verified_native_nontrade_scope',{p:plan});
   const r=obj(result);
   if(error||r.ok!==true||r.persisted!==false||r.ledger_mutated!==false||r.source_evidence_only!==true||r.scope_cas_verified_at_preview!==true||r.accountId!==scope.accountId||r.portfolioId!==scope.id||list(r.facts).length!==plan.events.length||!/^[a-f0-9]{64}$/.test(str(r.reviewed_preview_hash)))throw Error('Preview unavailable');
   const facts=list(r.facts),ids=new Set(facts.map(x=>str(x.source_hash)));
   const components=facts.filter(x=>x.kind==='trade_fee_vat').flatMap(x=>[...(positive(x.source_fee_sar)?[str(x.fee_component_identity)]:[]),...(positive(x.source_vat_sar)?[str(x.vat_component_identity)]:[])]);
   if(ids.size!==plan.events.length||plan.events.some(e=>!facts.some(x=>x.source_hash===e.source_hash&&x.legacy_transaction_id===e.legacy_transaction_id))||components.some(x=>!/^[a-f0-9]{64}$/.test(x))||new Set(components).size!==components.length)throw Error('Source or cost identity mismatch');
   if(token===seq.current){setPreview(r);setStatus('Exact owner-scoped preview verified against current rows. Nothing persisted or posted.');}
  }catch{if(token===seq.current)setStatus('Source preview unavailable or changed. Review the current scope and exact source evidence before continuing. Nothing posted.');}
  finally{if(token===seq.current)setBusy(false);}
 };
 const commit=async()=>{
  if(!supabase||!scope||!plan||!preview||!checked||busy)return;
  const token=++seq.current;setBusy(true);try{
   if(!await confirm({title:'Commit verified native nontrade source evidence?',message:'Only independently reviewed source evidence is appended. No receipt amount/date, trade, holding, lot, current cash, capital or dated ROI changes. Divergent receipts stay unresolved; explicit fees/VAT are separate and never inferred or deducted twice.',details:[whole(preview.dividend_count)+' reviewed native receipts',whole(preview.dividend_divergence_count)+' divergences remain',whole(preview.explicit_fee_trade_count)+' explicit gross-trade cost sources','Historical cash closing/ROI remain unavailable'],confirmLabel:'Commit reviewed native evidence'}))return;
   if(token!==seq.current)return;
   const reviewed={...plan,reviewed_preview_hash:str(preview.reviewed_preview_hash)};
   const {data:result,error}=await supabase.rpc('commit_verified_native_nontrade',{p:reviewed});const r=obj(result);
   if(error||r.ok!==true||r.id!==plan.id||r.ledger_mutated!==false||r.source_evidence_only!==true||r.reviewed_preview_hash!==preview.reviewed_preview_hash||r.dividend_count!==preview.dividend_count||r.explicit_fee_trade_count!==preview.explicit_fee_trade_count)throw Error('Commit result unavailable');
   if(token===seq.current){setPlan(null);setPreview(null);setChecked(false);setStatus('Verified native evidence committed. No financial rows, cash or capital changed. Re-read committed evidence.');}
  }catch{if(token===seq.current)setStatus('Commit result could not be verified. Inspect committed evidence before retrying the same reviewed plan; do not duplicate or adjust cash.');}
  finally{if(token===seq.current)setBusy(false);}
 };
 const loadRevoke=async(f:File)=>{
  const token=++seq.current;setPlan(null);setPreview(null);setRevokePlan(null);setRevokePreview(null);setReport(null);setChecked(false);setStatus('');setBusy(true);
  try{if(f.size>2_000_000)throw Error('Plan too large');const parsed=parseNativeNontradeRevocation(await f.text());if(!scope||parsed.account_id!==scope.accountId||parsed.portfolio_id!==scope.id)throw Error('Scope mismatch');if(token===seq.current)setRevokePlan(parsed);}
  catch{if(token===seq.current)setStatus('Invalid or mismatched reviewed revocation scope.');}finally{if(token===seq.current)setBusy(false);}
 };
 const revArgs=(r:NativeNontradeRevocation)=>({p_batch:r.batch_id,p_manifest_hash:r.manifest_hash,p_anchor:r.anchor_id,p_expected_cash:r.expected_cash,p_reason:r.reason});
 const reviewRevoke=async()=>{
  if(!supabase||!scope||!revokePlan||!checked||busy)return;const token=++seq.current;setBusy(true);setRevokePreview(null);
  try{const {data:result,error}=await supabase.rpc('preview_revoke_verified_native_nontrade',revArgs(revokePlan));const r=obj(result);
   if(error||r.ok!==true||r.preview!==true||r.persisted!==false||r.ledger_mutated!==false||r.id!==revokePlan.batch_id||r.manifest_hash!==revokePlan.manifest_hash||r.accountId!==scope.accountId||r.portfolioId!==scope.id)throw Error('Revocation preview unavailable');
   if(token===seq.current){setRevokePreview(r);setStatus('Exact active evidence revocation reviewed. Nothing changed.');}}
  catch{if(token===seq.current)setStatus('Revocation preview unavailable or changed. No evidence revoked.');}finally{if(token===seq.current)setBusy(false);}
 };
 const revoke=async()=>{
  if(!supabase||!scope||!revokePlan||!revokePreview||!checked||busy)return;const token=++seq.current;setBusy(true);
  try{if(!await confirm({title:'Revoke reviewed native source evidence?',message:'Append an audit revocation to the exact reviewed evidence batch only. No financial rows, current balance or capital change. Removed evidence no longer contributes to verified historical settlement.',details:[revokePlan.reason],confirmLabel:'Revoke exact native evidence'}))return;
   if(token!==seq.current)return;
   const {data:result,error}=await supabase.rpc('revoke_verified_native_nontrade',revArgs(revokePlan));const r=obj(result);
   if(error||r.ok!==true||r.ledger_mutated!==false)throw Error('Revocation not verified');
   if(token===seq.current){setRevokePlan(null);setRevokePreview(null);setChecked(false);setStatus('Reviewed native evidence revoked. No financial rows or balances changed.');}}
  catch{if(token===seq.current)setStatus('Revocation result not verified. Read committed evidence before retrying; no cash adjustment.');}finally{if(token===seq.current)setBusy(false);}
 };
 const read=async()=>{
  if(!supabase||!scope||busy)return;const token=++seq.current;setBusy(true);setPreview(null);setRevokePreview(null);setReport(null);setReportedRows([]);setStatus('');
  try{
   const {data:result,error}=await supabase.rpc('read_verified_native_nontrade',{p_account:scope.accountId,p_portfolio:scope.id});
   const r=obj(result);
   if(error||r.accountId!==scope.accountId||r.portfolioId!==scope.id||r.settlement_posted!==false||r.not_roi!==true||!Array.isArray(r.facts)||!Array.isArray(r.batches))throw Error('Read unavailable');
   let acceptedSourceBasis:unknown;try{const {data:resolved,error:resolveError}=await supabase.rpc('read_native_dividend_source_basis',{p_account:scope.accountId,p_portfolio:scope.id});if(!resolveError)acceptedSourceBasis=resolved;}catch{/* unavailable remains excluded */}
   const projected=projectVerifiedNativeNontrade({accountId:scope.accountId,portfolioId:scope.id,serverEvidence:r,acceptedSourceBasis});
   if(token===seq.current){const acceptedIds=new Set(projected.settlementFacts.filter(f=>f.reviewedSourceBasis).map(f=>f.transactionId));setReport(projected);setReportedRows(list(r.facts).map(f=>({...f,basis_reviewed:acceptedIds.has(str(f.legacy_transaction_id))})));setStatus(projected.validSourceCount?'Read-only immutable source evidence. No ledger or balance changes.':'No current verified native nontrade source facts in this scope.');}
  }catch{if(token===seq.current)setStatus('Verified native source evidence unavailable. No legacy amounts substituted.');}
  finally{if(token===seq.current)setBusy(false);}
 };
 const exact=(label:string,v:{exact:{numerator:string;denominator:string};display:string}|null)=><p>{label}: {v?maskBalance(v.display+' SAR; exact '+v.exact.numerator+'/'+v.exact.denominator):'Unavailable'}</p>;
 const previewRows=preview?list(preview.facts):[],costElements=previewRows.filter(x=>x.kind==='trade_fee_vat').flatMap(x=>[...(positive(x.source_fee_sar)?[str(x.fee_component_identity)]:[]),...(positive(x.source_vat_sar)?[str(x.vat_component_identity)]:[])]),distinctComponents=new Set(costElements);
 return <details className="border rounded-lg p-3 mt-2 min-w-0" aria-label="Verified native statement nontrade evidence">
 <summary className="font-semibold text-sm">Verified native dividend receipts and explicit trade costs</summary>
 <p className="text-xs">Source-native SAR evidence only. The legacy USD conversion is a reference comparison, not execution FX. Gross dividend entitlement, unspecified fees, net realized and portfolio ROI are unavailable here. This is not a cash close.</p>
 <label className="block text-xs">Owned SAR broker portfolio<select className="w-full border rounded p-2" value={selected} disabled={busy} onChange={e=>{reset();setSelected(e.target.value);}}><option value="">Choose portfolio</option>{scopes.map((v,i)=><option key={v.id} value={v.id}>{maskSensitive?'Private portfolio '+(i+1):v.name}</option>)}</select></label>
 <button type="button" className="btn-secondary" disabled={!scope||busy||!supabase} onClick={()=>void read()}>Read committed source evidence</button>
 <label className="block text-xs">Preview sanitized reviewed source-only JSON (not a raw statement)<input type="file" accept=".json,application/json" disabled={!scope||busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f);}}/></label>
 <label className="block text-xs">Load separately reviewed native evidence revocation<input type="file" accept=".json,application/json" disabled={!scope||busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void loadRevoke(f);}}/></label>
 {revokePlan&&<div className="text-xs"><p>Reviewed revocation only; no financial row or current cash change.</p><label className="block"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setRevokePreview(null);}}/> I reviewed the exact active evidence revocation and current cash anchor.</label><button type="button" className="btn-secondary" disabled={!checked||busy||!!revokePreview} onClick={()=>void reviewRevoke()}>Preview reviewed native revocation</button>{revokePreview&&<><p>Current cash {maskBalance(str(revokePreview.current_available_cash_sar)+' SAR')} · capital {maskBalance(str(revokePreview.economic_capital_sar)+' SAR')}, both unchanged.</p><button type="button" className="btn-primary" disabled={!checked||busy} onClick={()=>void revoke()}>Apply reviewed native revocation</button></>}</div>}
 {plan&&<div className="text-xs"><p>{plan.events.length} explicit reviewed source events. Scope is a reviewed event window, not the unverified statement header start.</p><label className="block"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setPreview(null);setStatus('');}}/> I reviewed the exact source facts and scoped legacy rows.</label><button type="button" className="btn-secondary" disabled={!checked||busy||!supabase} onClick={()=>void verifyPreview()}>Preview current scoped native evidence</button></div>}
 {status&&<p role="status" className="text-xs">{status}</p>}
 {preview&&<div aria-label="Native evidence preview" className="text-xs space-y-1">
 <p>{whole(preview.dividend_count)-whole(preview.dividend_divergence_count)} source/reference matched receipts · {whole(preview.dividend_divergence_count)} divergent receipts needing review · {distinctComponents.size} distinct explicit fee/VAT components{distinctComponents.size!==costElements.length?' (duplicate rejected; review)':''}.</p>
 <p>Native receipts: {whole(preview.dividend_count)?maskBalance(str(preview.native_dividend_receipts_sar)+' SAR'):'Unavailable (no receipt evidence)'} · Legacy reference: {whole(preview.dividend_count)?maskBalance(str(preview.legacy_dividend_reference_sar)+' SAR'):'Unavailable'}</p>
 <p>Explicit fees: {whole(preview.explicit_fee_trade_count)?maskBalance(str(preview.explicit_trade_fees_sar)+' SAR'):'Unavailable (no explicit cost evidence)'} · VAT: {whole(preview.explicit_fee_trade_count)?maskBalance(str(preview.explicit_trade_vat_sar)+' SAR'):'Unavailable'}</p>
 <p>Source statement closing cash: {maskBalance(str(preview.source_statement_close_sar)+' SAR')} · Available cash at review: {maskBalance(str(preview.current_available_cash_sar)+' SAR')}</p>
 <p className="text-amber-800">Observed difference: {maskBalance(str(preview.difference_current_available_minus_statement_close_sar)+' SAR')}. Cutoff or balance definition not proven equivalent; no cash adjustment or closure asserted.</p>
 <p>Current economic capital: {maskBalance(str(preview.economic_capital_sar)+' SAR')}. Source evidence only; cash and capital unchanged.</p>
 <ScopeRows rows={previewRows} masked={maskSensitive} maskBalance={maskBalance}/><button type="button" className="btn-primary" disabled={!checked||busy} onClick={()=>void commit()}>Commit verified native source evidence</button></div>}
 {report&&<div aria-label="Committed native evidence report" className="text-xs space-y-1">
 <p>{report.settlementFacts.length-report.acceptedDivergentReceiptCount} source/reference aligned receipts · {report.acceptedDivergentReceiptCount} accepted native source basis · {report.divergentReceiptCount} divergent receipts · {report.explicitCosts.length} distinct explicit fee/VAT components · {report.reviewRowIds.length} stale/invalid source facts excluded.</p>
 {exact('Native statement receipts',report.receiptsSar)}{exact('Legacy receipt reference',report.legacyReceiptReferenceSar)}{exact('Source/reference receipt difference',report.receiptReferenceDifferenceSar)}{exact('Explicit fee source',report.explicitFeesSar)}{exact('Explicit VAT source',report.explicitVatSar)}
 {report.sourceStatementCashObservations.map((o,i)=><p className="text-amber-800" key={i}>At reviewed cutoff {maskSensitive?'••••':o.statementEnd}: source closing {maskBalance(o.statementCloseSar+' SAR')}, available at review {maskBalance(o.availableCashAtReviewSar+' SAR')}, observed difference {maskBalance(o.observedDifferenceSar+' SAR')}. No proven cash equivalence or closure.</p>)}
 <ScopeRows rows={reportedRows} masked={maskSensitive} maskBalance={maskBalance}/>{scope&&<VerifiedNativeDividendBasisPanel key={scope.id} accountId={scope.accountId} portfolioId={scope.id} sourceRows={reportedRows} onRefresh={()=>void read()}/>}</div>}
 </details>;
}
