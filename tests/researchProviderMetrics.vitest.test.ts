import {describe,it,expect} from 'vitest';
import {normalizeAnnualResearchMetrics} from '../services/researchProviderMetrics';
const today='2026-12-29';
const raw={symbol:'LCID',series:{annual:{cashFlow:[{period:'2025-12-31',v:-5},{period:'2023-12-31',v:0},{period:'2026-02-30',v:10},{period:'2027-12-31',v:4}]},quarterly:{cashFlow:[{period:'2025-03-31',v:99}]}}};
describe('dated financial observations',()=>{
 it('keeps annual periods, negative/zero and missing-year gap without imputation',()=>expect(normalizeAnnualResearchMetrics(raw,'LCID',today)).toEqual([{key:'cashFlow',rows:[{period:'2025-12-31',value:-5},{period:'2023-12-31',value:0}],gaps:1}]));
 it('holds another ticker and flat series without verified annual basis',()=>{expect(normalizeAnnualResearchMetrics(raw,'TTD',today)).toEqual([]);expect(normalizeAnnualResearchMetrics({symbol:'LCID',series:{cashFlow:raw.series.annual.cashFlow}},'LCID',today)).toEqual([]);});
 it('holds conflicting date and annual ambiguity',()=>expect(normalizeAnnualResearchMetrics({symbol:'LCID',series:{annual:{rev:[{period:'2025-12-31',v:1},{period:'2025-12-31',v:2},{period:'2024-12-31',v:2},{period:'2024-09-30',v:3}]}}},'LCID',today)).toEqual([]));
});
