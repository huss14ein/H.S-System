import {describe,it,expect} from 'vitest';
import {reportEvidenceCoverage} from '../components/reports/ReportCoverageOverview';
import type {SourceRecoveryReport} from '../hooks/useSourceNativeRecovery';
const item=(id:string,valid:boolean,cutoff:string)=>({account_id:id,account_name:id,source_type:'broker',valid,cutoff,hold_reason:'Held evidence'} as SourceRecoveryReport);
describe('dated report coverage',()=>{
 it('holds invalid dates, duplicate scope and reports zero source coverage as no returned entries',()=>{const r=reportEvidenceCoverage([item('a',true,'2026-11-30'),item('b',true,'bad'),item('c',false,'2026-11-30'),item('d',true,'2026-11-30'),item('d',true,'2026-11-30')]);expect(r.available).toBe(1);expect(r.held).toBe(2);expect(r.ambiguous).toBe(2);expect(r.rows.find(x=>x.id==='b')?.cutoff).toBeNull();expect(reportEvidenceCoverage([]).rows).toEqual([]);});
});
