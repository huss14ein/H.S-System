/** Owner-only independently reviewed source opening basis, hydrated from the read RPC.
 * This metadata is transient: never create a cash transaction or use backup metadata
 * as an authoritative opening. */
export interface NativeBankCanonicalRow {id:string;amount_minor:string;date:string;category:string;}
export interface CompleteBankEconomicSource {
  account_id:string;
  status:'complete_source_account_economic_ledger';
  opening:string;closing:string;current_balance:string;previous_balance:string;correction:string;
  issuer_start:string;issuer_end:string;owner_cutoff:string;
  source_count:number;current_identity_count:number;peer_identity_count:number;legacy_audit_count:number;
  peer_current_balances_changed:false;no_cash_plug:true;
  canonical_row_count?:number;approved_ledger_net_minor?:string;historical_basis_minor?:string;economic_rows?:NativeBankCanonicalRow[];historical_basis_rows?:NativeBankCanonicalRow[];classification_open?:true;
}
const verifiedObjects=new WeakSet<object>();
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const date=/^\d{4}-\d{2}-\d{2}$/;
export function exactBankCents(v:unknown):bigint|undefined {const s=String(v??'');if(!/^-?(0|[1-9][0-9]*)(\.[0-9]{1,2})?$/.test(s))return;const neg=s.startsWith('-'),[w,f='']=s.replace(/^-/,'').split('.');return (BigInt(w)*100n+BigInt(f.padEnd(2,'0')))*(neg?-1n:1n);}
export function parseCompleteBankEconomicSources(value:unknown):CompleteBankEconomicSource[]{
 if(!Array.isArray(value))return [];
 const rows=value.filter((r):r is CompleteBankEconomicSource=>r&&typeof r==='object'&&typeof r.account_id==='string'&&uuid.test(r.account_id)&&r.status==='complete_source_account_economic_ledger'&&r.peer_current_balances_changed===false&&r.no_cash_plug===true&&[r.issuer_start,r.issuer_end,r.owner_cutoff].every(x=>typeof x==='string'&&date.test(x))&&r.issuer_start<=r.issuer_end&&r.issuer_end<=r.owner_cutoff&&[r.opening,r.closing,r.current_balance,r.previous_balance,r.correction].every(x=>typeof x==='string'&&exactBankCents(x)!==undefined)&&exactBankCents(r.closing)===exactBankCents(r.current_balance)&&(exactBankCents(r.closing)! - exactBankCents(r.previous_balance)!) === exactBankCents(r.correction)&&[r.source_count,r.current_identity_count,r.peer_identity_count,r.legacy_audit_count].every(x=>Number.isSafeInteger(x)&&x>=0)&&r.source_count>0&&r.current_identity_count===r.source_count);
 return rows.filter(r=>value.filter(x=>x?.account_id===r.account_id).length===1&&validComposite(r)).map(r=>{const held={...r};verifiedObjects.add(held);return held;});
}
const integer=/^-?(0|[1-9][0-9]*)$/;
function validComposite(r:CompleteBankEconomicSource):boolean{
 const has=[r.canonical_row_count,r.approved_ledger_net_minor,r.historical_basis_minor,r.economic_rows,r.historical_basis_rows].some(x=>x!==undefined);
 if(!has)return true;
 if(!Number.isSafeInteger(r.canonical_row_count)||r.canonical_row_count!<r.source_count||typeof r.approved_ledger_net_minor!=='string'||!integer.test(r.approved_ledger_net_minor)||typeof r.historical_basis_minor!=='string'||!integer.test(r.historical_basis_minor)||!Array.isArray(r.economic_rows)||!Array.isArray(r.historical_basis_rows)||r.economic_rows.length!==r.canonical_row_count)return false;
 const all=[...r.economic_rows,...r.historical_basis_rows];if(!all.every(x=>x&&typeof x.id==='string'&&uuid.test(x.id)&&typeof x.amount_minor==='string'&&integer.test(x.amount_minor)&&typeof x.date==='string'&&date.test(x.date)&&typeof x.category==='string')||new Set(all.map(x=>x.id)).size!==all.length||!r.historical_basis_rows.every(x=>x.category==='Reconciliation Adjustment'))return false;
 const econ=r.economic_rows.reduce((v,x)=>v+BigInt(x.amount_minor),0n),basis=r.historical_basis_rows.reduce((v,x)=>v+BigInt(x.amount_minor),0n);
 return econ===BigInt(r.approved_ledger_net_minor)&&basis===BigInt(r.historical_basis_minor)&&econ+(exactBankCents(r.opening)??0n)===exactBankCents(r.closing);
}
export function isVerifiedCompleteBankEconomicSource(r:unknown):r is CompleteBankEconomicSource {return !!r&&typeof r==='object'&&verifiedObjects.has(r as object);}
export function formatExactBankAmount(v:string|bigint):string{const n=typeof v==='bigint'?v:exactBankCents(v);if(n===undefined)return 'Unavailable';const abs=n<0n?-n:n;return `${n<0n?'−':''}${(abs/100n).toString().replace(/\B(?=(\d{3})+(?!\d))/g,',')}.${(abs%100n).toString().padStart(2,'0')}`;}
