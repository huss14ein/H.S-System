import type {InvestmentTransaction} from '../types';
import type {VerifiedNonTradeSettlementFact} from './exactHistoricalSettlement';
import {decimalRational} from './exactVerifiedRealizedProjection';
export type ReviewedDividendReversal=VerifiedNonTradeSettlementFact & {type:'dividend_reversal';status:'posted';sourceSettledSar:string|null;financial_posting:false};
const exact=(s:unknown)=>typeof s==='string'&&/^-?\d{1,18}(\.\d{1,18})?$/.test(s);
export function parseReviewedDistributionReversals(raw:unknown):ReviewedDividendReversal[]|null{
 if(!Array.isArray(raw))return null;const posted=raw.filter(x=>x?.status==='posted'),ids=new Set<string>(),hashes=new Set<string>();
 for(const r of posted){if(!r||r.type!=='dividend_reversal'||r.financial_posting!==false||r.authority!=='immutable_statement_cash_event'||!['SAR','USD'].includes(r.currency)||typeof r.transactionId!=='string'||typeof r.accountId!=='string'||typeof r.portfolioId!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(r.date)||!/^([a-f0-9]{64})$/.test(r.sourceHash)||!exact(r.signedAmount)||!r.signedAmount.startsWith('-')||r.sourceSettledSar!==null&&(!exact(r.sourceSettledSar)||!r.sourceSettledSar.startsWith('-'))||ids.has(r.transactionId)||hashes.has(r.sourceHash))return null;
 try{if(decimalRational(r.signedAmount).n>=0n||r.sourceSettledSar!==null&&decimalRational(r.sourceSettledSar).n>=0n||r.currency==='SAR'&&(r.sourceSettledSar===null||(()=>{const a=decimalRational(r.signedAmount),b=decimalRational(r.sourceSettledSar);return a.n*b.d!==b.n*a.d;})()))return null;}catch{return null;}ids.add(r.transactionId);hashes.add(r.sourceHash);}
 return posted as ReviewedDividendReversal[];
}
export function annotateReviewedDistributionReversals(rows:InvestmentTransaction[],facts:ReviewedDividendReversal[]|null):InvestmentTransaction[]{
 const byId=new Map((facts??[]).map(x=>[x.transactionId,x]));return rows.map(t=>{if(t.type!=='dividend_reversal')return t;
 const f=byId.get(t.id);let amountMatches=false;try{const a=decimalRational(String(t.total)),b=decimalRational(f?.signedAmount??'0');amountMatches=a.n*b.d===-b.n*a.d;}catch{}
 const matched=!!f&&amountMatches&&f.accountId===t.accountId&&f.portfolioId===t.portfolioId&&f.currency===t.currency&&f.date===t.date.slice(0,10);
 return {...t,reviewedDividendReversalSettledSar:matched?f!.sourceSettledSar?.slice(1)??null:null};
 });}
