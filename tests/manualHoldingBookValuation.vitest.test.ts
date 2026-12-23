import { describe,it,expect } from 'vitest';
import type { Holding } from '../types';
import { effectiveHoldingValueInBookCurrency, effectiveHoldingUnitPriceInBookCurrency, holdingValueEvidenceInBookCurrency } from '../utils/holdingValuation';
const manual = (v: Partial<Holding> = {}): Holding => ({id:'fixture',symbol:'RETIRE1',holdingType:'manual_fund',quantity:2,currentPrice:5400,currentValue:10800,avgCost:5250,zakahClass:'Zakatable',realizedPnL:0,...v});
describe('manual book currency and valuation provenance',()=>{
  it('uses book total in SAR without symbol FX, ignores market quote and rounded unit',()=>{
    const h=manual({currentPrice:5399.99});
    expect(effectiveHoldingValueInBookCurrency(h,'SAR',{RETIRE1:{price:100}},3.75)).toBe(10800);
    expect(effectiveHoldingUnitPriceInBookCurrency(h,'SAR',{},3.75)).toBe(5400);
    expect(holdingValueEvidenceInBookCurrency(h,'SAR',{},3.75).provenance).toBe('stored_value');
    expect(holdingValueEvidenceInBookCurrency(h,'SAR',{},3.75).observedAt).toBeNull();
  });
  it('does not convert USD manual book marks or fallback quantity × unit',()=>{
    const h=manual({currentValue:0,currentPrice:1000,avgCost:950});
    expect(effectiveHoldingValueInBookCurrency(h,'USD',{},3.75)).toBe(2000);
    expect(effectiveHoldingValueInBookCurrency(h,'SAR',{},3.75)).toBe(2000);
    expect(effectiveHoldingUnitPriceInBookCurrency(h,'SAR',{},3.75)).toBe(1000);
  });
  it('legacy zero is not confirmed zero; cost fallback identified',()=>{
    expect(holdingValueEvidenceInBookCurrency(manual({currentValue:0,currentPrice:0,avgCost:250}),'SAR',{},3.75)).toEqual({value:500,provenance:'cost_fallback',observedAt:null});
    expect(holdingValueEvidenceInBookCurrency(manual({currentValue:0,currentPrice:0,avgCost:0}),'SAR',{},3.75)).toEqual({value:0,provenance:'missing',observedAt:null});
  });
  it('keeps the fractional stored NAV unchanged and total authoritative',()=>{
    const h=manual({quantity:1.487958,currentPrice:9.3551,currentValue:13.92,avgCost:9.3551});
    expect(effectiveHoldingValueInBookCurrency(h,'SAR',{},3.75)).toBe(13.92);
    expect(h.currentPrice).toBe(9.3551);
  });
  it('ticker currency routing unchanged',()=>{
    const h=manual({symbol:'AAPL',holdingType:'ticker',quantity:2,avgCost:90});
    expect(effectiveHoldingValueInBookCurrency(h,'SAR',{AAPL:{price:100}},3.75)).toBe(750);
    expect(effectiveHoldingValueInBookCurrency(h,'USD',{AAPL:{price:100}},3.75)).toBe(200);
  });
});
