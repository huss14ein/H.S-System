import { describe, expect, it } from 'vitest';
import { rebuildPortfolioFromEvents } from '../services/portfolioReplayEngine';
import { rebuildCostLotsFromEvents } from '../services/portfolioLotReplayEngine';
import type { InvestmentTransaction } from '../types';

const t = (id:string,type:'buy'|'sell',quantity:number,price:number): InvestmentTransaction => ({
 id, accountId:'a', portfolioId:'p', date:'2026-03-09', type, symbol:'TEST', quantity, price, total:quantity*price, currency:'USD'
});
// Deliberately misleading IDs and input order. Broker confirms two buys, one sale, then a new buy.
const txs = [t('a-sell','sell',5,72.22),t('z-buy1','buy',1,73),t('y-buy4','buy',4,72),t('b-buy2','buy',2,60)];
const verifiedDayOrder = {'2026-03-09':['z-buy1','y-buy4','a-sell','b-buy2']};
describe('broker-verified intraday correction replay', () => {
 it('reconstructs weighted average using actual statement order', async () => {
   const r = await rebuildPortfolioFromEvents({transactions:txs,corporateActions:[],verifiedDayOrder});
   expect(r.holdings.get('TEST')).toMatchObject({quantity:2,avgCost:60});
 });
 it('FIFO preserves the same order and realized gain', async () => {
   const r = await rebuildCostLotsFromEvents({portfolioId:'p',transactions:txs,corporateActions:[],bookCurrency:'USD',verifiedDayOrder});
   expect(r.lots).toHaveLength(1);
   expect(r.lots[0]).toMatchObject({quantityRemaining:2,costPerShare:60});
   expect(r.realizedPnLByTransactionId.get('a-sell')).toBeCloseTo(.1,6);
 });
 it('refuses incomplete and duplicate statement ordering rather than silently guessing', async () => {
   await expect(rebuildPortfolioFromEvents({transactions:txs,corporateActions:[],verifiedDayOrder:{'2026-03-09':['z-buy1']}})).rejects.toThrow('Statement order');
   await expect(rebuildCostLotsFromEvents({portfolioId:'p',transactions:txs,corporateActions:[],verifiedDayOrder:{'2026-03-09':['z-buy1','y-buy4','a-sell','a-sell']}})).rejects.toThrow('Statement order');
 });
});
