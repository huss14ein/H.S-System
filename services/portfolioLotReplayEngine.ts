/**
 * FIFO cost lot replay — chronological rebuild from trades + corporate actions.
 * KSA product: realized P/L in SAR/USD book currency, not tax reporting.
 */
import type { CorporateAction } from './corporateActions';
import { splitRatio, shouldFloorSplitQuantity } from './corporateActions';
import { allocateFifoSell, openCostLotFromBuy, newCostLotId, type CostLot } from './investmentCostLots';
import { costLotToInvestmentCostLot, isCostLotUuid } from './investmentCostLotDb';
import type { CorporateActionReplayEvent } from './portfolioReplayEngine';
import { sortInvestmentTransactionsChronological } from './portfolioReplayEngine';
import type { InvestmentCostLot, InvestmentTransaction } from '../types';
import { yieldToMain } from '../utils/yieldToMain';
import { isVerifiedTrade,replayVerifiedFifo } from './verifiedFifoPrecision';
import { filterTransactionsForPortfolioReplay } from './portfolioTransactionScope';

export type LotReplayResult = {
  lots: InvestmentCostLot[];
  realizedPnLBySymbol: Map<string, number>;
  realizedPnLByTransactionId: Map<string, number>;
  verifiedRoundedPnLBySymbol: Map<string, number>;
  verifiedPnLUnavailable: Set<string>;
};

const CHUNK_SIZE = 100;

function applyCorporateActionToCostLots(
  lots: CostLot[],
  symbol: string,
  action: CorporateAction,
  linkedSymbol?: string,
): CostLot[] {
  const sym = symbol.toUpperCase();
  const symLots = lots.filter((l) => l.symbol.toUpperCase() === sym);
  const other = lots.filter((l) => l.symbol.toUpperCase() !== sym);

  if (action.type === 'stock_split' || action.type === 'stock_dividend') {
    const ratio = splitRatio(action);
    const updated = symLots.map((l) => ({
      ...l,
      quantityRemaining: l.quantityRemaining * ratio,
      costPerShare: ratio > 0 ? l.costPerShare / ratio : l.costPerShare,
    }));
    return [...other, ...updated];
  }

  if (action.type === 'reverse_stock_split') {
    const ratio = splitRatio(action);
    const totalQty = symLots.reduce((s, l) => s + l.quantityRemaining, 0);
    if (shouldFloorSplitQuantity(action, totalQty)) {
      const updated = symLots.map((l) => {
        const newQty = l.quantityRemaining * ratio;
        const whole = Math.floor(newQty);
        return {
          ...l,
          quantityRemaining: whole,
          costPerShare: ratio > 0 ? l.costPerShare / ratio : l.costPerShare,
        };
      });
      return [...other, ...updated.filter((l) => l.quantityRemaining > 1e-9)];
    }
    const updated = symLots.map((l) => ({
      ...l,
      quantityRemaining: l.quantityRemaining * ratio,
      costPerShare: ratio > 0 ? l.costPerShare / ratio : l.costPerShare,
    }));
    return [...other, ...updated];
  }

  if (action.type === 'cash_in_lieu') {
    const ratio = splitRatio(action);
    const updated = symLots.map((l) => {
      const newQty = l.quantityRemaining * ratio;
      const whole = Math.floor(newQty);
      return {
        ...l,
        quantityRemaining: whole,
        costPerShare: ratio > 0 ? l.costPerShare / ratio : l.costPerShare,
      };
    });
    return [...other, ...updated.filter((l) => l.quantityRemaining > 1e-9)];
  }

  if (action.type === 'spinoff' && linkedSymbol) {
    const pct = Math.min(1, Math.max(0, Number(action.costBasisAllocationPct) || 0));
    const ratio = splitRatio(action);
    const childSym = linkedSymbol.toUpperCase();
    const childLots: CostLot[] = [];
    const parentUpdated: CostLot[] = [];
    for (const lot of symLots) {
      const childQty = lot.quantityRemaining * ratio;
      const childCostTotal = lot.quantityRemaining * lot.costPerShare * pct;
      const parentCostPerShare = lot.costPerShare * (1 - pct);
      parentUpdated.push({ ...lot, costPerShare: parentCostPerShare });
      if (childQty > 1e-9) {
        childLots.push({
          id: newCostLotId(),
          symbol: childSym,
          acquisitionDate: lot.acquisitionDate,
          quantityRemaining: childQty,
          costPerShare: childQty > 0 ? childCostTotal / childQty : 0,
          bookCurrency: lot.bookCurrency,
          sourceTransactionId: lot.sourceTransactionId ?? null,
          verifiedAcquisitionRank:lot.verifiedAcquisitionRank,
        });
      }
    }
    return [...other, ...parentUpdated, ...childLots];
  }

  if (action.type === 'merger' && linkedSymbol) {
    const conv = Math.max(0, Number(action.conversionRatio) || 1);
    const childSym = linkedSymbol.toUpperCase();
    const childLots: CostLot[] = [];
    for (const lot of symLots) {
      const grantQty = lot.quantityRemaining * conv;
      if (grantQty > 1e-9) {
        childLots.push({
          id: newCostLotId(),
          symbol: childSym,
          acquisitionDate: lot.acquisitionDate,
          quantityRemaining: grantQty,
          costPerShare: grantQty > 0 ? (lot.quantityRemaining * lot.costPerShare) / grantQty : lot.costPerShare,
          bookCurrency: lot.bookCurrency,
          sourceTransactionId: lot.sourceTransactionId ?? null,
          verifiedAcquisitionRank:lot.verifiedAcquisitionRank,
        });
      }
    }
    return [...other, ...childLots];
  }

  return lots;
}

export async function rebuildCostLotsFromEvents(args: {
  portfolioId: string;
  transactions: InvestmentTransaction[];
  corporateActions: CorporateActionReplayEvent[];
  bookCurrency?: 'SAR' | 'USD';
  signal?: AbortSignal;
  /** Symbols already held — allows legacy orphan buys to feed FIFO lots. */
  holdingSymbols?: Iterable<string>;
  accountId?: string | null;
  /**
   * When false, run the timeline without yielding (Record Trade hot path).
   * Default true so long CA/repair rebuilds keep the UI responsive.
   */
  yieldDuringReplay?: boolean;
  /** Same broker-verified order used by weighted-cost replay. */
  verifiedDayOrder?: Readonly<Record<string, readonly string[]>>;
}): Promise<LotReplayResult> {
  const bookCurrency = args.bookCurrency ?? 'SAR';
  const yieldDuringReplay = args.yieldDuringReplay !== false;
  let internalLots: CostLot[] = [];
  const realizedPnLBySymbol = new Map<string, number>();
  const realizedPnLByTransactionId = new Map<string, number>();

  type TimelineItem =
    | { kind: 'tx'; at: string; tx: InvestmentTransaction }
    | { kind: 'ca'; at: string; ev: CorporateActionReplayEvent };

  const portfolioTxs = filterTransactionsForPortfolioReplay({
    portfolioId: args.portfolioId,
    transactions: args.transactions,
    holdingSymbols: args.holdingSymbols,
    accountId: args.accountId,
  });
  const timeline: TimelineItem[] = [];
  for (const tx of sortInvestmentTransactionsChronological(portfolioTxs, args.verifiedDayOrder)) {
    timeline.push({ kind: 'tx', at: String(tx.date ?? '').slice(0, 10), tx });
  }
  for (const ev of args.corporateActions) {
    timeline.push({ kind: 'ca', at: ev.executionDate, ev });
  }
  timeline.sort((a, b) => {
    const d = a.at.localeCompare(b.at);
    if (d !== 0) return d;
    if (a.kind !== b.kind) return a.kind === 'tx' ? -1 : 1;
    return 0; // Stable sort preserves the resolved transaction order.
  });

  for (let i = 0; i < timeline.length; i++) {
    if (args.signal?.aborted) break;
    if (yieldDuringReplay && i > 0 && i % CHUNK_SIZE === 0) await yieldToMain();

    const item = timeline[i]!;
    if (item.kind === 'tx') {
      const tx = item.tx;
      const sym = String(tx.symbol ?? '').trim().toUpperCase();
      const qty = Math.abs(Number(tx.quantity) || 0);
      const total = Math.abs(Number(tx.total) || Number(tx.price) * qty || 0);
      const px = qty > 0 ? total / qty : Number(tx.price) || 0;
      const txBook: 'SAR' | 'USD' =
        tx.currency === 'USD' || tx.currency === 'SAR' ? tx.currency : bookCurrency;

      if (tx.type === 'buy' && sym && qty > 0) {
        const txId = tx.id ? String(tx.id) : '';
        internalLots.push(
          openCostLotFromBuy({
            id: newCostLotId(),
            symbol: sym,
            acquisitionDate: String(tx.date ?? '').slice(0, 10),
            quantity: qty,
            costPerShare: px,
            bookCurrency: txBook,
            sourceTransactionId: isCostLotUuid(txId) ? txId : null,
            verifiedAcquisitionRank:tx.verifiedExecutionRank,
          }),
        );
      } else if (tx.type === 'sell' && sym && qty > 0) {
        const { allocations, remainingLots } = allocateFifoSell(internalLots, sym, qty, px);
        internalLots = remainingLots;
        let txRealized = 0;
        for (const a of allocations) {
          txRealized += a.realizedPnL;
        }
        if (tx.id) realizedPnLByTransactionId.set(String(tx.id), txRealized);
        realizedPnLBySymbol.set(sym, (realizedPnLBySymbol.get(sym) ?? 0) + txRealized);
      }
    } else {
      internalLots = applyCorporateActionToCostLots(
        internalLots,
        item.ev.symbol,
        item.ev.action,
        item.ev.action.linkedSymbol,
      );
    }
  }

  const lots: InvestmentCostLot[] = internalLots
    .filter((l) => l.quantityRemaining > 1e-9)
    .map((l) =>
      costLotToInvestmentCostLot({
        id: l.id,
        portfolioId: args.portfolioId,
        symbol: l.symbol,
        acquisitionDate: l.acquisitionDate,
        quantityRemaining: l.quantityRemaining,
        costPerShare: l.costPerShare,
        bookCurrency: l.bookCurrency,
        sourceTransactionId: isCostLotUuid(l.sourceTransactionId) ? l.sourceTransactionId : null,
        verifiedAcquisitionRank:l.verifiedAcquisitionRank,
      }),
    );

  const verifiedRoundedPnLBySymbol=new Map<string,number>(),verifiedPnLUnavailable=new Set<string>();
  const verifiedSymbols=new Set(portfolioTxs.filter(isVerifiedTrade).filter(t=>t.type==='buy'||t.type==='sell').map(t=>String(t.symbol).trim().toUpperCase()));
  for(const sym of verifiedSymbols){
    // A corporate action touching this symbol requires separate proven replay; never replace its audited realized amount with a floating guess.
    if(args.corporateActions.some(e=>String(e.symbol).toUpperCase()===sym||String(e.action.linkedSymbol??'').toUpperCase()===sym)){verifiedPnLUnavailable.add(sym);continue;}
    const exact=replayVerifiedFifo(sortInvestmentTransactionsChronological(portfolioTxs.filter(t=>String(t.symbol).trim().toUpperCase()===sym),args.verifiedDayOrder),bookCurrency);
    if(!exact){verifiedPnLUnavailable.add(sym);continue;}
    verifiedRoundedPnLBySymbol.set(sym,exact.rounded);
    realizedPnLBySymbol.set(sym,exact.raw);
    for(const [id,value] of exact.byTransaction)realizedPnLByTransactionId.set(id,value);
  }
  return { lots, realizedPnLBySymbol, realizedPnLByTransactionId,verifiedRoundedPnLBySymbol,verifiedPnLUnavailable };
}
