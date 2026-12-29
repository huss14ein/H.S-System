import {describe,it,expect} from 'vitest';
import {projectOriginalRefundBudgets,parseOriginalRefundAttributions,VERIFIED_MERCHANT_REFUND} from '../services/originalRefundAttribution';
import {countsAsIncomeForCashflowKpi} from '../services/transactionFilters';
import {aggregatePersonalBudgetSpendEvidenceSar} from '../services/budgetSpendMath';
import type {FinancialData,Transaction} from '../types';
const buy={id:'purchase',user_id:'owner',type:'expense',amount:-500,date:'2026-11-28',category:'Shopping',budgetCategory:'Shopping',accountId:'a',description:'Original purchase',status:'Approved'} as Transaction;
const receipt={...buy,id:'refund',type:'income',amount:200,date:'2026-12-29',category:VERIFIED_MERCHANT_REFUND,description:'Actual refund'} as Transaction;
const fact={review_id:'review',digest:'digest',status:'applied',purchase_id:'purchase',receipt_id:'refund',purchase_event:'source1',receipt_event:'source2',purchase_minor:'50000',receipt_minor:'20000',allocations:{Shopping:'20000'},purchase_date:'2026-11-28',receipt_date:'2026-12-29',purchase_cycle:'2026-11',receipt_cycle:'2026-12',original_period_locked:true,currency:'SAR',cash_date_unchanged:true,purchase_date_unchanged:true,earned_income:false,new_cash_posting:false,applied_at:null,reversed_at:null};
const data={transactions:[buy,receipt],originalRefundAttributions:parseOriginalRefundAttributions([fact]),settings:{monthStartDay:28}} as FinancialData;
describe('original purchase refund attribution',()=>{
 it('keeps original and receipt raw movements; budgets reduce original cycle, not receipt month or earned income',()=>{
 const p=projectOriginalRefundBudgets(data.transactions,data);expect(p.complete).toBe(true);expect(p.transactions[0].amount).toBe(-300);expect(p.transactions[0].date).toBe('2026-11-28');expect(p.transactions[1]).toEqual(receipt);expect(data.transactions[0].amount).toBe(-500);expect(countsAsIncomeForCashflowKpi(receipt)).toBe(false);
 const accounts=new Map<string,'SAR'|'USD'>([['a','SAR']]),nov=aggregatePersonalBudgetSpendEvidenceSar(data.transactions,new Date(2026,10,28),new Date(2026,11,27,23,59),accounts,data,3.75),dec=aggregatePersonalBudgetSpendEvidenceSar(data.transactions,new Date(2026,11,28),new Date(2027,0,27,23,59),accounts,data,3.75);expect(nov.spending.get('Shopping')).toBe(300);expect(dec.bookedTotalSar).toBe(0);expect(nov.complete).toBe(true);expect(dec.complete).toBe(true);
 });
 it('preserves exact split categories and fails closed on duplicate, missing, stale, overallocated or inconsistent source',()=>{
 const split={...buy,splitLines:[{category:'A',amount:300},{category:'B',amount:200}]},f={...fact,allocations:{A:'17500',B:'2500'}},d={...data,transactions:[split,receipt],originalRefundAttributions:parseOriginalRefundAttributions([f])};const p=projectOriginalRefundBudgets(d.transactions,d);expect(p.complete).toBe(true);expect(p.transactions[0].splitLines).toEqual([{category:'A',amount:125},{category:'B',amount:175}]);
 expect(projectOriginalRefundBudgets(data.transactions,{...data,originalRefundAttributions:null}).complete).toBe(false);expect(parseOriginalRefundAttributions([fact,{...fact,review_id:'second'}])).toBeNull();expect(projectOriginalRefundBudgets(d.transactions,{...d,originalRefundAttributions:parseOriginalRefundAttributions([{...f,allocations:{A:'1',B:'19999'}}]),transactions:[{...split,splitLines:[{category:'A',amount:499},{category:'B',amount:1}]},receipt]}).complete).toBe(false);
 });
});
