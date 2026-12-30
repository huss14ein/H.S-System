import {describe,it,expect} from 'vitest';
import {missingEnvelopeRegistrations} from '../services/transactionBudgetRegistration';
const rows=[{category:'Transportation'},{category:'Annual Vacation'},{category:' transportation '},{category:'Personal'}];
describe('explicit factual expense without fabricated budget',()=>{
 it('shows only actually registered missing owner envelopes, never first annual category',()=>{
  expect(missingEnvelopeRegistrations(rows,['Annual Vacation'],true,false,false)).toEqual(['Personal','Transportation']);
 });
 it.each([[false,false,false],[true,true,false],[true,false,true]])('no broader categories for restricted, active or held policy', (owner,active,held)=>{
  expect(missingEnvelopeRegistrations(rows,['Annual Vacation'],owner,active,held)).toEqual([]);
 });
});
