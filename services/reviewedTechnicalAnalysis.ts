/** Descriptive analysis only. Exact source decimals retained; BigInt arithmetic.
 * Derived display values are rounded only when shown. No order, alert or live-price authority.
 */
export type TaBar={ordinal:string;session_date:string;start_at:string;end_at:string;currency:string;security_id:string;closed:true;open:string;high:string;low:string;close:string;volume:string;zero_volume_confirmed?:true};
export type TaIdentity={symbol:string;exchange_mic:string;security_id:string;currency:string;timezone:string;instrument_type:string};
export type TaDocument={kind:string;sha:string;source_url:string};
export type ReviewedTaSeries={id:string;digest:string;predecessor:string|null;identity:TaIdentity;interval:'1D'|'15m'|'1h';session:'regular'|'pre_market'|'after_hours';source_kind:'provider_native_json'|'synthetic_test_only';provider:{name:string;source_url:string};observed_at:string;cutoff_at:string;next_expected_complete_at:string;adjustment:{price_basis:string;volume_basis:string;effective_through:string;corporate_actions:unknown[]};bar_count:number;bars:TaBar[];source_complete:true;live_price_claim:false;signal_authority:false;alert_mutation:false;order_mutation:false;financial_posting:false;status:'review_ready'|'synthetic_test_only'|'historical_stale_source'|'verified_dated_source';analysis_allowed:boolean;source_docs:TaDocument[]};
const PX=100000000n;
const positive=(s:unknown):s is string=>typeof s==='string'&&/^\d{1,12}(\.\d{1,8})?$/.test(s)&&scaled(s)>0n;
const integer=(s:unknown):s is string=>typeof s==='string'&&/^\d{1,18}$/.test(s);
const timestamp=(s:unknown):s is string=>typeof s==='string'&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(s)&&Number.isFinite(Date.parse(s))&&new Date(s).toISOString().replace('.000','')===s;
const uid=(s:unknown):s is string=>typeof s==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(s);
export function scaled(s:string):bigint{const [a,b='']=s.split('.');return BigInt(a)*PX+BigInt(b.padEnd(8,'0'));}
const abs=(x:bigint)=>x<0n?-x:x;
const max=(...x:bigint[])=>x.reduce((a,b)=>a>b?a:b);
const min=(...x:bigint[])=>x.reduce((a,b)=>a<b?a:b);
const sum=(x:bigint[])=>x.reduce((a,b)=>a+b,0n);
const lastOf=<T>(a:T[]):T|undefined=>a[a.length-1];
function rounded(n:bigint,d:bigint,dp:number):string{
 if(d<=0n)return 'N/A';const f=10n**BigInt(dp),v=(abs(n)*f*2n+d)/(2n*d),s=(v/f).toString(),tail=dp?'.'+(v%f).toString().padStart(dp,'0'):'';return(n<0n&&v!==0n?'-':'')+s+tail;
}
const price=(n:bigint,d=1n)=>rounded(n,d*PX,4);
const ratio=(n:bigint,d:bigint,dp=2)=>rounded(n,d,dp);
export function parseReviewedTaSeries(value:unknown):ReviewedTaSeries[]{
 if(!Array.isArray(value))return [];
 return value.filter((x):x is ReviewedTaSeries=>{
  if(!x||!uid(x.id)||typeof x.digest!=='string'||!/^[0-9a-f]{64}$/.test(x.digest)||!(x.predecessor===null||uid(x.predecessor))
   ||x.source_complete!==true||x.live_price_claim!==false||x.signal_authority!==false||x.alert_mutation!==false||x.order_mutation!==false||x.financial_posting!==false
   ||!x.identity||typeof x.identity.symbol!=='string'||typeof x.identity.security_id!=='string'||typeof x.identity.exchange_mic!=='string'||typeof x.identity.currency!=='string'||typeof x.identity.timezone!=='string'
   ||!['1D','15m','1h'].includes(x.interval)||!['regular','pre_market','after_hours'].includes(x.session)||!['provider_native_json','synthetic_test_only'].includes(x.source_kind)||!['review_ready','synthetic_test_only','historical_stale_source','verified_dated_source'].includes(x.status)
   ||typeof x.analysis_allowed!=='boolean'||(x.status==='synthetic_test_only'&&x.source_kind!=='synthetic_test_only')||(x.status==='verified_dated_source'&&x.source_kind!=='provider_native_json')
   ||!x.provider||typeof x.provider.name!=='string'||typeof x.provider.source_url!=='string'||!x.provider.source_url.startsWith('https://')
   ||!timestamp(x.observed_at)||!timestamp(x.cutoff_at)||!timestamp(x.next_expected_complete_at)||Date.parse(x.cutoff_at)>Date.parse(x.observed_at)||Date.parse(x.next_expected_complete_at)<=Date.parse(x.observed_at)
   ||!x.adjustment||!['split_adjusted_to_cutoff','unadjusted_no_split_in_scope'].includes(x.adjustment.price_basis)||!Array.isArray(x.adjustment.corporate_actions)||!Array.isArray(x.bars)||x.bar_count!==x.bars.length||x.bars.length<1||x.bars.length>520||!Array.isArray(x.source_docs)||x.source_docs.length!==3)return false;
  if((x.adjustment.price_basis==='split_adjusted_to_cutoff'&&x.adjustment.volume_basis!=='split_adjusted_consistent')||(x.adjustment.price_basis==='unadjusted_no_split_in_scope'&&(x.adjustment.volume_basis!=='native_reported'||x.adjustment.corporate_actions.length!==0)))return false;
  let prev=0;
  for(const [n,b] of x.bars.entries()){
   if(!b||b.ordinal!==String(n+1)||b.closed!==true||b.currency!==x.identity.currency||b.security_id!==x.identity.security_id||!timestamp(b.start_at)||!timestamp(b.end_at)||Date.parse(b.start_at)>=Date.parse(b.end_at)||(prev&&Date.parse(b.start_at)<prev)||!positive(b.open)||!positive(b.high)||!positive(b.low)||!positive(b.close)||!integer(b.volume)||(BigInt(b.volume)===0n&&b.zero_volume_confirmed!==true))return false;
   const o=scaled(b.open),h=scaled(b.high),l=scaled(b.low),c=scaled(b.close);if(h<max(o,l,c)||l>min(o,h,c))return false;prev=Date.parse(b.end_at);
  }
  return x.bars[x.bars.length-1]?.end_at===x.cutoff_at;
 });
}
export function taAnalysisAllowed(s:ReviewedTaSeries,now=Date.now()):boolean{
 if(!s.analysis_allowed||!Number.isFinite(now)||Date.parse(s.observed_at)>now)return false;
 if(s.source_kind==='synthetic_test_only')return s.status==='synthetic_test_only'&&now<=Date.parse(s.next_expected_complete_at);
 return s.status==='verified_dated_source'&&now<=Date.parse(s.next_expected_complete_at);
}
type BarValue={t:TaBar;o:bigint;h:bigint;l:bigint;c:bigint;v:bigint};
type Pivot={index:number;kind:'high'|'low';price:bigint;date:string};
export type TaPivotDisplay={index:number;kind:'high'|'low';price:string;date:string};
export type TaAnalysis={
 count:number;lastClose:string;trend:string;movingAverages:{period:number;value:string;position:string}[];rsi14:string|null;atr14:string|null;volumeRatio20:string|null;volumeObservation:string;
 candle:string[];patterns:string[];rollingSupport:string|null;rollingResistance:string|null;support:TaPivotDisplay|null;resistance:TaPivotDisplay|null;
 dowSwing:string;fib:{direction:'up'|'down';start:TaPivotDisplay;end:TaPivotDisplay;levels:{ratio:string;price:string}[]} |null;pivots:TaPivotDisplay[];
};
function bars(s:ReviewedTaSeries):BarValue[]{return s.bars.map(t=>({t,o:scaled(t.open),h:scaled(t.high),l:scaled(t.low),c:scaled(t.close),v:BigInt(t.volume)}));}
function pivotsOf(b:BarValue[],window=3):Pivot[]{
 const out:Pivot[]=[];
 for(let i=window;i<b.length-window;i++){
  const peers=b.slice(i-window,i+window+1).filter((_,j)=>j!==window);
  const h=peers.every(z=>b[i].h>z.h),l=peers.every(z=>b[i].l<z.l);
  // An outside bar can be both extrema; ambiguous pivot is not an ordered swing.
  if(h!==l)out.push({index:i,kind:h?'high':'low',price:h?b[i].h:b[i].l,date:b[i].t.end_at});
 }
 return out;
}
const pd=(p:Pivot):TaPivotDisplay=>({index:p.index,kind:p.kind,price:price(p.price),date:p.date});
function moving(b:BarValue[],n:number,end=b.length):bigint|null{return end>=n?sum(b.slice(end-n,end).map(z=>z.c)):null;}
export function analyzeReviewedTa(s:ReviewedTaSeries,now=Date.now()):TaAnalysis|null{
 if(!taAnalysisAllowed(s,now))return null;
 const b=bars(s),n=b.length,last=b[n-1],prev=b[n-2],pc=last.c;
 const movingAverages=[20,50,200].flatMap(period=>{const m=moving(b,period);return m===null?[]:[{period,value:price(m,BigInt(period)),position:pc*BigInt(period)>m?'close above':pc*BigInt(period)<m?'close below':'equal'}];});
 let trend='Insufficient history for 20/50 trend (55 complete bars required)';
 const ma20=moving(b,20),ma50=moving(b,50),prior20=moving(b,20,n-5),prior50=moving(b,50,n-5);
 if(ma20!==null&&ma50!==null&&prior20!==null&&prior50!==null){
  trend=ma20*50n>ma50*20n&&ma20>prior20&&ma50>prior50&&pc*20n>ma20?'Rising trend observation (SMA20/SMA50 aligned, rising over 5 bars)':ma20*50n<ma50*20n&&ma20<prior20&&ma50<prior50&&pc*20n<ma20?'Falling trend observation (SMA20/SMA50 aligned, falling over 5 bars)':'Mixed or range-like moving-average observation';
 }
 let rsi14:string|null=null,atr14:string|null=null;
 if(n>=15){let g=0n,l=0n,tr=0n;for(let i=n-14;i<n;i++){const delta=b[i].c-b[i-1].c;if(delta>0n)g+=delta;else l-=delta;tr+=max(b[i].h-b[i].l,abs(b[i].h-b[i-1].c),abs(b[i].l-b[i-1].c));}rsi14=g+l===0n?'50.00':ratio(g*100n,g+l);atr14=price(tr,14n);}
 let volumeRatio20:string|null=null,volumeObservation='Insufficient previous 20 complete volume bars';
 if(n>=21){const prior=sum(b.slice(n-21,n-1).map(z=>z.v));if(prior>0n){const numerator=last.v*20n;volumeRatio20=ratio(numerator,prior);volumeObservation=numerator*2n>=prior*3n?'Elevated relative to prior 20-bar mean (≥1.5×)':numerator*2n<=prior?'Subdued relative to prior 20-bar mean (≤0.5×)':'Within defined prior-volume band';}else volumeObservation='Prior mean volume is zero; relative volume unavailable';}
 const candle:string[]=[],span=last.h-last.l,body=abs(last.c-last.o),upper=last.h-max(last.o,last.c),lower=min(last.o,last.c)-last.l;
 if(span===0n)candle.push('Flat closed bar');else{
  if(body*10n<=span)candle.push('Doji-like: body ≤10% of range');
  if(body>0n&&lower>=2n*body&&upper<=body)candle.push('Hammer-like lower-wick shape (no reversal confirmation)');
  if(body>0n&&upper>=2n*body&&lower<=body)candle.push('Shooting-star-like upper-wick shape (no reversal confirmation)');
 }
 if(prev){if(prev.c<prev.o&&last.c>last.o&&last.o<=prev.c&&last.c>=prev.o)candle.push('Bullish body engulfing shape');if(prev.c>prev.o&&last.c<last.o&&last.o>=prev.c&&last.c<=prev.o)candle.push('Bearish body engulfing shape');}
 if(!candle.length)candle.push('No defined candle shape on last closed bar');
 const piv=pivotsOf(b),hs=piv.filter(z=>z.kind==='high'),ls=piv.filter(z=>z.kind==='low');
 const support=ls.filter(z=>z.price<=pc).sort((a,c)=>a.price===c.price?c.index-a.index:a.price>c.price?-1:1)[0]??null;
 const resistance=hs.filter(z=>z.price>=pc).sort((a,c)=>a.price===c.price?c.index-a.index:a.price<c.price?-1:1)[0]??null;
 let rollingSupport:string|null=null,rollingResistance:string|null=null;const patterns:string[]=[];
 if(n>=21){const prev20=b.slice(n-21,n-1);const low=min(...prev20.map(z=>z.l)),high=max(...prev20.map(z=>z.h));rollingSupport=price(low);rollingResistance=price(high);
  if(pc>high)patterns.push('Closing break above prior 20-bar observed range');if(pc<low)patterns.push('Closing break below prior 20-bar observed range');}
 let dowSwing='Insufficient confirmed swing highs and lows';
 if(hs.length>=2&&ls.length>=2){const [h0,h1]=hs.slice(-2),[l0,l1]=ls.slice(-2);dowSwing=h1.price>h0.price&&l1.price>l0.price?'Higher highs and higher lows':h1.price<h0.price&&l1.price<l0.price?'Lower highs and lower lows':'Mixed confirmed swing sequence';}
 // Double top needs only two highs and one intervening confirmed trough;
 // double bottom requires the symmetric evidence, independently of Dow.
 if(hs.length>=2){const [h0,h1]=hs.slice(-2);if(abs(h1.price-h0.price)*100n<=max(h1.price,h0.price)){const neck=lastOf(ls.filter(z=>z.index>h0.index&&z.index<h1.index));if(neck&&neck.price<min(h0.price,h1.price))patterns.push(pc<neck.price?'Double-top-like shape; close below observed intervening trough':'Double-top-like shape; neckline break not observed');}}
 if(ls.length>=2){const [l0,l1]=ls.slice(-2);if(abs(l1.price-l0.price)*100n<=max(l1.price,l0.price)){const neck=lastOf(hs.filter(z=>z.index>l0.index&&z.index<l1.index));if(neck&&neck.price>max(l0.price,l1.price))patterns.push(pc>neck.price?'Double-bottom-like shape; close above observed intervening peak':'Double-bottom-like shape; neckline break not observed');}}
 if(!patterns.length)patterns.push('No defined range-break or double-pivot pattern observed');
 let fib:TaAnalysis['fib']=null;const end=lastOf(piv);
 if(end){const start=lastOf(piv.filter(z=>z.index<end.index&&z.kind!==end.kind));
  if(start&&abs(end.price-start.price)*100n>=start.price*3n){
   const span=abs(end.price-start.price),direction=end.kind==='high'?'up':'down';
   const ratios=[['23.6%',236n],['38.2%',382n],['50% midpoint',500n],['61.8%',618n],['78.6%',786n]] as const;
   fib={direction,start:pd(start),end:pd(end),levels:ratios.map(([label,r])=>({ratio:label,price:price(end.price*1000n+(direction==='up'?-span*r:span*r),1000n)}))};
  }}
 return{count:n,lastClose:last.t.close,trend,movingAverages,rsi14,atr14,volumeRatio20,volumeObservation,candle,patterns,rollingSupport,rollingResistance,support:support?pd(support):null,resistance:resistance?pd(resistance):null,dowSwing,fib,pivots:piv.map(pd)};
}
/** User-supplied price per complete bar; a reference line, not a prediction or geometric chart angle. */
export function manualGannReference(s:ReviewedTaSeries,analysis:TaAnalysis,anchorIndex:number,pricePerBar:string):string|null{
 if(!positive(pricePerBar))return null;
 const p=analysis.pivots.find(z=>z.index===anchorIndex);if(!p)return null;
 const source=s.bars[anchorIndex];if(!source)return null;
 const anchor=scaled(p.kind==='high'?source.high:source.low),move=scaled(pricePerBar)*BigInt(s.bars.length-1-anchorIndex),value=p.kind==='high'?anchor-move:anchor+move;
 return value>0n?price(value):null;
}

/** Legacy day-index/close caches intentionally lack native OHLCV, independent
 * identity/calendar/split authority and a verified current receipt. No legacy
 * technical alert can be justified from that data. Separate verified market
 * receipt alert service remains unchanged. */
export function legacyCloseOnlyTaNotificationAllowed():false{return false;}
