import {describe,it,expect} from 'vitest';
import {parseEquivalentGroupPlan} from '../services/exactEquivalentGroupPlan';
const id=(n:number)=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const make=()=>({id:id(1),account_id:id(2),portfolio_id:id(3),anchor_id:id(4),symbol:'SYNTH',expected_cash:'10.25',reference_fx:'3.75',statement_evidence_hash:'d'.repeat(64),events:[1,2].map((n)=>({id:id(n+10),trade_date:'2025-01-01',trade_time:'09:00:00',rank:n,type:'buy',quantity:'2',price:'3.125',cash_sar:'23.4375',source_hash:String(n).repeat(64)})),expected_versions:{[id(21)]:'2025-01-01T00:00:00+00:00',[id(22)]:'2025-01-01T00:00:00+00:00'},groups:[{id:id(31),source_ids:[id(11),id(12)],legacy_ids:[id(21),id(22)]}]});
describe('reviewed equivalent group plan',()=>{
 it('keeps source and legacy sets separate, including same-time economic rows',()=>{const p=make();expect(parseEquivalentGroupPlan(JSON.stringify([p]))).toEqual([p]);});
 it('rejects missing source or legacy member',()=>{const p=make();p.groups[0].legacy_ids.pop();expect(()=>parseEquivalentGroupPlan(JSON.stringify([p]))).toThrow(/multiplicity/);});
 it('rejects group source ID reused or source/legacy overlap',()=>{const p=make();p.groups[0].source_ids=[id(11),id(11)];expect(()=>parseEquivalentGroupPlan(JSON.stringify([p]))).toThrow(/repeated source/);const q=make();q.events[0].id=id(21);expect(()=>parseEquivalentGroupPlan(JSON.stringify([q]))).toThrow(/separate legacy/);});
 it('rejects numeric rather than explicit decimal input',()=>{const p=make();const raw=JSON.stringify([p]).replace('"quantity":"2"','"quantity":2');expect(()=>parseEquivalentGroupPlan(raw)).toThrow(/precise|exact source/);});
 it('rejects mixed currency native symbols in the USD group scope',()=>{const p=make();p.symbol='9988';expect(()=>parseEquivalentGroupPlan(JSON.stringify([p]))).toThrow(/Invalid exact group/);});
});
