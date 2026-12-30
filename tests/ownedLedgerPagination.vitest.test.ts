import {describe,it,expect} from 'vitest';
import {readAllOwnedLedgerRows} from '../services/ownedLedgerPagination';
const user='fixture-owner';
const fixture=(n:number)=>Array.from({length:n},(_,i)=>({id:String(i).padStart(6,'0'),user_id:user,amount:i}));
function db(rows:ReturnType<typeof fixture>,options:{failPage?:number;repeat?:boolean;changedCount?:boolean;foreign?:boolean;apiLimit?:number}={}){
 const calls:Array<{table:string;owner:string;start:number;end:number}>=[];
 const reader={from:(table:'transactions'|'investment_transactions')=>({select:()=>({eq:(_column:'user_id',owner:string)=>({order:()=>({range:async(start:number,end:number)=>{
  calls.push({table,owner,start,end}); const page=calls.length;
  if(options.failPage===page)return {data:null,error:{message:'unavailable'}};
  const from=options.repeat&&page>1?0:start;
  const data=rows.slice(from,Math.min(end+1,from+(options.apiLimit??500))).map(x=>({...x}));
  if(options.foreign&&data[0])data[0].user_id='other-owner';
  return {data,error:null,count:rows.length+(options.changedCount&&page>1?1:0)};
 }})})})})};
 return {reader,calls};
}
describe('complete owner ledger reads',()=>{
 it('loads rows beyond both 1000 and 500 without duplication',async()=>{
  const rows=fixture(1249),{reader,calls}=db(rows);
  expect(await readAllOwnedLedgerRows(reader,'transactions',user)).toEqual({data:rows,error:null});
  expect(calls.map(c=>c.start)).toEqual([0,500,1000]);expect(calls.every(c=>c.owner===user)).toBe(true);
 });
 it('handles a smaller configured API page ceiling from exact count',async()=>{
  const rows=fixture(1021),{reader,calls}=db(rows,{apiLimit:125});
  expect((await readAllOwnedLedgerRows(reader,'investment_transactions',user)).data).toEqual(rows);
  expect(calls.at(-1)?.start).toBe(1000);
 });
 it.each([{failPage:2},{repeat:true},{changedCount:true},{foreign:true}])('never returns partial or out-of-scope data: %o',async(options)=>{
  const {reader}=db(fixture(1001),options);
  const r=await readAllOwnedLedgerRows(reader,'transactions',user);expect(r.data).toBeNull();expect(r.error).toBeTruthy();
 });
 it('valid empty ledger',async()=>{const {reader}=db(fixture(0));expect(await readAllOwnedLedgerRows(reader,'transactions',user)).toEqual({data:[],error:null});});
});
