import type { Budget } from '../types';
import { fiscalYearForFinancialKey, budgetRowViewMatchScore, financialMonthKey, type FinancialMonthKey } from '../utils/financialMonth';
import {
  isYearlyPeriodBudget,
  normalizeBudgetCategoryKey,
  normalizeBudgetPeriod,
} from './budgetPeriod';

/** Stored limit → normalized monthly SAR equivalent (matches Budgets.tsx / household engine). */
export function monthlyEquivalentStoredLimit(b: Pick<Budget, 'limit' | 'period'>): number {
  const p = normalizeBudgetPeriod(b.period);
  if (p === 'yearly') return b.limit / 12;
  if (p === 'weekly') return b.limit * (52 / 12);
  if (p === 'daily') return b.limit * (365 / 12);
  return b.limit;
}

/**
 * Collapse overlapping legacy rows (e.g. calendar month 5 + financial index 4) into one row per financial month.
 */
export function dedupeBudgetRowsByFinancialMonthInYear<T extends Budget>(
  rows: T[],
  year: number,
  monthStartDay: unknown,
): T[] {
  const byFinMonth = new Map<string, T>();
  for (const r of rows) {
    if (Number(r.year) !== year) continue;
    const month = Number(r.month);
    if (!Number.isFinite(month)) continue;
    const anchor = new Date(year, month - 1, 15);
    const finKey = financialMonthKey(anchor, monthStartDay);
    const fk = `${finKey.year}::${finKey.month}`;
    const viewKey: FinancialMonthKey = { year: finKey.year, month: finKey.month };
    const prev = byFinMonth.get(fk);
    if (!prev) {
      byFinMonth.set(fk, r);
      continue;
    }
    if (isYearlyPeriodBudget(r) && !isYearlyPeriodBudget(prev)) {
      byFinMonth.set(fk, r);
      continue;
    }
    if (isYearlyPeriodBudget(prev) && !isYearlyPeriodBudget(r)) {
      continue;
    }
    const scoreR = budgetRowViewMatchScore(r, viewKey, monthStartDay);
    const scorePrev = budgetRowViewMatchScore(prev, viewKey, monthStartDay);
    if (
      scoreR > scorePrev ||
      (scoreR === scorePrev && Number(r.limit) > Number(prev.limit))
    ) {
      byFinMonth.set(fk, r);
    }
  }
  return Array.from(byFinMonth.values());
}

export type AnnualEnvelopeEvidence = {
  kind:'approved_yearly'|'complete_monthly_plan'|'partial_plan'|'projected_monthly'|'missing'|'conflict';
  approvedCapSar:number|null; recordedTotalSar:number; projectionSar:number|null;
};
export function annualEnvelopeEvidenceForCategory(category:string,year:number,budgets:Budget[],monthStartDay:unknown=1):AnnualEnvelopeEvidence{
  const rows=budgets.filter(b=>(isYearlyPeriodBudget(b)?Number(b.year):fiscalYearForFinancialKey({year:Number(b.year),month:Number(b.month)},monthStartDay))===year&&normalizeBudgetCategoryKey(b.category)===normalizeBudgetCategoryKey(category));
  const missing:AnnualEnvelopeEvidence={kind:'missing',approvedCapSar:null,recordedTotalSar:0,projectionSar:null};
  if(!rows.length)return missing;
  const cents=(v:number)=>{const n=Math.round(Number(v)*100);return Number.isSafeInteger(n)&&n>=0&&Math.abs(Number(v)*100-n)<1e-7?n:null;};
  if(rows.some(b=>cents(b.limit)==null))return {...missing,kind:'conflict'};
  const yearly=rows.filter(isYearlyPeriodBudget);
  if(yearly.length){
    const caps=new Set(yearly.map(b=>cents(b.limit)!));
    if(caps.size!==1)return {...missing,kind:'conflict'};
    const cap=[...caps][0]!/100;
    return {kind:'approved_yearly',approvedCapSar:cap,recordedTotalSar:cap,projectionSar:null};
  }
  const seen=new Map<string,string>();
  for(const b of rows){
    const m=Number(b.month);if(!Number.isInteger(m)||m<1||m>12)return {...missing,kind:'conflict'};
    const fk=Number(monthStartDay)>1?{year:Number(b.year),month:m}:financialMonthKey(new Date(year,m-1,15),monthStartDay), key=`${fk.year}::${fk.month}`;
    const signature=`${normalizeBudgetPeriod(b.period)}:${cents(b.limit)}`;
    if(seen.has(key)&&seen.get(key)!==signature)return {...missing,kind:'conflict'};
    seen.set(key,signature);
  }
  const deduped=Number(monthStartDay)>1?[...new Map(rows.map(b=>[`${b.year}:${b.month}`,b])).values()]:dedupeBudgetRowsByFinancialMonthInYear(rows,year,monthStartDay);
  const monthlyOnly=deduped.every(b=>normalizeBudgetPeriod(b.period)==='monthly');
  const total=monthlyOnly?deduped.reduce((a,b)=>a+cents(b.limit)!,0)/100:deduped.reduce((a,b)=>a+monthlyEquivalentStoredLimit(b),0);
  if(monthlyOnly&&deduped.length===12)return {kind:'complete_monthly_plan',approvedCapSar:total,recordedTotalSar:total,projectionSar:null};
  if(monthlyOnly&&deduped.length===1)return {kind:'projected_monthly',approvedCapSar:null,recordedTotalSar:total,projectionSar:cents(deduped[0].limit)!*12/100};
  return {kind:'partial_plan',approvedCapSar:null,recordedTotalSar:total,projectionSar:null};
}
/** Only approved annual caps may drive annual headroom. */
export function annualEnvelopeLimitForCategory(category:string,year:number,budgets:Budget[],monthStartDay:unknown=1):number{
  return annualEnvelopeEvidenceForCategory(category,year,budgets,monthStartDay).approvedCapSar??0;
}
