import {describe,it,expect} from 'vitest';
import {buildInstallmentCalendar} from '../services/installmentCalendar';
const imported=[{id:'a',provider:'Demo',merchant:'item',remaining_minor:'12719',due_date:'2027-02-02'},{id:'b',provider:'Demo',merchant:'item',remaining_minor:'311',due_date:'2027-02-01'},{id:'c',provider:'Demo',merchant:'item',remaining_minor:'245',due_date:'2027-01-30'}];
const plans=[{plan_id:'p',provider:'Demo',description:'linked',currency:'SAR',imported_id:'a',status:'verified_lifecycle',schedule:[{id:'due1',sequence:1,due:'2027-02-03',remaining_minor:'10005'},{id:'paid',sequence:2,due:'2027-02-04',remaining_minor:'0'}]},{plan_id:'foreign',provider:'Demo',description:'foreign',currency:'USD',imported_id:null,status:'verified_lifecycle',schedule:[{id:'due2',sequence:1,due:'2027-02-02',remaining_minor:'912'}]}];
describe('commitment calendar',()=>{
 it('groups native amount, avoids duplicate imported lifecycle, uses exact dates',()=>{const r=buildInstallmentCalendar(imported,plans,'2027-02-01','2027-02-03')!;expect(r.upcomingTotals).toEqual([['SAR',10316n],['USD',912n]]);expect(r.overdueTotals).toEqual([['SAR',245n]]);expect(r.upcoming).toHaveLength(3);expect(r.held).toBe(0);});
 it('holds stale lifecycle and never resurrects predecessor snapshot',()=>{const r=buildInstallmentCalendar(imported,[{...plans[0],status:'stale'}],'2027-02-01','2027-02-03')!;expect(r.upcomingTotals).toEqual([['SAR',311n]]);expect(r.held).toBe(1);});
 it('rejects impossible dates and missing amounts',()=>{expect(buildInstallmentCalendar([],[],'2027-02-30','2027-03-02')).toBeNull();const r=buildInstallmentCalendar([{...imported[0],due_date:'2027-02-31'}],[],'2027-02-01','2027-02-28')!;expect(r.held).toBe(1);expect(r.upcoming).toHaveLength(0);});
});
