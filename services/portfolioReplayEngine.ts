import {sourceReversalSar} from '../utils/investmentTransactionCash';
/**
 * Chronological portfolio replay with corporate actions (chunked, abortable).
 */
import type { CorporateAction } from './corporateActions';
import { applyCorporateAction } from './corporateActions';
import type { InvestmentTransaction } from '../types';
import { yieldToMain } from '../utils/yieldToMain';

export type ReplayHolding = { symbol: string; quantity: number; avgCost: number };

export type CorporateActionReplayEvent = {
  id: string;
  executionDate: string;
  symbol: string;
  action: CorporateAction;
};

export type PortfolioReplayResult = {
  holdings: Map<string, ReplayHolding>;
  cashSar: number;
};

const CHUNK_SIZE = 100;

function sortKey(tx: InvestmentTransaction): number {
  const d = String(tx.date ?? '').slice(0, 10);
  return new Date(d).getTime() || 0;
}

export async function rebuildPortfolioFromEvents(args: {
  transactions: InvestmentTransaction[];
  corporateActions: CorporateActionReplayEvent[];
  fromDate?: string;
  initialHoldings?: ReplayHolding[];
  onProgress?: (pct: number) => void;
  signal?: AbortSignal;
  /** Broker-verified chronological IDs for complete affected days. */
  verifiedDayOrder?: Readonly<Record<string, readonly string[]>>;
}): Promise<PortfolioReplayResult> {
  const holdings = new Map<string, ReplayHolding>();
  for (const h of args.initialHoldings ?? []) {
    holdings.set(h.symbol.toUpperCase(), { ...h, symbol: h.symbol.toUpperCase() });
  }
  let cashSar = 0;

  type TimelineItem =
    | { kind: 'tx'; at: string; tx: InvestmentTransaction }
    | { kind: 'ca'; at: string; ev: CorporateActionReplayEvent };

  const fromMs = args.fromDate ? new Date(args.fromDate).getTime() : 0;
  const timeline: TimelineItem[] = [];

  const orderedTransactions = sortInvestmentTransactionsChronological(args.transactions, args.verifiedDayOrder, 'input');
  for (const tx of orderedTransactions) {
    const at = String(tx.date ?? '').slice(0, 10);
    if (fromMs && new Date(at).getTime() < fromMs) continue;
    timeline.push({ kind: 'tx', at, tx });
  }
  for (const ev of args.corporateActions) {
    if (fromMs && new Date(ev.executionDate).getTime() < fromMs) continue;
    timeline.push({ kind: 'ca', at: ev.executionDate, ev });
  }

  timeline.sort((a, b) => {
    const da = a.at.localeCompare(b.at);
    if (da !== 0) return da;
    if (a.kind !== b.kind) return a.kind === 'tx' ? -1 : 1;
    return 0;
  });

  let i = 0;
  for (; i < timeline.length; i++) {
    if (args.signal?.aborted) break;
    if (i > 0 && i % CHUNK_SIZE === 0) {
      await yieldToMain();
      args.onProgress?.(Math.round((i / timeline.length) * 100));
    }

    const item = timeline[i]!;
    if (item.kind === 'tx') {
      const tx = item.tx;
      const sym = String(tx.symbol ?? '').trim().toUpperCase();
      const qty = Math.abs(Number(tx.quantity) || 0);
      const total = Math.abs(Number(tx.total) || Number(tx.price) * qty || 0);
      if (tx.type === 'buy' && sym) {
        const cur = holdings.get(sym) ?? { symbol: sym, quantity: 0, avgCost: 0 };
        const newQty = cur.quantity + qty;
        const newCost = newQty > 0 ? (cur.quantity * cur.avgCost + total) / newQty : 0;
        holdings.set(sym, { symbol: sym, quantity: newQty, avgCost: newCost });
        cashSar -= total;
      } else if (tx.type === 'sell' && sym) {
        const cur = holdings.get(sym);
        if (cur) {
          const newQty = Math.max(0, cur.quantity - qty);
          holdings.set(sym, { symbol: sym, quantity: newQty, avgCost: cur.avgCost });
        }
        cashSar += total;
      } else if (tx.type === 'dividend') {
        cashSar += total;
      } else if(tx.type==='dividend_reversal'){
        cashSar += sourceReversalSar(tx)??Number.NaN;
      } else if (tx.type === 'deposit') {
        cashSar += total;
      } else if (tx.type === 'withdrawal') {
        cashSar -= total;
      }
    } else {
      const ev = item.ev;
      const sym = ev.symbol.toUpperCase();
      const cur = holdings.get(sym) ?? { symbol: sym, quantity: 0, avgCost: 0 };
      const applied = applyCorporateAction({ action: ev.action, holding: cur });
      holdings.set(sym, { symbol: sym, quantity: applied.quantity, avgCost: applied.avgCost });
      if (applied.cashReceived) cashSar += applied.cashReceived;
      if (applied.cashInLieu) cashSar += applied.cashInLieu;
      if (applied.spinoffGrant) {
        const g = applied.spinoffGrant;
        holdings.set(g.symbol.toUpperCase(), {
          symbol: g.symbol.toUpperCase(),
          quantity: g.quantity,
          avgCost: g.avgCost,
        });
      }
      if (applied.mergerGrant) {
        holdings.delete(sym);
        const g = applied.mergerGrant;
        holdings.set(g.symbol.toUpperCase(), {
          symbol: g.symbol.toUpperCase(),
          quantity: g.quantity,
          avgCost: g.avgCost,
        });
      }
    }
  }

  args.onProgress?.(100);
  for (const [k, h] of holdings) {
    if (h.quantity <= 1e-9) holdings.delete(k);
  }
  return { holdings, cashSar };
}

/** Sort by date; use statement order for explicitly evidenced complete days. */
export function sortInvestmentTransactionsChronological(
  txs: InvestmentTransaction[],
  verifiedDayOrder?: Readonly<Record<string, readonly string[]>>,
  unverifiedDayFallback: 'id' | 'input' = 'id',
): InvestmentTransaction[] {
  const rank = new Map<string, number>();
  for (const [date, ids] of Object.entries(verifiedDayOrder ?? {})) {
    const actual = txs.filter(t => String(t.date ?? '').slice(0,10) === date).map(t => String(t.id));
    if (actual.length !== ids.length || new Set(ids).size !== ids.length ||
        new Set(actual).size !== actual.length || actual.some(id => !ids.includes(id))) {
      throw new Error('Statement order must identify every included transaction exactly once for ' + date);
    }
    ids.forEach((id, index) => rank.set(id, index));
  }
  const ordered = [...txs].sort((a, b) => {
    const da = sortKey(a);
    const db = sortKey(b);
    if (da !== db) return da - db;
    if (rank.has(String(a.id)) && rank.has(String(b.id))) {
      return rank.get(String(a.id))! - rank.get(String(b.id))!;
    }
    return unverifiedDayFallback === 'input' ? 0 : String(a.id).localeCompare(String(b.id));
  });
  // A stable date sort followed by slot-wise symbol/day ordering avoids a
  // non-transitive comparison between ranked and unranked symbols.
  // Only complete, unique, non-negative rank sets are authoritative.
  const groups = new Map<string, number[]>();
  ordered.forEach((t,i)=>{
    if(t.type!=='buy'&&t.type!=='sell')return;
    const date=String(t.date??'').slice(0,10);
    if(verifiedDayOrder?.[date])return;
    const key=JSON.stringify([t.portfolioId??t.accountId,date,String(t.symbol).toUpperCase()]);
    const slots=groups.get(key)??[];slots.push(i);groups.set(key,slots);
  });
  for(const slots of groups.values()){
    const group=slots.map(i=>ordered[i]!);
    const ranks=group.map(t=>t.verifiedExecutionRank);
    if(!ranks.some(r=>r!==undefined))continue;
    if(ranks.some(r=>!Number.isSafeInteger(r)||Number(r)<0)||new Set(ranks).size!==ranks.length)
      throw Error('Incomplete or duplicate verified execution rank.');
    group.sort((a,b)=>a.verifiedExecutionRank!-b.verifiedExecutionRank!);
    slots.forEach((slot,i)=>{ordered[slot]=group[i]!;});
  }
  return ordered;
}
