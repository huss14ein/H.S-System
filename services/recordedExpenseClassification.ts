import type {FinancialData,Transaction} from '../types';
import {bookedMinorUnits} from './transactionBudgetAllocations';
import {countsAsExpenseForCashflowKpi} from './transactionFilters';
const missing=(c:unknown)=>['','uncategorized','unclassified'].includes(String(c??'').trim().toLowerCase());
const label=(s:unknown)=>String(s??'').trim().toLowerCase();
const isComplex=(t:Transaction)=>!!t.transferGroupId||!!t.transferRole||!!t.splitLines?.length||!!t.historicalTransferRestorationId||/tamara|tabby|refund|reimburse|principal|third.party|تمارا|تابي|استرداد/i.test(t.description+' '+(t.note??''));
export type ClassificationReviewRow={id:string;date:string;description:string;category:string;budget:string|null;currency:'SAR'|'USD';signedMinor:string;reason:'multiple_recorded_categories'|'consistent_history_candidate'|'financial_lifecycle_review'|'insufficient_evidence'|'budget_category_missing';candidate:string|null;matches:number;};
export function buildRecordedExpenseClassificationReview(data:FinancialData,owner:string,year:number){
 const accounts=new Map(data.accounts.filter(a=>a.user_id===owner&&!a.owner&&(a.currency==='SAR'||a.currency==='USD')).map(a=>[a.id,a]));
 const own=data.transactions.filter(t=>t.user_id===owner&&t.status==='Approved'&&t.type==='expense'&&t.date.startsWith(String(year)+'-')&&accounts.has(t.accountId));
 const countIds=new Map<string,number>();for(const t of own)countIds.set(t.id,(countIds.get(t.id)??0)+1);
 const byHistory=new Map<string,Map<string,number>>();
 const key=(t:Transaction)=>JSON.stringify([label(t.description),label(t.budgetCategory),accounts.get(t.accountId)?.currency]);
 const eligible=(t:Transaction)=>!!t.id&&countIds.get(t.id)===1&&bookedMinorUnits(t.amount)!==null&&t.amount<0&&countsAsExpenseForCashflowKpi(t)&&!isComplex(t);
 for(const t of own){if(!eligible(t)||missing(t.category)||missing(t.budgetCategory)||!label(t.description))continue;const k=key(t),cat=t.category.trim(),hist=byHistory.get(k)??new Map();hist.set(cat,(hist.get(cat)??0)+1);byHistory.set(k,hist);}
 let unresolvedScope=0;const rows:ClassificationReviewRow[]=[];
 for(const t of own){
  if(!countsAsExpenseForCashflowKpi(t)||(!missing(t.category)&&!missing(t.budgetCategory)))continue;
  const minor=bookedMinorUnits(t.amount),currency=accounts.get(t.accountId)?.currency;
  if(minor===null||minor>=0||countIds.get(t.id)!==1||!t.id||(currency!=='SAR'&&currency!=='USD')){unresolvedScope++;continue;}
  const history=byHistory.get(key(t))??new Map<string,number>();
  const entries=[...history];let reason:ClassificationReviewRow['reason']='insufficient_evidence',candidate:string|null=null,matches=0;
  if(isComplex(t))reason='financial_lifecycle_review';
  else if(missing(t.budgetCategory))reason='budget_category_missing';
  else if(entries.length>1)reason='multiple_recorded_categories';
  else if(entries.length===1&&entries[0][1]>=2){reason='consistent_history_candidate';candidate=entries[0][0];matches=entries[0][1];}
  rows.push({id:t.id,date:t.date,description:t.description,category:t.category,budget:missing(t.budgetCategory)?null:t.budgetCategory!,currency,signedMinor:String(minor),reason,candidate,matches});
 }
 return {rows:rows.sort((a,b)=>a.date.localeCompare(b.date)||a.id.localeCompare(b.id)),unresolvedScope,bookedReviewOnly:true,sourceComplete:false};
}
