import {describe,it,expect} from 'vitest';
import {parseExactStatementFile,parseExactSms,exactIntakeDate,exactIntakeAmount,parseExactNativeLines} from '../services/exactStatementIntake';
describe('local exact statement occurrences',()=>{
 it('preserves equal physical rows and quarantines malformed source without raw text',async()=>{
  const text='date,amount,currency,description,reference,kind,status\n2026-12-20,-10.22,SAR,Same,r1,expense,posted\n2026-12-20,-10.22,SAR,Same,r1,expense,posted\n2026-12-20,-1,SAR,PRIVATE_UNPARSEABLE';
  const d=await parseExactStatementFile(new File([text],'s.csv'));
  expect(d.rows).toHaveLength(3);expect(d.rows[0].row_sha).toBe(d.rows[1].row_sha);expect(d.rows[0].ordinal).not.toBe(d.rows[1].ordinal);expect(d.rows[2].reason).toBeTruthy();expect(JSON.stringify(d)).not.toContain('PRIVATE_UNPARSEABLE');
 });
 it('reads OFX exact explicit date, currency and reference without guessing',async()=>{
  const f=new File(['<CURDEF>SAR<STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20261220102233<TRNAMT>-10.22<FITID>synthetic-r1<NAME>Synthetic merchant</STMTTRN>'],'s.ofx');
  const d=await parseExactStatementFile(f);expect(d.rows[0]).toMatchObject({date:'2026-12-20',time:'10:22:33',amount:'-10.22',currency:'SAR',kind:'expense',source_status:'posted'});expect(d.rows[0].reference_sha).toHaveLength(64);
 });
 it('preserves explicit pending/observed notification without inventing balance movement',async()=>{
  const d=await parseExactSms('Purchase pending\nMerchant: Synthetic\nAmount: 5.75 SAR\nDate: 20/12/26 11:20\nReference: ref-s');expect(d.rows[0]).toMatchObject({amount:'-5.75',source_status:'pending',date:'2026-12-20'});
  expect(exactIntakeDate('31/2/2026')).toBeNull();expect(exactIntakeAmount('1.005')).toBeNull();
 });
 it('retains native posted vs original date and holds amount disagreement',async()=>{
  const rows=await parseExactNativeLines([{locator:'p1 line1',text:'-12.34 Synthetic merchant SAR -12.34 20-12-2026 19-12-2026'},{locator:'p1 line2',text:'-12.34 Synthetic merchant SAR -12.35 20-12-2026 19-12-2026'}]);expect(rows[0]).toMatchObject({date:'2026-12-19',posting_date:'2026-12-20',amount:'-12.34',source_account_kind:'card'});expect(rows[1].reason).toBe('native_currency_or_amount_discrepancy');
 });
});

describe('native consecutive Arabic SMS intake',()=>{
 it('preserves distinct purchases, wallet rewards, salary, ATM and exact fee totals without pretending settled balances',async()=>{
  const d=await parseExactSms(`شراء عبر نقاط البيع
بطاقة:1234 ;فيزا-أثير
لدى:SYNTHETIC MARKET
مبلغ:1.5 SAR
رصيد:2487.37 SAR
23-12-2026 12:06
بطاقة ائتمانية استرجاع نقدي :
تم إضافة 3.44 ريال إلى محفظة الاسترجاع النقدي لبطاقة كاش باك بلس
بطاقة ائتمانية استرجاع نقدي :
تم إضافة 0.25 ريال إلى محفظة الاسترجاع النقدي لبطاقة كاش باك بلس
شراء إنترنت بـSR 34.75
عبر1234;فيزا-ابل باي
لـSYNTHETIC RET
رصيد:2452.62 SR
24-12-2026 22:41
شراء انترنت
بطاقة:5678 ;فيزا-ابل باي
مبلغ: 33.99 SAR
لدى:SYNTHETIC GAME
رسوم وضريبة: 0.78 SAR
اجمالي المبلغ المستحق: 34.77 SAR
دولة:UK
رصيد:48465.23 SAR
في:26-12-2026 13:20
حوالة محلية صادرة بـSR 800
من1111
لـ2222;Synthetic Person
رسوم:SR 0.29
26/12/25 22:03
حوالة واردة راتب
مبلغ:SAR 21060
الى:1111
27/12/26 10:59
شراء PoS
عبر:1234;مدى-ابل باي
بـSAR 1035
لـSYNTHETIC AUTO
26/12/26 19:45
سحب:صراف آلي بSR 350
عبر1234;مدى
منMakkah
27/12/26 22:13`);
  expect(d.rows).toHaveLength(9);
  expect(d.rows[0]).toMatchObject({date:'2026-12-23',time:'12:06',amount:'-1.50',description:'SYNTHETIC MARKET',account_hint:'1234',source_status:'observed',source_reported_balance:'2487.37'});
  expect(d.rows[1]).toMatchObject({date:null,amount:'3.44',kind:'specialized',source_status:'observed'});expect(d.rows[2]).toMatchObject({date:null,amount:'0.25',kind:'specialized'});
  expect(d.rows[3]).toMatchObject({amount:'-34.75',currency:'SAR',description:'SYNTHETIC RET'});
  expect(d.rows[4]).toMatchObject({amount:'-34.77',source_principal_amount:'33.99',source_fee_amount:'0.78',source_total_amount:'34.77',source_reported_balance:'48465.23'});
  expect(d.rows[5]).toMatchObject({date:'2025-12-26',amount:'-800.00',source_fee_amount:'0.29',source_total_amount:'800.29',kind:'transfer_out',reason:'paired_source_required'});
  expect(d.rows[6]).toMatchObject({date:'2026-12-27',amount:'21060.00',kind:'income',description:'Salary',account_hint:'1111'});
  expect(d.rows[7]).toMatchObject({amount:'-1035.00',kind:'expense',description:'SYNTHETIC AUTO'});
  expect(d.rows[8]).toMatchObject({amount:'-350.00',kind:'transfer_out',reason:'paired_source_required'});
  expect(d.rows.every(r=>r.source_status!=='posted')).toBe(true);
 });
 it('preserves legacy currency-first Arabic amount labels',async()=>{const d=await parseExactSms('شراء عبر نقاط البيع\nلدى: Synthetic SMS Merchant\nSAR مبلغ:5.75\n23-12-2026');expect(d.rows[0]).toMatchObject({amount:'-5.75',description:'Synthetic SMS Merchant',source_status:'observed'});});
 it('holds an inconsistent fee total without creating an actual expense',async()=>{
  const d=await parseExactSms('شراء انترنت\nبطاقة:1234\nمبلغ: 33.99 SAR\nلدى:SYNTHETIC\nرسوم وضريبة:0.78 SAR\nاجمالي المبلغ المستحق:34.78 SAR\nفي:26-12-2026 13:20');
  expect(d.rows[0]).toMatchObject({reason:'issuer_principal_fee_total_disagreement',source_status:'observed'});
 });
});
