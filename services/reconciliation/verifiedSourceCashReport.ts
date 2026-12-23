import {sarCents,sarString,validDate} from './verifiedSarCashEvidence';
/** Read-only source statement proof; no conversion to economic transactions. */
export type SourceCashReport={accountId:string;asOfDate:string;openingSar:string;statementClosingSar:string;sourceRows:number;cutoff:string;laterRows:number;laterNetSar:string;derivedCurrentSar:string;verifiedAnchorSar:string;driftSar:string;cashMatches:boolean;economicMappingResolved:false;unresolvedSource:number;unresolvedLegacy:number;sourceHashes:string[]};
type RawRow={source_hash:string;date:string;amount:string;balance:string};
type Later={source_hash:string;date:string;amount:string};
const obj=(x:unknown):x is Record<string,unknown>=>!!x&&typeof x==='object'&&!Array.isArray(x);
const keys=(x:Record<string,unknown>,ks:string[])=>Object.keys(x).length===ks.length&&ks.every(k=>Object.prototype.hasOwnProperty.call(x,k));
const uuid=(x:unknown):x is string=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x);
const hash=(x:unknown):x is string=>typeof x==='string'&&/^[a-f0-9]{64}$/.test(x);
export function buildVerifiedSourceCashReport(raw:string):SourceCashReport {
 if(raw.length>2000000)throw Error('Source report is too large.');const p:unknown=JSON.parse(raw);
 if(!obj(p)||!keys(p,['account_id','as_of_date','currency','statement_rows','later_confirmed_notices','verified_current_balance','unresolved_source','unresolved_legacy'])||!uuid(p.account_id)||!validDate(p.as_of_date)||p.currency!=='SAR'||!Array.isArray(p.statement_rows)||p.statement_rows.length<1||p.statement_rows.length>10000||!Array.isArray(p.later_confirmed_notices)||p.later_confirmed_notices.length>10000||typeof p.unresolved_source!=='number'||!Number.isSafeInteger(p.unresolved_source)||p.unresolved_source<0||typeof p.unresolved_legacy!=='number'||!Number.isSafeInteger(p.unresolved_legacy)||p.unresolved_legacy<0)throw Error('Expected reviewed SAR statement and notice evidence, no raw statement upload.');
 const rows=p.statement_rows.map(r=>{if(!obj(r)||!keys(r,['source_hash','date','amount','balance'])||!hash(r.source_hash)||!validDate(r.date))throw Error('Statement row identity or date missing.');sarCents(r.amount);sarCents(r.balance);return r as RawRow;});
 const later=p.later_confirmed_notices.map(r=>{if(!obj(r)||!keys(r,['source_hash','date','amount'])||!hash(r.source_hash)||!validDate(r.date))throw Error('Later notice identity or date missing.');sarCents(r.amount);return r as Later;});
 const hashes=[...rows,...later].map(r=>r.source_hash);if(new Set(hashes).size!==hashes.length)throw Error('Duplicate source/notice fingerprint.');
 const opening=sarCents(rows[0].balance)-sarCents(rows[0].amount);let running=opening,prev=rows[0].date;
 for(const r of rows){if(r.date<prev)throw Error('Statement ordering differs from source.');prev=r.date;running+=sarCents(r.amount);if(running!==sarCents(r.balance))throw Error('Statement running balance mismatch; do not substitute an anchor.');}
 const closing=running,cutoff=prev;let latest=cutoff;
 for(const r of later){if(r.date<=cutoff||r.date<latest)throw Error('Later notice overlaps statement cutoff or order.');latest=r.date;running+=sarCents(r.amount);}
 if(p.as_of_date!==latest)throw Error('Anchor date must equal the end of the evidenced cash coverage.');
 const anchor=sarCents(p.verified_current_balance);
 return {accountId:p.account_id,asOfDate:p.as_of_date,openingSar:sarString(opening),statementClosingSar:sarString(closing),sourceRows:rows.length,cutoff,laterRows:later.length,laterNetSar:sarString(running-closing),derivedCurrentSar:sarString(running),verifiedAnchorSar:sarString(anchor),driftSar:sarString(anchor-running),cashMatches:anchor===running,economicMappingResolved:false,unresolvedSource:p.unresolved_source,unresolvedLegacy:p.unresolved_legacy,sourceHashes:hashes};
}
