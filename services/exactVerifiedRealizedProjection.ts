/** Exact rational, never a JS Number. Only renderDisplay rounds to minor units. */
export type Rational = Readonly<{ n: bigint; d: bigint }>;
const abs=(n:bigint)=>n<0n?-n:n;
function gcd(a:bigint,b:bigint):bigint {a=abs(a);b=abs(b);while(b!==0n){[a,b]=[b,a%b];}return a||1n;}
export function rational(n:bigint,d=1n):Rational {
 if(d===0n)throw new Error('zero denominator');
 if(d<0n){n=-n;d=-d;}const g=gcd(n,d);return {n:n/g,d:d/g};
}
export function decimalRational(s:string):Rational {
 if(typeof s!=='string'||!/^[-+]?\d{1,100}(\.\d{1,100})?$/.test(s))throw new Error('Exact decimal string required');
 const neg=s[0]==='-';const [w,f='']=s.replace(/^[-+]/,'').split('.');
 return rational(BigInt(w+f)*(neg?-1n:1n),10n**BigInt(f.length));
}
export const addR=(a:Rational,b:Rational)=>rational(a.n*b.d+b.n*a.d,a.d*b.d);
export const subR=(a:Rational,b:Rational)=>rational(a.n*b.d-b.n*a.d,a.d*b.d);
export const mulR=(a:Rational,b:Rational)=>rational(a.n*b.n,a.d*b.d);
export const divR=(a:Rational,b:Rational)=>rational(a.n*b.d,a.d*b.n);
const cmp=(a:Rational,b:Rational)=>a.n*b.d-b.n*a.d;
const ZERO=rational(0n);
export const exactFraction=(a:Rational)=>({numerator:a.n.toString(),denominator:a.d.toString()});
export type ExactFraction=ReturnType<typeof exactFraction>;
export function renderDisplay(a:Rational,places=2):string{
 if(!Number.isInteger(places)||places<0||places>8)throw new Error('Display scale unsupported.');
 const scale=10n**BigInt(places),scaled=abs(a.n)*scale;let whole=scaled/a.d;
 if((scaled%a.d)*2n>=a.d)whole++;
 const w=whole.toString().padStart(places+1,'0');
 return (a.n<0n&&whole!==0n?'-':'')+(places?w.slice(0,-places)+'.'+w.slice(-places):w);
}
export type ExactAuditedExecution={
 id:string; sourceHash:string; date:string; time:string; rank:number; type:'buy'|'sell';
 quantity:string; displayedPriceUsd:string; sourceReportedCashSar:string;
};
export type EquivalentGroupSource={currency:'USD';fifoGross:string;wacAverage:ExactFraction;quantity:string;settlementSar:string;unclassifiedSar:string;ledgerFieldDifferenceCount:number;mapping:'equivalent_group_unassigned';netRealized:'unavailable'};
export type NativeSarSource={currency:'SAR';isin:string;grossFifoSar:string;quantity:string;wacAverageSar:ExactFraction;sourceCashSar:string;unclassifiedSar:string;netRealized:'unavailable'};
export type ExactAuditedSymbol={
 symbol:string; state:'verified_gross_basis'|'incomplete'; reason?:string;
 auditId?:string; fifoRealizedExactUsd?:string; finalQuantity?:string; executionRows?:ExactAuditedExecution[];
 exactBasisSource?:'existing_immutable_trade_audit'|'exact_committed_source_facts'|'verified_equivalent_group_facts'|'verified_split_adjusted_source_facts'; numericAverageCacheAuthoritative?:boolean; expectedWacBasis?:ExactFraction; expectedWacAverage?:ExactFraction; equivalentGroupSource?:EquivalentGroupSource; nativeSarSource?:NativeSarSource;
};
export type ExactAuditedScope={
 portfolioId:string; referenceFxSarPerUsd:string; referenceFxKind:'finova_reference_not_execution_fx';
 symbols:ExactAuditedSymbol[];
};
type Lot={id:string;quantity:Rational;unitBasis:Rational};
const validDate=(s:string)=>/^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(Date.parse(s+'T00:00:00Z'))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s;
function replay(events:ExactAuditedExecution[], reference:Rational) {
 if(!events.length||events.length>5000)throw new Error('Complete source executions required.');
 const ids=new Set<string>(),hashes=new Set<string>();const lots:Lot[]=[];
 let totalQty=ZERO,wacBasis=ZERO,fifo=ZERO,sourceCash=ZERO,referenceCash=ZERO;
 let lastDate='',lastTime='',lastRank=-1;
 const saleRows:Array<{executionId:string;date:string;grossFifoUsd:ExactFraction}>=[];
 const differences:Array<{id:string;sourceSar:ExactFraction;referenceSar:ExactFraction;unclassifiedDifferenceSar:ExactFraction}>=[];
 for(const e of events){
  if(!e.id||ids.has(e.id)||!/^([a-f0-9]{64})$/.test(e.sourceHash)||hashes.has(e.sourceHash)||!validDate(e.date)||!/^\d{2}:\d{2}:\d{2}(\.\d+)?$/.test(e.time)||!Number.isSafeInteger(e.rank)||e.rank<0||!['buy','sell'].includes(e.type))throw new Error('Invalid or duplicate source execution.');
  if(e.date<lastDate||(e.date===lastDate&&(e.rank<=lastRank||e.time<lastTime)))throw new Error('Source order ambiguous.');
  ids.add(e.id);hashes.add(e.sourceHash);lastDate=e.date;lastTime=e.time;lastRank=e.rank;
  const quantity=decimalRational(e.quantity),price=decimalRational(e.displayedPriceUsd),cashSar=decimalRational(e.sourceReportedCashSar);
  if(quantity.n<=0n||price.n<=0n||cashSar.n<=0n)throw new Error('Positive exact source amounts required.');
  const gross=mulR(quantity,price),fxGross=mulR(gross,reference);
  const signedSource=e.type==='buy'?rational(-cashSar.n,cashSar.d):cashSar;
  const signedReference=e.type==='buy'?rational(-fxGross.n,fxGross.d):fxGross;
  sourceCash=addR(sourceCash,signedSource);referenceCash=addR(referenceCash,signedReference);
  const difference=subR(signedSource,signedReference);
  if(difference.n!==0n)differences.push({id:e.id,sourceSar:exactFraction(signedSource),referenceSar:exactFraction(signedReference),unclassifiedDifferenceSar:exactFraction(difference)});
  if(e.type==='buy'){lots.push({id:e.id,quantity,unitBasis:price});totalQty=addR(totalQty,quantity);wacBasis=addR(wacBasis,gross);continue;}
  if(cmp(quantity,totalQty)>0n)throw new Error('Sale exceeds complete verified holdings.');
  // Rational average-cost allocation; no finite division or intermediate rounding.
  wacBasis=subR(wacBasis,mulR(quantity,divR(wacBasis,totalQty)));
  totalQty=subR(totalQty,quantity);
  let left=quantity,sale=ZERO;
  for(const l of lots){
   if(left.n===0n)break;
   if(l.quantity.n===0n)continue;
   const take=cmp(left,l.quantity)<0n?left:l.quantity;
   const gain=mulR(take,subR(price,l.unitBasis));
   fifo=addR(fifo,gain);sale=addR(sale,gain);
   l.quantity=subR(l.quantity,take);left=subR(left,take);
  }
  if(left.n!==0n)throw new Error('Incomplete FIFO lots.');
  saleRows.push({executionId:e.id,date:e.date,grossFifoUsd:exactFraction(sale)});
 }
 const remaining=lots.reduce((sum,l)=>addR(sum,l.quantity),ZERO);
 if(cmp(remaining,totalQty)!==0n)throw new Error('Open quantity mismatch.');
 return {fifo,totalQty,wacBasis,wacAverage:totalQty.n===0n?ZERO:divR(wacBasis,totalQty),sourceCash,referenceCash,differences,saleRows,
  openFifoLots:lots.filter(l=>l.quantity.n>0n).map(l=>({executionId:l.id,quantity:exactFraction(l.quantity),unitBasisUsd:exactFraction(l.unitBasis),costBasisUsd:exactFraction(mulR(l.quantity,l.unitBasis))}))};
}
/**
 * The immutable audit proves gross FIFO under source displayed prices, not
 * complete net/after-fee returns. Reference-FX mismatch is kept separately
 * as observed difference; never treated as fee, funding or cash correction.
 * Never sum a rounded holding cache or feed this subtotal to portfolio ROI.
 */
export function buildExactVerifiedRealizedProjection(scope:ExactAuditedScope){
 if(!scope.portfolioId||scope.referenceFxKind!=='finova_reference_not_execution_fx')throw new Error('Explicit reference rate convention required.');
 const reference=decimalRational(scope.referenceFxSarPerUsd);
 if(reference.n<=0n)throw new Error('Positive reference rate required.');
 const duplicates=new Set(scope.symbols.filter((s,i)=>scope.symbols.findIndex(x=>x.symbol===s.symbol)!==i).map(s=>s.symbol));
 let gross=ZERO,sourceCash=ZERO,referenceCash=ZERO,verifiedCount=0;
 const counts=(values:string[])=>{const m=new Map<string,number>();for(const v of values)m.set(v,(m.get(v)??0)+1);return m;};
 const auditIds=counts(scope.symbols.flatMap(s=>s.auditId?[s.auditId]:[]));
 const eventIds=counts(scope.symbols.flatMap(s=>(s.executionRows??[]).map(e=>e.id)));
 const sourceHashes=counts(scope.symbols.flatMap(s=>(s.executionRows??[]).map(e=>e.sourceHash)));
 const rows=scope.symbols.map(s=>{
  const source=s.equivalentGroupSource;
  let equivalentGroupSource:EquivalentGroupSource|undefined;
  if(source&&source.currency==='USD'&&source.mapping==='equivalent_group_unassigned'&&source.netRealized==='unavailable'&&Number.isSafeInteger(source.ledgerFieldDifferenceCount)&&source.ledgerFieldDifferenceCount>=0){
   try {
    decimalRational(source.fifoGross);decimalRational(source.quantity);decimalRational(source.settlementSar);decimalRational(source.unclassifiedSar);
    if(!/^-?\d{1,100}$/.test(source.wacAverage.numerator)||!/^\d{1,100}$/.test(source.wacAverage.denominator))throw Error('Invalid source fraction');
    rational(BigInt(source.wacAverage.numerator),BigInt(source.wacAverage.denominator));equivalentGroupSource=source;
   }catch{/* fail closed, source values unavailable */}
  }
  let nativeSarSource:NativeSarSource|undefined;
  const native=s.nativeSarSource;
  if(native&&native.currency==='SAR'&&native.netRealized==='unavailable'&&/^SA[A-Z0-9]{10}$/.test(native.isin)){
   try{
    decimalRational(native.grossFifoSar);decimalRational(native.quantity);decimalRational(native.sourceCashSar);decimalRational(native.unclassifiedSar);
    if(!/^-?\d{1,100}$/.test(native.wacAverageSar.numerator)||!/^\d{1,100}$/.test(native.wacAverageSar.denominator))throw Error('Invalid source fraction');
    rational(BigInt(native.wacAverageSar.numerator),BigInt(native.wacAverageSar.denominator));nativeSarSource=native;
   }catch{/* fail closed */}
  }
  const unavailable=(reason:string)=>({symbol:s.symbol,status:'incomplete' as const,reason,equivalentGroupSource,nativeSarSource});
  if(!s.symbol||duplicates.has(s.symbol)||s.state!=='verified_gross_basis'||!s.auditId||!s.fifoRealizedExactUsd||!s.finalQuantity||!s.executionRows?.length)return unavailable(s.reason??'Incomplete verified history.');
  if((auditIds.get(s.auditId)??0)!==1||s.executionRows.some(e=>(eventIds.get(e.id)??0)!==1||(sourceHashes.get(e.sourceHash)??0)!==1))return unavailable('Duplicate audit or execution across scope.');
  try{
   const r=replay(s.executionRows,reference);
   if(cmp(r.fifo,decimalRational(s.fifoRealizedExactUsd))!==0n||cmp(r.totalQty,decimalRational(s.finalQuantity))!==0n)return unavailable('Source replay differs from immutable audit.');
   if(s.exactBasisSource==='exact_committed_source_facts'||s.exactBasisSource==='verified_equivalent_group_facts'||s.exactBasisSource==='verified_split_adjusted_source_facts'){
    const equalFraction=(actual:Rational,expected?:ExactFraction)=>!!expected&&typeof expected.numerator==='string'&&typeof expected.denominator==='string'&&/^-?\d+$/.test(expected.numerator)&&/^\d+$/.test(expected.denominator)&&cmp(actual,rational(BigInt(expected.numerator),BigInt(expected.denominator)))===0n;
    if(!equalFraction(r.wacBasis,s.expectedWacBasis)||!equalFraction(r.wacAverage,s.expectedWacAverage))return unavailable('Exact source WAC rational differs from independent replay.');
   }
   gross=addR(gross,r.fifo);sourceCash=addR(sourceCash,r.sourceCash);referenceCash=addR(referenceCash,r.referenceCash);verifiedCount++;
   return {symbol:s.symbol,status:'verified_gross_basis' as const,equivalentGroupSource,nativeSarSource:undefined,auditId:s.auditId,exactBasisSource:s.exactBasisSource??'existing_immutable_trade_audit',numericAverageCacheAuthoritative:s.numericAverageCacheAuthoritative,grossFifoUsd:exactFraction(r.fifo),grossFifoDisplayUsd:renderDisplay(r.fifo),
    openQuantity:exactFraction(r.totalQty),openWacBasisUsd:exactFraction(r.wacBasis),openWacAverageUsd:exactFraction(r.wacAverage),
    sourceReportedCashSar:exactFraction(r.sourceCash),referenceGrossCashSar:exactFraction(r.referenceCash),unclassifiedDifferenceSar:exactFraction(subR(r.sourceCash,r.referenceCash)),
    sourceDifferences:r.differences,saleRows:r.saleRows,openFifoLots:r.openFifoLots,netRealized:'unavailable' as const};
  }catch(e){return unavailable(e instanceof Error?e.message:'Unverified source.');}
 });
 return {portfolioId:scope.portfolioId,rows,verifiedCount,totalSymbols:scope.symbols.length,
  completeGrossScope:scope.symbols.length>0&&verifiedCount===scope.symbols.length,
  verifiedGrossSubtotalUsd:verifiedCount?exactFraction(gross):null,verifiedGrossSubtotalDisplayUsd:verifiedCount?renderDisplay(gross):null,
  verifiedSourceReportedCashSar:verifiedCount?exactFraction(sourceCash):null,verifiedReferenceGrossCashSar:verifiedCount?exactFraction(referenceCash):null,
  verifiedUnclassifiedDifferenceSar:verifiedCount?exactFraction(subR(sourceCash,referenceCash)):null,
  netRealized:'unavailable' as const,notPortfolioRoi:true as const};
}
