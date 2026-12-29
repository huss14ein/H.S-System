import {rational,decimalRational,addR,subR,mulR,divR,type Rational} from './exactVerifiedRealizedProjection';
import {exactDecisionText,parseDecisionSources,type DecisionSource,type HypotheticalBand,type HypotheticalLimits} from './buySellDecisionSimulator';
type Point={sequence:number;at:string;observed_at:string;price:string;currency:string;session:string;fee:string;tax:string;fx:string|null;other_equities:string|null};
export type ReplaySource={id:string;source_id:string;manifest:{security_id:string;currency:'USD'|'SAR';coverage:'complete_reviewed_sample_schedule';corporate_action_coverage:'reviewed_no_actions_in_interval';opening_at:string;end_at:string;opening_cash:string;expected_sample_times:string[];points:Point[]};financial_posting:false;alert_activation:false};
const z=rational(0n),hundred=rational(100n),cmp=(a:Rational,b:Rational)=>a.n*b.d-b.n*a.d;
const d=(s:unknown)=>{if(typeof s!=='string'||!/^\d{1,18}(\.\d{1,18})?$/.test(s))throw Error('Missing exact decimal');return decimalRational(s)};
const t=(x:string)=>{let v=Date.parse(x);if(!Number.isFinite(v))throw Error('Invalid source time');return v};
export function parseDecisionReplays(x:unknown):ReplaySource[]|null{
 if(!Array.isArray(x))return null;
 try{for(const s of x){const m=s.manifest;if(typeof s.id!=='string'||typeof s.source_id!=='string'||s.financial_posting!==false||s.alert_activation!==false||!['USD','SAR'].includes(m.currency)||m.coverage!=='complete_reviewed_sample_schedule'||m.corporate_action_coverage!=='reviewed_no_actions_in_interval'||!Array.isArray(m.points)||m.points.length<2||m.points.length>366||!Array.isArray(m.expected_sample_times)||m.expected_sample_times.length!==m.points.length)return null;d(m.opening_cash);let prev=t(m.opening_at),obs=prev;for(const [i,p] of m.points.entries()){let at=t(p.at),o=t(p.observed_at);if(p.sequence!==i+1||m.expected_sample_times[i]!==p.at||at<=prev||at<obs||o<at||p.currency!==m.currency||!['regular','pre-market','post-market'].includes(p.session)||d(p.price).n<=0n)return null;d(p.fee);d(p.tax);if(p.other_equities!==null)d(p.other_equities);if(m.currency==='USD'){if(d(p.fx).n<=0n)return null}else if(p.fx!==null)return null;prev=at;obs=o}if(prev!==t(m.end_at))return null;}}catch{return null}return new Set(x.map(s=>s.id)).size===x.length?x as ReplaySource[]:null;
}
type ReplayResult={state:'held'|'theoretical';reason:string;rows:{at:string;action:string;quantity:string;basis:string;cash:string;markedEquity:string;referenceSar:string;fifoPnl:string}[];openingEquity:string;endingEquity:string;change:string;returnPct:string};
export function replayHistoricalDecision(source:DecisionSource|null,replay:ReplaySource|null,bands:HypotheticalBand[],limits:HypotheticalLimits):ReplayResult{
 const held=(reason:string):ReplayResult=>({state:'held',reason,rows:[],openingEquity:'N/A',endingEquity:'N/A',change:'N/A',returnPct:'N/A'});
 if(!source||!replay||!parseDecisionSources([source])||!parseDecisionReplays([replay])||replay.source_id!==source.id)return held('Complete independently reviewed chronological source required.');
 const m=source.manifest,h=replay.manifest;
 if(h.security_id!==m.security_id||h.currency!==m.currency||h.opening_at!==m.quote.source_at||!m.complete_lots||!m.lots||!m.quantity_step)return held('Opening position, lots or source identity differs.');
 try{
 const active=bands.filter(b=>b.enabled).map(b=>({side:b.side,label:b.label,low:d(b.low),high:d(b.high),q:d(b.quantity)}));
 if(active.some(b=>!['buy','sell'].includes(b.side)||b.low.n<=0n||cmp(b.high,b.low)<0n||b.q.n<=0n||divR(b.q,d(m.quantity_step)).d!==1n))return held('Explicit ordered eligible hypothetical bands required.');
 if(!active.length)return held('Enable at least one hypothetical band.');
 const maxq=limits.maxQuantity?d(limits.maxQuantity):null,maxc=limits.maxConcentrationPercent?d(limits.maxConcentrationPercent):null,maxsp=limits.maxNativeBuyCost?d(limits.maxNativeBuyCost):null;
 if(maxc&&cmp(maxc,hundred)>0n)return held('Invalid concentration limit.');
 let q=d(m.position.quantity),basis=mulR(q,d(m.position.average)),cash=d(h.opening_cash),spent=z,pnl=z,stage=0,signal=false;
 const open=addR(cash,mulR(q,d(m.quote.price))),lots=m.lots.map(l=>({q:d(l.quantity),cost:d(l.unitBasis)})),rows:ReplayResult['rows']=[];
 const fund=m.fundamentals,valid=(at:string)=>fund.status==='reviewed_pass'&&!!fund.as_of&&!!fund.valid_until&&t(fund.as_of)<=t(at)&&t(at)<=t(fund.valid_until);
 // Observe a band on a source sample; only the NEXT sample may execute. A gap never implies a fill.
 for(const p of h.points){
 const px=d(p.price),b=active[stage],inside=!!b&&cmp(px,b.low)>=0n&&cmp(px,b.high)<=0n;
 let action='No execution';
 if(b&&signal&&inside&&valid(p.at)){
 const gross=mulR(b.q,px),fees=addR(d(p.fee),d(p.tax));
 if(b.side==='buy'){
 const cost=addR(gross,fees),newq=addR(q,b.q);
 // Verify source position concentration only for same cutoff; no future other-equity marks inferred.
 // Thus historical buys require explicit quantity+cash caps and no unsupported concentration projection.
 if(maxc!==null&&(p.other_equities===null||cmp(mulR(mulR(newq,px),hundred),mulR(addR(mulR(newq,px),d(p.other_equities)),maxc))>0n)){action='Held: contemporaneous concentration unavailable or cap exceeded';}
 else if(maxq&&maxsp&&cmp(newq,maxq)<=0n&&cmp(addR(spent,cost),maxsp)<=0n&&cmp(cost,cash)<=0n){
 cash=subR(cash,cost);spent=addR(spent,cost);q=newq;basis=addR(basis,gross);lots.push({q:b.q,cost:px});action='Theoretical '+b.label;stage++;
 }else action='Held: hypothetical cash or quantity/cost cap';
 }else if(cmp(b.q,q)<=0n&&q.n>0n){
 const net=subR(gross,fees),avg=divR(basis,q);
 let rem=b.q,fifo=z;const next=lots.map(l=>({...l}));for(const l of next){const take=cmp(l.q,rem)<0n?l.q:rem;fifo=addR(fifo,mulR(take,l.cost));l.q=subR(l.q,take);rem=subR(rem,take);if(rem.n===0n)break}
 const gain=subR(net,fifo);
 if(rem.n===0n&&fifo.n>0n&&cmp(net,mulR(avg,b.q))>=0n&&cmp(mulR(gain,hundred),mulR(fifo,rational(20n)))>=0n){
 cash=addR(cash,net);q=subR(q,b.q);basis=subR(basis,mulR(avg,b.q));lots.splice(0,lots.length,...next);pnl=addR(pnl,gain);action='Theoretical '+b.label;stage++;
 }else action='Held: no loss and minimum 20% net FIFO gate';
 }else action='Held: sell exceeds owned quantity';
 }else if(b&&signal&&!inside)action='No fill: next observed quote outside band';
 signal=!!b&&stage<active.length&&action.startsWith('Theoretical')===false&&inside&&valid(p.at);
 const eq=addR(cash,mulR(q,px));rows.push({at:p.at,action,quantity:exactDecisionText(q),basis:exactDecisionText(basis),cash:exactDecisionText(cash),markedEquity:exactDecisionText(eq),referenceSar:exactDecisionText(h.currency==='USD'?mulR(eq,d(p.fx)):eq),fifoPnl:exactDecisionText(pnl)});
 }
 const end=addR(cash,mulR(q,d(h.points[h.points.length-1].price))),change=subR(end,open);
 return {state:'theoretical',reason:'Discrete reviewed samples only; next-sample execution assumption, native fees/tax and reference FX. No intraday path, fill, cash flow, dividend, corporate action, forecast or actual performance assumed. Concentration-limited buys require contemporaneous complete equity marks.',rows,openingEquity:exactDecisionText(open),endingEquity:exactDecisionText(end),change:exactDecisionText(change),returnPct:open.n>0n?exactDecisionText(mulR(divR(change,open),hundred)):'N/A'};
 }catch{return held('Incomplete or invalid exact historical input.')}
}
