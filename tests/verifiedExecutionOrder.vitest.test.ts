import {describe,it,expect} from 'vitest';
import {sortInvestmentTransactionsChronological} from '../services/portfolioReplayEngine';
import {allocateFifoSell,openCostLotFromBuy} from '../services/investmentCostLots';
import {investmentCostLotToRow,normalizeInvestmentCostLotRow} from '../services/investmentCostLotDb';
import type {InvestmentTransaction} from '../types';
const tx=(id:string,symbol:string,type:'buy'|'sell',rank?:number,price=10):InvestmentTransaction=>({id,accountId:'acct',portfolioId:'p',date:'2025-06-12',symbol,type,quantity:1,price,total:price,currency:'USD',verifiedExecutionRank:rank});
describe('persistent verified executions',()=>{
 it('uses rank in symbol slots without changing unrelated fallback ordering',()=>{
   const a=tx('z','ABC','buy',0),b=tx('a','ABC','sell',1),c=tx('m','XYZ','buy');
   expect(sortInvestmentTransactionsChronological([a,b,c]).map(x=>x.id)).toEqual(['z','m','a']);
 });
 it('rejects incomplete and duplicate verified same day rank',()=>{
  expect(()=>sortInvestmentTransactionsChronological([tx('a','ABC','buy',0),tx('b','ABC','sell')])).toThrow(/Incomplete/);
  expect(()=>sortInvestmentTransactionsChronological([tx('a','ABC','buy',0),tx('b','ABC','sell',0)])).toThrow(/duplicate/);
 });
 it('uses actual order not random UUIDs for same-day FIFO lots',()=>{
  const first=openCostLotFromBuy({id:'z',symbol:'ABC',acquisitionDate:'2025-06-12',quantity:1,costPerShare:10,verifiedAcquisitionRank:0});
  const second=openCostLotFromBuy({id:'a',symbol:'ABC',acquisitionDate:'2025-06-12',quantity:1,costPerShare:20,verifiedAcquisitionRank:1});
  expect(allocateFifoSell([second,first],'ABC',1,30).allocations[0]).toMatchObject({lotId:'z',realizedPnL:20});
 });
 it('round trips persisted lot rank',()=>{
  const r=normalizeInvestmentCostLotRow({id:'x',portfolio_id:'p',symbol:'ABC',market:'US',acquisition_date:'2025-06-12',quantity_remaining:1,cost_per_share:10,book_currency:'USD',verified_acquisition_rank:4});
  expect(r.verifiedAcquisitionRank).toBe(4);
  expect(investmentCostLotToRow(r).verified_acquisition_rank).toBe(4);
 });
});
