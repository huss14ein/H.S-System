// Pure exact what-if arithmetic. No source, settings, order, scheduler or financial writes.
import {rational,decimalRational,addR,subR,mulR,divR,type Rational} from './exactVerifiedRealizedProjection';
export type DecisionManifest={symbol:string;security_id:string;currency:'SAR'|'USD';basis_policy:'gross_native_wac_fifo';position:{quantity:string;average:string;as_of:string;confirmed_unchanged_through_quote?:boolean};quote:{price:string;currency:'SAR'|'USD';provider:string;source_at:string;observed_at:string;kind:'independently_verified_market_quote';session:string;is_open:boolean};complete_lots:boolean;lots:ReadonlyArray<{id:string;quantity:string;unitBasis:string;acquisitionDate:string;rank:number|null;nativeCurrency:string}>|null;quantity_step?:string|null;fundamentals:{status:'reviewed_pass'|'reviewed_hold'|'missing';as_of?:string;valid_until?:string;review_summary?:string};concentration:{complete_native_equities:true;as_of:string;equities_total:string;other_equities_value:string}|null;fx:{pair:'USD/SAR';rate:string;as_of:string}|null;fee_reference:{fee:string;tax:string;currency:'SAR'|'USD';as_of:string}|null};
export type DecisionSource={id:string;state:'fresh_independently_reviewed_source'|'historical_only_book_changed'|'historical_only_quote_stale_or_closed';fresh_until:string;server_at:string;manifest:DecisionManifest;financial_posting:false;alert_activation:false;aggregate_roi_authority:false};
export type HypotheticalBand={label:string;enabled:boolean;side:'buy'|'sell';low:string;high:string;execution:string;quantity:string;fee:string;tax:string};
export type HypotheticalLimits={maxQuantity:string;maxConcentrationPercent:string;maxNativeBuyCost:string};
const z=rational(0n),hundred=rational(100n),twenty=rational(20n);
const cmp=(a:Rational,b:Rational)=>a.n*b.d-b.n*a.d;
const same=(a:Rational,b:Rational)=>cmp(a,b)===0n;
const dec=(s:unknown):s is string=>typeof s==='string'&&/^\d{1,18}(\.\d{1,18})?$/.test(s);
const ts=(v:unknown):v is string=>typeof v==='string'&&Number.isFinite(Date.parse(v));
function r(s:string):Rational{if(!dec(s))throw Error('Explicit nonnegative exact decimal required');return decimalRational(s)}
const min=(a:Rational,b:Rational)=>cmp(a,b)<0n?a:b;
export function exactDecisionText(a:Rational|null):string{
 if(a===null)return 'N/A';let d=a.d,k=0;while(d%2n===0n){d/=2n;k++}let j=0;while(d%5n===0n){d/=5n;j++}const scale=Math.max(k,j);if(d!==1n||scale>24)return a.n.toString()+'/'+a.d.toString()+' (exact)';
 const sign=a.n<0n?'-':'',n=a.n<0n?-a.n:a.n,scaled=(n*10n**BigInt(scale))/a.d;if(!scale)return sign+scaled.toString();const w=scaled.toString().padStart(scale+1,'0');return sign+w.slice(0,-scale)+'.'+w.slice(-scale).replace(/0+$/,'');
}
export function parseDecisionSources(raw:unknown):DecisionSource[]|null{
 if(!Array.isArray(raw))return null;
 try{for(const s of raw){const m=s?.manifest,q=m?.quote,p=m?.position,f=m?.fundamentals;if(!s||typeof s.id!=='string'||!['fresh_independently_reviewed_source','historical_only_book_changed','historical_only_quote_stale_or_closed'].includes(s.state)||!ts(s.fresh_until)||!ts(s.server_at)||s.financial_posting!==false||s.alert_activation!==false||s.aggregate_roi_authority!==false||!m||!['USD','SAR'].includes(m.currency)||typeof m.symbol!=='string'||typeof m.security_id!=='string'||m.basis_policy!=='gross_native_wac_fifo'||!dec(p?.quantity)||!dec(p?.average)||!ts(p?.as_of)||!dec(q?.price)||q.currency!==m.currency||q.kind!=='independently_verified_market_quote'||!ts(q.source_at)||!ts(q.observed_at)||typeof q.provider!=='string'||typeof q.session!=='string'||typeof q.is_open!=='boolean'||r(p.quantity).n<=0n||r(p.average).n<=0n||r(q.price).n<=0n||Date.parse(p.as_of)>Date.parse(q.source_at)||Date.parse(q.source_at)>Date.parse(q.observed_at)||Date.parse(q.observed_at)>Date.parse(s.server_at)||Date.parse(p.as_of)<Date.parse(q.source_at)&&p.confirmed_unchanged_through_quote!==true||!['reviewed_pass','reviewed_hold','missing'].includes(f?.status)||typeof m.complete_lots!=='boolean')return null;
 if(f.status!=='missing'&&(!ts(f.as_of)||!ts(f.valid_until)||Date.parse(f.as_of)>Date.parse(q.source_at)||Date.parse(f.valid_until)<Date.parse(f.as_of)||typeof f.review_summary!=='string'))return null;
 if(m.quantity_step!=null&&(!dec(m.quantity_step)||r(m.quantity_step).n<=0n))return null;
 if(m.complete_lots){if(!Array.isArray(m.lots)||new Set(m.lots.map((l:any)=>l.id)).size!==m.lots.length)return null;let total=z,lastDate='',lastRank:number|null=null;for(const l of m.lots){if(typeof l.id!=='string'||!dec(l.quantity)||!dec(l.unitBasis)||r(l.quantity).n<=0n||!/^\d{4}-\d{2}-\d{2}$/.test(l.acquisitionDate)||l.acquisitionDate<lastDate||l.nativeCurrency!==m.currency||(l.rank!==null&&!Number.isSafeInteger(l.rank))||l.acquisitionDate===lastDate&&(l.rank===null||lastRank===null||l.rank<=lastRank))return null;total=addR(total,r(l.quantity));lastDate=l.acquisitionDate;lastRank=l.rank}if(!same(total,r(p.quantity)))return null;}else if(m.lots!==null)return null;
 if(m.concentration!==null&&(!m.concentration.complete_native_equities||m.concentration.as_of!==q.source_at||!dec(m.concentration.equities_total)||!dec(m.concentration.other_equities_value)||!same(r(m.concentration.equities_total),addR(mulR(r(p.quantity),r(q.price)),r(m.concentration.other_equities_value)))))return null;
 if(m.fx!==null&&(m.currency!=='USD'||m.fx.pair!=='USD/SAR'||!dec(m.fx.rate)||r(m.fx.rate).n<=0n||!ts(m.fx.as_of)||Date.parse(m.fx.as_of)>Date.parse(q.source_at)))return null;
 if(m.fee_reference!==null&&(!dec(m.fee_reference.fee)||!dec(m.fee_reference.tax)||m.fee_reference.currency!==m.currency||!ts(m.fee_reference.as_of)||Date.parse(m.fee_reference.as_of)>Date.parse(q.source_at)))return null;
 }}catch{return null;}return new Set(raw.map(s=>s.id)).size===raw.length?raw as DecisionSource[]:null;
}
export type DecisionStage={label:string;side:'buy'|'sell';state:'hypothetical_review_only'|'held'|'historical_only'|'invalid';reason:string;quantityAfter:string;averageAfter:string;cashNative:string;referenceSar:string;fifoNetProfit:string;fifoReturnPct:string;remainingGrossUnrealized:string;concentrationPct:string;averageDirection:string;sourceWithinBand:boolean|null;nativeBasis:string;};
export type DecisionProjection={state:'source_unavailable'|'current_source_stale'|'hypothetical_only'|'historical_only';sourceValue:string;sourceConcentration:string;stages:DecisionStage[];note:string;financialPosting:false;alertActivation:false};
export function projectBuySellScenario(source:DecisionSource|null,bands:HypotheticalBand[],limits:HypotheticalLimits,mode:'current'|'historical',serverNowMs:number):DecisionProjection{
 const note='Scenario only. All enabled stages are assumed at the explicitly entered prices and in listed order; no fill, forecast, return, order, alert or budget change is implied.';
 const empty=(state:DecisionProjection['state']):DecisionProjection=>({state,sourceValue:'N/A',sourceConcentration:'N/A',stages:[],note,financialPosting:false,alertActivation:false});
 if(!source||!parseDecisionSources([source]))return empty('source_unavailable');
 const m=source.manifest,sourceAge=serverNowMs-Date.parse(m.quote.source_at),observationAge=serverNowMs-Date.parse(m.quote.observed_at),positionAge=serverNowMs-Date.parse(m.position.as_of),fresh=source.state==='fresh_independently_reviewed_source'&&m.quote.is_open&&m.quote.session!=='closed'&&sourceAge>=0&&sourceAge<=120000&&observationAge>=0&&observationAge<=120000&&positionAge>=0&&positionAge<=86400000&&serverNowMs<=Date.parse(source.fresh_until)&&serverNowMs>=Date.parse(source.server_at)-1000;
 if(mode==='current'&&!fresh)return empty('current_source_stale');
 let quantity=r(m.position.quantity),avg=r(m.position.average),basis=mulR(quantity,avg),spent=z;
 const quote=r(m.quote.price),other=m.concentration?r(m.concentration.other_equities_value):null;
 const slots=m.lots?.map(l=>({q:r(l.quantity),cost:r(l.unitBasis)}))??null;
 const concentration=(q:Rational,p:Rational):Rational|null=>{if(other===null)return null;const v=mulR(q,p),total=addR(other,v);return total.n>0n?mulR(divR(v,total),hundred):null};
 const originalValue=mulR(quantity,quote),originalConcentration=concentration(quantity,quote);
 const f=m.fundamentals,fundOK=f.status==='reviewed_pass'&&!!f.valid_until&&Date.parse(f.valid_until)>=Date.parse(m.quote.source_at)&&(mode==='historical'||Date.parse(f.valid_until)>=serverNowMs);
 const stageList:DecisionStage[]=[];let invalid=false,priorHeld=false;
 const fail=(b:HypotheticalBand,why:string):DecisionStage=>({label:b.label,side:b.side,state:'invalid',reason:why,quantityAfter:'N/A',averageAfter:'N/A',cashNative:'N/A',referenceSar:'N/A',fifoNetProfit:'N/A',fifoReturnPct:'N/A',remainingGrossUnrealized:'N/A',concentrationPct:'N/A',averageDirection:'N/A',sourceWithinBand:null,nativeBasis:'N/A'});
 for(const b of bands.filter(x=>x.enabled).slice(0,8)){
  if(invalid){stageList.push(fail(b,'An earlier enabled stage is incomplete or invalid; no later sequence assumed.'));continue;}
  try{
   if(!['buy','sell'].includes(b.side))throw Error('Unsupported side');
   const low=r(b.low),high=r(b.high),price=r(b.execution),q=r(b.quantity),fee=r(b.fee),tax=r(b.tax);
   if(low.n<=0n||high.n<=0n||q.n<=0n||price.n<=0n||cmp(low,high)>0n||cmp(price,low)<0n||cmp(price,high)>0n)throw Error('Enter positive ordered band, execution price inside it, positive quantity and explicit fees/tax.');
   if(q.n*1000000n%q.d!==0n)throw Error('Quantity precision exceeds six decimal places.');
   const within=cmp(quote,low)>=0n&&cmp(quote,high)<=0n,oldAvg=quantity.n>0n?avg:null,gross=mulR(q,price),charges=addR(fee,tax);
   let cash:Rational,profit:Rational|null=null,ret:Rational|null=null,lossGate=false,avgDir='Unchanged',reason:string[]=[];
   if(b.side==='buy'){
    const cost=addR(gross,charges);cash=subR(z,cost);spent=addR(spent,cost);quantity=addR(quantity,q);basis=addR(basis,gross);avg=divR(basis,quantity);
    if(slots)slots.push({q,cost:price});avgDir=oldAvg===null?'First hypothetical basis':cmp(avg,oldAvg)<0n?'Lowers weighted average':cmp(avg,oldAvg)>0n?'Raises weighted average':'Unchanged';
    const maxq=limits.maxQuantity? r(limits.maxQuantity):null,maxc=limits.maxConcentrationPercent?r(limits.maxConcentrationPercent):null,maxsp=limits.maxNativeBuyCost?r(limits.maxNativeBuyCost):null;
    if(maxc&&cmp(maxc,hundred)>0n)throw Error('Hypothetical concentration maximum cannot exceed 100%.');
    if(!maxq||!maxc||!maxsp)reason.push('Enter hypothetical quantity, concentration and cumulative buy-cost limits.');
    else {if(cmp(quantity,maxq)>0n)reason.push('Hypothetical position quantity limit exceeded.');if(cmp(spent,maxsp)>0n)reason.push('Hypothetical cumulative buy-cost limit exceeded.');const c=concentration(quantity,price);if(c===null)reason.push('Complete concentration source unavailable.');else if(cmp(c,maxc)>0n)reason.push('Hypothetical concentration limit exceeded.');}
   }else{
    if(cmp(q,quantity)>0n||oldAvg===null)throw Error('Sell quantity exceeds hypothetical owned quantity.');
    cash=subR(gross,charges);if(cash.n<0n)throw Error('Fees/tax exceed gross sell value.');
    if(slots){let remaining=q,fifo=z;for(const l of slots){const used=min(l.q,remaining);fifo=addR(fifo,mulR(used,l.cost));l.q=subR(l.q,used);remaining=subR(remaining,used);if(remaining.n===0n)break;}if(remaining.n!==0n)throw Error('FIFO source lots incomplete.');profit=subR(cash,fifo);ret=fifo.n>0n?mulR(divR(profit,fifo),hundred):null;}
    quantity=subR(quantity,q);basis=subR(basis,mulR(oldAvg,q));avg=quantity.n>0n?divR(basis,quantity):z;avgDir=quantity.n>0n?'Remains unchanged':'No remaining holding';
    lossGate=profit===null||ret===null||profit.n<0n||cmp(cash,mulR(oldAvg,q))<0n||cmp(ret,twenty)<0n;
    if(lossGate)reason.push(profit===null?'Exact FIFO net gain unavailable; no sell review.':'Sell gate held: no loss and minimum 20% net FIFO profit, including average-cost protection.');
   }
   const c=concentration(quantity,price),unreal=subR(mulR(quantity,price),basis);
   if(!m.quantity_step||divR(q,r(m.quantity_step)).d!==1n)reason.push('Quantity step not supported by reviewed source.');
   if(!fundOK)reason.push('Fundamental review missing, adverse or expired; arithmetic is not a recommendation.');
   if(priorHeld)reason.push('An earlier hypothetical stage is held; no later sequence eligibility.');
   if(!within)reason.push('Dated source quote is outside this hypothetical band; crossing not inferred.');
   const state=mode==='historical'?'historical_only':reason.length?'held':'hypothetical_review_only';if(state==='held')priorHeld=true;
   stageList.push({label:b.label,side:b.side,state,reason:mode==='historical'?['Historical as-of scenario only; no backtest outcome or action.',...reason].join(' '):reason.length?reason.join(' '):'Hypothetical thresholds satisfied; independent human review still required, never a trade or alert.',quantityAfter:exactDecisionText(quantity),averageAfter:quantity.n>0n?exactDecisionText(avg):'N/A',cashNative:exactDecisionText(cash),referenceSar:m.currency==='USD'&&m.fx?exactDecisionText(mulR(cash,r(m.fx.rate))):m.currency==='SAR'?exactDecisionText(cash):'N/A',fifoNetProfit:exactDecisionText(profit),fifoReturnPct:exactDecisionText(ret),remainingGrossUnrealized:exactDecisionText(unreal),concentrationPct:exactDecisionText(c),averageDirection:avgDir,sourceWithinBand:within,nativeBasis:exactDecisionText(basis)});
  }catch(e){invalid=true;stageList.push(fail(b,e instanceof Error?e.message:'Incomplete source scenario'))}
 }
 return {state:mode==='historical'?'historical_only':'hypothetical_only',sourceValue:exactDecisionText(originalValue),sourceConcentration:exactDecisionText(originalConcentration),stages:stageList,note,financialPosting:false,alertActivation:false};
}
