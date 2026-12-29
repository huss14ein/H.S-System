import {describe,it,expect} from 'vitest';
import {analyzeReviewedTa,parseReviewedTaSeries,taAnalysisAllowed,manualGannReference,legacyCloseOnlyTaNotificationAllowed,type ReviewedTaSeries,type TaBar} from '../services/reviewedTechnicalAnalysis';
import {readFileSync} from 'node:fs';
import {shouldNotifyFibZoneEntry,evaluateFibonacciRetracement,type FibAnalysis} from '../services/fibonacciAnalysis';
const start=Date.parse('2026-01-01T12:00:00Z'),date=(i:number)=>new Date(start+i*86400000).toISOString().replace('.000','');
function series(closes:number[],opts?:{last?:Partial<TaBar>;volume?:number[]}):ReviewedTaSeries{
 const bars=closes.map((p,i):TaBar=>({ordinal:String(i+1),session_date:date(i).slice(0,10),start_at:date(i),end_at:new Date(Date.parse(date(i))+3600000).toISOString().replace('.000',''),closed:true,currency:'USD',security_id:'TEST-IDENTITY',open:String(p),high:String(p+1),low:String(p-1),close:String(p),volume:String(opts?.volume?.[i]??100)}));
 if(opts?.last)Object.assign(bars[bars.length-1],opts.last);
 const cutoff=bars[bars.length-1].end_at,observed=new Date(Date.parse(cutoff)+1000).toISOString().replace('.000','');
 return {id:'00000000-0000-4000-8000-000000000100',digest:'a'.repeat(64),predecessor:null,identity:{symbol:'SYNTH',exchange_mic:'XNAS',security_id:'TEST-IDENTITY',currency:'USD',timezone:'America/New_York',instrument_type:'listed_equity'},interval:'1D',session:'regular',source_kind:'synthetic_test_only',provider:{name:'Synthetic test',source_url:'https://example.invalid'},observed_at:observed,cutoff_at:cutoff,next_expected_complete_at:date(closes.length),adjustment:{price_basis:'unadjusted_no_split_in_scope',volume_basis:'native_reported',effective_through:cutoff.slice(0,10),corporate_actions:[]},bar_count:bars.length,bars,source_complete:true,live_price_claim:false,signal_authority:false,alert_mutation:false,order_mutation:false,financial_posting:false,status:'synthetic_test_only',analysis_allowed:true,source_docs:['native_ohlcv','session_calendar','adjustment_basis'].map((kind,i)=>({kind,sha:String(i+1).repeat(64),source_url:'https://example.invalid'}))};
}
const instant=(s:ReviewedTaSeries)=>Date.parse(s.observed_at)+1;
describe('reviewed native TA source arithmetic',()=>{
 it('calculates exact 20/50 trend, Cutler RSI, ATR and relative volume on ordered complete source',()=>{
  const s=series(Array.from({length:65},(_,i)=>100+i),{volume:Array.from({length:65},(_,i)=>i===64?150:100)});
  expect(parseReviewedTaSeries([s])).toHaveLength(1);
  const a=analyzeReviewedTa(s,instant(s))!;expect(a.trend).toContain('Rising');expect(a.movingAverages).toEqual([{period:20,value:'154.5000',position:'close above'},{period:50,value:'139.5000',position:'close above'}]);expect(a.rsi14).toBe('100.00');expect(a.atr14).toBe('2.0000');expect(a.volumeRatio20).toBe('1.50');expect(a.volumeObservation).toContain('Elevated');expect(a.patterns).toContain('No defined range-break or double-pivot pattern observed');
 });
 it('flat market RSI is neutral and insufficient trend is unavailable',()=>{
  const s=series(Array(21).fill(100));const a=analyzeReviewedTa(s,instant(s))!;expect(a.rsi14).toBe('50.00');expect(a.volumeRatio20).toBe('1.00');expect(a.trend).toContain('Insufficient');expect(a.fib).toBeNull();expect(a.dowSwing).toContain('Insufficient');
 });
 it('observes defined candle shape from actual completed OHLC and confirms no lookahead',()=>{
  const s=series([100,101,100,102,100,101,105,103,100,98,97,90,92,96,103,110,101,99,97,94,95,100],{last:{open:'100',close:'101',high:'101.2',low:'96'}});
  const a=analyzeReviewedTa(s,instant(s))!;expect(a.candle).toContain('Hammer-like lower-wick shape (no reversal confirmation)');expect(a.pivots.every(p=>p.index<=s.bars.length-4)).toBe(true);expect(a.fib).not.toBeNull();
  const pivot=a.pivots[0];expect(manualGannReference(s,a,pivot.index,'0')).toBeNull();expect(manualGannReference(s,a,pivot.index,'0.25')).toMatch(/^\d+\.\d{4}$/);
 });
 it('recognizes double-top-like shape only after confirmed pivots and observed neckline close',()=>{
  const s=series([100,110,120,130,145,170,199,180,160,155,151,149,153,160,180,198,180,165,160,155,148,147,146,145]);
  const a=analyzeReviewedTa(s,instant(s))!;expect(a.patterns.some(p=>p.includes('Double-top-like shape; close below observed intervening trough'))).toBe(true);
 });
 it('held, stale, future, malformed or unaccepted source cannot authorize analytical output',()=>{
  const s=series([100,101,102]);const now=instant(s);
  expect(analyzeReviewedTa({...s,status:'review_ready',analysis_allowed:false},now)).toBeNull();
  const d={...s,source_kind:'provider_native_json' as const,status:'verified_dated_source' as const};expect(taAnalysisAllowed(d,now)).toBe(true);expect(analyzeReviewedTa(d,Date.parse(d.next_expected_complete_at)+1)).toBeNull();
  expect(analyzeReviewedTa({...d,status:'historical_stale_source',analysis_allowed:false},now)).toBeNull();
  expect(analyzeReviewedTa(s,Date.parse(s.observed_at)-1)).toBeNull();
  expect(parseReviewedTaSeries([{...s,signal_authority:true}])).toEqual([]);expect(parseReviewedTaSeries([{...s,bars:s.bars.map((b,i)=>i===1?{...b,currency:'SAR'}:b)}])).toEqual([]);
  expect(parseReviewedTaSeries([{...s,bars:[s.bars[0],s.bars[0],s.bars[2]]}])).toEqual([]);expect(parseReviewedTaSeries([{...s,bars:s.bars.map((b,i)=>i===0?{...b,high:'0.1'}:b)}])).toEqual([]);
 });
 it('legacy close-only cannot send a technical notification; verified market receipt path not replaced',()=>{
  expect(legacyCloseOnlyTaNotificationAllowed()).toBe(false);
  let writes=0;const storage={getItem:()=>null,setItem:()=>{writes++}};
  const hypothetical=evaluateFibonacciRetracement([95,96,97,98,99,100,105,110,115,118,120,115,110,105,100,95,90,85,82,80,82,85,90,95,100,105,108,109],{currentPrice:109}) as FibAnalysis;expect(hypothetical.signal).toBe('in_reversal_zone');
  const notification=legacyCloseOnlyTaNotificationAllowed()&&shouldNotifyFibZoneEntry(hypothetical,'SYNTH',storage);
  expect(notification).toBe(false);expect(writes).toBe(0);
  const w=readFileSync('pages/WatchlistView.tsx','utf8'),h=readFileSync('pages/Investments.tsx','utf8');
  expect(w).toContain('!legacyCloseOnlyTaNotificationAllowed() || !fib || !shouldNotifyFibZoneEntry');
  expect(h).toContain('!legacyCloseOnlyTaNotificationAllowed() || !holding?.symbol || !holdingFibAnalysis');
  expect(w).toContain('Unverified close-only heuristic · no alert authority');expect(h).toContain('Legacy unverified Fib heuristic');
 });
});
