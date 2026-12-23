import {describe,it,expect} from 'vitest';
import {parseExactClosedMonetaryBatch,parseExactClosedMonetaryReversal} from '../services/exactClosedMonetaryPlan';
const id=(n:number)=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const buy=id(4),sell=id(5),batch=id(10),anchor=id(7),fixed='2024-03-01T12:00:00.123456+00:00';
const plan={id:id(1),account_id:id(2),portfolio_id:id(3),anchor_id:anchor,expected_cash:'100.125',symbol:'FIX',events:[
 {id:buy,trade_date:'2024-03-01',trade_time:'12:00:00',rank:0,type:'buy',quantity:'1',price:'1.234567',cash_sar:'4.62962625',source_hash:'a'.repeat(64)},
 {id:sell,trade_date:'2024-03-01',trade_time:'12:01:00',rank:1,type:'sell',quantity:'1',price:'2',cash_sar:'7.5',source_hash:'b'.repeat(64)}
],expected_versions:{[buy]:fixed,[sell]:fixed},reference_fx:'3.75',statement_evidence_hash:'c'.repeat(64),prior_audit_id:null,
expected_changes:[{id:buy,old_price:'1.2345670000000001',old_gross:'1.2345670000000001',new_price:'1.234567',new_gross:'1.234567'}],
expected_lots:[{id:id(6),source_transaction_id:buy,quantity_remaining:'1',cost_per_share:'1.234567',acquisition_date:'2024-03-01'}],expected_old_realized:'0.7654'};
const valid={batch_id:batch,plans:[plan]};
describe('exact private reviewed closed monetary plans',()=>{
 it('preserves all string decimals and original versions without transforming money',()=>expect(parseExactClosedMonetaryBatch(JSON.stringify(valid))).toEqual(valid));
 it('rejects missing, numeric, NaN, malformed and duplicate monetary rows',()=>{
  for(const c of [{...plan.expected_changes[0],old_gross:1.234567},{...plan.expected_changes[0],new_price:'NaN'},{...plan.expected_changes[0],id:id(98)}]){
   expect(()=>parseExactClosedMonetaryBatch(JSON.stringify({...valid,plans:[{...plan,expected_changes:[c]}]}))).toThrow();
  }
  expect(()=>parseExactClosedMonetaryBatch(JSON.stringify({...valid,plans:[{...plan,expected_changes:[plan.expected_changes[0],plan.expected_changes[0]]}]}))).toThrow();
  expect(()=>parseExactClosedMonetaryBatch(JSON.stringify({...valid,plans:[{...plan,expected_lots:[{...plan.expected_lots[0],acquisition_date:'2024-02-30'}]}]}))).toThrow();
  expect(()=>parseExactClosedMonetaryBatch(JSON.stringify({...valid,plans:[{...plan,expected_lots:[{...plan.expected_lots[0],source_transaction_id:id(99)}]}]}))).toThrow();
 });
 it('requires a distinct reversal UUID, exact anchor amount and expected unique symbols',()=>{
 const rev={batch_id:batch,reversal_id:id(11),anchor_id:anchor,expected_cash:'100.125',expected_symbols:['FIX']};
 expect(parseExactClosedMonetaryReversal(JSON.stringify(rev))).toEqual(rev);
 expect(()=>parseExactClosedMonetaryReversal(JSON.stringify({...rev,expected_cash:100.125}))).toThrow();
 expect(()=>parseExactClosedMonetaryReversal(JSON.stringify({...rev,reversal_id:batch}))).toThrow();
 expect(()=>parseExactClosedMonetaryReversal(JSON.stringify({...rev,expected_symbols:['FIX','FIX']}))).toThrow();
 });
});
