import {describe,it,expect} from 'vitest';
import {attachFinnhubQuoteEvidence,verifiedUsMarketObservation,evaluateVerifiedQuoteAlerts,type AlertCrossingState} from '../services/verifiedQuoteAlerts';
import {isQuoteFresh} from '../services/quotePriceCache';
import type {PriceAlert} from '../types';
const t=Date.parse('2026-05-01T15:30:00Z');
const a:PriceAlert={id:'alert',user_id:'owner',symbol:'AAPL',targetPrice:100,currency:'USD',status:'active',createdAt:'2026-04-01'};
const session=(now=t)=>verifiedUsMarketObservation({exchange:'US',session:'regular',isOpen:true,holiday:null},now);
function quote(price:number,at:number,source=true,key='AAPL'){
 const row={price,change:0,changePercent:0};if(source)attachFinnhubQuoteEvidence(row,key,key,{c:price,t:at/1000});return row;
}
const evaluate=(rows:Record<string,ReturnType<typeof quote>>,prior:AlertCrossingState=new Map(),now=t,alerts=[a],owner:string|null='owner',market=session(now))=>evaluateVerifiedQuoteAlerts(alerts,rows,prior,owner,market,now);
describe('verified source-only native quote alert crossing',()=>{
 it('first sample silent, second distinct ordered fresh source crosses once',()=>{
  const p=evaluate({AAPL:quote(99,t)});expect(p.triggered).toEqual([]);
  const crossing=evaluate({AAPL:quote(100,t+1000)},p.state,t+1000);expect(crossing.triggered).toEqual([{...a,status:'triggered'}]);
  expect(evaluate({AAPL:quote(101,t+2000)},crossing.state,t+2000).triggered).toEqual([]);
 });
 it('cached or simulated result never triggers; fake fallback prior cannot initialize',()=>{
  const p=evaluate({AAPL:quote(99,t,false)});expect(p.state.size).toBe(0);
  const q=evaluate({AAPL:quote(99,t)});const gap=evaluate({AAPL:{...quote(101,t+1000)}},q.state,t+1000);expect(gap.triggered).toEqual([]);expect(gap.state.size).toBe(0);expect(evaluate({AAPL:quote(101,t+2000)},gap.state,t+2000).triggered).toEqual([]);
 });
 it('reject current zero/previous close and missing time',()=>{
  const r=quote(101,t,false);attachFinnhubQuoteEvidence(r,'AAPL','AAPL',{c:0,t:t/1000});
  expect(evaluate({AAPL:r}).state.size).toBe(0);
  attachFinnhubQuoteEvidence(r,'AAPL','AAPL',{c:101});expect(evaluate({AAPL:r}).state.size).toBe(0);
 });
 it('blocks future, stale, repeated, old source and previous session',()=>{
  const p=evaluate({AAPL:quote(99,t)});
  for(const [now,at] of [[t+1000,t+2000],[t+200000,t],[t+1000,t],[t+1000,t-1000]])expect(evaluate({AAPL:quote(101,at)},p.state,now).triggered).toEqual([]);
  const after=verifiedUsMarketObservation({exchange:'US',session:'post-market',isOpen:true,holiday:null},t+1000);
  expect(evaluate({AAPL:quote(101,t+1000)},p.state,t+1000,[a],'owner',after).triggered).toEqual([]);
  expect(isQuoteFresh({...quote(10,t),fetchedAt:Date.now()+100000})).toBe(false);
 });
 it('explicit source market evidence required; closed, unknown, missing and holidays fail',()=>{
  for(const raw of [{exchange:'US',session:'regular',isOpen:true},{exchange:'US',session:'closed',isOpen:false,holiday:null},{exchange:'US',session:'regular',isOpen:true,holiday:'Holiday'},{session:'regular',isOpen:true,holiday:null}])expect(verifiedUsMarketObservation(raw,t)).toBeNull();
  const p=evaluate({AAPL:quote(99,t)});expect(evaluate({AAPL:quote(101,t+1000)},p.state,t+1000,[a],'owner',null).triggered).toEqual([]);
 });
 it('reject currency ambiguity, wrong owner, incompatible symbol, duplicate IDs and conflicting identity',()=>{
  const p=evaluate({AAPL:quote(99,t)}),rows={AAPL:quote(101,t+1000)};
  for(const alerts of [[{...a,currency:'SAR' as const}],[{...a,currency:undefined}],[{...a,user_id:'other'}],[a,a]])expect(evaluate(rows,p.state,t+1000,alerts).triggered).toEqual([]);
  expect(evaluate(rows,p.state,t+1000,[a],null).triggered).toEqual([]);
  expect(evaluate({'AAPL.SR':rows.AAPL},p.state,t+1000).triggered).toEqual([]);
  expect(evaluate({...rows,aapl:quote(102,t+1000)},p.state,t+1000).triggered).toEqual([]);
 });
});
