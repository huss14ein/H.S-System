import {addR,subR,mulR,rational,type Rational} from './exactVerifiedRealizedProjection';
type Q={n:string;d:string};
type Execution={sequence:number;source_hash:string;type:'buy'|'sell';quantity:Q;price:Q};
type SymbolRow={symbol:string;currency:'USD'|'SAR';gross:Q;basis:Q;quantity:Q;executions:Execution[]};
type Input={status:string;portfolio_id:string;source_review_id:string;statement_manifest_hash:string;prior_canonical_reference_crosswalk_sha256:string;source_through:string;rows:SymbolRow[];gross_usd:Q;gross_native_sar:Q;open_fifo_basis_usd:Q;open_fifo_basis_native_sar:Q;trade_count:number;reversal_count:number;reversal_source_hashes:string[];distinct_source_claims:number;historical_symbol_count:number;usd_symbols:number;native_sar_symbols:number;current_position_count:number;prior_canonical_reference_count:number;net_realized:string;roi:string;ledger_mutated:boolean;canonical_legacy_reader_restored:boolean;prior_reference_is_not_legacy_activation:boolean};
const zero=rational(0n);
const parse=(x:Q)=>{if(!x||typeof x.n!=='string'||typeof x.d!=='string'||!/^[-]?\d{1,200}$/.test(x.n)||!/^\d{1,200}$/.test(x.d))throw Error('Invalid exact rational');const r=rational(BigInt(x.n),BigInt(x.d));if(r.n.toString()!==x.n||r.d.toString()!==x.d)throw Error('Noncanonical rational');return r;};
const eq=(a:Rational,b:Rational)=>a.n===b.n&&a.d===b.d;
const lt=(a:Rational,b:Rational)=>a.n*b.d<b.n*a.d;
const sha=(s:unknown)=>typeof s==='string'&&/^[a-f0-9]{64}$/.test(s);
export function exactGrossFormat(v:Q):string{
 const r=parse(v);let d=r.d,two=0,five=0;while(d%2n===0n){d/=2n;two++;}while(d%5n===0n){d/=5n;five++;}
 if(d!==1n)return r.n+'/'+r.d;
 const places=Math.max(two,five),scaled=(r.n<0n?-r.n:r.n)*(10n**BigInt(places))/r.d;const s=scaled.toString().padStart(places+1,'0');
 return (r.n<0n?'-':'')+(places?s.slice(0,-places)+'.'+s.slice(-places):s);
}
export function verifyRecoveredSourceGross(v:unknown,portfolio:string):Input|null{
 try{
 const i=v as Input;
 if(i.status!=='verified_recovered_source_gross_only'||i.portfolio_id!==portfolio||!i.source_review_id||!sha(i.statement_manifest_hash)||!sha(i.prior_canonical_reference_crosswalk_sha256)||!/^\d{4}-\d{2}-\d{2}/.test(i.source_through)||i.net_realized!=='unavailable'||i.roi!=='unavailable'||i.ledger_mutated!==false||i.canonical_legacy_reader_restored!==false||i.prior_reference_is_not_legacy_activation!==true||!Array.isArray(i.rows)||!Array.isArray(i.reversal_source_hashes))return null;
 const seen=new Set<string>(),seqs=new Set<number>(),symbols=new Set<string>();let trade=0,usd=0,sar=0,open=0,gUsd=zero,gSar=zero,bUsd=zero,bSar=zero;
 for(const h of i.reversal_source_hashes){if(!sha(h)||seen.has(h))return null;seen.add(h);}
 for(const row of i.rows){if(!/^[A-Z0-9.\-]{1,20}$/.test(row.symbol)||symbols.has(row.symbol)||!['USD','SAR'].includes(row.currency)||!row.executions?.length)return null;symbols.add(row.symbol);
  const lots:{q:Rational;p:Rational}[]=[];let qty=zero,gross=zero,prev=0;
  for(const e of row.executions){if(!Number.isSafeInteger(e.sequence)||e.sequence<=prev||seqs.has(e.sequence)||!sha(e.source_hash)||seen.has(e.source_hash)||!['buy','sell'].includes(e.type))return null;prev=e.sequence;seqs.add(e.sequence);seen.add(e.source_hash);trade++;
   const q=parse(e.quantity),p=parse(e.price);if(q.n<=0n||p.n<=0n)return null;
   if(e.type==='buy'){lots.push({q,p});qty=addR(qty,q);}else{if(lt(qty,q))return null;qty=subR(qty,q);let left=q;for(const l of lots){if(left.n===0n)break;const take=lt(left,l.q)?left:l.q;gross=addR(gross,mulR(take,subR(p,l.p)));l.q=subR(l.q,take);left=subR(left,take);}if(left.n!==0n)return null;}
  }
  let basis=zero;for(const l of lots)basis=addR(basis,mulR(l.q,l.p));
  if(!eq(qty,parse(row.quantity))||!eq(gross,parse(row.gross))||!eq(basis,parse(row.basis)))return null;if(qty.n>0n)open++;
  if(row.currency==='USD'){usd++;gUsd=addR(gUsd,gross);bUsd=addR(bUsd,basis);}else{sar++;gSar=addR(gSar,gross);bSar=addR(bSar,basis);}
 }
 if(trade!==i.trade_count||i.reversal_count!==i.reversal_source_hashes.length||seen.size!==i.distinct_source_claims||seen.size!==i.prior_canonical_reference_count||symbols.size!==i.historical_symbol_count||usd!==i.usd_symbols||sar!==i.native_sar_symbols||open!==i.current_position_count||!eq(gUsd,parse(i.gross_usd))||!eq(gSar,parse(i.gross_native_sar))||!eq(bUsd,parse(i.open_fifo_basis_usd))||!eq(bSar,parse(i.open_fifo_basis_native_sar)))return null;
 return i;
 }catch{return null;}
}
