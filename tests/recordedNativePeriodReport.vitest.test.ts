import {describe,it,expect} from 'vitest';
import {buildRecordedNativePeriodReport,nativePeriodReportHtml,nativeEvidenceView,nativeReportGroups} from '../services/recordedNativePeriodReport';
import type {FinancialData} from '../types';
const owner='owner',accounts=[{id:'cash',user_id:owner,type:'Checking',currency:'SAR'},{id:'card',user_id:owner,type:'Credit',currency:'SAR'},{id:'usd',user_id:owner,type:'Checking',currency:'USD'},{id:'foreign',user_id:'other',type:'Checking',currency:'SAR'}];
const row=(id:string,accountId:string,amount:number,category:string,type='expense',status='Approved',user_id=owner)=>({id,accountId,amount,category,type,status,user_id,date:'2026-12-24'});
describe('owner native report',()=>{
 it('separates currencies, cards, refunds, transfers, held and foreign; no conversion or fake aggregate',()=>{
 const data={accounts,transactions:[row('1','cash',-25.15,'Personal'),row('2','cash',-0.15,'Personal'),row('3','cash',200.11,'Salary','income'),row('4','usd',-1.23,'Personal'),row('5','card',100,'Verified merchant expense refund','income'),row('6','cash',-90,'Transfer'),row('7','cash',-999,'Personal','expense','Pending'),row('8','foreign',-777,'Private','expense','Approved','other'),row('9','cash',-98,'<script>unsafe</script>'),row('10','cash',-1.2345,'Invalid'),row('11','cash',-100,'Duplicate'),row('11','cash',-100,'Duplicate')]} as unknown as FinancialData;
 const r=buildRecordedNativePeriodReport(data,owner,'2026-01-01','2026-12-31')!;
 expect(r.lines.find(l=>l.category==='Personal'&&l.currency==='SAR')?.debit).toBe('25.30');expect(r.lines.find(l=>l.currency==='USD')?.debit).toBe('1.23');expect(r.lines.find(l=>l.basis==='card_liability')?.kind).toBe('other_neutral_or_held');expect(r.lines.find(l=>l.category==='Transfer')?.kind).toBe('internal_transfer');expect(r.held).toBe(4);expect(r.combinedNetWorth).toBeNull();expect(r.investmentRoi).toBeNull();expect(r.annualHeadroom).toBeNull();
 const html=nativePeriodReportHtml(r);expect(html).toContain('25.30');expect(html).toContain('100.00');expect(html).toContain('N/A');expect(html).not.toContain('777.00');expect(html).not.toContain('999.00');expect(html).not.toContain('<script>');expect(html).toContain('&lt;script&gt;');expect(buildRecordedNativePeriodReport(data,owner,'2026-12-31','2026-01-01')).toBeNull();
 const filter={scope:'SAR|cash_account',kind:'recorded_expense',search:'Personal',sort:'debit' as const};
 expect(nativeEvidenceView(r,filter).map(l=>l.debit)).toEqual(['25.30']);
 expect(nativeReportGroups({...r,lines:nativeEvidenceView(r,filter)})[0].debitTotal).toBe('25.30');
 const filtered=nativePeriodReportHtml(r,filter);expect(filtered).toContain('Filtered view');expect(filtered).toContain('25.30');expect(filtered).not.toContain('200.11');expect(filtered).not.toContain('Exceptional posted-date detail');
 });
});
