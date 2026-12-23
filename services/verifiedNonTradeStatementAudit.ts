/** Read-only evidence matcher. No posting, adjustment, ROI, or balance mutation. */
export type DividendStatementRow={sourceHash:string;symbol:string;postedDate:string;amountSar:string};
export type DividendBookRow={id:string;symbol:string;date:string;amount:string;currency:'SAR'|'USD';sarPerUsd?:string};
export type DividendMatch={sourceHash:string;bookId:string|null;kind:'exact'|'date_only'|'amount_review'|'missing_or_ambiguous';sourceDate:string;bookDate:string|null;deltaSar:string|null};
const date=(s:string)=>{const t=Date.parse(s+'T00:00:00Z');return Number.isFinite(t)&&new Date(t).toISOString().slice(0,10)===s?t:NaN;};
const canonical=(s:string)=>s.trim().toUpperCase();
/** Exact decimal arithmetic at millionth-SAR scale. Reject rather than round fractional evidence. */
function units(s:string):bigint|null {
 if(!/^\d+(?:\.\d{1,6})?$/.test(s))return null;
 const [w,f='']=s.split('.');
 return BigInt(w)*1000000n+BigInt(f.padEnd(6,'0'));
}
function asDecimal(n:bigint):string{
 const sign=n<0n?'-':'';const a=n<0n?-n:n;
 return sign+(a/1000000n).toString()+'.'+(a%1000000n).toString().padStart(6,'0');
}
function bookSar(row:DividendBookRow):bigint|null {
 const amount=units(row.amount);if(amount===null)return null;
 if(row.currency==='SAR')return amount;
 const rate=row.sarPerUsd===undefined?null:units(row.sarPerUsd);
 if(rate===null||rate<=0n)return null;
 const product=amount*rate;return product%1000000n===0n?product/1000000n:null;
}
export function auditStatementDividends(source:DividendStatementRow[],book:DividendBookRow[]):{matches:DividendMatch[];unmatchedBookIds:string[];amountReviewDeltaSar:string;eligibleForDirectWrite:false}{
 const used=new Set<string>();const matches:DividendMatch[]=[];
 const uniqueHashes=new Set(source.map(r=>r.sourceHash)).size===source.length;
 const uniqueIds=new Set(book.map(r=>r.id)).size===book.length;
 let delta=0n;
 // Require unique identities and exact source evidence. Do not resolve duplicates by order.
 const pending=[...source];
 const emit=(s:DividendStatementRow,b:DividendBookRow|undefined,kind:DividendMatch['kind'])=>{
  const x=units(s.amountSar);const y=b?bookSar(b):null;
  const d=x!==null&&y!==null?x-y:null;
  if(b)used.add(b.id);
  if(kind==='amount_review'&&d!==null)delta+=d;
  matches.push({sourceHash:s.sourceHash,bookId:b?.id??null,kind,sourceDate:s.postedDate,bookDate:b?.date??null,deltaSar:d===null?null:asDecimal(d)});
 };
 const valid=(s:DividendStatementRow)=>uniqueHashes&&uniqueIds&&/^[a-f0-9]{64}$/.test(s.sourceHash)&&canonical(s.symbol)!==''&&Number.isFinite(date(s.postedDate))&&units(s.amountSar)!==null&&units(s.amountSar)!>0n;
 const candidates=(s:DividendStatementRow,mode:'exact'|'date_only'|'amount_review')=>book.filter(b=>{
  if(used.has(b.id)||canonical(b.symbol)!==canonical(s.symbol)||!Number.isFinite(date(b.date)))return false;
  const from=units(s.amountSar);const to=bookSar(b);if(from===null||to===null||to<=0n)return false;
  const dayGap=Math.abs(date(s.postedDate)-date(b.date))/86400000;
  const diff=from>to?from-to:to-from;
  return mode==='exact'?dayGap===0&&diff===0n:mode==='date_only'?dayGap<=31&&diff===0n:dayGap<=1&&diff>0n&&diff<=250000n;
 });
 for(const mode of ['exact','date_only','amount_review'] as const){
  // Only mutually unique matches in this pass; equal amounts repeated nearby cannot claim each other.
  const proposals=pending.filter(valid).map(s=>({s,rows:candidates(s,mode)}));
  for(const {s,rows} of proposals){
   if(rows.length!==1||proposals.filter(p=>p.rows.some(b=>b.id===rows[0].id)).length!==1)continue;
   emit(s,rows[0],mode);pending.splice(pending.indexOf(s),1);
  }
 }
 for(const s of pending)emit(s,undefined,'missing_or_ambiguous');
 return {matches,unmatchedBookIds:book.filter(b=>!used.has(b.id)).map(b=>b.id),amountReviewDeltaSar:asDecimal(delta),eligibleForDirectWrite:false};
}
export type FeeEvidence={orderRef:string;postedDate:string;symbol:string;feeSar:string;vatSar:string};
export type GrossTradeEvidence={orderRef:string;postedDate:string;symbol:string;side:'buy'|'sell';grossSar:string;bookGrossSar:string};
export function auditStatementTradeFees(fees:FeeEvidence[],trades:GrossTradeEvidence[]){
 const seen=new Set<string>();let total=0n;
 const rows=fees.map(f=>{
  const collision=seen.has(f.orderRef)||fees.filter(x=>x.orderRef===f.orderRef).length!==1;
  seen.add(f.orderRef);
  const found=trades.filter(t=>t.orderRef===f.orderRef&&t.postedDate===f.postedDate&&canonical(t.symbol)===canonical(f.symbol));
  const fee=units(f.feeSar),vat=units(f.vatSar);
  if(collision||found.length!==1||fee===null||vat===null||!Number.isFinite(date(f.postedDate)))return {orderRef:f.orderRef,status:'review' as const,feeTotalSar:null,brokerNetSar:null};
  const t=found[0];const gross=units(t.grossSar);const book=units(t.bookGrossSar);
  if(gross===null||book===null||gross!==book||gross<=0n||(t.side==='sell'&&gross<fee+vat))return {orderRef:f.orderRef,status:'review' as const,feeTotalSar:null,brokerNetSar:null};
  const amount=fee+vat;total+=amount;
  return {orderRef:f.orderRef,status:'verified_fee_on_gross_trade' as const,feeTotalSar:asDecimal(amount),brokerNetSar:asDecimal(t.side==='buy'?gross+amount:gross-amount)};
 });
 return {rows,totalVerifiedFeesSar:asDecimal(total),eligibleForDirectWrite:false as const};
}
