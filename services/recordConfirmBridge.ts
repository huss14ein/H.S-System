import type { ConfirmActionOptions } from '../hooks/useConfirmAction';

/** Pass `confirmed: true` after the UI modal; `system: true` for automation (recurring apply, internal transfers). */
export type RecordWriteOptions = {
  confirmed?: boolean;
  system?: boolean;
  /** Stable UI request and original receipt/provider reference for atomic manual posting. */
  manualRequestId?: string;
  sourceReference?: string;
  inboundAmount?: string;
  correctionReason?: string;
  /** Owner-confirmed budget allocation; cash posting and attribution must be atomic. */
  budgetPeriodIntent?: import('./budgetPeriodAttribution').BudgetPeriodIntent;
  /** Optional private follow-up after the existing transaction save, never another cash posting. */
  onCreated?: (transactionId:string)=>Promise<void>;
};

export function currentRiyadhRecordDate(): string { return new Date(Date.now()+3*60*60*1000).toISOString().slice(0,10); }

type ConfirmFn = (options: ConfirmActionOptions) => Promise<boolean>;

/** Native `window.confirm` text when the modal provider is unavailable. */
export function formatNativeConfirmMessage(options: ConfirmActionOptions): string {
  const lines = [options.title, '', options.message];
  if (options.details?.length) {
    lines.push('', ...options.details);
  }
  return lines.join('\n');
}

let confirmFn: ConfirmFn | null = null;

export function registerRecordConfirm(fn: ConfirmFn | null): void {
  confirmFn = fn;
}

export async function guardRecordWrite(
  opts: RecordWriteOptions | undefined,
  payload: ConfirmActionOptions,
): Promise<boolean> {
  if (opts?.confirmed || opts?.system) return true;
  if (confirmFn) return confirmFn(payload);
  if (typeof window !== 'undefined') {
    return window.confirm(formatNativeConfirmMessage(payload));
  }
  return false;
}
