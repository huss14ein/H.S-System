import {describe,it,expect} from 'vitest';
import {describeTechnicalConfluence,scopeResearchTechnicalSeries} from '../services/researchTechnicalConfluence';
import type {TaAnalysis,ReviewedTaSeries} from '../services/reviewedTechnicalAnalysis';
const analysis=(trend:string,dowSwing:string,rsi14:string|null='50')=>({trend,dowSwing,rsi14} as TaAnalysis);
const row=(symbol:string,currency:string,id:string,exchange='XNYS')=>({identity:{symbol,currency,security_id:id,exchange_mic:exchange}} as ReviewedTaSeries);
describe('Technical research observations',()=>{
 it('reports conflict without trade signal',()=>expect(describeTechnicalConfluence(analysis('Rising trend observation','Lower highs and lower lows')).label).toBe('Conflicting'));
 it('reports extreme momentum as caution, insufficient history as held',()=>{expect(describeTechnicalConfluence(analysis('Rising trend observation','Higher highs and higher lows','72')).label).toBe('Mixed');expect(describeTechnicalConfluence(analysis('Insufficient history','Higher highs and higher lows')).label).toBe('Insufficient');expect(describeTechnicalConfluence(analysis('Falling trend observation','Lower highs and lower lows')).label).toBe('Aligned');});
 it('does not cross instrument or currency, holds ambiguous identity',()=>{const a=row('NKE','USD','1'),b=row('NKE','SAR','2'),c=row('NKE','USD','3','XNAS');expect(scopeResearchTechnicalSeries([a,b],'NKE','USD')).toEqual([a]);expect(scopeResearchTechnicalSeries([a,c],'NKE','USD')).toEqual([]);expect(scopeResearchTechnicalSeries([a,b],'NKE')).toEqual([]);});
});
