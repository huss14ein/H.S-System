import Decimal from 'decimal.js';

const D = Decimal.clone({ precision: 50, rounding: Decimal.ROUND_HALF_UP });
const input = (v: string): Decimal | null => /^-?\d{1,15}(?:\.\d{1,12})?$/.test(v.trim()) ? new D(v.trim()) : null;
export type EquityValuationMethod = 'fcfe' | 'earnings_multiple';
export type ResearchValuationCase = { label: 'Bear' | 'Base' | 'Bull'; basePerShare: string; growthPercent: string; discountPercent: string; terminalGrowthPercent: string; multiple: string };
export type ResearchValuationInput = { method: EquityValuationMethod; currency: 'USD' | 'SAR'; price: string; quoteDate: string; quoteSource: string; financialDate: string; financialSource: string; horizon: string; cases: readonly ResearchValuationCase[] };
export type ResearchValuationResult = {label: ResearchValuationCase['label']; fairValue: string; marginOfSafetyPercent: string; upsidePercent: string};
const validDay = (v: string, today: string) => /^\d{4}-\d{2}-\d{2}$/.test(v) && v <= today && Number.isFinite(Date.parse(v)) && new Date(v).toISOString().slice(0,10) === v;
function validRef(v:string) { return v.trim().length > 0 && v.length <= 1000 && !/^\s*(javascript|data):/i.test(v); }
function format(x:Decimal){return x.toFixed(4);}
export function evaluateResearchFairValue(x: ResearchValuationInput, today: string): {rows:ResearchValuationResult[];reason?:string} {
 const unavailable = (reason:string) => ({ rows: [], reason });
 if (!['USD','SAR'].includes(x.currency) || !['fcfe','earnings_multiple'].includes(x.method)) return unavailable('Unsupported currency or valuation method.');
 const price=input(x.price);
 if (!price?.gt(0) || !validDay(x.quoteDate,today) || !validDay(x.financialDate,today) || x.financialDate>x.quoteDate || !validRef(x.quoteSource) || !validRef(x.financialSource)) return unavailable('Enter dated price and financial evidence references in the same native currency.');
 if (!/^([1-9]|10)$/.test(x.horizon)) return unavailable('Forecast horizon must be 1–10 whole years.');
 if(x.cases.length!==3 || x.cases.map(c=>c.label).join(',')!=='Bear,Base,Bull') return unavailable('Include Bear, Base and Bull cases.');
 const horizon=Number(x.horizon), rows:ResearchValuationResult[]=[];
 const rawValues:Decimal[]=[];
 for(const c of x.cases){
  const base=input(c.basePerShare),growth=input(c.growthPercent),discount=input(c.discountPercent),terminal=input(c.terminalGrowthPercent),multiple=input(c.multiple);
  if(!base?.gt(0)||growth===null||growth.lte(-100)||growth.gt(100))return unavailable(c.label+': positive base per share and growth greater than −100% and no more than 100% required.');
  if(!discount?.gt(0)||discount.gt(100))return unavailable(c.label+': discount rate must be above zero and no more than 100%.');
  const g=growth.div(100),d=discount.div(100);
  let fair=new D(0);
  if(x.method==='fcfe'){
   if(terminal===null||terminal.lte(-100)||terminal.gte(discount))return unavailable(c.label+': terminal growth must be below the discount rate and above −100%.');
   const t=terminal.div(100);
   for(let i=1;i<=horizon;i++) fair=fair.add(base.mul(g.add(1).pow(i)).div(d.add(1).pow(i)));
   const next=base.mul(g.add(1).pow(horizon)).mul(t.add(1));
   fair=fair.add(next.div(d.sub(t)).div(d.add(1).pow(horizon)));
  }else{
   if(!multiple?.gt(0)||multiple.gt(100))return unavailable(c.label+': positive earnings multiple up to 100× required.');
   fair=base.mul(g.add(1).pow(horizon)).mul(multiple).div(d.add(1).pow(horizon));
  }
  if(!fair.isFinite()||!fair.gt(0))return unavailable(c.label+': no valid positive value.');
  rawValues.push(fair);
  rows.push({label:c.label,fairValue:format(fair),marginOfSafetyPercent:fair.sub(price).div(fair).mul(100).toFixed(2),upsidePercent:fair.sub(price).div(price).mul(100).toFixed(2)});
 }
 if(rawValues[0].gt(rawValues[1])||rawValues[1].gt(rawValues[2]))return unavailable('Bear, Base and Bull values are not in ascending order; revise the assumptions.');
 return {rows};
}
