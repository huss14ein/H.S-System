/** Store expense splits inside `note` so any DB schema works. */

export const SPLIT_MARKER = '__FINOVA_SPLITS__';

export interface SplitLineRow {
  category: string;
  amount: number;
}

export function encodeNoteWithSplits(userNote: string | undefined, lines: SplitLineRow[]): string {
  const payload = JSON.stringify({ lines });
  const base = (userNote || '').trim();
  return base ? `${base}\n${SPLIT_MARKER}\n${payload}` : `${SPLIT_MARKER}\n${payload}`;
}

export function parseSplitsFromNote(note?: string | null): {
  cleanNote: string | undefined;
  splitLines: SplitLineRow[] | undefined;
} {
  const n = (note || '').trim();
  if (!n.includes(SPLIT_MARKER)) {
    return { cleanNote: note?.trim() || undefined, splitLines: undefined };
  }
  const [before, after] = n.split(SPLIT_MARKER);
  const cleanNote = before.trim() || undefined;
  try {
    const j = JSON.parse((after || '').trim());
    // A malformed split must remain distinguishable from no split.
    // Do not fabricate categories or change a negative amount into an expense.
    const lines = Array.isArray(j.lines)
      ? j.lines.map((x: { category?: string; amount?: number; currency?: string } | null) => ({
          category: typeof x?.category === 'string' ? x.category.trim() : '',
          amount: (typeof x?.amount === 'number' || typeof x?.amount === 'string') && String(x.amount).trim() !== '' ? Number(x.amount) : Number.NaN,
          ...(typeof x?.currency === 'string' ? {currency:x.currency}:{}),
        }))
      : [];
    return {cleanNote,splitLines:lines};
  } catch {
    return {cleanNote:n,splitLines:[]};
  }
}
