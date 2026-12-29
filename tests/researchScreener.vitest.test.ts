import {describe,it,expect} from 'vitest';
import {evaluateResearchScreener,parseResearchTickerList,sortResearchScreen} from '../services/researchScreener';
const today='2026-12-29',period='2025-12-31';
const names=[{symbol:'A',annual:[{key:'roe',rows:[{period,value:12}],gaps:0}]},{symbol:'B',annual:[{key:'roe',rows:[{period,value:0}],gaps:0}]},{symbol:'C',annual:[{key:'roe',rows:[{period:'2025-09-30',value:80}],gaps:0}]}];
describe('source-dated research comparison',()=>{
 it('does not compare a different fiscal period or missing observation',()=>expect(evaluateResearchScreener(names,[{key:'roe',operator:'min',threshold:'10',period}],false,today).map(r=>r.status)).toEqual(['match','non-match','unassessed']));
 it('requires source-specific Sharia status, never infers status',()=>expect(evaluateResearchScreener(names,[{key:'roe',operator:'min',threshold:'10',period}],true,today).map(r=>r.status)).toEqual(['unassessed','non-match','unassessed']));
 it('sorts only comparable observations within evidence-status groups',()=>{let r=evaluateResearchScreener(names,[{key:'roe',operator:'min',threshold:'0',period}],false,today);expect(sortResearchScreen(r,'roe · '+period,'asc').map(x=>x.symbol)).toEqual(['B','A','C']);expect(sortResearchScreen(r,'roe · '+period,'desc').map(x=>x.symbol)).toEqual(['A','B','C']);});
 it('validates direct public ticker list only and deduplicates',()=>{expect(parseResearchTickerList('NKE, TTD NKE')).toEqual(['NKE','TTD']);expect(parseResearchTickerList('https://test')).toBeNull();expect(parseResearchTickerList('')).toBeNull();});
});
