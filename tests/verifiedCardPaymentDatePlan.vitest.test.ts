import {describe,it,expect} from 'vitest';
import {parseCardDatePlan,parseCardDateReversalPlan,cardDatePreview,sarCents} from '../services/reconciliation/verifiedCardPaymentDatePlan';
const id=(n:number)=>`00000000-0000-4000-8000-${String(n).padStart(12,'0')}`;const ver='2025-01-01T00:00:00.123456Z';
const a=[{id:id(1),balance:'100.0100',expected_updated_at:ver,anchor_id:id(4)},{id:id(2),balance:'-20.00',expected_updated_at:ver,anchor_id:id(5)}];
const g={group_id:id(6),debit_id:id(7),credit_id:id(8),debit_account:id(1),credit_account:id(2),amount:'10.01',bank_amount:'-10.01',card_amount:'10.01',bank_hash:'a'.repeat(64),card_hash:'b'.repeat(64),bank_posted_date:'2025-01-01',card_transaction_date:'2025-01-01',card_posted_date:'2025-01-01',debit_old_date:'2025-01-03',credit_old_date:'2025-01-03',debit_updated_at:ver,credit_updated_at:ver};
const p={p_batch:id(9),p_accounts:a,p_groups:[g]};
describe('reviewed linked payment dates',()=>{
 it('retains exact decimals and previews no current balance delta',()=>{const r=cardDatePreview(parseCardDatePlan(JSON.stringify(p),'2025-12-23'));expect(r.totalPrincipalSar).toBe('10.01');expect(r.cashDeltaSar).toBe('0.00');expect(r.accounts.map(x=>x.unchangedBalance)).toEqual(['100.01','-20.00']);});
 it.each([{card_amount:'10.02'},{card_posted_date:'2025-01-02'},{debit_old_date:'2025-04-01'},{bank_hash:g.card_hash},{amount:10.01}])('rejects unsupported or inexact data',patch=>expect(()=>parseCardDatePlan(JSON.stringify({...p,p_groups:[{...g,...patch}]}),'2025-12-23')).toThrow());
 it('fails closed on incomplete reversal and sub-halalas',()=>{expect(()=>parseCardDateReversalPlan(JSON.stringify({p_batch:id(9),p_reversal:id(10),p_accounts:a,p_expected_versions:{[id(7)]:ver}}))).toThrow();expect(()=>sarCents('1.001')).toThrow();});
});
