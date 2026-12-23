import type { SubscriptionRecord } from '../types';
import { resolveSarPerUsd } from '../utils/currencyMath';

type WriteResult = { data?: unknown; error?: { message?: string; code?: string } | null };
/** Existing subscriptions table; require server acknowledgement before mirroring a mutation. */
type SubscriptionDb = { from: (table: string) => any };

const statusResult = (result: WriteResult, id: string, status: SubscriptionRecord['status']) => {
  if (result.error) throw new Error(result.error.message || 'Subscription write failed');
  const row = result.data as { id?: string; status?: string } | null | undefined;
  if (row?.id !== id || row.status !== status) {
    throw new Error('Subscription write could not be verified');
  }
};

export function monthlySubscriptionAmountSar(
  sub: Pick<SubscriptionRecord, 'amount' | 'currency' | 'cadence'>,
  sarPerUsd: number,
): number {
  const amount = Number(sub.amount);
  if (!Number.isFinite(amount) || amount < 0) return 0;
  const sar = sub.currency === 'USD' ? amount * resolveSarPerUsd(null, sarPerUsd) : amount;
  if (sub.cadence === 'yearly') return sar / 12;
  if (sub.cadence === 'weekly') return sar * (52 / 12);
  return sar;
}

/** Renewal date is informational only: it never proves a bill was issued, paid, or cancelled. */
export async function insertSubscription(
  db: SubscriptionDb | null | undefined,
  userId: string | undefined,
  sub: SubscriptionRecord,
): Promise<void> {
  if (!db || !userId) throw new Error('Sign in and connect to save subscriptions');
  if (!sub.name.trim() || !Number.isFinite(sub.amount) || sub.amount <= 0) {
    throw new Error('Enter a service name and positive amount');
  }
  const result = await db.from('subscriptions').insert({
    id: sub.id,
    user_id: userId,
    name: sub.name.trim(),
    amount: sub.amount,
    currency: sub.currency ?? 'SAR',
    cadence: sub.cadence,
    status: sub.status,
    next_renewal_date: sub.nextRenewalDate || null,
  }).select('id,status').single();
  statusResult(result, sub.id, sub.status);
}

export async function updateSubscriptionStatus(
  db: SubscriptionDb | null | undefined,
  userId: string | undefined,
  id: string,
  status: SubscriptionRecord['status'],
): Promise<void> {
  if (!db || !userId) throw new Error('Sign in and connect to update subscriptions');
  const result = await db.from('subscriptions')
    .update({ status })
    .match({ id, user_id: userId })
    .select('id,status')
    .single();
  statusResult(result, id, status);
}
