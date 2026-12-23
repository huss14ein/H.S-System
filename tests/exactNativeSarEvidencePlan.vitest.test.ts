import {describe,it,expect} from 'vitest';
import {parseNativeSarPlan} from '../services/exactNativeSarEvidencePlan';
const id=(n:number)=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const make=()=>({id:id(1),account_id:id(2),portfolio_id:id(3),anchor_id:id(4),symbol:'9988',isin:'SA00SYNTH001',venue:'SAUDI_EXCHANGE',price_currency:'SAR',cash_currency:'SAR',expected_cash:'10.25',statement_hash:'d'.repeat(64),identity_hash:'e'.repeat(64),events:[{id:id(11),trade_date:'2025-01-01',trade_time:'09:00:00',rank:0,type:'buy',quantity:'2',price:'3.125',cash_sar:'6.25',source_hash:'f'.repeat(64)}],expected_versions:{[id(21)]:'2025-01-01T00:00:00+00:00'},legacy_links:[{source_id:id(11),legacy_id:id(21)}]});
describe('native Saudi source plan',()=>{
 it('requires explicit SAR and separate legacy evidence identities',()=>{const p=make();expect(parseNativeSarPlan(JSON.stringify(p))).toEqual(p);});
 it('rejects currency switches or missing official identity',()=>{const p=make();p.price_currency='USD';expect(()=>parseNativeSarPlan(JSON.stringify(p))).toThrow(/native SAR/);const q=make();q.identity_hash='';expect(()=>parseNativeSarPlan(JSON.stringify(q))).toThrow(/identity/);});
 it('rejects incomplete membership and approximate numeric input',()=>{const p=make();p.legacy_links=[];expect(()=>parseNativeSarPlan(JSON.stringify(p))).toThrow(/coverage/);expect(()=>parseNativeSarPlan(JSON.stringify(make()).replace('"quantity":"2"','"quantity":2'))).toThrow(/native source fact/);});
 it('does not accept USD-symbol or unproven source/legacy identity mapping',()=>{const p=make();p.symbol='SYNTH';expect(()=>parseNativeSarPlan(JSON.stringify(p))).toThrow(/native SAR/);const q=make();q.legacy_links[0].legacy_id=id(99);expect(()=>parseNativeSarPlan(JSON.stringify(q))).toThrow(/incomplete or ambiguous/);});
});
