/** Reviewed evidence plan. All numeric values remain JSON strings, never rounded in JS. */
export type DividendDateRow={id:string;source_hash:string;old_date:string;posted_date:string;symbol:string;currency:'SAR'|'USD';amount:string;source_amount_sar:string;source_fx:string;expected_updated_at:string};
export type DividendDatePlan={p_batch:string;p_account:string;p_portfolio:string;p_anchor:string;p_balance:string;p_rows:DividendDateRow[]};
const object=(x:unknown):x is Record<string,unknown>=>!!x&&typeof x==='object'&&!Array.isArray(x);
const keys=(x:Record<string,unknown>,ks:string[])=>Object.keys(x).length===ks.length&&ks.every(k=>Object.prototype.hasOwnProperty.call(x,k));
const uuid=(x:unknown):x is string=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x);
const decimal=(x:unknown):x is string=>typeof x==='string'&&/^-?(?:0|[1-9]\d{0,39})(?:\.\d{1,40})?$/.test(x);
const date=(x:unknown):x is string=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x+'T00:00:00Z'))&&new Date(x+'T00:00:00Z').toISOString().slice(0,10)===x;
const version=(x:unknown):x is string=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(x)&&Number.isFinite(Date.parse(x));
const factor=(s:string)=>{const [a,b='']=s.split('.');return {n:BigInt(a+b),d:10n**BigInt(b.length)};};
const positive=(s:string)=>factor(s).n>0n;
function exactProduct(a:string,b:string,c:string){const x=factor(a),y=factor(b),z=factor(c);return x.n*y.n*z.d===z.n*x.d*y.d;}
export function parseVerifiedDividendDatePlan(raw:string,today:string):DividendDatePlan {
 if(raw.length>500000||!date(today))throw Error('Invalid plan size or current date.');
 const p:unknown=JSON.parse(raw);
 if(!object(p)||!keys(p,['p_batch','p_account','p_portfolio','p_anchor','p_balance','p_rows'])||!uuid(p.p_batch)||!uuid(p.p_account)||!uuid(p.p_portfolio)||!uuid(p.p_anchor)||!decimal(p.p_balance)||!Array.isArray(p.p_rows)||p.p_rows.length<1||p.p_rows.length>100)throw Error('Expected a complete reviewed dividend date-only JSON plan with exact decimal strings.');
 const rows:DividendDateRow[]=p.p_rows.map(r=>{
  if(!object(r)||!keys(r,['id','source_hash','old_date','posted_date','symbol','currency','amount','source_amount_sar','source_fx','expected_updated_at'])||!uuid(r.id)||typeof r.source_hash!=='string'||!(/^[a-f0-9]{64}$/).test(r.source_hash)||!date(r.old_date)||!date(r.posted_date)||r.old_date===r.posted_date||r.old_date>today||r.posted_date>today||Math.abs(Date.parse(r.old_date)-Date.parse(r.posted_date))>31*86400000||typeof r.symbol!=='string'||!r.symbol.trim()||r.symbol.length>80||!(r.currency==='SAR'||r.currency==='USD')||!decimal(r.amount)||!decimal(r.source_amount_sar)||!decimal(r.source_fx)||!positive(r.amount)||!positive(r.source_amount_sar)||!positive(r.source_fx)||!exactProduct(r.amount,r.source_fx,r.source_amount_sar)||(r.currency==='SAR'&&!exactProduct(r.source_fx,'1','1'))||!version(r.expected_updated_at))throw Error('Invalid exact date-only evidence row. No amount, currency or other edits permitted.');
  return r as DividendDateRow;
 });
 if(new Set(rows.map(r=>r.id.toLowerCase())).size!==rows.length||new Set(rows.map(r=>r.source_hash)).size!==rows.length)throw Error('Duplicate row or source reference.');
 return {...p,p_rows:rows} as DividendDatePlan;
}
