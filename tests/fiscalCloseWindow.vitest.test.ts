import {describe,it,expect} from 'vitest';
import {fiscalCloseWindow} from '../services/fiscalCloseWindow';
describe('salary fiscal closure dates',()=>{
 it('uses end-year fiscal naming and all original dates',()=>{
  expect(fiscalCloseWindow(2027,'month',1,28)).toEqual({start:'2026-12-28',end:'2027-01-27'});
  expect(fiscalCloseWindow(2027,'quarter',1,28)).toEqual({start:'2026-12-28',end:'2027-03-27'});
  expect(fiscalCloseWindow(2027,'year',1,28)).toEqual({start:'2026-12-28',end:'2027-12-27'});
 });
 it('clamps leap-year dates and calendar start',()=>{
  expect(fiscalCloseWindow(2024,'month',3,31)).toEqual({start:'2024-02-29',end:'2024-03-30'});
  expect(fiscalCloseWindow(2024,'year',1,1)).toEqual({start:'2024-01-01',end:'2024-12-31'});
  expect(()=>fiscalCloseWindow(2027,'quarter',5,28)).toThrow('Invalid fiscal period');
 });
});
