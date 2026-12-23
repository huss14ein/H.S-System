import {addR,decimalRational,exactFraction,mulR,subR,type Rational} from './exactVerifiedRealizedProjection';
const zero=decimalRational('0');
const equal=(a:Rational,b:Rational)=>a.n*b.d===b.n*a.d;
const decimal=(s:string)=>decimalRational(s);
const hash=(s:string)=>/^[a-f0-9]{64}$/.test(s);
export type ReviewedSourceTradeCash={sourceHash:string;legacyId:string;expectedVersion:string;side:'buy'|'sell';quantity:string;price:string;gross:string;fees:string[];signedSettlement:string;legacySignedSettlement:string;currency:'SAR'|'USD'};
export type ReviewedUnclassifiedReceipt={sourceHash:string;date:string;amount:string;currency:'SAR'|'USD';classification:'unclassified_source_cash_credit'};
export type ReviewedBonusObservation={sourceHash:string;symbol:string;sourceDate:string;sourceBeforeQuantity:string;sourceBonusQuantity:string;sourceAfterQuantity:string;laterBookNetQuantity:string;currentBookQuantity:string;currentBrokerQuantity:string;basisStatus:'unresolved'|'exact_source_verified'};
export type ReviewedOpenOrder={id:string;status:'open';quantity:string;limitPrice:string};
export function projectVerifiedBrokerReconciliationBridge(input:{currency:'SAR'|'USD';currentBookCash:string;currentBrokerCash:string;sourceCutoffNetCash:string;laterBookCashMovements:string[];buyingPower:string;tradeCorrections:ReviewedSourceTradeCash[];unclassifiedReceipts:ReviewedUnclassifiedReceipt[];bonus:ReviewedBonusObservation[];openOrders:ReviewedOpenOrder[];alreadyAppliedSourceHashes:string[];openingSeedStatus:'preserve_unresolved_no_automatic_replacement'}){
 const sourceHashes=[...input.tradeCorrections.map(x=>x.sourceHash),...input.unclassifiedReceipts.map(x=>x.sourceHash),...input.bonus.map(x=>x.sourceHash)];
 if(sourceHashes.some(x=>!hash(x))||new Set(sourceHashes).size!==sourceHashes.length||sourceHashes.some(x=>input.alreadyAppliedSourceHashes.includes(x)))throw Error('Duplicate, stale or unverified source identity');
 if(new Set(input.tradeCorrections.map(x=>x.legacyId)).size!==input.tradeCorrections.length)throw Error('Duplicate legacy row');
 let tradeDelta=zero,receiptDelta=zero;
 const tradeResults=input.tradeCorrections.map(x=>{
  if(!x.legacyId||!x.expectedVersion||x.currency!==input.currency||!['buy','sell'].includes(x.side))throw Error('Exact scoped current row and currency required');
  const quantity=decimal(x.quantity),price=decimal(x.price),gross=decimal(x.gross),fees=x.fees.map(decimal).reduce(addR,zero),feeValues=x.fees.map(decimal);
  if(quantity.n<=0n||price.n<0n||feeValues.some(f=>f.n<0n)||!equal(mulR(quantity,price),gross))throw Error('Gross or fee source mismatch');
  const signed=x.side==='buy'?subR(zero,addR(gross,fees)):subR(gross,fees);
  if(!equal(signed,decimal(x.signedSettlement)))throw Error('Signed native settlement does not equal explicit gross and fees');
  const legacy=decimal(x.legacySignedSettlement);if((x.side==='buy'&&legacy.n>0n)||(x.side==='sell'&&legacy.n<0n))throw Error('Legacy direction mismatch');
  const delta=subR(signed,legacy);tradeDelta=addR(tradeDelta,delta);
  return {sourceHash:x.sourceHash,legacyId:x.legacyId,expectedVersion:x.expectedVersion,nativeSettlement:exactFraction(signed),cashDelta:exactFraction(delta)};
 });
 for(const x of input.unclassifiedReceipts){if(x.currency!==input.currency||x.classification!=='unclassified_source_cash_credit'||!/^\d{4}-\d{2}-\d{2}$/.test(x.date)||decimal(x.amount).n<=0n)throw Error('Unclassified source cash receipt invalid');receiptDelta=addR(receiptDelta,decimal(x.amount));}
 const observed=decimal(input.currentBrokerCash),book=decimal(input.currentBookCash);
 const cutoffReplay=addR(decimal(input.sourceCutoffNetCash),input.laterBookCashMovements.map(decimal).reduce(addR,zero));
 const proposed=addR(book,addR(tradeDelta,receiptDelta));
 const reservationGap=subR(observed,decimal(input.buyingPower));
 if(new Set(input.openOrders.map(x=>x.id)).size!==input.openOrders.length||input.openOrders.some(x=>!x.id||x.status!=='open'||decimal(x.quantity).n<=0n||decimal(x.limitPrice).n<=0n))throw Error('Open order evidence invalid');
 const orderNominal=input.openOrders.reduce((s,x)=>addR(s,mulR(decimal(x.quantity),decimal(x.limitPrice))),zero);
 const bonus=input.bonus.map(x=>{
  const before=decimal(x.sourceBeforeQuantity),added=decimal(x.sourceBonusQuantity),after=decimal(x.sourceAfterQuantity),later=decimal(x.laterBookNetQuantity),current=decimal(x.currentBookQuantity),broker=decimal(x.currentBrokerQuantity);
  if(before.n<0n||added.n<=0n||!equal(addR(before,added),after)||!equal(addR(after,later),broker)||!equal(addR(current,added),broker))throw Error('Bonus source and current quantity do not tie');
  return {symbol:x.symbol,sourceHash:x.sourceHash,sourceDate:x.sourceDate,quantityBefore:exactFraction(current),quantityObserved:exactFraction(broker),quantityDelta:exactFraction(added),cashDelta:exactFraction(zero),externalCapitalDelta:exactFraction(zero),basisStatus:x.basisStatus,liveHoldingWrite:'blocked_requires_atomic_exact_basis_and_lot_writer'};
 });
 const matched=equal(cutoffReplay,observed)&&equal(proposed,observed);
 return {status:matched?'both_exact_cash_bridges_match_observation':'unresolved_cash_difference',sourceCutoffReplay:exactFraction(cutoffReplay),sourceCutoffReplayMatchesObserved:equal(cutoffReplay,observed),rawLedgerChangeBridgeMatchesObserved:equal(proposed,observed),observedCash:exactFraction(observed),currentBookCash:exactFraction(book),tradeCorrectionDelta:exactFraction(tradeDelta),unclassifiedReceiptDelta:exactFraction(receiptDelta),proposedCash:exactFraction(proposed),unexplainedDifference:exactFraction(subR(observed,proposed)),tradeResults,bonus,orderNominal:exactFraction(orderNominal),reservationDifference:exactFraction(subR(reservationGap,orderNominal)),openOrdersExecuted:0,capitalContributionFromCorrections:exactFraction(zero),cashWrite:'blocked_until_atomic_source_and_classification_contract',openingSeedStatus:input.openingSeedStatus,roi:'unavailable',historicalCoverage:'later_book_movements_not_independent_statement'};
}
