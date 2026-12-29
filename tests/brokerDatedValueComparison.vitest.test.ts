import {describe,expect,it} from 'vitest';
import {createElement} from 'react';
import {renderToStaticMarkup} from 'react-dom/server';
import {buildReviewedBrokerComparison,BrokerDatedValueComparison} from '../components/investments/RecoveredBrokerNativeSourcePanel';
const row={net_capital:'100.00',equities:'70.00',owner_cash:'10.00',gain:'-20.00',roi_percent:'-20.00'};
describe('verified dated broker comparison',()=>{
 it('uses exact same-cutoff total, gain and shared bar scale',()=>{
  const a=buildReviewedBrokerComparison(row)!;
  expect(a.value).toEqual({n:80n,d:1n});expect(a.gain).toEqual({n:-20n,d:1n});
  expect(a.capitalWidth).toBe('100.0000%');expect(a.valueWidth).toBe('80.0000%');
  const markup=renderToStaticMarkup(createElement(BrokerDatedValueComparison,{row,hidden:false}));
  expect(markup).toContain('Dated capital versus portfolio value');expect(markup).toContain('80 SAR');expect(markup).toContain('Not current equity value or consolidated ROI.');
 });
 it('fails closed for inconsistent source gain, ROI, absent, negative or zero capital',()=>{
  for(const invalid of [{...row,gain:'-21'},{...row,roi_percent:'-19'},{...row,owner_cash:null},{...row,net_capital:'0'},{...row,net_capital:'-1'}])expect(buildReviewedBrokerComparison(invalid)).toBeNull();
 });
 it('masks the entire chart geometry and labels, not only the visible values',()=>{
  const markup=renderToStaticMarkup(createElement(BrokerDatedValueComparison,{row,hidden:true}));
  expect(markup).toContain('hidden for privacy');expect(markup).not.toContain('80 SAR');expect(markup).not.toContain('100 SAR');expect(markup).not.toContain('width:');expect(markup).not.toContain('<figure');
 });
 it('uses source precision for a positive return and zero-valued portfolio without fabricated segments',()=>{
  const a=buildReviewedBrokerComparison({net_capital:'1.25',equities:'1.625',owner_cash:'0',gain:'0.375',roi_percent:'30'})!;
  expect(a.capitalWidth).toBe('76.9231%');expect(a.valueWidth).toBe('100.0000%');
  const b=buildReviewedBrokerComparison({net_capital:'1.25',equities:'0',owner_cash:'0',gain:'-1.25',roi_percent:'-100'})!;
  expect(b.valueWidth).toBe('0.0000%');
 });
});
