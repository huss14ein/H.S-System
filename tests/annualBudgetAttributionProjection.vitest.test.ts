import React from 'react';
import {renderToStaticMarkup} from 'react-dom/server';
import {describe,it,expect} from 'vitest';
import type {FinancialData,Account,Budget,Transaction} from '../types';
import {projectAnnualBudgetAttributions,type AnnualAllocation} from '../services/annualBudgetAttributionProjection';
import AnnualAttributionBudgetSummary from '../components/AnnualAttributionBudgetSummary';
import BudgetCardMetricsBlocks from '../components/BudgetCardMetricsBlocks';
import {monthlyAnnualBudgetDisplayEvidence} from '../services/budgetCardMetrics';
const user='synthetic-owner',day=28;
const acct={id:'bank',user_id:user,name:'Synthetic bank',type:'Checking',balance:100,currency:'SAR'} as Account;
const budget=(id:string,year:number,category='Travel',limit=1000):Budget=>({id,user_id:user,category,year,month:1,period:'yearly',limit});
const tx=(id:string,date:string,amount:number,category='Travel',status:Transaction['status']='Approved'):Transaction=>({id,user_id:user,date,amount,type:'expense',category:'Synthetic expense',budgetCategory:category,status,description:'Synthetic receipt',accountId:'bank'});
const old=tx('old','2025-12-29',-200.12);
const other=tx('other','2026-06-10',-35.33);
const a=tx('a','2026-12-28',-94.19);
const b=tx('b','2026-12-30',-0.81);
const rej=tx('rejected','2026-12-10',-999,'Travel','Rejected');
const rows=(overrides:Partial<AnnualAllocation>[]=[]):AnnualAllocation[]=>[a,b].map((t,i)=>({transaction_id:t.id,target_budget_id:'oldbudget',actual_date:t.date,actual_fiscal_year:2027,target_fiscal_year:2026,source_category:'Travel',target_category:'Travel',amount_minor:String(-Math.round(t.amount*100)),state:'active',revision:1,reason:'Owner review',...overrides[i]}));
const fixture=(overrides:Partial<FinancialData>={})=>({accounts:[acct],transactions:[old,other,a,b,rej],budgets:[budget('oldbudget',2026),budget('newbudget',2027)],...overrides}) as FinancialData;
const project=(r:AnnualAllocation[]|null=rows(),d=fixture())=>projectAnnualBudgetAttributions(r,d,user,day);
describe('annual envelope attribution projection',()=>{
 it('applies multiple inbound/outbound allocations exactly once without modifying transaction dates or cash',()=>{
  const d=fixture(),before=JSON.stringify(d),p=project(rows(),d);
  expect(p.status).toBe('recorded');
  expect(p.summaries).toEqual([
   {year:2026,category:'Travel',capMinor:100000,chronologicalMinor:23545,incomingMinor:9500,outgoingMinor:0,adjustedMinor:33045,recordedRemainderMinor:66955},
   {year:2027,category:'Travel',capMinor:100000,chronologicalMinor:9500,incomingMinor:0,outgoingMinor:9500,adjustedMinor:0,recordedRemainderMinor:100000}
  ]);
  expect(JSON.stringify(d)).toBe(before);
 });
 it('ignores reversed allocations, but does not silently accept duplicate active ids',()=>{
  expect(project(rows([{state:'reversed'}])).summaries[0]?.incomingMinor).toBe(81);
  expect(project([...rows(),rows()[0]]).status).toBe('held');
  expect(project(rows([{state:'reversed'},{state:'reversed'}])).summaries).toEqual([]);
 });
 it('holds stale amount, wrong source year, unknown budget or foreign account; no invented remaining',()=>{
  for(const r of [rows([{amount_minor:'9418'}]),rows([{actual_fiscal_year:2026}]),rows([{target_budget_id:'unknown'}]),rows([{source_category:'Other'}])])expect(project(r).status).toBe('held');
  expect(project(rows(),fixture({accounts:[{...acct,currency:'USD'}]})).status).toBe('held');
  expect(project(rows(),fixture({transactions:[old,other,a]})).status).toBe('held');
  expect(project(null).status).toBe('unavailable');
 });
 it('isolates owner and category, and retains missing cap as unavailable',()=>{
  const d=fixture({budgets:[budget('oldbudget',2026),{...budget('other-owner',2027),user_id:'not-owner'}]});
  const p=project(rows(),d);expect(p.summaries[1].recordedRemainderMinor).toBeNull();
  expect(projectAnnualBudgetAttributions(rows(),d,'not-owner',day).status).toBe('held');
 });
 it('reports recorded arithmetic separately with no verified headroom in annual card or report',()=>{
  const summary=project().summaries[0];
  const summaryMarkup=renderToStaticMarkup(React.createElement(AnnualAttributionBudgetSummary,{summary}));
  expect(summaryMarkup).toContain('669.55 SAR');expect(summaryMarkup).toContain('Recorded remaining (unverified)');expect(summaryMarkup).toContain('not verified headroom');
  const envelope=monthlyAnnualBudgetDisplayEvidence({category:'Travel',finKey:{year:2026,month:11},monthStartDay:28,budgets:fixture().budgets,monthRecordedSar:0,yearRecordedSar:330.45,evidenceComplete:false});
  const card=renderToStaticMarkup(React.createElement(BudgetCardMetricsBlocks,{budget:{annualAttributionSummary:summary,monthlyAnnualEvidence:envelope,spent:0,displayLimit:1000,monthlyLimit:0,percentage:0,colorClass:'bg-primary',budgetEvidenceUnverified:true},budgetView:'Monthly',currentYear:2026,formatCurrencyString:x=>x.toFixed(2)}));
  expect(card).toContain('330.45 SAR');expect(card).toContain('669.55 SAR');expect(card).toContain('Headroom unavailable');expect(card).not.toContain('Remaining: 669.55');
 });
});
