import {describe,it,expect} from 'vitest';
import {readFileSync} from 'node:fs';
describe('read-only hydration and the paused legacy all-book rewrite',()=>{
 const source=readFileSync('context/DataContext.tsx','utf8');
 it('has no hydration-triggered realized P/L writer',()=>{
  expect(source).not.toContain('realizedPnLBackfillDoneRef');
  expect(source).not.toContain('backfillRealizedPnLForAllPortfoliosRef');
  expect(source).not.toContain('backfillRealizedPnLForPortfolio');
 });
 it('explicit legacy all-book action reports no writes rather than rebuilding lots',()=>{
  const block=source.slice(source.indexOf('const backfillRealizedPnLForAllPortfolios ='),source.indexOf('const applyCorporateActionEvent'));
  expect(block).toContain('return { patchedSymbols: 0 }');
  expect(block).toContain('No financial data was changed');
  expect(block).not.toMatch(/supabase|enqueueLotSyncWork|updateHolding|patchHoldingRealizedPnL|persistInvestmentCostLots|applyFinancialDataPatch/);
 });
 it('preserves explicit ordinary transaction-scoped lot sync entry points',()=>{
  expect(source).toContain('await syncLotsAfterTrade(');
  expect(source).toContain('touchedSymbols:');
  expect(source).toContain('const rebuildHoldingsFromLedgerForSymbols');
 });
});
