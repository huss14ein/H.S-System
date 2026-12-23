import {sarCents,sarString,validDate} from './verifiedSarCashEvidence';
export {sarCents,sarString,validDate} from './verifiedSarCashEvidence';
/** Generic exact-evidence input. Monetary numbers must remain decimal strings. */
export type CardDateAccount = { id: string; balance: string; expected_updated_at: string; anchor_id: string };
export type CardDateGroup = {
 group_id:string;debit_id:string;credit_id:string;debit_account:string;credit_account:string;amount:string;bank_amount:string;card_amount:string;
 bank_hash:string;card_hash:string;bank_posted_date:string;card_transaction_date:string;card_posted_date:string;
 debit_old_date:string;credit_old_date:string;debit_updated_at:string;credit_updated_at:string;
};
export type CardDatePlan={p_batch:string;p_accounts:CardDateAccount[];p_groups:CardDateGroup[]};
export type CardDateReversalPlan={p_reversal:string;p_batch:string;p_accounts:CardDateAccount[];p_expected_versions:Record<string,string>};
const obj=(x:unknown):x is Record<string,unknown>=>!!x&&typeof x==='object'&&!Array.isArray(x);
const exactKeys=(x:Record<string,unknown>,ks:string[])=>Object.keys(x).length===ks.length&&ks.every(k=>Object.prototype.hasOwnProperty.call(x,k));
const uuid=(x:unknown):x is string=>typeof x==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(x);
const hash=(x:unknown):x is string=>typeof x==='string'&&/^[a-f0-9]{64}$/.test(x);
const version=(x:unknown):x is string=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}:\d{2})$/.test(x)&&Number.isFinite(Date.parse(x));
const sameSet=(a:string[],b:string[])=>a.length===b.length&&new Set(a).size===a.length&&a.every(x=>b.includes(x));
const days=(a:string,b:string)=>Math.abs(Date.parse(a+'T00:00:00Z')-Date.parse(b+'T00:00:00Z'))/86400000;
function parseAccounts(x:unknown):CardDateAccount[]{
 if(!Array.isArray(x)||x.length<2||x.length>51)throw Error('Exact account scope required.');
 const rows=x.map(a=>{if(!obj(a)||!exactKeys(a,['id','balance','expected_updated_at','anchor_id'])||!uuid(a.id)||!uuid(a.anchor_id)||!version(a.expected_updated_at))throw Error('Exact account balance/version/anchor required.');sarCents(a.balance);return a as CardDateAccount;});
 if(new Set(rows.map(a=>a.id)).size!==rows.length||new Set(rows.map(a=>a.anchor_id)).size!==rows.length)throw Error('Duplicate account or anchor.');
 return rows;
}
export function parseCardDatePlan(raw:string,today:string):CardDatePlan{
 if(raw.length>500000||!validDate(today))throw Error('Invalid plan size or date.');
 const p:unknown=JSON.parse(raw);if(!obj(p)||!exactKeys(p,['p_batch','p_accounts','p_groups'])||!uuid(p.p_batch)||!Array.isArray(p.p_groups)||p.p_groups.length<1||p.p_groups.length>50)throw Error('Expected exact reviewed linked card-payment date plan.');
 const accounts=parseAccounts(p.p_accounts);
 const groups=p.p_groups.map(g=>{
  if(!obj(g)||!exactKeys(g,['group_id','debit_id','credit_id','debit_account','credit_account','amount','bank_amount','card_amount','bank_hash','card_hash','bank_posted_date','card_transaction_date','card_posted_date','debit_old_date','credit_old_date','debit_updated_at','credit_updated_at'])||
   ![g.group_id,g.debit_id,g.credit_id,g.debit_account,g.credit_account].every(uuid)||g.debit_id===g.credit_id||g.debit_account===g.credit_account||!hash(g.bank_hash)||!hash(g.card_hash)||
   !validDate(g.bank_posted_date)||g.card_transaction_date!==g.bank_posted_date||g.card_posted_date!==g.bank_posted_date||!validDate(g.debit_old_date)||!validDate(g.credit_old_date)||!version(g.debit_updated_at)||!version(g.credit_updated_at))throw Error('Whole ordinary paired posting dates and versions required.');
  const n=sarCents(g.amount);if(n<=0n||n>10000000000n||sarCents(g.bank_amount)!==-n||sarCents(g.card_amount)!==n)throw Error('Exact reciprocal SAR source amounts required.');
  if([g.debit_old_date,g.credit_old_date,g.bank_posted_date].some(d=>d>today)||g.debit_old_date===g.bank_posted_date&&g.credit_old_date===g.bank_posted_date||days(g.debit_old_date,g.bank_posted_date)>31||days(g.credit_old_date,g.bank_posted_date)>31)throw Error('Invalid historical date-only change.');
  return g as CardDateGroup;
 });
 if(!sameSet(accounts.map(a=>a.id),[...new Set(groups.flatMap(g=>[g.debit_account,g.credit_account]))])||new Set(groups.map(g=>g.group_id)).size!==groups.length||new Set(groups.flatMap(g=>[g.debit_id,g.credit_id])).size!==2*groups.length||new Set(groups.flatMap(g=>[g.bank_hash,g.card_hash])).size!==2*groups.length)throw Error('Duplicate or incomplete group, source or account scope.');
 return {p_batch:p.p_batch,p_accounts:accounts,p_groups:groups};
}
export function parseCardDateReversalPlan(raw:string):CardDateReversalPlan {
 if(raw.length>500000)throw Error('Invalid plan size.');const p:unknown=JSON.parse(raw);
 if(!obj(p)||!exactKeys(p,['p_reversal','p_batch','p_accounts','p_expected_versions'])||!uuid(p.p_batch)||!uuid(p.p_reversal)||!obj(p.p_expected_versions))throw Error('Expected whole reviewed reversal.');
 const versions=Object.entries(p.p_expected_versions);if(versions.length<2||versions.length>100||versions.length%2!==0||versions.some(([k,v])=>!uuid(k)||!version(v)))throw Error('All corrected row versions required.');
 return {p_reversal:p.p_reversal,p_batch:p.p_batch,p_accounts:parseAccounts(p.p_accounts),p_expected_versions:p.p_expected_versions as Record<string,string>};
}
export function cardDatePreview(p:CardDatePlan){return {groups:p.p_groups.length,legs:p.p_groups.length*2,totalPrincipalSar:sarString(p.p_groups.reduce((n,g)=>n+sarCents(g.amount),0n)),cashDeltaSar:'0.00',accounts:p.p_accounts.map(a=>({id:a.id,unchangedBalance:sarString(sarCents(a.balance))})),dates:p.p_groups.map(g=>({group:g.group_id,amount:sarString(sarCents(g.amount)),debitOld:g.debit_old_date,creditOld:g.credit_old_date,posted:g.bank_posted_date}))};}
