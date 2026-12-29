import type {TaAnalysis,ReviewedTaSeries} from './reviewedTechnicalAnalysis';
export type TechnicalConfluence={label:'Aligned'|'Conflicting'|'Mixed'|'Insufficient';details:string};
export function describeTechnicalConfluence(a:TaAnalysis):TechnicalConfluence{
 const trend=a.trend.startsWith('Rising trend')?'up':a.trend.startsWith('Falling trend')?'down':null;
 const swing=a.dowSwing==='Higher highs and higher lows'?'up':a.dowSwing==='Lower highs and lower lows'?'down':null;
 if(!trend||!swing){
  const insufficient=a.trend.startsWith('Insufficient')||a.dowSwing.startsWith('Insufficient');
  return {label:insufficient?'Insufficient':'Mixed',details:'Moving-average trend and confirmed swing sequence do not establish a common directional observation.'};
 }
 if(trend!==swing)return {label:'Conflicting',details:'Moving-average trend and confirmed swings point in opposite directions. No combined directional signal inferred.'};
 if(a.rsi14!==null&&((trend==='up'&&Number(a.rsi14)>=70)||(trend==='down'&&Number(a.rsi14)<=30)))return {label:'Mixed',details:'Trend and swing align, but RSI is at an extreme. This is a caution, not proof of reversal.'};
 return {label:'Aligned',details:'Moving-average trend and confirmed swing sequence point in the same direction. This does not establish probability, target, or recommendation.'};
}
export function scopeResearchTechnicalSeries(rows:ReviewedTaSeries[],symbol?:string,currency?:string){
 if(!symbol&&!currency)return rows;
 if(!symbol||!currency)return [];
 const matched=rows.filter(r=>r.identity.symbol.toUpperCase()===symbol.toUpperCase()&&r.identity.currency===currency);
 const identities=new Set(matched.map(r=>r.identity.exchange_mic+'|'+r.identity.security_id));
 return identities.size===1?matched:[];
}
