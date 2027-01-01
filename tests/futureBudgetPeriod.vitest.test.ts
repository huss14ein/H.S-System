import {describe,it,expect} from 'vitest';
import type {FinancialData,Transaction} from '../types';
import {futureBudgetCycles,validateBudgetPeriodIntent,projectBudgetPeriodTransactions,type BudgetPeriodAttribution} from '../services/budgetPeriodAttribution';
import {aggregatePersonalBudgetSpendEvidenceSar} from '../services/budgetSpendMath';
const tx={id:'school',user_id:'owner',type:'expense',amount:-824.37,date:'2025-12-24',category:'Kids School Transportation',budgetCategory:'School & Children',accountId:'bank',description:'School transport',status:'Approved'} as Transaction;
const a:BudgetPeriodAttribution={transaction_id:'school',actual_date:'2025-12-24',account_id:'bank',source_category:'School & Children',amount_minor:'82437',start_day:28,allocations:[{cycle_start:'2025-12-28',amount_minor:'82437'}],revision:1,state:'active',reason:'School transport next month'};
const data={transactions:[tx],accounts:[{id:'bank',user_id:'owner',currency:'SAR'}],settings:{monthStartDay:28},budgetPeriodAttributions:[a]} as FinancialData;
const accounts=new Map<string,'SAR'|'USD'>([['bank','SAR']]);
const spend=(d:FinancialData,start:Date,end:Date)=>aggregatePersonalBudgetSpendEvidenceSar(d.transactions,start,end,accounts,d,3.75);
describe('advance payment budget allocation',()=>{
 it('December payment for January uses January budget, actual bank date and amount untouched',()=>{
  expect(futureBudgetCycles(tx.date,28,2)).toEqual([{start:'2025-12-28',end:'2026-01-27',label:'2025-12-28 – 2026-01-27'},{start:'2026-01-28',end:'2026-02-27',label:'2026-01-28 – 2026-02-27'}]);
  expect(spend(data,new Date(2025,10,28),new Date(2025,11,27,23,59)).bookedTotalSar).toBe(0);
  expect(spend(data,new Date(2025,11,28),new Date(2026,0,27,23,59)).spending.get('School & Children')).toBe(824.37);
  expect(data.transactions).toEqual([tx]);expect(tx.amount).toBe(-824.37);expect(tx.date).toBe('2025-12-24');
 });
 it('allocates partial advances and future cycles exactly to halala',()=>{
  const r={...a,allocations:[{cycle_start:'2025-12-28',amount_minor:'50001'},{cycle_start:'2026-01-28',amount_minor:'32435'}]};
  const p=projectBudgetPeriodTransactions([tx],{...data,budgetPeriodAttributions:[r]});
  expect(p.complete).toBe(true);expect(p.transactions.map(t=>[t.date,t.amount])).toEqual([['2025-12-28',-500.01],['2026-01-28',-324.35],['2025-12-24',-.01]]);
 });
 it('rejects invalid dates, totals, duplicates, stale proof, unavailable evidence',()=>{
  for (const alloc of [[{cycle_start:'2025-12-24',amount_minor:'82437'}],[{cycle_start:'2025-12-28',amount_minor:'82438'}],[{cycle_start:'2025-12-28',amount_minor:'1.1'}],[{cycle_start:'2025-12-28',amount_minor:'1'},{cycle_start:'2025-12-28',amount_minor:'1'}]]) expect(validateBudgetPeriodIntent({...a,allocations:alloc},tx.date,82437,28)).toBe(false);
  expect(projectBudgetPeriodTransactions([tx],{...data,budgetPeriodAttributions:null}).complete).toBe(false);
  expect(projectBudgetPeriodTransactions([tx],{...data,budgetPeriodAttributions:[{...a,actual_date:'2025-12-23'}]}).complete).toBe(false);
  expect(projectBudgetPeriodTransactions([tx],{...data,budgetPeriodAttributions:[{...a,state:'reversed'}]}).transactions).toEqual([tx]);
 });
});
