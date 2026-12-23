import {describe,it,expect} from 'vitest';
import {prepareNativeBookedTransfer,bookedTransferCurrencyError} from '../services/nativeBookedTransferPreflight';
import {validateSplitTotal} from '../services/transactionIntelligence';
const source={id:'source',currency:'SAR' as const},destination={id:'dest',currency:'SAR' as const};
const calc=(amount:number|string,fee?:number|string,available?:number)=>prepareNativeBookedTransfer({from:source,to:destination,amount,fee,available});
describe('booked native transfer preflight',()=>{
 it('adds principal and fee exactly without binary intermediate rounding',()=>{expect(calc('0.10','0.20',0.30)).toMatchObject({ok:true,amountMinor:10n,feeMinor:20n,totalDebit:0.30});expect(calc('0.10','0.20',0.29)).toMatchObject({ok:false});});
 it('blocks explicit FX or unknown currency without a reference rate substitution',()=>{expect(prepareNativeBookedTransfer({from:{...source,currency:'USD'},to:destination,amount:'100'})).toMatchObject({ok:false,error:expect.stringContaining('settlement evidence')});expect(bookedTransferCurrencyError(source,{})).toContain('currency is unavailable');expect(bookedTransferCurrencyError({currency:'EUR' as any},{currency:'EUR' as any})).toContain('currency is unavailable');});
 it.each(['1.001','1foo','NaN','Infinity','-1','0','12,34'])('rejects unbookable amount %s',amount=>expect(calc(amount).ok).toBe(false));
 it.each(['0.001','-0.01','NaN','Infinity'])('rejects unbookable fee %s',fee=>expect(calc('1',fee).ok).toBe(false));
 it('rejects direct numeric NaN, overflow, or non-cent source balance',()=>{expect(calc(NaN).ok).toBe(false);expect(calc(90071992547409.91,0.01).ok).toBe(false);expect(calc('1',0,100.001).ok).toBe(false);});
 it('split lines must equal booked parent cents exactly',()=>{expect(validateSplitTotal(.30,[{category:'A',amount:.1},{category:'B',amount:.2}]).ok).toBe(true);expect(validateSplitTotal(.30,[{category:'A',amount:.1},{category:'B',amount:.19}]).ok).toBe(false);expect(validateSplitTotal(.30,[{category:'A',amount:.105},{category:'B',amount:.195}]).ok).toBe(false);});
});
