import {describe,expect,it} from 'vitest';
import {exactBillMinor,billMinorDisplay,isExpectedOnlyRecurringExpense} from '../services/recurringBillObservation';
import {readFileSync} from 'node:fs';
describe('source-linked monthly bill expectation',()=>{
 it('does not round or invent a cent',()=>{expect(exactBillMinor('32.17')).toBe('3217');expect(exactBillMinor('0.01')).toBe('1');expect(billMinorDisplay('3217','SAR')).toBe('32.17 SAR');for(const x of ['0','1.005','-1','NaN','1e2'])expect(()=>exactBillMinor(x)).toThrow();});
 it('ordinary recurring expenses remain expected-only; income and transfers retain prior behavior',()=>{expect(isExpectedOnlyRecurringExpense({type:'expense',category:'Utilities'})).toBe(true);expect(isExpectedOnlyRecurringExpense({type:'expense',category:'Transfer'})).toBe(false);expect(isExpectedOnlyRecurringExpense({type:'income',category:'Salary'})).toBe(false);});
 it('all three legacy auto application paths exclude ordinary expense templates',()=>{const s=readFileSync('context/DataContext.tsx','utf8');expect(s).toContain('!rule.enabled||isExpectedOnlyRecurringExpense(rule)');expect(s).toContain('!(r.addManually === true) && !isExpectedOnlyRecurringExpense(r)');});
});
