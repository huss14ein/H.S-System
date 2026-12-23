import {describe,it,expect,vi} from 'vitest';
import {readFileSync} from 'node:fs';
import {replayVerifiedFifo,roundFifoRealizedPnL,retainVerifiedLotIds} from '../services/verifiedFifoPrecision';
import {backfillRealizedPnLForPortfolio,syncLotsAfterTrade,syncPortfolioLedgerAfterChange} from '../services/portfolioLedgerSync';
import type {InvestmentTransaction,InvestmentPortfolio,InvestmentCostLot,Holding} from '../types';
const bid='11111111-1111-1111-1111-111111111111',sid='22222222-2222-2222-2222-222222222222';
const lotId='33333333-3333-3333-3333-333333333333';
const buy:InvestmentTransaction={id:bid,portfolioId:'p',accountId:'a',date:'2025-01-01',type:'buy',symbol:'SYN',quantity:2,price:51.235,total:102.47,currency:'USD',verifiedExecutionRank:0,verifiedTradeHistoryRepairId:'audit'};
const sell:InvestmentTransaction={...buy,id:sid,date:'2025-01-02',type:'sell',quantity:1,price:40,total:40,verifiedExecutionRank:0};
const holding:Holding={id:'h',symbol:'SYN',name:'Synthetic',quantity:1,avgCost:51.235,currentValue:40,realizedPnL:-11.23,zakahClass:'Zakatable'};
const portfolio:InvestmentPortfolio={id:'p',accountId:'a',currency:'USD',name:'Synthetic',holdings:[holding]};
const old:InvestmentCostLot={id:lotId,portfolioId:'p',symbol:'SYN',market:'US',acquisitionDate:'2025-01-01',quantityRemaining:1,costPerShare:51.235,bookCurrency:'USD',sourceTransactionId:bid,verifiedAcquisitionRank:0};
describe('audited FIFO exact realized profit and read-only hydration',()=>{
 it('reproduces negative half cent and rounds like Postgres numeric',()=>{
   expect(Math.round((-11.235+Number.EPSILON)*100)/100).toBe(-11.23);
   expect(roundFifoRealizedPnL(-11.235)).toBe(-11.24);
   expect(replayVerifiedFifo([buy,sell],'USD')).toMatchObject({raw:-11.235,rounded:-11.24});
 });
 it('rejects rounded/truncated verified gross instead of guessing',()=>expect(replayVerifiedFifo([{...buy,total:102.46},sell],'USD')).toBeNull());
 it('does not write audited realized values or any lots on explicit backfill',async()=>{
   const update=vi.fn(),patch=vi.fn(),from=vi.fn(()=>{throw Error('Unexpected DB write')});
   const result=await backfillRealizedPnLForPortfolio({portfolio,investmentTransactions:[buy,sell],corporateActionEvents:[],existingLots:[old],updateHolding:update,patchHoldingRealizedPnL:patch,supabase:{from} as never,userId:'u'});
   expect(result).toEqual({patchedSymbols:0,lots:[old]});expect(update).not.toHaveBeenCalled();expect(patch).not.toHaveBeenCalled();expect(from).not.toHaveBeenCalled();
 });
 it('ordinary explicit P/L backfill still patches exactly one cent, without lot mutation',async()=>{
   const ordinary=[{...buy,verifiedExecutionRank:undefined,verifiedTradeHistoryRepairId:undefined},{...sell,verifiedExecutionRank:undefined,verifiedTradeHistoryRepairId:undefined,price:51.225,total:51.225}];
   const h={...holding,realizedPnL:0};const patch=vi.fn();
   const result=await backfillRealizedPnLForPortfolio({portfolio:{...portfolio,holdings:[h]},investmentTransactions:ordinary,corporateActionEvents:[],existingLots:[old],updateHolding:vi.fn(),patchHoldingRealizedPnL:patch});
   expect(result.patchedSymbols).toBe(1);expect(patch).toHaveBeenCalledWith('h',-0.01);expect(result.lots[0].id).toBe(lotId);
 });
 it('actual touched trade path uses exact verified P/L and preserves matching source lot id',async()=>{
   const patch=vi.fn();const onLotsUpdated=vi.fn();
   const result=await syncLotsAfterTrade({portfolio,investmentTransactions:[buy,sell],corporateActionEvents:[],touchedSymbols:['SYN'],existingLots:[old],resolveHolding:()=>holding,updateHolding:vi.fn(),patchHoldingRealizedPnL:patch,onLotsUpdated});
   expect(patch).toHaveBeenCalledWith('h',-11.24);expect(result.lots[0].id).toBe(lotId);expect(onLotsUpdated.mock.calls[0][0][0].id).toBe(lotId);
 });
 it('retains only the exact verified source-lot identity, not a guessed price',()=>{
   expect(retainVerifiedLotIds([{...old,id:'new',quantityRemaining:0.5}],[old])[0].id).toBe(lotId);
   expect(retainVerifiedLotIds([{...old,id:'new',costPerShare:51.234}],[old])[0].id).toBe('new');
 });
 it('scoped explicit ledger sync preserves unrelated audited lot IDs and never deletes portfolio-wide',async()=>{
   const unrelated={...old,symbol:'OTHER',id:'44444444-4444-4444-4444-444444444444'};
   const remove=vi.fn().mockReturnThis(),eq=vi.fn().mockReturnThis(),inside=vi.fn(async()=>({error:null})),insert=vi.fn(async()=>({error:null}));
   const supabase={from:vi.fn(()=>({delete:remove,eq,in:inside,insert}))};
   // chained delete is scoped to the explicit symbol only
   remove.mockReturnValue({eq:()=>({eq:()=>({in:inside})})});
   const result=await syncPortfolioLedgerAfterChange({portfolio,investmentTransactions:[buy,sell],corporateActionEvents:[],symbols:['SYN'],existingLots:[old,unrelated],updateHolding:vi.fn(),addHolding:vi.fn(),deleteHolding:vi.fn(),supabase:supabase as never,userId:'u'});
   expect(inside).toHaveBeenCalledWith('symbol',['SYN']);expect(result.lots.find(l=>l.symbol==='OTHER')).toEqual(unrelated);
   expect(result.lots.find(l=>l.symbol==='SYN')?.id).toBe(lotId);
 });
 it('navigation/hydration no longer invokes financial backfill',()=>{
  const source=readFileSync('context/DataContext.tsx','utf8');
  expect(source).not.toContain('realizedPnLBackfillDoneRef');expect(source).not.toContain('backfillRealizedPnLForAllPortfoliosRef');
 });
});
