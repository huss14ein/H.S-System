export const THIRD_PARTY_OUTLAY = 'Third-party outlay';
export const THIRD_PARTY_RECEIPT = 'Third-party reimbursement';
export function isThirdPartyMemoCategory(category?: string): boolean {
  return [THIRD_PARTY_OUTLAY,THIRD_PARTY_RECEIPT].some(x=>x.toLowerCase()===String(category??'').trim().toLowerCase());
}
export function exactReimbursementCents(value: unknown):bigint {
  if(typeof value!=='string'||!/^\d{1,18}\.\d{2}$/.test(value)) throw Error('Enter exact SAR with two decimal digits.');
  return BigInt(value.replace('.',''));
}
export function exactReimbursementString(value:bigint):string {
  if(value<0n) throw Error('Unexpected negative memo amount.');
  return `${value/100n}.${String(value%100n).padStart(2,'0')}`;
}
export type Claim={id:string;kind:'outlay'|'receipt'|'offset';amount:string;source_hash:string;reversed_at:string|null};
/** Informational recovery progress, not a receivable or recognized asset. */
export function summarizeThirdPartyCase(claims: Claim[]) {
  const active=claims.filter(c=>!c.reversed_at);const ids=new Set<string>();const sources=new Set<string>();let outlay=0n,received=0n,offset=0n;
  for(const c of active){if(ids.has(c.id)||sources.has(c.source_hash))throw Error('Duplicate claim evidence.');ids.add(c.id);sources.add(c.source_hash);const n=exactReimbursementCents(c.amount);if(n===0n)throw Error('Zero claim.');if(c.kind==='outlay')outlay+=n;else if(c.kind==='receipt')received+=n;else if(c.kind==='offset')offset+=n;else throw Error('Invalid claim kind.');}
  const recovered=received+offset;
  if(outlay===0n&&recovered>0n)throw Error('Reimbursement without evidenced outlay.');
  const remaining=outlay>recovered?outlay-recovered:0n,excess=recovered>outlay?recovered-outlay:0n;
  return {outlay:exactReimbursementString(outlay),received:exactReimbursementString(received),offset:exactReimbursementString(offset),remaining:outlay===0n?null:exactReimbursementString(remaining),excess:exactReimbursementString(excess),state:outlay===0n?'awaiting_evidence':excess>0n?'excess_review':remaining===0n?'reimbursed':recovered===0n?'pending':'partial'};
}
