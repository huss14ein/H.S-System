import {describe,it,expect,vi} from 'vitest';
import {deleteEstateReference,parseEstateShare,parsePensionBalance,recordedEstateAllocation,saveEstateBeneficiary,savePensionReference} from '../services/estatePlanning';
describe('estate planning references',()=>{
 it('validates exact inputs and does not fabricate missing values',()=>{
  expect(parseEstateShare('')).toBeUndefined();expect(parseEstateShare('0')).toBe(0);expect(parseEstateShare('3.17')).toBe(3.17);
  for(const v of ['-1','101','1.234','NaN','10%'])expect(()=>parseEstateShare(v)).toThrow();
  expect(()=>parsePensionBalance('')).toThrow();expect(()=>parsePensionBalance('12x')).toThrow();expect(parsePensionBalance('4.09')).toBe(4.09);
  expect(recordedEstateAllocation([{id:'a',name:'A',sharePercent:33.33},{id:'b',name:'B',sharePercent:66.67},{id:'c',name:'C'}])).toEqual({percent:100,unknown:1,remaining:0});
 });
 it('holds storage failures, missing acknowledgement or wrong owner instead of fake success',async()=>{
  const result={data:{id:'row',user_id:'owner'},error:null};const single=vi.fn().mockResolvedValue(result);
  const db={from:vi.fn(()=>({insert:vi.fn(()=>({select:vi.fn(()=>({single}))})),delete:vi.fn(()=>({match:vi.fn(()=>({select:vi.fn(()=>({single}))}))}))}))};
  const row={id:'row',name:'Synthetic',sharePercent:12.14};
  await saveEstateBeneficiary(db,'owner',row);
  single.mockResolvedValueOnce({error:{message:'source unavailable'}});await expect(saveEstateBeneficiary(db,'owner',row)).rejects.toThrow('source unavailable');
  single.mockResolvedValueOnce({data:{id:'row',user_id:'other'},error:null});await expect(deleteEstateReference(db,'owner','estate_beneficiaries','row')).rejects.toThrow('acknowledgement');
  single.mockResolvedValueOnce({data:null,error:null});await expect(savePensionReference(db,'owner',{id:'row',name:'Synthetic',kind:'gosi',balance:12.31,currency:'SAR'})).rejects.toThrow('acknowledgement');
  await expect(deleteEstateReference(null,'owner','pension_accounts','row')).rejects.toThrow('connection');
 });
});
import {hydrateFoundationsTables} from '../services/foundationsHydrate';
it('distinguishes read failure from confirmed empty pension or beneficiary sources',async()=>{
 const db={from:(table:string)=>({select:()=>({eq:async()=>table==='estate_beneficiaries'?{data:null,error:{message:'unavailable'}}:{data:[],error:null}})})};
 const r=await hydrateFoundationsTables(db,'synthetic');expect(r.estateBeneficiaries).toBeUndefined();expect(r.pensionAccounts).toEqual([]);
});
