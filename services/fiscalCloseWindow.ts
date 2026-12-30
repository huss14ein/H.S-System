import {salaryFiscalYearKeys} from './salaryFiscalYear';
import {financialMonthRangeFromKey} from '../utils/financialMonth';
export type FiscalCloseKind='month'|'quarter'|'year';
export function fiscalCloseWindow(year:number,kind:FiscalCloseKind,period:number,day:number){
 const count=kind==='month'?12:kind==='quarter'?4:1;
 if(!Number.isInteger(period)||period<1||period>count)throw Error('Invalid fiscal period');
 const keys=salaryFiscalYearKeys(year,day);
 const span=12/count,start=(period-1)*span;
 const date=(d:Date)=>`${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`;
 return {start:date(financialMonthRangeFromKey(keys[start],day).start),end:date(financialMonthRangeFromKey(keys[start+span-1],day).end)};
}
