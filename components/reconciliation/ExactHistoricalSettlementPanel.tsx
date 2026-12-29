import {useContext,useRef,useState} from 'react';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {deriveExactScopedHistoricalSettlement,listInvestmentTransactionsForAccount} from '../../services/investmentAccountKpiScope';
import {portfolioBelongsToAccount} from '../../utils/investmentLedgerCurrency';
import {projectVerifiedNativeNontrade} from '../../services/verifiedNativeNontrade';
import type {VerifiedTradeSettlementScope,VerifiedNonTradeSettlementFact,VerifiedExplicitTradeCostScope} from '../../services/exactHistoricalSettlement';
import type {GroupScope,NativeScope,SplitScope,CapitalScope} from '../../services/exactGroupedHistoricalSettlement';
import type {ExactAuditedScope} from '../../services/exactVerifiedRealizedProjection';
import {getPersonalAccounts,getPersonalInvestments} from '../../utils/wealthScope';
type Result=ReturnType<typeof deriveExactScopedHistoricalSettlement>;
export default function ExactHistoricalSettlementPanel(){
 const ctx=useContext(DataContext),auth=useContext(AuthContext),{maskBalance}=usePrivacyMask();
 const data=ctx?.data,accounts=data?getPersonalAccounts(data).filter(a=>a.type==='Investment'&&(a.currency==='SAR'||data.reviewedDividendReversals?.some(f=>f.accountId===a.id))&&!String(a.owner??'').trim()):[],portfolios=data?getPersonalInvestments(data):[];
 const [groupStatus,setGroupStatus]=useState<boolean|null>(null);
 const [splitStatus,setSplitStatus]=useState<boolean|null>(null);
 const [nontradeStatus,setNontradeStatus]=useState<{divergent:number;accepted:number;stale:number;available:boolean;observations:ReturnType<typeof projectVerifiedNativeNontrade>['sourceStatementCashObservations']}|null>(null);
 const [selected,setSelected]=useState(''),[result,setResult]=useState<Result|null>(null),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),request=useRef(0);
 const choices=accounts.filter(a=>portfolios.some(p=>portfolioBelongsToAccount(p,a,data?.accounts??[])&&!String(p.owner??'').trim()&&(p.currency==='USD'||data?.reviewedDividendReversals?.some(f=>f.accountId===a.id))));
 const visible=result&&result.accountId===selected&&choices.some(a=>a.id===selected);
 const load=async()=>{
  if(!supabase||!data||!auth?.user?.id||busy||!choices.some(a=>a.id===selected))return;
  const token=++request.current;setBusy(true);setResult(null);setNontradeStatus(null);setGroupStatus(null);setSplitStatus(null);setStatus('');
  try{
   const scopes:VerifiedTradeSettlementScope[]=[],nonTradeFacts:VerifiedNonTradeSettlementFact[]=[],explicitCosts:VerifiedExplicitTradeCostScope[]=[],groupScopes:GroupScope[]=[],nativeScopes:NativeScope[]=[],splitScopes:SplitScope[]=[];let groupAvailable=true,splitAvailable=true,nontradeAvailable=true,divergent=0,accepted=0,stale=0;const observations:ReturnType<typeof projectVerifiedNativeNontrade>['sourceStatementCashObservations']=[];
   const account=choices.find(a=>a.id===selected);if(!account)throw Error('Account unavailable.');
   try{const originals=await supabase.rpc('read_my_distribution_posted_cash_facts');if(!originals.error&&Array.isArray(originals.data))nonTradeFacts.push(...originals.data.filter(x=>x.type==='dividend'&&x.accountId===account.id&&x.authority==='immutable_statement_cash_event'&&x.financial_posting===false));}catch{/* no inferred original */}
   try{const r=await supabase.rpc('read_my_distribution_economic_reversals');if(!r.error&&Array.isArray(r.data))nonTradeFacts.push(...r.data.filter(x=>x.status==='posted'&&x.type==='dividend_reversal'&&x.accountId===account.id&&x.authority==='immutable_statement_cash_event'&&x.financial_posting===false));}catch{/* no invented source amount */}
   const capitalScopes:CapitalScope[]=[];try{const {data:capital,error:ce}=await supabase.rpc('read_native_capital_membership',{p_account:account.id});if(!ce&&capital?.accountId===account.id&&capital?.not_closing_balance===true&&capital?.ledger_mutated===false&&Array.isArray(capital.groups))capitalScopes.push(capital as CapitalScope);}catch{/* no evidence, no inferred capital */}
   try{const {data:aliases,error:ae}=await supabase.rpc('read_native_capital_alias',{p_account:account.id});if(!ae&&aliases?.accountId===account.id&&aliases?.not_closing_balance===true&&aliases?.ledger_mutated===false&&Array.isArray(aliases.groups))capitalScopes.push(aliases as CapitalScope);}catch{/* unavailable dual-date source remains missing */}
   const allAccounts=data.accounts??[], allInvestments=data.investments??[];
   const owned=portfolios.filter(p=>portfolioBelongsToAccount(p,account,allAccounts)&&!String(p.owner??'').trim());
   for(const p of owned.filter(x=>x.currency==='USD')){
    const {data:scope,error}=await supabase.rpc('read_exact_execution_evidence_scope',{p_portfolio:p.id});
    if(error||!scope||scope.portfolioId!==p.id||!Array.isArray(scope.symbols)){groupAvailable=false;continue;}
    scopes.push({accountId:selected,scope:scope as ExactAuditedScope});
    try{const {data:g,error:ge}=await supabase.rpc('read_exact_equivalent_group_settlement_scope',{p_portfolio:p.id});if(ge||!g||g.accountId!==account.id||g.portfolioId!==p.id||g.nativeCurrency!=='SAR'||g.isAccountClosingBalance!==false||!Array.isArray(g.groups))throw Error('Group settlement unavailable.');groupScopes.push(g as GroupScope);}catch{groupAvailable=false;}
    try{const {data:n,error:ne}=await supabase.rpc('read_exact_native_sar_settlement_scope',{p_portfolio:p.id});if(ne||!n||n.accountId!==account.id||n.portfolioId!==p.id||n.nativeCurrency!=='SAR'||n.isAccountClosingBalance!==false||!Array.isArray(n.facts))throw Error('Native settlement unavailable.');nativeScopes.push(n as NativeScope);}catch{groupAvailable=false;}
    try{const {data:s,error:se}=await supabase.rpc('read_exact_split_trade_settlement_scope',{p_portfolio:p.id});if(se||!s||s.accountId!==account.id||s.portfolioId!==p.id||s.sourceAuthority!=='immutable_split_adjusted_raw_source'||s.completeAccountCash!==false||s.netRealized!=='unavailable'||!Array.isArray(s.facts))throw Error('Split raw settlement unavailable.');splitScopes.push(s as SplitScope);}catch{splitAvailable=false;}
    try{const {data:source,error:sourceError}=await supabase.rpc('read_verified_native_nontrade',{p_account:account.id,p_portfolio:p.id});
     if(sourceError||!source||source.accountId!==account.id||source.portfolioId!==p.id||source.settlement_posted!==false||source.not_roi!==true||!Array.isArray(source.facts)||!Array.isArray(source.batches))throw Error('Nontrade evidence unavailable.');
     let acceptedSourceBasis:unknown;try{const {data:resolution,error:resolutionError}=await supabase.rpc('read_native_dividend_source_basis',{p_account:account.id,p_portfolio:p.id});if(!resolutionError)acceptedSourceBasis=resolution;}catch{/* unavailable means divergent facts remain excluded */}
     const evidence=projectVerifiedNativeNontrade({accountId:account.id,portfolioId:p.id,serverEvidence:source,acceptedSourceBasis});
     nonTradeFacts.push(...evidence.settlementFacts);explicitCosts.push(...evidence.explicitCosts.map(component=>({accountId:account.id,portfolioId:p.id,component})));
     divergent+=evidence.divergentReceiptCount;accepted+=evidence.acceptedDivergentReceiptCount;stale+=evidence.reviewRowIds.length;observations.push(...evidence.sourceStatementCashObservations);
    }catch{nontradeAvailable=false;}

   }
   const next=deriveExactScopedHistoricalSettlement({account,personalPortfolios:owned,allInvestments,accounts:allAccounts,accountTransactions:listInvestmentTransactionsForAccount(data,account,allAccounts,allInvestments),tradeScopes:scopes,nonTradeFacts,explicitCosts,groupScopes,nativeScopes,splitScopes,capitalScopes});
   if(request.current===token){setResult(next);setGroupStatus(groupAvailable);setSplitStatus(splitAvailable);setNontradeStatus({divergent,accepted,stale,available:nontradeAvailable,observations});}
  }catch{if(request.current===token)setStatus('Audited historical settlement unavailable. No legacy gross or estimated FX substituted.');}finally{if(request.current===token)setBusy(false);}
 };
 if(!auth?.user?.id||!choices.length)return null;
 return <details id="verified-historical-settlement" className="border rounded p-3 mt-2 text-sm scroll-mt-24"><summary className="font-medium">Verified historical broker cash movements</summary>
 <p className="text-xs my-2">Reported native settlement from immutable execution evidence only. Gross trade price is not a cash or FX estimate. Current broker cash and external capital remain separate. Legacy reference cash drift is a diagnostic only, not independently verified settlement. Non-trade settlement and statement completeness require independent evidence.</p>
 <label className="block text-xs">Investment account<select className="w-full border rounded p-2" value={selected} onChange={e=>{request.current++;setSelected(e.target.value);setResult(null);setNontradeStatus(null);setBusy(false);setStatus('');}}><option value="">Choose account</option>{choices.map(a=><option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
 <button className="btn-secondary mt-2" type="button" disabled={!selected||busy||!supabase} onClick={()=>void load()}>Read verified historical settlement</button>
 {status&&<p role="status" className="text-xs">{status}</p>}
 {visible&&<div className="space-y-1 text-xs mt-2"><p>Verified source movements: {result.verifiedRowCount}; missing source evidence: {result.missingRowIds.length}; excluded non-economic cash basis: {result.excludedBasisRowIds.length}.</p>
 {result.verifiedNativeSubtotalDisplay?<p className="font-semibold">Verified native cash movement subtotal: {maskBalance(result.verifiedNativeSubtotalDisplay.SAR+' SAR')} · {maskBalance(result.verifiedNativeSubtotalDisplay.USD+' USD')}</p>:<p>Verified movement subtotal unavailable.</p>}
 {result.verifiedNativeSubtotal&&<p className="break-all">Exact SAR fraction: {maskBalance(result.verifiedNativeSubtotal.SAR.numerator+'/'+result.verifiedNativeSubtotal.SAR.denominator)}</p>}
 {groupStatus===false&&<p>Equivalent group or native SAR settlement evidence unavailable; no source cash inferred.</p>}
 {splitStatus===false&&<p>Split raw settlement evidence unavailable; no normalized gross or FX substituted.</p>}
 <p>Verified split-normalized ledger raw source cash movements: {result.splitLegacyRowsVerified}.</p>
 <p>Verified exact source external-capital movements: {result.capitalSourceLegacyRowsVerified}; rejected capital source group claims: {result.rejectedCapitalClaimIds.length}.</p><p>Verified group/native legacy movements: {result.groupedLegacyRowsVerified}; unresolved source claims: {result.rejectedGroupClaimIds.length}.</p>
 {nontradeStatus&&!nontradeStatus.available&&<p>Non-trade source evidence unavailable for at least one portfolio; no inferred receipts or costs included.</p>}
 {nontradeStatus&&<><p>Reviewed native receipt basis accepted: {nontradeStatus.accepted}; divergent source receipts excluded: {nontradeStatus.divergent}; stale source facts excluded: {nontradeStatus.stale}.</p>{nontradeStatus.observations.map(o=><p key={o.batchId}>Reviewed source cutoff {o.statementEnd}: closing cash {maskBalance(o.statementCloseSar+' SAR')}; available at review {maskBalance(o.availableCashAtReviewSar+' SAR')}; unresolved cutoff/definition difference {maskBalance(o.observedDifferenceSar+' SAR')}. No cash adjustment.</p>)}</>}
 <p>Explicit separate cost components verified against counted gross source: {result.verifiedExplicitCostCount}; pending gross source proof: {result.pendingExplicitCostComponentIds.length}.</p>
 <p>Full historical closing cash: unavailable without complete source evidence and matching opening/closing cutoff. This is not current cash, net realized return or ROI.</p>
 </div>}
 </details>;
}
