/**
 * Exact booked-currency reconciliation amounts. SAR/USD cash postings are
 * integer minor units; do not round statement source amounts to fit the ledger.
 * Sub-cent source fees/dividends belong in a separate evidence audit.
 */
const MAX_SAFE_MINOR = BigInt(Number.MAX_SAFE_INTEGER);

export function exactMinorUnits(value: number | string): bigint | null {
  if (typeof value !== 'number' && typeof value !== 'string') return null;
  if (typeof value === 'number' && !Number.isFinite(value)) return null;
  const raw = String(value);
  const m = raw.match(/^([+-]?)(\d+)(?:\.(\d+))?(?:[eE]([+-]?\d+))?$/);
  if (!m) return null;
  const fraction = m[3] ?? '';
  const digits = m[2] + fraction;
  const exponent = Number(m[4] ?? 0);
  // Bound work without accepting out-of-range or silently truncated data.
  if (digits.length > 128 || !Number.isSafeInteger(exponent) || Math.abs(exponent) > 128) return null;
  let minor = BigInt(digits);
  const shift = 2 + exponent - fraction.length;
  if (shift >= 0) minor *= 10n ** BigInt(shift);
  else {
    const divisor = 10n ** BigInt(-shift);
    if (minor % divisor !== 0n) return null;
    minor /= divisor;
  }
  if (m[1] === '-') minor = -minor;
  return minor > MAX_SAFE_MINOR || minor < -MAX_SAFE_MINOR ? null : minor;
}

/** Existing numeric API boundary: explicitly reject a decimal that cannot round-trip. */
export function minorUnitsToExactAmount(minor: bigint): number | null {
  if (minor > MAX_SAFE_MINOR || minor < -MAX_SAFE_MINOR) return null;
  const amount = Number(minor) / 100;
  return exactMinorUnits(amount) === minor ? amount : null;
}

export function exactBookedCashAmount(value: number): number | null {
  if (typeof value !== 'number') return null;
  const minor = exactMinorUnits(value);
  return minor === null ? null : minorUnitsToExactAmount(minor);
}

export function exactBookedCashDelta(before: number, actual: number): number | null {
  if (exactBookedCashAmount(before) === null || exactBookedCashAmount(actual) === null) return null;
  return minorUnitsToExactAmount(exactMinorUnits(actual)! - exactMinorUnits(before)!);
}

export function parseExactBookedCashInput(raw: string): number | null {
  const cleaned = String(raw ?? '').trim();
  if (!/^[+-]?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?$/.test(cleaned)) return null;
  const minor = exactMinorUnits(cleaned.replace(/,/g, ''));
  return minor === null ? null : minorUnitsToExactAmount(minor);
}
