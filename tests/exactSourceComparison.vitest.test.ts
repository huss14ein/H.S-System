import {describe,it,expect} from 'vitest';
import {comparisonMinor,comparisonDecimal,comparisonScale,comparisonWidth,type ComparisonRow} from '../components/charts/ExactSourceComparison';
describe('source-qualified comparison geometry',()=>{
 it('preserves exact huge signed amounts and equal scale without float conversion',()=>{
  const rows:ComparisonRow[]=[{key:'a',label:'A',values:[{label:'verified',value:comparisonMinor('900719925474099312345')},{label:'negative',value:comparisonMinor('-450359962737049656172')},{label:'unavailable',value:null}]}];
  const m=comparisonScale(rows)!;
  expect(comparisonWidth(rows[0].values[0].value!,m)).toBe('100.0000%');
  expect(comparisonWidth(rows[0].values[1].value!,m)).toBe('49.9999%');
  expect(rows[0].values[2].value).toBeNull();
 });
 it('distinguishes zero from unavailable and invalid or unverified values',()=>{
  expect(comparisonMinor(0)).toBeNull();expect(comparisonMinor('0')).toEqual({n:0n,d:100n});
  expect(comparisonDecimal('0.00125')).toEqual({n:1n,d:800n});
  expect(comparisonScale([{key:'a',label:'A',values:[{label:'unknown',value:null}]}])).toBeNull();
  expect(comparisonScale([{key:'a',label:'A',values:[{label:'zero',value:comparisonMinor('0')}]}])?.n).toBe(0n);
 });
 it('scales repeating fractions by exact numerator/denominator before display truncation',()=>{
  const p={n:200n,d:3n},q={n:100n,d:3n}; const rows=[{key:'a',label:'A',values:[{label:'weight',value:p},{label:'weight2',value:q}]}];expect(comparisonWidth(q,comparisonScale(rows))).toBe('50.0000%');
 });
});
