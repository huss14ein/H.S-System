import {addMonthsToKey,clampMonthStartDay,financialMonthColumnHeaderLabel,financialMonthKey,financialMonthKeyFromTransactionDate,financialMonthLabel,fiscalYearForFinancialKey,type FinancialMonthKey} from './financialMonth';
/** Fiscal-year labels refer to the ending year. Stored budget keys keep their actual cycle-start year/month. */
export function fiscalPlanCycleKey(year:number,index:number,startDay:unknown):FinancialMonthKey{
 const offset=clampMonthStartDay(startDay,1)>1;
 return addMonthsToKey(offset?{year:year-1,month:12}:{year,month:1},index);
}
export function fiscalPlanYearForDate(date:Date,startDay:unknown){return fiscalYearForFinancialKey(financialMonthKey(date,startDay),startDay);}
export function fiscalPlanIndexForKey(key:FinancialMonthKey,year:number,startDay:unknown):number|null{
 if(fiscalYearForFinancialKey(key,startDay)!==year)return null;
 return clampMonthStartDay(startDay,1)>1?key.month%12:key.month-1;
}
export function fiscalPlanIndexForDate(date:Date|string,year:number,startDay:unknown):number|null{
 const parsed=financialMonthKeyFromTransactionDate(date,startDay);if(!Number.isFinite(parsed.year)||!Number.isFinite(parsed.month))return null;return fiscalPlanIndexForKey(parsed,year,startDay);
}
export function currentFiscalPlanEndIndex(year:number,now:Date,startDay:unknown):number{
 const key=financialMonthKey(now,startDay),current=fiscalYearForFinancialKey(key,startDay);
 return current<year?-1:current>year?11:fiscalPlanIndexForKey(key,year,startDay)??-1;
}
export function fiscalPlanColumnHeaders(year:number,startDay:unknown){
 return Array.from({length:12},(_,i)=>{const k=fiscalPlanCycleKey(year,i,startDay);return financialMonthColumnHeaderLabel(k.year,k.month,startDay);});
}
export function fiscalPlanCycleLabel(year:number,index:number,startDay:unknown){return financialMonthLabel(fiscalPlanCycleKey(year,index,startDay),startDay);}
