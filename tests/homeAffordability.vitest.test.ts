import {describe,it,expect} from 'vitest';
import {amortizeHome,homeAffordability,type HomeAssumptions} from '../services/homeAffordability';
const input:HomeAssumptions={property:'240000',cash:'50000',emergencyReserve:'10000',down:'30000',purchaseFees:'1000',financeCashFees:'500',financeAddedFees:'1200',annualRate:'0',stressRate:'12',term:'120',horizon:'24',ageYears:'35',ageMonths:'2',retirementYears:'44',retirementMonths:'0',monthlyNet:'5000',fixedLiving:'1000',variableLiving:'500',otherMonthlyDebt:'200',annualCosts:'12000',protectedSavings:'800',ownerFixed:'100',ownerVariable:'50',rent:'1500',rentFees:'200',rentDeposit:'1000',delayMonths:'12',delayPrice:'230000',delayFees:'1000',delaySavings:'1000',incomeStress:'10',costStress:'20',rateKind:'variable'};
const source={floor:80000n,knownDue:10000n,coverageHeld:true};
describe('exact hypothetical home affordability',()=>{
 it('amortizes zero and positive rates with exact rounded interest and principal conservation',()=>{
 const zero=amortizeHome(10001n,0n,3);expect(zero.rows.map(x=>x.payment)).toEqual([3334n,3334n,3333n]);const loan=amortizeHome(21120000n,1200n,120);expect(loan.rows[0].interest).toBe(211200n);expect(loan.rows.reduce((s,x)=>s+x.principal,0n)).toBe(21120000n);expect(loan.total).toBe(21120000n+loan.totalInterest);expect(loan.rows.at(-1)?.balance).toBe(0n);
 });
 it('compares cash, finance, delay, rent with separate deposit, source due once, exact annual reserve and payoff age',()=>{
 const r=homeAffordability(input,source);expect(r.spendable).toBe(4000000n);expect(r.principal).toBe(21120000n);expect(r.loan.payment).toBe(176000n);expect(r.loan.peakPayment).toBe(176000n);expect(r.peakFinanceAfter).toBe(-41000n);expect(r.delayFeasibleUnderEnteredCashflow).toBe(false);expect(r.totalFinancePaid).toBe(24270000n);expect(r.remainingLoanAtHorizon).toBe(16896000n);expect(r.annualReserve).toBe(100000n);expect(r.financeAfterRetirement).toBe(true);expect(r.options.find(x=>x.key==='finance')?.finalAge).toBe(542);expect(r.options.find(x=>x.key==='finance')?.monthlyAfter).toBe(-41000n);expect(r.options.find(x=>x.key==='finance')?.knownCycleAfter).toBe(-51000n);expect(r.options.find(x=>x.key==='finance')?.commonOutlay).toBe(7734000n);expect(r.options.find(x=>x.key==='rent')?.commonOutlay).toBe(3620000n);expect(r.options.find(x=>x.key==='delay')?.monthlyAfter).toBe(-20000n);expect(r.cashAtDelay).toBe(5080000n);expect(r.delayPurchaseGap).toBe(18020000n);expect(r.stress.payment>r.loan.payment).toBe(true);
 });
 it('holds unknowns, refuses reducing protection, and treats annual remainder and stress as explicit scenario only',()=>{
 expect(()=>homeAffordability({...input,protectedSavings:'799.99'},source)).toThrow(/protected savings/);
 expect(()=>homeAffordability({...input,rent:''},source)).toThrow(/explicit exact/);
 expect(()=>homeAffordability({...input,annualRate:'4',stressRate:'3'},source)).toThrow(/Stress rate/);
 const r=homeAffordability({...input,annualCosts:'12000.01',retirementYears:'33'},source);expect(r.annualReserve).toBe(100001n);expect(r.roundReserve).toBe(11n);expect(r.sourceCoverageHeld).toBe(true);expect(r.financeAfterRetirement).toBe(true);
 });
});
