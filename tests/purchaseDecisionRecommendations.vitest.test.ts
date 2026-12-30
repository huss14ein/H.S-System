import {describe,it,expect} from 'vitest';
import {evaluatePurchaseAlternatives,parsePurchaseMoney} from '../services/purchaseDecisionRecommendations';
const base={purchaseMinor:25000,refundableMinor:5000,alternativeMinor:10000,monthlyRemaining:20000,annualRemaining:50000,requiresMonthly:true,availableUnprotectedCash:18000,futureCycleMinor:30000};
describe('purchase decision alternatives',()=>{
 it('compares alternatives, exact maximum and future review',()=>{
  const r=evaluatePurchaseAlternatives(base);expect(r.rows.map(x=>[x.code,x.verdict])).toEqual([['original','over_budget'],['alternative','within_verified_caps'],['lower_cost','within_verified_caps'],['defer','future_review']]);expect(r.maxNow).toBe(13000);expect(r.rows[1].cashAfter).toBe(3000);
 });
 it('never approves on missing evidence or source caps',()=>{
  const r=evaluatePurchaseAlternatives({...base,annualRemaining:null,availableUnprotectedCash:null,purchaseMinor:100});expect(r.rows[0].verdict).toBe('held');expect(r.maxNow).toBeNull();
 });
 it('enforces annual limit even with monthly room',()=>expect(evaluatePurchaseAlternatives({...base,purchaseMinor:5000,annualRemaining:4000}).rows[0].verdict).toBe('over_budget'));
 it('distinguishes refundable deposit from expense, including shortage',()=>expect(evaluatePurchaseAlternatives({...base,purchaseMinor:15000,refundableMinor:5000}).rows[0]).toMatchObject({verdict:'cash_shortfall',monthlyAfter:5000,cashAfter:-2000}));
 it('parses exact halalas without float rounding',()=>{expect(parsePurchaseMoney('12.34')).toBe(1234);expect(parsePurchaseMoney('0.1')).toBe(10);expect(parsePurchaseMoney('1.001')).toBeNull();expect(parsePurchaseMoney('-1')).toBeNull()});
});
