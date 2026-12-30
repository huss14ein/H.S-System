import type { Budget } from '../types';
import { fiscalYearForFinancialKey, budgetsForFinancialMonthView, type FinancialMonthKey } from '../utils/financialMonth';
import { isYearlyPeriodBudget, normalizeBudgetCategoryKey, normalizeBudgetPeriod } from './budgetPeriod';
import { annualEnvelopeEvidenceForCategory } from './budgetEnvelopeMath';
import { bookedMinorUnits } from './transactionBudgetAllocations';
export type StrictBudgetDecision={status:'within'|'over'|'unverified';monthlyCapSar:number|null;annualCapSar:number|null;reason:string};
export function evaluateStrictBudgetDecision(args:{
 category:string; finKey:FinancialMonthKey; monthStartDay:unknown; budgets:Budget[];
 monthSpentSar:number; ytdSpentSar:number; upcomingSar?:number; evidenceComplete:boolean;
}):StrictBudgetDecision{
 const key=normalizeBudgetCategoryKey(args.category);
 const year=fiscalYearForFinancialKey(args.finKey,args.monthStartDay);
 const rows=args.budgets.filter(b=>(isYearlyPeriodBudget(b)?Number(b.year):fiscalYearForFinancialKey({year:Number(b.year),month:Number(b.month)},args.monthStartDay))===year&&normalizeBudgetCategoryKey(b.category)===key);
 const active=budgetsForFinancialMonthView(rows.filter(b=>normalizeBudgetPeriod(b.period)==='monthly'),args.finKey,args.monthStartDay);
 const monthly=new Set(active.map(b=>bookedMinorUnits(b.limit)));
 const mcap=monthly.size===1&&[...monthly][0]!=null&&[...monthly][0]!>=0?[...monthly][0]!:null;
 const annual=annualEnvelopeEvidenceForCategory(args.category,year,args.budgets,args.monthStartDay);
 const acap=annual.approvedCapSar==null?null:bookedMinorUnits(annual.approvedCapSar);
 const m=bookedMinorUnits(args.monthSpentSar),y=bookedMinorUnits(args.ytdSpentSar),u=bookedMinorUnits(args.upcomingSar??0);
 const result=(status:StrictBudgetDecision['status'],reason:string):StrictBudgetDecision=>({status,reason,monthlyCapSar:mcap==null?null:mcap/100,annualCapSar:acap==null?null:acap/100});
 if(!args.evidenceComplete||m==null||y==null||u==null||m<0||y<0||u<0||!Number.isSafeInteger(m+u)||!Number.isSafeInteger(y+u))return result('unverified','Allocation or amount evidence incomplete.');
 if(mcap!=null&&m+u>mcap)return result('over','Approved monthly cap exceeded.');
 if(acap!=null&&y+u>acap)return result('over','Approved annual cap exceeded.');
 const yearlyOnly=rows.length>0&&rows.every(isYearlyPeriodBudget);
 if(acap==null||(!yearlyOnly&&mcap==null))return result('unverified','Approved monthly or annual cap missing or conflicting.');
 return result('within','Verified approved budget caps have enough headroom.');
}
