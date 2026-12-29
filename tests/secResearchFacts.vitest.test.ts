import {describe,it,expect} from 'vitest';
import {matchSecTicker,parseSecFacts,secArchiveLink} from '../services/secResearchFacts';
const today='2026-12-29',mapping={'0':{cik_str:123,ticker:'TEST',title:'Synthetic issuer'}},issuer=matchSecTicker(mapping,'TEST')!;
const fact={start:'2024-01-01',end:'2024-12-31',val:100,form:'10-K',fp:'FY',filed:'2025-02-10',accn:'0000000123-25-000001'};
const data=(rows:unknown[])=>({cik:123,entityName:'Synthetic issuer',facts:{'us-gaap':{Revenues:{units:{USD:rows}}}}});
describe('SEC annual filing data import',()=>{
 it('matches exact public ticker/CIK, holds ambiguous or wrong identities',()=>{expect(issuer.cik).toBe('0000000123');expect(matchSecTicker(mapping,'TTD')).toBeNull();expect(matchSecTicker({...mapping,'1':mapping['0']},'TEST')).toBeNull();expect(parseSecFacts({...data([fact]),cik:432},issuer,today)).toEqual([]);});
 it('uses latest same-period annual filing, includes real accession link, never annualizes quarter',()=>{let m=parseSecFacts(data([fact,{...fact,val:110,filed:'2025-03-01',accn:'0000000123-25-000002'},{...fact,start:'2024-09-01',val:200,form:'10-Q'}]),issuer,today)[0];expect(m.observations).toHaveLength(1);expect(m.observations[0].value).toBe('110');expect(secArchiveLink(m.observations[0])).toBe('https://www.sec.gov/Archives/edgar/data/123/000000012325000002/');});
 it('holds conflicting latest values and unsafe unit amounts',()=>{expect(parseSecFacts(data([fact,{...fact,val:101}]),issuer,today)).toEqual([]);expect(parseSecFacts(data([{...fact,val:9007199254740992}]),issuer,today)).toEqual([]);});
});
