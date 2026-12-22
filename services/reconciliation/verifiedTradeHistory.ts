import Decimal from 'decimal.js';

export type BookTrade = {
  id: string; date: string; symbol: string; type: 'buy' | 'sell';
  quantity: string; price: string; total: string; currency: 'USD' | 'SAR';
};
export type VerifiedTrade = {
  sourceHash: string; date: string; time: string;
  symbol: string; type: 'buy' | 'sell'; quantity: string; price: string;
  currency: 'USD' | 'SAR'; total: string;
};
export type MatchedTrade = { id: string; events: readonly VerifiedTrade[] };

const exactDay = (d: string) => /^\d{4}-\d{2}-\d{2}$/.test(d) &&
  Number.isFinite(Date.parse(d)) && new Date(d).toISOString().slice(0, 10) === d;
function positive(s: string) {
  if (!/^\d+(\.\d+)?$/.test(s)) throw Error('Invalid decimal.');
  const n = new Decimal(s);
  if (!n.isFinite() || !n.gt(0)) throw Error('Expected positive decimal.');
  return n;
}
function sum(values: readonly Decimal[]) {
  return values.reduce((a,b)=>a.plus(b),new Decimal(0));
}
function sameBook(a: BookTrade,b: BookTrade) {
  return a.date===b.date && a.symbol===b.symbol && a.type===b.type &&
    a.currency===b.currency && positive(a.quantity).eq(positive(b.quantity)) &&
    positive(a.price).eq(positive(b.price)) && positive(a.total).eq(positive(b.total));
}

/** Private preflight model only. Requires a complete, independently matched history
 *  for one symbol and one book currency. Never changes cash or the database. */
export function validateVerifiedTradeHistory(args: {
  symbol: string; currency: 'USD' | 'SAR'; book: readonly BookTrade[];
  matched: readonly MatchedTrade[]; duplicateIds: readonly string[];
  expectedQuantity: string; expectedAverage: string; anchorBalance: string;
  hasCorporateAction: boolean; completeStatementHistory: boolean;
}) {
  if (!args.completeStatementHistory || args.hasCorporateAction) throw Error('Unsupported or incomplete history.');
  if (!args.symbol.trim() || !['USD','SAR'].includes(args.currency) || !args.book.length) throw Error('Invalid scope.');
  const book=new Map(args.book.map(t=>[t.id,t]));
  if(book.size!==args.book.length)throw Error('Duplicate book IDs.');
  for(const r of args.book){
    if(!r.id || r.symbol!==args.symbol || r.currency!==args.currency || !exactDay(r.date))throw Error('Wrong book scope.');
    positive(r.quantity);positive(r.price);positive(r.total);
  }
  const ids=new Set<string>(), hashes=new Set<string>();
  const events: VerifiedTrade[]=[];
  const replacements:BookTrade[]=[];
  for(const m of args.matched){
    const old=book.get(m.id);
    if(!old||ids.has(m.id)||!m.events.length)throw Error('Missing or repeated book mapping.');
    ids.add(m.id);
    const head=m.events[0]!;
    for(const e of m.events){
      if(!/^[a-f0-9]{64}$/.test(e.sourceHash)||hashes.has(e.sourceHash))throw Error('Missing or repeated statement identity.');
      if(!exactDay(e.date)||!/^([01]\d|2[0-3]):[0-5]\d:[0-5]\d$/.test(e.time))throw Error('Invalid statement chronology.');
      if(e.symbol!==args.symbol||e.currency!==args.currency||e.type!==old.type||e.date!==head.date||!positive(e.price).eq(positive(head.price)))throw Error('Inconsistent match.');
      positive(e.quantity);positive(e.total);
      // Do not guess fees or convert statement cash to execution currency.
      if(!positive(e.quantity).times(positive(e.price)).eq(positive(e.total)))throw Error('Separate verified fee workflow required.');
      if(Math.abs(Date.parse(e.date)-Date.parse(old.date))>7*86400000 ||
        positive(e.price).minus(positive(old.price)).abs().gt('0.005'))throw Error('Unsafe amount or date change.');
      hashes.add(e.sourceHash);events.push(e);
    }
    const q=sum(m.events.map(e=>positive(e.quantity)));
    if(!q.eq(positive(old.quantity)))throw Error('Quantity mismatch.');
    replacements.push({...old,date:head.date,quantity:q.toString(),price:head.price,total:sum(m.events.map(e=>positive(e.total))).toString()});
  }
  const duplicateSet=new Set(args.duplicateIds);
  if(duplicateSet.size!==args.duplicateIds.length)throw Error('Repeated duplicate ID.');
  for(const id of duplicateSet){
    const old=book.get(id);
    if(!old||ids.has(id)||!replacements.some(r=>sameBook(old,book.get(r.id)!)))throw Error('Unverified duplicate.');
    ids.add(id);
  }
  if(ids.size!==book.size)throw Error('Unmapped book row.');
  events.sort((a,b)=>(a.date+'T'+a.time).localeCompare(b.date+'T'+b.time));
  for(let i=1;i<events.length;i++){
    const a=events[i-1]!,b=events[i]!;
    if(a.date===b.date&&a.time===b.time&&a.type!==b.type)throw Error('Ambiguous intraday chronology.');
  }
  let quantity=new Decimal(0), basis=new Decimal(0), fifoRealized=new Decimal(0), weightedRealized=new Decimal(0);
  const lots:{quantity:Decimal;price:Decimal;sourceHash:string}[]=[];
  for(const event of events){
    const q=positive(event.quantity),p=positive(event.price);
    if(event.type==='buy'){
      quantity=quantity.plus(q);basis=basis.plus(q.times(p));lots.push({quantity:q,price:p,sourceHash:event.sourceHash});
    }else{
      if(q.gt(quantity))throw Error('Statement sale exceeds owned quantity.');
      const avg=basis.div(quantity);
      weightedRealized=weightedRealized.plus(q.times(p.minus(avg)));basis=basis.minus(q.times(avg));quantity=quantity.minus(q);
      if(quantity.eq(0))basis=new Decimal(0);
      let left=q;
      while(left.gt(0)){
        const lot=lots[0]!;
        const n=Decimal.min(left,lot.quantity);
        fifoRealized=fifoRealized.plus(n.times(p.minus(lot.price)));lot.quantity=lot.quantity.minus(n);left=left.minus(n);
        if(lot.quantity.eq(0))lots.shift();
      }
    }
  }
  const average=quantity.eq(0)?new Decimal(0):basis.div(quantity);
  if(!quantity.eq(new Decimal(args.expectedQuantity))||average.minus(new Decimal(args.expectedAverage)).abs().gt('0.005')||
    !sum(lots.map(l=>l.quantity)).eq(quantity))throw Error('Replayed position does not match independent anchor.');
  const cashDelta = sum(replacements.map(r=>positive(r.total).times(r.type==='buy'?-1:1)))
    .minus(sum(args.book.map(r=>positive(r.total).times(r.type==='buy'?-1:1))));
  if(!/^-?\d+(\.\d+)?$/.test(args.anchorBalance)||!new Decimal(args.anchorBalance).isFinite())throw Error('Invalid cash anchor.');
  return {quantity:quantity.toString(),weightedAverage:average.toString(),weightedRealized:weightedRealized.toString(),fifoRealized:fifoRealized.toString(),
    cashDeltaInBookCurrency:cashDelta.toString(),unchangedCashAnchor:args.anchorBalance,
    replacements,archivedDuplicateIds:[...duplicateSet],orderedStatementHashes:events.map(e=>e.sourceHash),
    lots:lots.map(l=>({quantity:l.quantity.toString(),price:l.price.toString(),sourceHash:l.sourceHash}))};
}
