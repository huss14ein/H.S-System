import { describe, expect, it } from 'vitest';
import { replayHistoricalAccountSource as replay } from '../services/reconciliation/historicalAccountSourceReplay';
const h=(c:string)=>c.repeat(64);
const input=()=>({
 version:1,accountKind:'checking',currency:'SAR',statementHash:h('a'),from:'2026-01-01',through:'2026-01-31',opening:'100.00',closing:'70.00',
 rows:[
  {ordinal:1,sourceHash:h('b'),printedDate:'2026-01-14',effectiveDate:'2026-01-14',movement:'-10.00',balance:'90.00',linkState:'held'},
  {ordinal:2,sourceHash:h('c'),printedDate:'2026-01-10',effectiveDate:'2026-01-15',movement:'-20.00',balance:'70.00',linkState:'verified_pair'},
 ],
 anchors:[
  {anchorHash:h('d'),observedDate:'2026-01-16',sourceOrdinal:2 as number|null,sourceCutoffDate:'2026-01-15' as string|null,observedBalance:'70.00',generatedLink:'linked'},
  {anchorHash:h('e'),observedDate:'2026-01-17',sourceOrdinal:1 as number|null,sourceCutoffDate:'2026-01-14' as string|null,observedBalance:'90.00',generatedLink:'missing'},
 ],
 mark:{observedDate:'2026-01-31',sourceOrdinal:2 as number|null,postedBalance:'70.01' as string|null,pendingMovement:null as string|null,inclusiveBalance:null as string|null},
});
const run=(v:unknown)=>replay(JSON.stringify(v));
describe('historical account source-only diagnostics',()=>{
 it('replays exact source order independently of observed historical adjustments and links',()=>{
  const r=run(input());
  expect(r).toMatchObject({opening:'100.00',closing:'70.00',debits:'30.00',credits:'0.00',dateAnomalies:1,held:{count:1,absoluteAmount:'10.00'},paired:{count:1,absoluteAmount:'20.00'}});
  expect(r.anchors.map(x=>[x.sourceBalance,x.difference,x.overlapping])).toEqual([['70.00','0.00',false],['90.00','0.00',true]]);
  expect(r.mark?.sourceDifference).toBe('0.01');
 });
 it('refuses incomplete or inconsistent exact amounts, duplicate rows, ordinals and closing',()=>{
  for(const m of [
   (v:ReturnType<typeof input>)=>v.rows[0].balance='90.01',
   (v:ReturnType<typeof input>)=>v.rows[0].movement='-10.001',
   (v:ReturnType<typeof input>)=>v.rows[1].ordinal=1,
   (v:ReturnType<typeof input>)=>v.rows[1].sourceHash=v.rows[0].sourceHash,
   (v:ReturnType<typeof input>)=>v.closing='70.01',
   (v:ReturnType<typeof input>)=>v.anchors[0].sourceCutoffDate='2026-01-14',
   (v:ReturnType<typeof input>)=>v.mark.observedDate='2026-02-01',
  ]){const v=input();m(v);expect(()=>run(v)).toThrow();}
  expect(()=>run({...input(),rawStatement:'forbidden'})).toThrow();
  expect(()=>run({...input(),opening:100})).toThrow();
  expect(()=>run({...input(),accountKind:['checking']})).toThrow();
  expect(()=>replay('not-json sensitive contents')).toThrow('Invalid source manifest JSON.');
 });
 it('does not infer unmatched anchors or current source from matching amounts alone',()=>{
  const v=input();v.anchors[0].sourceOrdinal=null;v.anchors[0].sourceCutoffDate=null;v.mark.sourceOrdinal=null;
  const r=run(v);expect(r.anchors[0]).toMatchObject({sourceBalance:null,difference:null});expect(r.mark?.sourceDifference).toBeNull();
 });
 it('separates credit posted, pending, inclusive and refuses fabricated posted amount',()=>{
  const v=input();v.accountKind='credit';v.mark.postedBalance=null;v.mark.pendingMovement='-30.00';v.mark.inclusiveBalance='-100.00';
  expect(run(v).mark).toMatchObject({postedBalance:null,pendingMovement:'-30.00',inclusiveBalance:'-100.00',sourceDifference:null,pendingConsistency:'not_evaluable'});
  v.mark.postedBalance='-70.00';expect(run(v).mark?.pendingConsistency).toBe('verified_arithmetic');
  v.mark.inclusiveBalance='-100.01';expect(()=>run(v)).toThrow('does not equal');
 });
 it('keeps exact integer cents above Number range',()=>{
  const v=input();v.opening='9007199254740992.99';v.closing='9007199254740962.99';v.rows[0].balance='9007199254740982.99';v.rows[1].balance=v.closing;
  expect(run(v).closing).toBe(v.closing);
 });
});
