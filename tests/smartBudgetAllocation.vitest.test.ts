import {describe,it,expect} from 'vitest';
import {allocateIncome,allocationTemplate,allocationBuckets,compareSmartBudget,budgetScenarioChecks,sourceRegularIncome,validSmartBudgetScope} from '../services/smartBudgetAllocation';
import type {SourceBankActivity} from '../services/verifiedBankActivity';
describe('exact optional income allocation',()=>{
 it('allocates every halala once with deterministic greatest remainder and valid percentages',()=>{
  const p=allocateIncome(10001n,allocationTemplate);expect(p.reduce((n,x)=>n+x.amount,0n)).toBe(10001n);expect(p.map(x=>x.amount)).toEqual([5001n,2500n,1000n,500n,500n,500n]);expect(()=>allocateIncome(100n,{...allocationTemplate,Charity:'4.99'})).toThrow(/100%/);
 });
 it('separates dated observed salary, irregular income and transfers and refuses incomplete coverage',()=>{
  const s={account_id:'a',account_name:'Synthetic',issuer_start:'2026-01-01',owner_cutoff:'2026-03-31',rows:[{id:'s',date:'2026-02-15',type:'income',category:'Salary',amount_minor:'123456',has_split:false},{id:'i',date:'2026-02-16',type:'income',category:'Other Income',amount_minor:'2222',has_split:false},{id:'t',date:'2026-02-17',type:'transfer',category:'Salary',amount_minor:'3333',has_split:false}]} as unknown as SourceBankActivity;
  const r=sourceRegularIncome(s,'2026-02-01');expect(r.regular).toBe(123456n);expect(r.irregularObserved).toBe(2222n);expect(r.otherObserved).toBe(3333n);expect(sourceRegularIncome(s,'2026-03-28').regular).toBeNull();expect(sourceRegularIncome(s,'2026-05-01').irregularObserved).toBeNull();expect(sourceRegularIncome({...s,rows:[...s.rows,{...s.rows[0],id:'split',has_split:true}]},'2026-02-01').regular).toBeNull();
 });
 it('compares mapped approved/actual month and annual without invented incomplete amounts or duplicate categories',()=>{
  const row={id:'1',category:'Food',monthly_cap_minor:'10000',annual_cap_minor:'120000',month_actual_minor:'12200',annual_actual_minor:'12200',annual_plan_complete:true,protected:false};
  const scope=validSmartBudgetScope({status:'verified',period_start:'2026-02-01',period_end:'2026-02-28',through:'2026-02-28',rows:[row]})!;
  expect(compareSmartBudget(scope,{'1':'Essentials'},true).result[0].monthActual).toBe(12200n);expect(compareSmartBudget(scope,{'1':'Essentials'},false).result[0].monthActual).toBeNull();expect(compareSmartBudget(scope,{},true).complete).toBe(false);
  expect(validSmartBudgetScope({...scope,rows:[row,{...row,id:'2',category:' food '}]})).toBeNull();
 });
 it('keeps protected savings, essential commitments and emergency target separate',()=>{
  const r=budgetScenarioChecks(allocateIncome(10001n,allocationTemplate),3000n,4000n,2000n,2000n,null);expect(r.protectedShortfall).toBe(500n);expect(r.essentialShortfall).toBe(999n);expect(r.emergencyApproved).toEqual({min:6000n,max:12000n});expect(r.emergencyActual).toBeNull();
  expect(allocationBuckets.length).toBe(6);
 });
});
