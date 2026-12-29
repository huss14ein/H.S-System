// Self-contained exact SAR parser for recovered local source diagnostics.
const sarCents = (value: unknown): bigint => {
  if (typeof value !== 'string' || !/^-?(?:0|[1-9]\d*)\.\d{2}$/.test(value) || value.length > 80) throw Error('Expected canonical exact SAR decimal.');
  return BigInt(value.replace('.', ''));
};
const sarString = (value: bigint): string => { const n = value < 0n ? -value : value; return `${value < 0n ? '-' : ''}${n / 100n}.${String(n % 100n).padStart(2,'0')}`; };
const validDate = (value: unknown): value is string => {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const d = new Date(value + 'T00:00:00Z');
  return Number.isFinite(d.getTime()) && d.toISOString().slice(0,10) === value;
};

/**
 * Exact source-only diagnostic. A file is an independently prepared evidence
 * manifest, not an automatically verified bank statement or authority to post.
 * Source ordinal determines arithmetic, never the (possibly erroneous) date.
 * No adjustment, ledger balance or pending authorization seeds the source chain.
 */
const object = (v: unknown): v is Record<string, unknown> => !!v && typeof v === 'object' && !Array.isArray(v);
const keys = (o: Record<string, unknown>, k: string[]) => Object.keys(o).length === k.length && k.every(x => Object.prototype.hasOwnProperty.call(o,x));
const hash = (v: unknown): v is string => typeof v === 'string' && /^[a-f0-9]{64}$/.test(v);
const integerOrdinal = (v: unknown, max: number): v is number => typeof v === 'number' && Number.isSafeInteger(v) && v >= 0 && v <= max;
const same = (a: unknown, b: unknown) => sarCents(a) === sarCents(b);
const err = (s: string): never => { throw Error(s); };
const MAX_ROWS = 4000;

export function replayHistoricalAccountSource(raw: string) {
  if (raw.length > 1500000) err('Manifest exceeds size limit.');
  let parsed: unknown;
  try { parsed = JSON.parse(raw); } catch { throw Error('Invalid source manifest JSON.'); }
  if (!object(parsed) || !keys(parsed,['version','accountKind','currency','statementHash','from','through','opening','closing','rows','anchors','mark']) ||
      parsed.version !== 1 || typeof parsed.accountKind !== 'string' || !['checking','credit'].includes(parsed.accountKind) || parsed.currency !== 'SAR' || !hash(parsed.statementHash) ||
      !validDate(parsed.from) || !validDate(parsed.through) || parsed.from > parsed.through ||
      !Array.isArray(parsed.rows) || parsed.rows.length > MAX_ROWS || !Array.isArray(parsed.anchors) || parsed.anchors.length > MAX_ROWS) {
    throw Error('Expected sanitized exact SAR account manifest.');
  }
  const p = parsed;
  const sourceRows = p.rows as unknown[];
  const sourceAnchors = p.anchors as unknown[];
  const from = String(p.from), through = String(p.through);
  const within = (x: unknown): x is string => validDate(x) && x >= from && x <= through;
  const opening = sarCents(p.opening), declaredClose = sarCents(p.closing);
  let running = opening, debits = 0n, credits = 0n, heldAmount = 0n, pairedAmount = 0n;
  let heldCount = 0, pairedCount = 0, anomalies = 0;
  const sourceIdentities = new Set<string>();
  const cutoffs = [{ amount: opening, date: from }];
  const rows = sourceRows.map((r,i) => {
    if (!object(r) || !keys(r,['ordinal','sourceHash','printedDate','effectiveDate','movement','balance','linkState']) ||
        r.ordinal !== i+1 || !hash(r.sourceHash) || sourceIdentities.has(r.sourceHash) ||
        !validDate(r.printedDate) || !within(r.effectiveDate) ||
        typeof r.linkState !== 'string' || !['ordinary','verified_pair','held'].includes(r.linkState)) throw Error('Invalid statement row order, identity, date or link state.');
    sourceIdentities.add(r.sourceHash);
    const amount = sarCents(r.movement);
    if (amount === 0n && r.linkState !== 'ordinary') err('Zero movement cannot represent a transfer.');
    running += amount;
    if (!same(r.balance,sarString(running))) err('Source running balance mismatch at ordinal ' + (i+1) + '.');
    if (amount < 0n) debits -= amount; else credits += amount;
    const magnitude = amount < 0n ? -amount : amount;
    if (r.linkState === 'held') { heldCount++; heldAmount += magnitude; }
    if (r.linkState === 'verified_pair') { pairedCount++; pairedAmount += magnitude; }
    if (r.printedDate !== r.effectiveDate || r.effectiveDate < cutoffs[i].date) anomalies++;
    cutoffs.push({amount:running,date:r.effectiveDate});
    return {ordinal:i+1,printedDate:r.printedDate,effectiveDate:r.effectiveDate,movement:sarString(amount),balance:sarString(running),linkState:r.linkState as string};
  });
  if (running !== declaredClose) err('Declared statement closing balance does not match source replay.');
  const anchorsSeen = new Set<string>();
  const sourcePositions = new Set<number>();
  let lastMatched: number | null = null;
  const anchorRows = sourceAnchors.map(a => {
    if (!object(a) || !keys(a,['anchorHash','observedDate','sourceOrdinal','sourceCutoffDate','observedBalance','generatedLink']) ||
        !hash(a.anchorHash) || anchorsSeen.has(a.anchorHash) || !validDate(a.observedDate) ||
        typeof a.generatedLink !== 'string' || !['linked','missing','unknown'].includes(a.generatedLink)) throw Error('Invalid or duplicate historical anchor.');
    anchorsSeen.add(a.anchorHash);
    const amount = sarCents(a.observedBalance);
    if (a.sourceOrdinal === null && a.sourceCutoffDate === null) {
      return {observedDate:a.observedDate,sourceOrdinal:null,sourceCutoffDate:null,observedBalance:sarString(amount),sourceBalance:null,difference:null,overlapping:false,generatedLink:a.generatedLink as string};
    }
    if (!integerOrdinal(a.sourceOrdinal,rows.length) || !within(a.sourceCutoffDate) ||
        cutoffs[a.sourceOrdinal].date !== a.sourceCutoffDate) throw Error('Explicit source cutoff ordinal/date mismatch.');
    const sourceBalance = cutoffs[a.sourceOrdinal].amount;
    const overlapping = sourcePositions.has(a.sourceOrdinal) || (lastMatched !== null && a.sourceOrdinal <= lastMatched);
    sourcePositions.add(a.sourceOrdinal);
    lastMatched = a.sourceOrdinal;
    return {observedDate:a.observedDate,sourceOrdinal:a.sourceOrdinal,sourceCutoffDate:a.sourceCutoffDate,observedBalance:sarString(amount),sourceBalance:sarString(sourceBalance),difference:sarString(amount-sourceBalance),overlapping,generatedLink:a.generatedLink as string};
  });
  let mark: null | {
    observedDate:string; postedBalance:string|null; pendingMovement:string|null; inclusiveBalance:string|null;
    sourceDifference:string|null; pendingConsistency:'verified_arithmetic'|'not_evaluable'; cutoffMatched:boolean;
  } = null;
  if (p.mark !== null) {
    const m = p.mark;
    if (!object(m) || !keys(m,['observedDate','sourceOrdinal','postedBalance','pendingMovement','inclusiveBalance']) || !validDate(m.observedDate) ||
        (m.sourceOrdinal !== null && !integerOrdinal(m.sourceOrdinal,rows.length))) throw Error('Invalid current mark or cutoff.');
    if (p.accountKind === 'checking' && (m.pendingMovement !== null || m.inclusiveBalance !== null)) err('Credit-card pending fields are not a checking balance.');
    const posted = m.postedBalance === null ? null : sarCents(m.postedBalance);
    const pending = m.pendingMovement === null ? null : sarCents(m.pendingMovement);
    const inclusive = m.inclusiveBalance === null ? null : sarCents(m.inclusiveBalance);
    if (posted === null && inclusive === null) err('Provider mark requires a reported balance.');
    const canCompareAll = posted !== null && pending !== null && inclusive !== null;
    if (canCompareAll && posted+pending !== inclusive) err('Provider posted plus pending does not equal inclusive balance.');
    // Never infer posted from inclusive; explicit ordinal-date match required.
    const matched = typeof m.sourceOrdinal === 'number' &&
      (m.sourceOrdinal === rows.length ? through === m.observedDate : cutoffs[m.sourceOrdinal].date === m.observedDate);
    if (m.sourceOrdinal !== null && !matched) err('Provider mark is not at the stated source cutoff.');
    mark = {observedDate:m.observedDate,postedBalance:posted === null ? null : sarString(posted),pendingMovement:pending === null ? null : sarString(pending),
      inclusiveBalance:inclusive === null ? null : sarString(inclusive),sourceDifference:matched && posted !== null ? sarString(posted-cutoffs[m.sourceOrdinal as number].amount):null,
      pendingConsistency:canCompareAll?'verified_arithmetic':'not_evaluable',cutoffMatched:matched};
  }
  return {accountKind:p.accountKind as string,from,through,opening:sarString(opening),closing:sarString(running),debits:sarString(debits),credits:sarString(credits),rows,
    held:{count:heldCount,absoluteAmount:sarString(heldAmount)},paired:{count:pairedCount,absoluteAmount:sarString(pairedAmount)},dateAnomalies:anomalies,
    anchors:anchorRows,mark};
}
