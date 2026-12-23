/** Read-only projection of independently reviewed native broker nontrade source evidence.
 * Exact source receipt is NOT gross dividend entitlement, external capital, current liquidity or portfolio ROI.
 * Fee/VAT are explicit source costs, not inferred from reference conversion or net trade difference.
 */
import {addR, decimalRational, exactFraction, rational, renderDisplay, subR, type Rational} from './exactVerifiedRealizedProjection';
/** Structurally compatible with canonical VerifiedNonTradeSettlementFact, without coupling independent release branches. */
export type VerifiedNativeDividendSettlementFact={transactionId:string;accountId:string;portfolioId:string;date:string;sourceHash:string;type:'dividend';currency:'SAR';signedAmount:string;authority:'immutable_statement_cash_event'; reviewedSourceBasis?:{id:string;bookDate:string;symbol:string}};
type Json = Record<string, unknown>;
const Z=rational(0n);
const str=(v:unknown)=>typeof v==='string'?v:'';
const obj=(v:unknown):Json=>v!==null&&typeof v==='object'&&!Array.isArray(v)?v as Json:{};
const arr=(v:unknown):unknown[]=>Array.isArray(v)?v:[];
const hex=(s:string)=>/^[a-f0-9]{64}$/.test(s);
const validDate=(s:string)=>/^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(Date.parse(s+'T00:00:00Z'))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s;
const eq=(a:Rational,b:Rational)=>a.n*b.d===b.n*a.d;
const format=(a:Rational)=>({exact:exactFraction(a),display:renderDisplay(a)});
export type ExplicitSourceTradeCostComponent={componentIdentity:string;orderSourceHash:string;linkedTradeId:string;tradeSourceHash:string;date:string;currency:'SAR';type:'fee'|'tax';signedAmount:string;sourceGrossSar:string;authority:'explicit_separate_statement_cost';tradeCashBasis:'gross_excludes_separate_fee_vat'};
/** A receipt value discrepancy is preserved as native source evidence but NOT silently emitted as settled ledger movement. */
export function projectVerifiedNativeNontrade(args:{accountId:string;portfolioId:string;serverEvidence:unknown;acceptedSourceBasis?:unknown}){
 const raw=obj(args.serverEvidence),facts=arr(raw.facts).map(obj),batches=arr(raw.batches).map(obj);
 const acceptedRaw=obj(args.acceptedSourceBasis),acceptedRows=acceptedRaw.accountId===args.accountId&&acceptedRaw.portfolioId===args.portfolioId&&acceptedRaw.ledger_mutated===false&&acceptedRaw.not_roi===true?arr(acceptedRaw.facts).map(obj):[];
 const batchIds=new Set(batches.map(b=>str(b.id)).filter(Boolean));
 const sourceCounts=new Map<string,number>(), rowCounts=new Map<string,number>(), componentCounts=new Map<string,number>();
 for(const f of facts){
  const h=str(f.source_hash),row=str(f.legacy_transaction_id);
  sourceCounts.set(h,(sourceCounts.get(h)??0)+1);rowCounts.set(row,(rowCounts.get(row)??0)+1);
  if(f.kind==='trade_fee_vat'){for(const k of [str(f.fee_component_identity),str(f.vat_component_identity)])componentCounts.set(k,(componentCounts.get(k)??0)+1);}
 }
 let receipts=Z,legacyReference=Z,fees=Z,vat=Z,valid=0,divergent=0,acceptedDivergence=0,divCount=0,costCount=0;const review:string[]=[],settlementFacts:VerifiedNativeDividendSettlementFact[]=[],explicitCosts:ExplicitSourceTradeCostComponent[]=[];
 for(const f of facts){
  const hash=str(f.source_hash),id=str(f.legacy_transaction_id),date=str(f.source_date),bookDate=str(f.expected_date);
  try {
   if(!id||!hex(hash)||sourceCounts.get(hash)!==1||rowCounts.get(id)!==1||f.row_freshness!=='exact_prior_row'||f.native_currency!=='SAR'||!batchIds.has(str(f.batch_id))||!validDate(date)||!validDate(bookDate))throw new Error('stale, duplicated or missing evidence identity');
   if(f.kind==='dividend_receipt'&&f.source_basis==='native_statement_receipt_not_gross_entitlement'&&f.expected_type==='dividend'){
    const receipt=decimalRational(str(f.source_receipt_sar)),ref=decimalRational(str(f.legacy_reference_sar)),delta=decimalRational(str(f.source_minus_legacy_reference_sar));
    if(receipt.n<=0n||ref.n<=0n||!eq(subR(receipt,ref),delta))throw new Error('invalid exact source receipt');
    const aligned=delta.n===0n&&date===bookDate;
    if(f.quality!==(aligned?'source_receipt_reference_matched':'source_receipt_divergence_review'))throw new Error('inconsistent source mapping');
    receipts=addR(receipts,receipt);legacyReference=addR(legacyReference,ref);divCount++;
    const matches=acceptedRows.filter(x=>x.sourceHash===hash||x.legacyId===id);
    const accepted=matches.length===1&&matches[0].sourceHash===hash&&matches[0].legacyId===id&&matches[0].batchId===f.batch_id&&matches[0].authority==='accepted_native_statement_receipt_basis'&&matches[0].sourceDate===date&&matches[0].bookDate===bookDate&&matches[0].symbol===f.symbol&&matches[0].signedAmount===f.source_receipt_sar&&/^[0-9a-f-]{36}$/.test(str(matches[0].id));
    if(aligned||accepted){settlementFacts.push({transactionId:id,accountId:args.accountId,portfolioId:args.portfolioId,date,sourceHash:hash,type:'dividend',currency:'SAR',signedAmount:str(f.source_receipt_sar),authority:'immutable_statement_cash_event',...(!aligned&&accepted?{reviewedSourceBasis:{id:str(matches[0].id),bookDate,symbol:str(f.symbol)}}:{})});if(!aligned)acceptedDivergence++;}
    else divergent++;
   }else if(f.kind==='trade_fee_vat'&&f.quality==='explicit_separate_trade_cost_source'&&f.source_basis==='explicit_separate_fee_vat_statement_lines'&&f.trade_cash_basis==='gross_excludes_separate_fee_vat'){
    const fee=decimalRational(str(f.source_fee_sar)),tax=decimalRational(str(f.source_vat_sar)),gross=decimalRational(str(f.source_gross_sar)),tradeCash=decimalRational(str(f.source_reported_trade_cash_sar)),net=decimalRational(str(f.source_net_signed_sar));
    const side=str(f.expected_type),tradeSourceHash=str(f.trade_source_hash),feeId=str(f.fee_component_identity),vatId=str(f.vat_component_identity);
    if(gross.n<=0n||!eq(gross,tradeCash)||fee.n<0n||tax.n<0n||addR(fee,tax).n<=0n||!['buy','sell'].includes(side)||!eq(subR(subR(side==='buy'?rational(-gross.n,gross.d):gross,fee),tax),net)||date!==bookDate||!hex(tradeSourceHash)||!hex(feeId)||!hex(vatId)||feeId===vatId||componentCounts.get(feeId)!==1||componentCounts.get(vatId)!==1)throw new Error('invalid gross/fee/VAT source');
    fees=addR(fees,fee);vat=addR(vat,tax);costCount++;
    // Components deliberately are NOT settlementFacts sharing the legacy trade transaction ID.
    const base={orderSourceHash:hash,linkedTradeId:id,tradeSourceHash,date,currency:'SAR' as const,sourceGrossSar:str(f.source_gross_sar),authority:'explicit_separate_statement_cost' as const,tradeCashBasis:'gross_excludes_separate_fee_vat' as const};
    if(fee.n>0n)explicitCosts.push({...base,componentIdentity:feeId,type:'fee',signedAmount:'-'+str(f.source_fee_sar)});
    if(tax.n>0n)explicitCosts.push({...base,componentIdentity:vatId,type:'tax',signedAmount:'-'+str(f.source_vat_sar)});
   }else throw new Error('unsupported source fact');
   valid++;
  }catch{review.push(id||hash||'missing_identity');}
 }
 return {coverage:valid===0?'unavailable':review.length?'partial_source_evidence':'all_returned_source_facts' as const,validSourceCount:valid,reviewRowIds:review,divergentReceiptCount:divergent,acceptedDivergentReceiptCount:acceptedDivergence,
  receiptsSar:divCount?format(receipts):null,legacyReceiptReferenceSar:divCount?format(legacyReference):null,receiptReferenceDifferenceSar:divCount?format(subR(receipts,legacyReference)):null,explicitFeesSar:costCount?format(fees):null,explicitVatSar:costCount?format(vat):null,
  explicitCostsSar:costCount?format(addR(fees,vat)):null,coveredNontradeSourceNetSar:divCount&&costCount?format(subR(subR(receipts,fees),vat)):null,
  settlementFacts,explicitCosts,sourceStatementCashObservations:batches.map(b=>({batchId:str(b.id),statementEnd:str(b.source_end),statementCloseSar:str(obj(b.summary).source_statement_close_sar),availableCashAtReviewSar:str(obj(b.summary).current_available_cash_sar),observedDifferenceSar:str(obj(b.summary).difference_current_available_minus_statement_close_sar),equivalence:'unverified_different_cutoff_or_definition' as const})),notPortfolioRoi:true as const,notCurrentCash:true as const,netRealized:'unavailable_without_complete_execution_and_cost_coverage' as const};
}
