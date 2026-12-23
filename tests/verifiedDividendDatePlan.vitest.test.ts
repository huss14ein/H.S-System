import {expect,it} from 'vitest';
import {parseVerifiedDividendDatePlan} from '../services/verifiedDividendDatePlan';
const id=(n:number)=>String(n).padStart(8,'0')+'-1111-1111-1111-111111111111';
const row={id:id(5),source_hash:'a'.repeat(64),old_date:'2023-05-03',posted_date:'2023-05-02',symbol:'FIXTURE',currency:'USD',amount:'0.123456789123456789',source_fx:'3.75',source_amount_sar:'0.46296295921296295875',expected_updated_at:'2023-05-03T00:00:00.123456+00:00'};
const plan={p_batch:id(1),p_account:id(2),p_portfolio:id(3),p_anchor:id(4),p_balance:'123.456789000000000001',p_rows:[row]};
const parse=(x:unknown)=>parseVerifiedDividendDatePlan(JSON.stringify(x),'2023-06-01');
it('preserves exact decimal strings and microsecond timestamp without conversion',()=>expect(parse(plan)).toEqual(plan));
it('rejects numeric, non-finite or malformed amounts and invisible extra fields',()=>{
 for(const invalid of [0.123456789123456789,'NaN','Infinity','1e-10','1.00000000000000000000000000000000000000001'])expect(()=>parse({...plan,p_rows:[{...row,amount:invalid}]})).toThrow();
 expect(()=>parse({...plan,p_rows:[{...row,source_amount_sar:'0.46296295921296295874'}]})).toThrow();
 expect(()=>parse({...plan,p_rows:[{...row,new_amount:'1'}]})).toThrow();
 expect(()=>parse({...plan,p_balance:123.45})).toThrow();
});
it('rejects duplicate identities, same/future/invalid dates, and missing precise version',()=>{
 expect(()=>parse({...plan,p_rows:[row,{...row,source_hash:'b'.repeat(64)}]})).toThrow('Duplicate');
 for(const posted_date of ['2023-05-03','2023-06-02','2023-02-30','2023-03-01'])expect(()=>parse({...plan,p_rows:[{...row,posted_date}]})).toThrow();
 expect(()=>parse({...plan,p_rows:[{...row,expected_updated_at:'2023-05-03T00:00:00.1234567Z'}]})).toThrow();
});
