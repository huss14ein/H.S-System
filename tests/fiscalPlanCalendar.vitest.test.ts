import {describe,it,expect} from 'vitest';
import {currentFiscalPlanEndIndex,fiscalPlanCycleKey,fiscalPlanIndexForDate,fiscalPlanYearForDate} from '../utils/fiscalPlanCalendar';
import {buildAnnualPlanRows} from '../services/annualPlanFromData';
import {planExpenseOutlierPageAction} from '../services/planExpenseOutliers';
import type {FinancialData} from '../types';
describe('fiscal ending-year plan',()=>{
 it('uses prior December start for cycle one and stops 27 December',()=>{
 expect(fiscalPlanCycleKey(2027,0,28)).toEqual({year:2026,month:12});expect(fiscalPlanCycleKey(2027,11,28)).toEqual({year:2027,month:11});
 expect(fiscalPlanIndexForDate('2026-12-27',2027,28)).toBeNull();expect(fiscalPlanIndexForDate('2026-12-28',2027,28)).toBe(0);expect(fiscalPlanIndexForDate('2027-01-27',2027,28)).toBe(0);expect(fiscalPlanIndexForDate('2027-01-28',2027,28)).toBe(1);expect(fiscalPlanIndexForDate('2027-12-27',2027,28)).toBe(11);expect(fiscalPlanIndexForDate('2027-12-28',2027,28)).toBeNull();
 expect(fiscalPlanYearForDate(new Date(2026,11,28),28)).toBe(2027);expect(currentFiscalPlanEndIndex(2027,new Date(2026,11,28),28)).toBe(0);
 expect(planExpenseOutlierPageAction(2027,0,'Demo',28)).toBe('filter-plan-expense:2026:12:Demo');
 });
 it('maps stored monthly budgets and actual source dates without double-counting across years',()=>{
 const data={settings:{monthStartDay:28}} as FinancialData;
 const tx=(date:string,amount:number)=>({date,amount,type:'expense',category:'Demo',budgetCategory:'Demo',status:'Approved'});
 const {rows}=buildAnnualPlanRows({year:2027,budgets:[{id:'a',category:'Demo',year:2026,month:12,period:'monthly',limit:71},{id:'b',category:'Demo',year:2027,month:1,period:'monthly',limit:82},{id:'c',category:'Demo',year:2027,month:12,period:'monthly',limit:99},{id:'d',category:'Annual',year:2027,month:1,period:'yearly',limit:324}],transactions:[tx('2026-12-27',-12),tx('2026-12-28',-20),tx('2027-01-28',-30),tx('2027-12-28',-90)],recurringTransactions:[],investmentPlan:null,investmentTransactions:[],accounts:[],investments:[],personalAccountIds:new Set(),data,exchangeRate:3.75,sarPerUsd:3.75,expectedMonthlySalary:undefined,householdOverrides:[]});
 const row=rows.find(r=>r.category==='Demo')!;expect(row.monthly_planned.slice(0,2)).toEqual([71,82]);expect(row.monthly_planned.reduce((a,b)=>a+b,0)).toBe(153);expect(row.monthly_actual.slice(0,2)).toEqual([20,30]);expect(row.monthly_actual.reduce((a,b)=>a+b,0)).toBe(50);expect(rows.find(r=>r.category==='Annual')?.monthly_planned.every(x=>x===27)).toBe(true);
 });
});
