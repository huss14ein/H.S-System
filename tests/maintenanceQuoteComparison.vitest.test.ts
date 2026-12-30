import {describe,it,expect} from 'vitest';
import {compareMaintenanceQuotes,quoteMoney} from '../services/maintenanceQuoteComparison';
const side={labour:'19.25',fees:'0',warranty:''};
describe('maintenance comparison native cents',()=>{
 it('computes exact item/fees and difference without float',()=>{const r=compareMaintenanceQuotes([{name:'part',a:'67.81',b:'80.23'}],side,{labour:'10.11',fees:'2.20',warranty:'six months'})!;expect(r.totalA).toBe(8706n);expect(r.totalB).toBe(9254n);expect(r.difference).toBe(548n);expect(r.cheaper).toBe('A');expect(r.warrantyA).toBeNull();expect(r.warrantyB).toBe('six months');expect(quoteMoney(r.difference)).toBe('5.48 SAR');});
 it('does not treat missing or more than two decimal places as zero',()=>{for(const v of ['','-2','4.001','Infinity','1e3'])expect(compareMaintenanceQuotes([{name:'part',a:v,b:'0'}],side,side)).toBeNull();expect(compareMaintenanceQuotes([{name:'part',a:'0',b:'0'}],{...side,fees:''},side)).toBeNull();});
 it('requires unique comparable rows and represents equal or negative difference exactly',()=>{expect(compareMaintenanceQuotes([{name:'Bolt',a:'1',b:'1'},{name:' bolt ',a:'1',b:'1'}],side,side)).toBeNull();expect(compareMaintenanceQuotes([{name:'Bolt',a:'2',b:'2'}],side,side)?.cheaper).toBe('equal');expect(quoteMoney(-1n)).toBe('-0.01 SAR');expect(compareMaintenanceQuotes([{name:'Bolt',a:'2',b:'1'}],side,side)?.cheaper).toBe('B');});
});
