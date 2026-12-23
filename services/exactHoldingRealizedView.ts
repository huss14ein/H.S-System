import {buildExactVerifiedRealizedProjection, type ExactAuditedScope} from './exactVerifiedRealizedProjection';

/** Use the shared exact source-replay contract, never infer evidence from holding cache. */
export function selectExactHoldingRealizedView(payload: unknown, portfolioId: string, symbols: readonly string[]) {
 const scope=payload as ExactAuditedScope;
 const requested=[...new Set(symbols.map(s=>s.trim().toUpperCase()).filter(Boolean))].sort();
 if(!scope||scope.portfolioId!==portfolioId||!Array.isArray(scope.symbols))throw new Error('Verified scope identity mismatch.');
 const projection=buildExactVerifiedRealizedProjection(scope);
 return requested.map(symbol=>{
  const rows=projection.rows.filter(r=>r.symbol.toUpperCase()===symbol);
  if(rows.length!==1||rows[0].status!=='verified_gross_basis')return {symbol,status:'unavailable' as const};
  const row=rows[0];
  return {symbol,status:'verified_gross_basis' as const,exactGrossUsd:row.grossFifoUsd,displayGrossUsd:row.grossFifoDisplayUsd,
    exactSourceCashSar:row.sourceReportedCashSar,unclassifiedDifferenceSar:row.unclassifiedDifferenceSar,netRealized:'unavailable' as const};
 });
}
