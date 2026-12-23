import {projectExactHistoricalSettlement,type VerifiedTradeSettlementScope,type VerifiedNonTradeSettlementFact,type VerifiedExplicitTradeCostScope,type VerifiedNativeSarTradeSettlementFact} from './exactHistoricalSettlement';
import {buildExactVerifiedRealizedProjection,decimalRational,exactFraction,addR,rational,renderDisplay,type Rational,type ExactFraction} from './exactVerifiedRealizedProjection';
import type {InvestmentTransaction} from '../types';
import {isInvestmentReconciliationCashAdjustment} from './reconciliation/cashDelta';
type Member={sourceId:string;sourceHash:string;accountId:string;portfolioId:string;symbol:string;date:string;type:'buy'|'sell';quantity:string;cashAmount:string;cashCurrency:'SAR';grossPriceBasisUsd?:string;grossPriceBasisSar?:string;legacyId?:string;authority?:'immutable_native_sar_source'|'immutable_split_adjusted_raw_source'};
type Group={accountId:string;portfolioId:string;symbol:string;groupId:string;legacyIds:string[];sourceEvents:Member[];authority:'immutable_equivalent_source_group'};
export type GroupScope={accountId:string;portfolioId:string;groups:Group[];nativeCurrency:'SAR';isAccountClosingBalance:false};
export type NativeScope={accountId:string;portfolioId:string;facts:Array<Member&{legacyId:string;grossPriceBasisSar:string;authority:'immutable_native_sar_source'}>;nativeCurrency:'SAR';isAccountClosingBalance:false};
export type SplitScope={accountId:string;portfolioId:string;facts:Array<Member&{legacyId:string;authority:'immutable_split_adjusted_raw_source'}>;sourceAuthority:'immutable_split_adjusted_raw_source';completeAccountCash:false;netRealized:'unavailable'};
type CapitalGroup={id:string;accountId:string;date:string;type:'deposit'|'withdrawal';amountSar:string;sourceHashes:string[];legacyIds:string[];authority:'immutable_same_date_sar_capital_group'|'immutable_reviewed_dual_date_sar_capital_alias';bookDate?:string;bankStatementDate?:string;bankSourceHash?:string};
export type CapitalScope={accountId:string;groups:CapitalGroup[];not_closing_balance:true;ledger_mutated:false};
type Tx=InvestmentTransaction&{account_id?:string;portfolio_id?:string};
const Z=rational(0n),same=(a:Rational,b:Rational)=>a.n*b.d===b.n*a.d;
const counts=(values:string[])=>{const m=new Map<string,number>();for(const x of values)m.set(x,(m.get(x)??0)+1);return m;};
const date=(s:string)=>/^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(Date.parse(s+'T00:00:00Z'))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s;
type Claim={id:string;kind:'group'|'native'|'split';accountId:string;portfolioId:string;symbol:string;legacyIds:string[];sourceEvents:Member[];authority:string};
/** Test-only composition around the existing ordinary/nontrade canonical engine.
 * Source group cash is exact but never assigned to individual legacy members.
 * Native unique source link exposes gross SAR separately for explicit cost evidence.
 * All cross-scope duplicate source identities and legacy rows fail closed. */
export function projectGroupedHistoricalSettlement(args:{accountId:string;transactions:readonly Tx[];tradeScopes:readonly VerifiedTradeSettlementScope[];nonTradeFacts?:readonly VerifiedNonTradeSettlementFact[];explicitCosts?:readonly VerifiedExplicitTradeCostScope[];groupScopes:readonly GroupScope[];nativeScopes:readonly NativeScope[];nativeTradeFacts?:readonly VerifiedNativeSarTradeSettlementFact[];splitScopes?:readonly SplitScope[];capitalScopes?:readonly CapitalScope[]}){
 const claims:Claim[]=[];
 for(const s of args.groupScopes)if(s.accountId===args.accountId&&s.nativeCurrency==='SAR'&&s.isAccountClosingBalance===false)for(const g of s.groups)if(g.accountId===s.accountId&&g.portfolioId===s.portfolioId)claims.push({...g,kind:'group',id:g.groupId});
 for(const s of args.nativeScopes)if(s.accountId===args.accountId&&s.nativeCurrency==='SAR'&&s.isAccountClosingBalance===false)for(const f of s.facts)if(f.accountId===s.accountId&&f.portfolioId===s.portfolioId)claims.push({id:'native:'+f.legacyId,kind:'native',accountId:f.accountId,portfolioId:f.portfolioId,symbol:f.symbol,legacyIds:[f.legacyId],sourceEvents:[f],authority:f.authority});
 for(const f of args.nativeTradeFacts??[])if(f.accountId===args.accountId)claims.push({id:'native:'+f.legacyId,kind:'native',accountId:f.accountId,portfolioId:f.portfolioId,symbol:f.symbol,legacyIds:[f.legacyId],sourceEvents:[f],authority:f.authority});
 for(const s of args.splitScopes??[])if(s.accountId===args.accountId&&s.sourceAuthority==='immutable_split_adjusted_raw_source'&&s.completeAccountCash===false&&s.netRealized==='unavailable')for(const f of s.facts)if(f.accountId===s.accountId&&f.portfolioId===s.portfolioId)claims.push({id:'split:'+f.legacyId,kind:'split',accountId:f.accountId,portfolioId:f.portfolioId,symbol:f.symbol,legacyIds:[f.legacyId],sourceEvents:[f],authority:f.authority});
 const capitalClaims=(args.capitalScopes??[]).filter(s=>s.accountId===args.accountId&&s.not_closing_balance===true&&s.ledger_mutated===false).flatMap(s=>s.groups.filter(g=>g.accountId===s.accountId));
 const capitalIds=counts(capitalClaims.map(g=>g.id));
 const ordinaryScopes=args.tradeScopes.filter(t=>t.accountId===args.accountId).map(t=>({...t,scope:{...t.scope,symbols:t.scope.symbols.filter(s=>s.exactBasisSource!=='verified_equivalent_group_facts'&&s.exactBasisSource!=='verified_split_adjusted_source_facts'&&!s.equivalentGroupSource&&!s.nativeSarSource)}}));
 const ordinaryVerified=ordinaryScopes.flatMap(t=>{const verified=buildExactVerifiedRealizedProjection(t.scope).rows.filter(r=>r.status==='verified_gross_basis').map(r=>r.symbol);return t.scope.symbols.filter(s=>verified.includes(s.symbol)).flatMap(s=>s.executionRows??[]);});
 const totalLegacy=counts([...ordinaryVerified.map(e=>e.id),...(args.nonTradeFacts??[]).map(f=>f.transactionId),...claims.flatMap(c=>c.legacyIds),...capitalClaims.flatMap(c=>c.legacyIds)]);
 const totalHash=counts([...ordinaryVerified.map(e=>e.sourceHash),...(args.nonTradeFacts??[]).map(f=>f.sourceHash),...claims.flatMap(c=>c.sourceEvents.map(e=>e.sourceHash)),...capitalClaims.flatMap(c=>[...c.sourceHashes,...(c.bankSourceHash?[c.bankSourceHash]:[])])]);
 const totalSourceId=counts([...ordinaryVerified.map(e=>e.id),...claims.flatMap(c=>c.sourceEvents.map(e=>e.sourceId))]);
 const claimIds=counts(claims.map(c=>c.id)),txIds=counts(args.transactions.map(t=>t.id));
 // Any conflicting source event invalidates its full ordinary symbol contract;
 // do not silently trim a verified history to a different basis.
 const cleanScopes=ordinaryScopes.map(t=>({...t,scope:{...t.scope,symbols:t.scope.symbols.filter(s=>!(s.executionRows??[]).some(e=>totalLegacy.get(e.id)!==1||totalHash.get(e.sourceHash)!==1||totalSourceId.get(e.id)!==1))}}));
 const cleanNonTrade=(args.nonTradeFacts??[]).filter(f=>totalLegacy.get(f.transactionId)===1&&totalHash.get(f.sourceHash)===1);
 const excluded=new Set(args.transactions.filter(isInvestmentReconciliationCashAdjustment).map(t=>t.id)),accepted=new Set<string>(),splitAccepted=new Set<string>(),rejected:string[]=[],nativeFacts:VerifiedNativeSarTradeSettlementFact[]=[],verifiedNativeTrades:{legacyId:string;sourceHash:string;date:string;sourceGrossSar:string;sourceCashSar:string;type:'buy'|'sell';accountId:string;portfolioId:string}[]=[];
 let extra=Z;
 for(const c of claims){
  try{
   if(!c.id||claimIds.get(c.id)!==1||!c.sourceEvents.length||c.sourceEvents.length!==c.legacyIds.length||c.legacyIds.some(id=>totalLegacy.get(id)!==1||txIds.get(id)!==1||excluded.has(id))||c.sourceEvents.some(e=>totalHash.get(e.sourceHash)!==1||totalSourceId.get(e.sourceId)!==1))throw Error('duplicate/incomplete scope');
   if(c.authority!==(c.kind==='group'?'immutable_equivalent_source_group':c.kind==='split'?'immutable_split_adjusted_raw_source':'immutable_native_sar_source'))throw Error('invalid authority');
   const first=c.sourceEvents[0],q=decimalRational(first.quantity),cash=decimalRational(first.cashAmount);
   if(!date(first.date)||!['buy','sell'].includes(first.type)||q.n<=0n||cash.n<=0n)throw Error('invalid source');
   let signed=Z;
   for(const e of c.sourceEvents){
    const qty=decimalRational(e.quantity),amount=decimalRational(e.cashAmount);
    if(!e.sourceId||!/^[a-f0-9]{64}$/.test(e.sourceHash)||e.cashCurrency!=='SAR'||e.accountId!==c.accountId||e.portfolioId!==c.portfolioId||e.symbol!==c.symbol||e.date!==first.date||e.type!==first.type||!same(qty,q)||amount.n<=0n||c.kind==='group'&&c.sourceEvents.length>1&&!same(amount,cash))throw Error('source members not equivalent');
    signed=addR(signed,rational(e.type==='buy'?-amount.n:amount.n,amount.d));
   }
   for(const id of c.legacyIds){
    const t=args.transactions.find(x=>x.id===id);
    if(!t|| (t.accountId??t.account_id)!==c.accountId||(t.portfolioId??t.portfolio_id)!==c.portfolioId||t.symbol!==c.symbol||String(t.date).slice(0,10)!==first.date||String(t.type).toLowerCase()!==first.type||!same(decimalRational(String(t.quantity)),q))throw Error('legacy date/side/qty mismatch');
   }
   if(c.kind==='native'){
    const g=first.grossPriceBasisSar;
    if(!g||decimalRational(g).n<=0n||first.legacyId!==c.legacyIds[0])throw Error('native gross/link evidence invalid');
    verifiedNativeTrades.push({legacyId:c.legacyIds[0],sourceHash:first.sourceHash,date:first.date,sourceGrossSar:g,sourceCashSar:first.cashAmount,type:first.type,accountId:c.accountId,portfolioId:c.portfolioId});
    nativeFacts.push({...first,legacyId:c.legacyIds[0],grossPriceBasisSar:g,authority:'immutable_native_sar_source'});
   }else{if(c.kind==='split'&&(c.legacyIds.length!==1||first.legacyId!==c.legacyIds[0]))throw Error('split raw legacy link invalid');extra=addR(extra,signed);c.legacyIds.forEach(x=>{accepted.add(x);if(c.kind==='split')splitAccepted.add(x);});}
  }catch{rejected.push(c.id);}
 }
 const acceptedCapital=new Set<string>();const rejectedCapital:string[]=[];let extraCapital=Z;
 for(const c of capitalClaims){
  try{
   const amount=decimalRational(c.amountSar),alias=c.authority==='immutable_reviewed_dual_date_sar_capital_alias',bookDate=alias?c.bookDate??'':c.date;
   if(alias&&(c.type!=='deposit'||c.legacyIds.length!==1||!date(bookDate)||bookDate===c.date||!c.bankStatementDate||!date(c.bankStatementDate)||!c.bankSourceHash||!/^[a-f0-9]{64}$/.test(c.bankSourceHash)||totalHash.get(c.bankSourceHash)!==1))throw Error('invalid reviewed dual-date capital alias');
   if(!alias&&(c.bookDate!==undefined||c.bankSourceHash!==undefined))throw Error('unreviewed dual-date membership');
   if(!c.id||capitalIds.get(c.id)!==1||(c.authority!=='immutable_same_date_sar_capital_group'&&!alias)||!date(c.date)||!['deposit','withdrawal'].includes(c.type)||amount.n<=0n||!c.legacyIds.length||c.legacyIds.length!==c.sourceHashes.length||c.legacyIds.some(id=>totalLegacy.get(id)!==1||txIds.get(id)!==1||excluded.has(id))||c.sourceHashes.some(h=>!/^[a-f0-9]{64}$/.test(h)||totalHash.get(h)!==1))throw Error('invalid or duplicate capital membership');
   const sameGroup=args.transactions.filter(t=>(t.accountId??t.account_id)===c.accountId&&String(t.type).toLowerCase()===c.type&&String(t.date).slice(0,10)===bookDate&&t.currency==='SAR'&&!excluded.has(t.id)&&(()=>{try{return same(decimalRational(String(t.total)),amount);}catch{return false;}})());
   if(sameGroup.length!==c.legacyIds.length||sameGroup.some(t=>!c.legacyIds.includes(t.id)))throw Error('incomplete exact equivalent capital group');
   const n=BigInt(c.legacyIds.length);extraCapital=addR(extraCapital,rational(c.type==='withdrawal'?-amount.n*n:amount.n*n,amount.d));c.legacyIds.forEach(id=>acceptedCapital.add(id));
  }catch{rejectedCapital.push(c.id);}
 }
 const base=projectExactHistoricalSettlement({accountId:args.accountId,transactions:args.transactions,tradeScopes:cleanScopes,nonTradeFacts:cleanNonTrade,nativeTradeFacts:nativeFacts,explicitCosts:args.explicitCosts});
 const fraction=(x:ExactFraction|undefined)=>x?rational(BigInt(x.numerator),BigInt(x.denominator)):Z;
 const totalSar=addR(addR(fraction(base.verifiedNativeSubtotal?.SAR),extra),extraCapital),totalUsd=fraction(base.verifiedNativeSubtotal?.USD),tradeSar=addR(fraction(base.verifiedTradeSettlementSubtotal?.SAR),extra),tradeUsd=fraction(base.verifiedTradeSettlementSubtotal?.USD);
 const missing=base.missingRowIds.filter(x=>!accepted.has(x)&&!acceptedCapital.has(x)),n=base.verifiedRowCount+accepted.size+acceptedCapital.size;
 return {...base,coverage:n===0?'unavailable' as const:(missing.length||base.pendingExplicitCostComponentIds.length)?'partial' as const:'complete_returned_transactions' as const,verifiedRowCount:n,missingRowIds:missing,verifiedNativeSubtotal:n?{SAR:exactFraction(totalSar),USD:exactFraction(totalUsd)}:null,verifiedNativeSubtotalDisplay:n?{SAR:renderDisplay(totalSar),USD:renderDisplay(totalUsd)}:null,verifiedExternalCapitalSubtotal:acceptedCapital.size||base.verifiedExternalCapitalSubtotal?{SAR:exactFraction(addR(fraction(base.verifiedExternalCapitalSubtotal?.SAR),extraCapital)),USD:exactFraction(fraction(base.verifiedExternalCapitalSubtotal?.USD))}:null,verifiedTradeSettlementSubtotal:accepted.size||base.verifiedTradeSettlementSubtotal?{SAR:exactFraction(tradeSar),USD:exactFraction(tradeUsd)}:null,completeReturnedMovement:n&&!missing.length&&!base.pendingExplicitCostComponentIds.length?{SAR:exactFraction(totalSar),USD:exactFraction(totalUsd)}:null,groupedLegacyRowsVerified:accepted.size-splitAccepted.size+nativeFacts.length,splitLegacyRowsVerified:splitAccepted.size,capitalSourceLegacyRowsVerified:acceptedCapital.size,rejectedCapitalClaimIds:rejectedCapital,rejectedGroupClaimIds:rejected,verifiedNativeTrades,closingBalance:'unavailable_without_independent_complete_cutoff' as const,notPortfolioRoi:true as const};
}
