import {useContext,useRef,useState} from 'react';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {deriveExactScopedHistoricalSettlement,listInvestmentTransactionsForAccount} from '../../services/investmentAccountKpiScope';
import {portfolioBelongsToAccount} from '../../utils/investmentLedgerCurrency';
import type {VerifiedTradeSettlementScope} from '../../services/exactHistoricalSettlement';
import type {ExactAuditedScope} from '../../services/exactVerifiedRealizedProjection';
import {getPersonalAccounts,getPersonalInvestments} from '../../utils/wealthScope';
type Result=ReturnType<typeof deriveExactScopedHistoricalSettlement>;
export default function ExactHistoricalSettlementPanel(){
 const ctx=useContext(DataContext),auth=useContext(AuthContext),{maskBalance}=usePrivacyMask();
 const data=ctx?.data,accounts=data?getPersonalAccounts(data).filter(a=>a.type==='Investment'&&a.currency==='SAR'&&!String(a.owner??'').trim()):[],portfolios=data?getPersonalInvestments(data):[];
 const [selected,setSelected]=useState(''),[result,setResult]=useState<Result|null>(null),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),request=useRef(0);
 const choices=accounts.filter(a=>portfolios.some(p=>portfolioBelongsToAccount(p,a,data?.accounts??[])&&p.currency==='USD'&&!String(p.owner??'').trim()));
 const visible=result&&result.accountId===selected&&choices.some(a=>a.id===selected);
 const load=async()=>{
  if(!supabase||!data||!auth?.user?.id||busy||!choices.some(a=>a.id===selected))return;
  const token=++request.current;setBusy(true);setResult(null);setStatus('');
  try{
   const scopes:VerifiedTradeSettlementScope[]=[];
   const account=choices.find(a=>a.id===selected);if(!account)throw Error('Account unavailable.');
   const allAccounts=data.accounts??[], allInvestments=data.investments??[];
   const owned=portfolios.filter(p=>portfolioBelongsToAccount(p,account,allAccounts)&&!String(p.owner??'').trim());
   for(const p of owned.filter(x=>x.currency==='USD')){
    const {data:scope,error}=await supabase.rpc('read_exact_execution_evidence_scope',{p_portfolio:p.id});
    if(error||!scope||scope.portfolioId!==p.id||!Array.isArray(scope.symbols))throw Error('Source unavailable.');
    scopes.push({accountId:selected,scope:scope as ExactAuditedScope});
   }
   const next=deriveExactScopedHistoricalSettlement({account,personalPortfolios:owned,allInvestments,accounts:allAccounts,accountTransactions:listInvestmentTransactionsForAccount(data,account,allAccounts,allInvestments),tradeScopes:scopes});
   if(request.current===token)setResult(next);
  }catch{if(request.current===token)setStatus('Audited historical settlement unavailable. No legacy gross or estimated FX substituted.');}finally{if(request.current===token)setBusy(false);}
 };
 if(!auth?.user?.id||!choices.length)return null;
 return <details id="verified-historical-settlement" className="border rounded p-3 mt-2 text-sm scroll-mt-24"><summary className="font-medium">Verified historical broker cash movements</summary>
 <p className="text-xs my-2">Reported native settlement from immutable execution evidence only. Gross trade price is not a cash or FX estimate. Current broker cash and external capital remain separate. Legacy reference cash drift is a diagnostic only, not independently verified settlement. Non-trade settlement and statement completeness require independent evidence.</p>
 <label className="block text-xs">Investment account<select className="w-full border rounded p-2" value={selected} onChange={e=>{request.current++;setSelected(e.target.value);setResult(null);setBusy(false);setStatus('');}}><option value="">Choose account</option>{choices.map(a=><option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
 <button className="btn-secondary mt-2" type="button" disabled={!selected||busy||!supabase} onClick={()=>void load()}>Read verified historical settlement</button>
 {status&&<p role="status" className="text-xs">{status}</p>}
 {visible&&<div className="space-y-1 text-xs mt-2"><p>Verified source movements: {result.verifiedRowCount}; missing source evidence: {result.missingRowIds.length}; excluded non-economic cash basis: {result.excludedBasisRowIds.length}.</p>
 {result.verifiedNativeSubtotalDisplay?<p className="font-semibold">Verified native cash movement subtotal: {maskBalance(result.verifiedNativeSubtotalDisplay.SAR+' SAR')} · {maskBalance(result.verifiedNativeSubtotalDisplay.USD+' USD')}</p>:<p>Verified movement subtotal unavailable.</p>}
 {result.verifiedNativeSubtotal&&<p className="break-all">Exact SAR fraction: {maskBalance(result.verifiedNativeSubtotal.SAR.numerator+'/'+result.verifiedNativeSubtotal.SAR.denominator)}</p>}
 <p>Full historical closing cash: unavailable without complete source evidence and matching opening/closing cutoff. This is not current cash, net realized return or ROI.</p>
 </div>}
 </details>;
}
