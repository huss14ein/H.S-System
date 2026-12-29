import {describe,it,expect} from 'vitest';
import {validateThesisReview,matchThesisEntry,reviewContentId,type ThesisReviewDraft} from '../services/researchThesisReview';
const d:ThesisReviewDraft={symbol:'NKE',currency:'USD',reportDate:'2026-12-20',source:'Synthetic filing',thesis:'Profitability recovery',risks:'Margin pressure',invalidation:'Material sustained deterioration',decision:'weakened',metric:'Margin',priorDate:'2026-09-20',prior:'10.25',current:'9.15',unit:'percentage points'};
const today='2026-12-29';
describe('versioned source review',()=>{
 it('compares exact comparable values and renders owner judgment separately',()=>{const r=validateThesisReview(d,today)!;expect(r.change).toBe('-1.1');expect(r.body).toContain('Owner assessment: weakened');});
 it('holds invalid date, source, or incomplete metric pair',()=>{for(const patch of [{source:''},{reportDate:'2027-01-01'},{prior:''},{priorDate:'2026-12-20'},{decision:'' as const}])expect(validateThesisReview({...d,...patch},today)).toBeNull();});
 it('rejects other owners, instruments and currencies',()=>{let r=validateThesisReview(d,today)!;let row={id:'one',user_id:'owner',symbol:'NKE',entry_type:'research-thesis-review',body:r.body,tags:r.tags,created_at:'2026-12-29T01:00:00Z'};expect(matchThesisEntry(row,'owner','NKE','USD')).not.toBeNull();expect(matchThesisEntry(row,'another','NKE','USD')).toBeNull();expect(matchThesisEntry(row,'owner','TTD','USD')).toBeNull();expect(matchThesisEntry(row,'owner','NKE','SAR')).toBeNull();});
 it('same reviewed content and identity create same retry ID while another owner differs',async()=>{let r=validateThesisReview(d,today)!;expect(await reviewContentId('a','NKE',r.body,r.tags)).toBe(await reviewContentId('a','NKE',r.body,r.tags));expect(await reviewContentId('a','NKE',r.body,r.tags)).not.toBe(await reviewContentId('b','NKE',r.body,r.tags));});
});
