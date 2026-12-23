import {expect,it} from 'vitest';
import {parseExactExecutionEvidencePlan} from '../services/exactExecutionEvidencePlan';
const id=(n:number)=>String(n).padStart(8,'0')+'-1111-1111-1111-111111111111';
const e={id:id(5),trade_date:'2023-04-14',trade_time:'09:00:00',rank:0,type:'buy',quantity:'0.123456789123456789',price:'1.001',cash_sar:'0.463425922172175921',source_hash:'a'.repeat(64)};
const p={id:id(1),account_id:id(2),portfolio_id:id(3),anchor_id:id(4),expected_cash:'39.000000000000000001',symbol:'FIXA',events:[e],expected_versions:{[e.id]:'2023-04-14T01:02:03.123456+00:00'},reference_fx:'3.75',statement_evidence_hash:'1'.repeat(64),prior_audit_id:null};
it('preserves decimal strings and full versions',()=>expect(parseExactExecutionEvidencePlan(JSON.stringify([p]))).toEqual([p]));
it('rejects numbers or added fields, incomplete versions and duplicate source evidence across symbols',()=>{
 for(const v of [{...p,events:[{...e,quantity:0.123}]},{...p,expected_versions:{}},{...p,events:[{...e,estimatedFee:'1'}]},{...p,expected_cash:'NaN'}])expect(()=>parseExactExecutionEvidencePlan(JSON.stringify([v]))).toThrow();
 expect(()=>parseExactExecutionEvidencePlan(JSON.stringify([p,{...p,id:id(6),symbol:'FIXB'}]))).toThrow('duplicate');
});
