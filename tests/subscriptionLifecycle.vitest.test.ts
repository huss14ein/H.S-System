import { describe, expect, it, vi } from 'vitest';
import type { SubscriptionRecord, Transaction } from '../types';
import { insertSubscription, monthlySubscriptionAmountSar, updateSubscriptionStatus } from '../services/subscriptionLifecycle';
import { hydrateFoundationsTables } from '../services/foundationsHydrate';
import { detectRecurringBillPatterns } from '../services/hybridBudgetCategorization';

const fixture: SubscriptionRecord = {
  id: '11111111-1111-4111-8111-111111111111',
  name: 'Internet service',
  amount: 29.99,
  currency: 'USD',
  cadence: 'monthly',
  status: 'active',
  nextRenewalDate: '2027-01-23',
};

function mockWrite(result: unknown) {
  const single = vi.fn().mockResolvedValue(result);
  const select = vi.fn().mockReturnValue({ single });
  const match = vi.fn().mockReturnValue({ select });
  const insert = vi.fn().mockReturnValue({ select });
  const update = vi.fn().mockReturnValue({ match });
  return { from: vi.fn().mockReturnValue({ insert, update }), insert, update, select, single, match };
}

describe('subscription lifecycle', () => {
  it('persists full amount, book currency, owner and optional date before reporting success', async () => {
    const db = mockWrite({ data: { id: fixture.id, status: 'active' }, error: null });
    await expect(insertSubscription(db, 'synthetic-user', fixture)).resolves.toBeUndefined();
    expect(db.from).toHaveBeenCalledWith('subscriptions');
    expect(db.insert).toHaveBeenCalledWith({
      id: fixture.id, user_id: 'synthetic-user', name: 'Internet service', amount: 29.99,
      currency: 'USD', cadence: 'monthly', status: 'active', next_renewal_date: '2027-01-23',
    });
    expect(db.select).toHaveBeenCalledWith('id,status');
    expect(db.single).toHaveBeenCalledOnce();
  });
  it('fails closed for missing login/database, server errors, and missing/incorrect returned row', async () => {
    const db = mockWrite({ data: null, error: { message: 'permission denied' } });
    await expect(insertSubscription(db, 'synthetic-user', fixture)).rejects.toThrow('permission denied');
    await expect(insertSubscription(db, undefined, fixture)).rejects.toThrow('Sign in');
    await expect(insertSubscription(null, 'synthetic-user', fixture)).rejects.toThrow('Sign in');
    await expect(insertSubscription(mockWrite({ data: null, error: null }), 'synthetic-user', fixture)).rejects.toThrow('could not be verified');
    await expect(insertSubscription(mockWrite({ data: { id: fixture.id, status: 'paused' } }), 'synthetic-user', fixture)).rejects.toThrow('could not be verified');
    await expect(insertSubscription(mockWrite({ data: { id: 'other', status: 'active' } }), 'synthetic-user', fixture)).rejects.toThrow('could not be verified');
    await expect(insertSubscription(mockWrite({ data: { id: fixture.id, status: 'active' } }), 'synthetic-user', { ...fixture, amount: Infinity })).rejects.toThrow('positive amount');
  });
  it('requires the exact owner/id/status acknowledgement for pause and cancellation', async () => {
    const db = mockWrite({ data: { id: fixture.id, status: 'paused' } });
    await expect(updateSubscriptionStatus(db, 'synthetic-user', fixture.id, 'paused')).resolves.toBeUndefined();
    expect(db.match).toHaveBeenCalledWith({ id: fixture.id, user_id: 'synthetic-user' });
    expect(db.update).toHaveBeenCalledWith({ status: 'paused' });
    await expect(updateSubscriptionStatus(mockWrite({ data: null, error: { message: '0 rows' } }), 'synthetic-user', fixture.id, 'cancelled')).rejects.toThrow('0 rows');
    await expect(updateSubscriptionStatus(mockWrite({ data: null }), 'synthetic-user', fixture.id, 'cancelled')).rejects.toThrow('could not be verified');
    await expect(updateSubscriptionStatus(null, 'synthetic-user', fixture.id, 'cancelled')).rejects.toThrow('Sign in');
  });
  it('does not add a USD native amount as SAR or silently round halalas before aggregating', () => {
    expect(monthlySubscriptionAmountSar(fixture, 3.75)).toBeCloseTo(112.4625, 7);
    expect(monthlySubscriptionAmountSar({ ...fixture, amount: 1200.12, currency: 'SAR', cadence: 'yearly' }, 3.75)).toBeCloseTo(100.01, 8);
    expect(monthlySubscriptionAmountSar({ ...fixture, amount: 30, currency: 'SAR', cadence: 'weekly' }, 3.75)).toBe(130);
  });
  it('distinguishes read failure from true empty list and hydrates actual optional fields', async () => {
    const row = {
      id: fixture.id, name: fixture.name, amount: '29.99', currency: 'USD', cadence: 'monthly',
      status: 'active', next_renewal_date: fixture.nextRenewalDate, account_id: 'synthetic-account', category_id: 'utility',
    };
    const db = (subscriptionResult: unknown) => ({
      from: (table: string) => ({
        select: () => ({
          eq: async () => table === 'subscriptions' ? subscriptionResult : { data: [], error: null },
        }),
      }),
    });
    expect((await hydrateFoundationsTables(db({data: null, error: { message: 'timeout' }}), 'synthetic-user')).subscriptions).toBeUndefined();
    expect((await hydrateFoundationsTables(db({data: [], error: null}), 'synthetic-user')).subscriptions).toEqual([]);
    expect((await hydrateFoundationsTables(db({data: [row], error: null}), 'synthetic-user')).subscriptions?.[0]).toMatchObject({
      ...fixture, accountId: 'synthetic-account', categoryId: 'utility',
    });
  });
});

const tx = (id: string, date: string, override: Partial<Transaction> = {}): Transaction => ({
  id, date, description: 'Internet service', accountId: 'account', category: 'Utilities', amount: -99.95,
  type: 'expense', status: 'Approved', ...override,
});

describe('historical recurring bill hints', () => {
  it('recognizes an actual approved expense pattern', () => {
    const patterns = detectRecurringBillPatterns([
      tx('a', '2026-10-20'), tx('b', '2026-11-20'), tx('c', '2026-12-20'),
    ], 2);
    expect(patterns).toHaveLength(1);
    expect(patterns[0].frequency).toBe('monthly');
    expect(Number.isFinite(patterns[0].reliabilityScore)).toBe(true);
  });
  it.each([
    { type: 'income', amount: 99.95 },
    { category: 'Transfer' },
    { category: 'Opening Balance' },
    { category: 'Rewards Statement Credit' },
    { status: 'Pending' },
    { status: 'Rejected' },
    { transferRole: 'principal_out' },
    { amount: 0 },
    { amount: Infinity },
  ] as Partial<Transaction>[])('excludes non-spend or unresolved rows: %j', (override) => {
    expect(detectRecurringBillPatterns([tx('a', '2026-11-20', override), tx('b', '2026-12-20', override)], 2)).toEqual([]);
  });
  it('does not infer a recurring obligation from same-day duplicates or malformed dates', () => {
    expect(detectRecurringBillPatterns([tx('a', '2026-12-20'), tx('b', '2026-12-20')], 2)).toEqual([]);
    expect(detectRecurringBillPatterns([tx('a', 'invalid-date'), tx('b', '2026-12-20')], 2)).toEqual([]);
  });
});
