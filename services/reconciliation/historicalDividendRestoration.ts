import type { Account, InvestmentPortfolio, ReconciliationAdjustmentRecord } from '../../types';
import { appCalendarTodayYmd } from './constants';
import { isPersonalWealth } from '../../utils/wealthScope';

export interface StatementDividendRow {
  source_hash: string;
  posted_date: string;
  symbol: string;
  currency: 'SAR' | 'USD';
  amount: number;
}
export function eligibleDividendHistoryAnchors(
  accounts: readonly Account[], portfolios: readonly InvestmentPortfolio[],
  adjustments: readonly ReconciliationAdjustmentRecord[], today=appCalendarTodayYmd(),
) {
  return portfolios.filter(isPersonalWealth).flatMap(portfolio => {
    const account=accounts.find(a => a.id===portfolio.accountId && a.type==='Investment' && isPersonalWealth(a));
    if (!account) return [];
    const anchor=adjustments.filter(a => a.entityType==='account' && a.entityId===account.id
      && a.mechanism==='reconcile_balance' && a.status==='applied' && !a.reversedByAdjustmentId
      && a.effectiveDate.slice(0,10)===today && Number(a.actualValue)===Number(account.balance))
      .sort((a,b)=>String(b.createdAt??'').localeCompare(String(a.createdAt??'')))[0];
    return anchor ? [{ account, portfolio, anchor }] : [];
  });
}
export function parseStatementDividendRows(raw: string, anchorDate: string): StatementDividendRow[] {
  const rows = JSON.parse(raw) as unknown;
  if (!Array.isArray(rows) || rows.length===0 || rows.length>500) throw new Error('Provide 1–500 verified statement rows.');
  const references=new Set<string>(), fingerprints=new Set<string>();
  return rows.map(item => {
    if (!item || typeof item !== 'object') throw new Error('Invalid statement row.');
    const {source_hash,posted_date,symbol,currency,amount}=item as StatementDividendRow;
    if (typeof source_hash!=='string' || !/^[0-9a-f]{64}$/.test(source_hash) ||
      typeof posted_date!=='string' || !/^\d{4}-\d{2}-\d{2}$/.test(posted_date) ||
      !Number.isFinite(Date.parse(posted_date)) || new Date(posted_date).toISOString().slice(0,10)!==posted_date ||
      posted_date>anchorDate || typeof symbol!=='string' || !/^[A-Z0-9][A-Z0-9._-]{0,31}$/.test(symbol) ||
      !['SAR','USD'].includes(currency) || typeof amount!=='number' || !(amount>0 && amount<=100000000)) {
      throw new Error('Invalid statement reference, payment date, symbol, currency or amount.');
    }
    const fp=[posted_date,symbol,currency,amount].join('|');
    if (references.has(source_hash) || fingerprints.has(fp)) throw new Error('Duplicate or ambiguous statement dividend.');
    references.add(source_hash); fingerprints.add(fp);
    return {source_hash,posted_date,symbol,currency,amount};
  });
}
