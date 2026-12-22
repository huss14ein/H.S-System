/**
 * Read-only gate for historical cash corrections. All amounts use signed integer
 * minor units in one currency. A historical statement balance cannot be compared
 * directly to today's stored balance. The independently matched bridge must reach
 * an independently confirmed current balance, before any proposed correction is
 * evaluated. This function never writes or proposes unclassified balancing entries.
 */
export type CashBridgeRow = Readonly<{ reference: string; amountMinor: number }>;
export type CashBridgeSide = Readonly<{
  cutoffBalanceMinor: number;
  currentBalanceMinor: number;
  subsequentPosted: readonly CashBridgeRow[];
}>;
export type HistoricalCashBridgeResult =
  | { ok: true; historicalGapMinor: number; currentGapMinor: number; laterGapMinor: number }
  | { ok: false; reason: string };

function sumRows(rows: readonly CashBridgeRow[]): number | null {
  const seen = new Set<string>();
  let total = 0;
  for (const row of rows) {
    const reference = row.reference.trim();
    if (!reference || seen.has(reference) || !Number.isSafeInteger(row.amountMinor)) return null;
    seen.add(reference);
    total += row.amountMinor;
    if (!Number.isSafeInteger(total)) return null;
  }
  return total;
}

export function evaluateHistoricalCashBridge(args: {
  /** Dates and currencies must be matched to the two independently verified account snapshots. */
  cutoff: string;
  currentCutoff: string;
  statement: CashBridgeSide;
  ledger: CashBridgeSide;
  /** Explicit, externally evidenced completion of all posted movement in the interval. */
  statementComplete: boolean;
  ledgerComplete: boolean;
}): HistoricalCashBridgeResult {
  const validDate = (s: string) => /^\d{4}-\d{2}-\d{2}$/.test(s) && Number.isFinite(Date.parse(s)) && new Date(s).toISOString().slice(0, 10) === s;
  if (!validDate(args.cutoff) || !validDate(args.currentCutoff) || args.cutoff >= args.currentCutoff) return { ok: false, reason: 'Invalid or non-historical cutoff.' };
  if (!args.statementComplete || !args.ledgerComplete) return { ok: false, reason: 'Posted movement is incomplete or unverified.' };
  const totals = [args.statement, args.ledger].map(side => {
    if (!Number.isSafeInteger(side.cutoffBalanceMinor) || !Number.isSafeInteger(side.currentBalanceMinor)) return null;
    const later = sumRows(side.subsequentPosted);
    if (later === null || !Number.isSafeInteger(side.cutoffBalanceMinor + later) || side.cutoffBalanceMinor + later !== side.currentBalanceMinor) return null;
    return later;
  });
  if (totals[0] === null || totals[1] === null) return { ok: false, reason: 'A side does not reconcile to its current confirmed balance or has invalid/duplicate references.' };
  const historicalGapMinor = args.statement.cutoffBalanceMinor - args.ledger.cutoffBalanceMinor;
  const currentGapMinor = args.statement.currentBalanceMinor - args.ledger.currentBalanceMinor;
  const laterGapMinor = totals[0] - totals[1];
  if (![historicalGapMinor, currentGapMinor, laterGapMinor, historicalGapMinor + laterGapMinor].every(Number.isSafeInteger) || historicalGapMinor + laterGapMinor !== currentGapMinor) return { ok: false, reason: 'Historical and current gaps do not bridge.' };
  return { ok: true, historicalGapMinor, currentGapMinor, laterGapMinor };
}
