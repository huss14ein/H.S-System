import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {exactBankCents,formatExactBankAmount,isVerifiedCompleteBankEconomicSource} from '../../services/completeBankEconomicSource';
import {reconcileCashAccountBalance} from '../../services/dataQuality/accountReconciliation';
import {supabase} from '../../services/supabaseClient';
type HeldOrigin={group_id:string;provider_account_id:string;provider_date:string;provider_amount:string;reason:string;status:'provider_origin_held'};
export default function CompleteBankEconomicSourcePanel({accountId}:{accountId:string}){
 const auth=useContext(AuthContext),data=useContext(DataContext)?.data,{maskBalance,maskSensitive}=usePrivacyMask();
 const proof=auth?.isAdmin?(data?.reviewedCompleteBankSources??[]).find(r=>isVerifiedCompleteBankEconomicSource(r)&&r.account_id===accountId):undefined;
 const [holds,setHolds]=useState<HeldOrigin[]>([]),[holdUnavailable,setHoldUnavailable]=useState(false);
 useEffect(()=>{setHolds([]);setHoldUnavailable(false);if(!proof?.classification_open||!auth?.isAdmin||!supabase)return;let active=true;void supabase.rpc('read_my_recovered_native_origin_holds',{a:accountId}).then(({data,error})=>{if(!active)return;if(error||!Array.isArray(data)){setHoldUnavailable(true);return;}const verified=data.filter((r):r is HeldOrigin=>r&&r.status==='provider_origin_held'&&typeof r.group_id==='string'&&typeof r.provider_account_id==='string'&&typeof r.provider_date==='string'&&typeof r.provider_amount==='string'&&exactBankCents(r.provider_amount)!==undefined);if(verified.length!==data.length)setHoldUnavailable(true);else setHolds(verified);},()=>{if(active)setHoldUnavailable(true)});return()=>{active=false};},[auth?.isAdmin,accountId,proof?.classification_open]);
 if(!proof)return null;
 const account=data?.accounts.find(a=>a.id===accountId);
 const relevant=(data?.transactions??[]).filter(t=>t.accountId===accountId&&String(t.status??'Approved').trim().toLowerCase()==='approved');
 const amounts=relevant.map(t=>exactBankCents(t.amount));
 if(!account||exactBankCents(account.balance)!==exactBankCents(proof.closing)||!amounts.every((x):x is bigint=>x!==undefined))return null;
 if(proof.economic_rows){const rec=reconcileCashAccountBalance({...account,reviewedCompleteBankSource:proof},relevant);if(!rec||rec.showWarning||rec.sourceEvidenceStale)return null;}
 else if(relevant.length!==proof.source_count||amounts.reduce((a,b)=>a+b,0n)!==(exactBankCents(proof.closing)! - exactBankCents(proof.opening)!))return null;
 const opening=exactBankCents(proof.opening)!,closing=exactBankCents(proof.closing)!;
 return <section aria-label="Complete reviewed source account ledger" className="mt-3 rounded-lg border border-emerald-200 bg-emerald-50 p-2 text-xs text-slate-800 break-words">
  <p className="font-semibold text-emerald-900">Verified source account ledger · {proof.current_identity_count}/{proof.source_count} source movements</p>
  <p>Opening {maskBalance(formatExactBankAmount(opening)+' SAR')} + net {maskBalance(formatExactBankAmount(closing-opening)+' SAR')} = {maskBalance(formatExactBankAmount(closing)+' SAR')}</p>
  <p>Issuer {maskSensitive?'••••':proof.issuer_start}–{maskSensitive?'••••':proof.issuer_end} · current mark {maskSensitive?'••••':proof.owner_cutoff}</p>
  {proof.economic_rows?<><p>{proof.economic_rows.length} canonical economic records; {proof.historical_basis_rows?.length??0} immutable, noncash historical basis records retained outside cash replay. No cash plug or deleted source history.</p><p className="text-amber-900 font-semibold">Bank balance fully reconciled to the dated source. Historical purpose and provider origins reviewed separately.</p>{holdUnavailable?<p>Provider-origin hold details unavailable; no inferred destination.</p>:holds.length>0&&<details className="text-amber-900"><summary className="cursor-pointer">{holds.length} historical provider-origin relationships held separately</summary><ul className="space-y-1">{holds.map(h=><li key={h.group_id}>{maskSensitive?'••••':h.provider_date} · {maskSensitive?'••••':data?.accounts.find(a=>a.id===h.provider_account_id)?.name??'Provider record'} · {maskBalance(formatExactBankAmount(h.provider_amount)+' SAR')} original provider record, actual funding origin not verified.</li>)}</ul></details>}</>:<p>{proof.peer_identity_count} verified reciprocal source members · {proof.legacy_audit_count} superseded original audit records retained. No cash plug; peer current account balances not certified by this source scope.</p>}
 </section>;
}
