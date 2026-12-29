import {isCorporateCashDispositionCandidate} from './reconciliation/cashDelta';
import type {InvestmentTransaction, Transaction} from '../types';

/** Transient owner-only, independently reviewed economic link. Raw ledger remains immutable. */
export interface RecoveredBankBrokerRoute {
  id:string;status:'effective_economic_route';bank_transaction_id:string;broker_transaction_id:string;broker_source_group:string;
  prior_cash_account_id:string;effective_cash_account_id:string;broker_account_id:string;amount_sar:string;source_date:string;
  raw_legacy_mutated:false;current_cash_delta:'0.00';capital_delta:'0.00';
}
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function exactCents(v:unknown):bigint|undefined {const s=String(v??''); if(!/^-?(0|[1-9][0-9]*)(\.[0-9]{1,2})?$/.test(s))return;const neg=s.startsWith('-'),[w,f='']=s.replace(/^-/, '').split('.');return (BigInt(w)*100n+BigInt(f.padEnd(2,'0')))*(neg?-1n:1n);}
export function parseRecoveredBankBrokerRoutes(v:unknown):RecoveredBankBrokerRoute[] {
 if(!Array.isArray(v))return [];
 const candidates=v.filter((r):r is RecoveredBankBrokerRoute=>r&&typeof r==='object'&&r.status==='effective_economic_route'&&r.raw_legacy_mutated===false&&r.current_cash_delta==='0.00'&&r.capital_delta==='0.00'&&[r.id,r.bank_transaction_id,r.broker_transaction_id,r.broker_source_group,r.prior_cash_account_id,r.effective_cash_account_id,r.broker_account_id].every(x=>typeof x==='string'&&uuid.test(x))&&new Set([r.prior_cash_account_id,r.effective_cash_account_id,r.broker_account_id]).size===3&&typeof r.amount_sar==='string'&&/^[1-9][0-9]*\.[0-9]{2}$/.test(r.amount_sar)&&typeof r.source_date==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(r.source_date));
 return candidates.filter(r=>candidates.filter(x=>x.id===r.id||x.bank_transaction_id===r.bank_transaction_id||x.broker_transaction_id===r.broker_transaction_id||x.broker_source_group===r.broker_source_group).length===1);
}
export function effectiveInvestmentFundingAccountId(t:InvestmentTransaction,routes?:readonly RecoveredBankBrokerRoute[]):string|undefined {
 if(isCorporateCashDispositionCandidate(t))return undefined; // held source, never an inferred bank route
 const raw=t as InvestmentTransaction&{linked_cash_account_id?:string;account_id?:string};const original=t.linkedCashAccountId??raw.linked_cash_account_id;
 const matches=(routes??[]).filter(r=>r.broker_transaction_id===t.id&&r.prior_cash_account_id===original&&r.broker_account_id===(t.accountId??raw.account_id)&&t.type==='deposit'&&t.currency==='SAR'&&String(t.date).slice(0,10)===r.source_date&&exactCents(t.total)===exactCents(r.amount_sar));
 return matches.length===1?matches[0].effective_cash_account_id:original;
}
/** Read model only: exact bank debit is internal, not a personal expense or a new transfer leg. */
export function projectRecoveredBankCashRows(rows:readonly Transaction[],routes?:readonly RecoveredBankBrokerRoute[]):Transaction[]{
 return rows.map(t=>{const matches=(routes??[]).filter(r=>r.bank_transaction_id===t.id&&r.effective_cash_account_id===t.accountId&&t.type==='expense'&&t.status==='Approved'&&t.category==='Source movement (classification held)'&&String(t.date).slice(0,10)===r.source_date&&exactCents(t.amount)===-(exactCents(r.amount_sar)??0n));return matches.length===1?{...t,category:'Transfer',transferRole:'principal_out'}:t;});
}
