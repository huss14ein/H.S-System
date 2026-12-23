/**
 * Household Autopilot “Auto-setup” — single resolver for profile + salary source.
 * Budgets button must call this (not a missing `suggestedProfile` on the plan result).
 */
import type { HouseholdEngineProfile } from './householdBudgetEngine';
import {
  deriveEngineProfileFromRiskProfile,
  suggestProfileFromIncomeVariance,
} from './householdBudgetEngine';
import type { HouseholdMonthlyOverride } from './householdBudgetEngine';

export type HouseholdAutoSetupResult = {
  profile: HouseholdEngineProfile;
  /** Empty string clears manual override so UI uses income-history average. */
  expectedMonthlySalary: number | '';
  adults: number;
  kids: number;
  /** Clear monthly scenario overrides so projections match live txs. */
  clearOverrides: boolean;
  /** Pre-fill bulk-add salary when income history exists. */
  bulkAddSalary: number | '';
  messages: string[];
};

export type HouseholdProfileSnapshot = {
  adults: number;
  kids: number;
  overrides: HouseholdMonthlyOverride[];
  profile: HouseholdEngineProfile;
  /** Positive override, or `null` when Auto-setup clears a prior override (must persist — not omit). */
  expectedMonthlySalary?: number | null;
};

/** JSON shape persisted locally and in `household_budget_profiles.profile`. */
export function buildHouseholdProfileSnapshot(
  setup: Pick<HouseholdAutoSetupResult, 'adults' | 'kids' | 'profile' | 'expectedMonthlySalary' | 'clearOverrides'>,
  prevOverrides: HouseholdMonthlyOverride[] = [],
): HouseholdProfileSnapshot {
  return {
    adults: setup.adults,
    kids: setup.kids,
    profile: setup.profile,
    overrides: setup.clearOverrides ? [] : prevOverrides,
    // Explicit null so JSON.stringify / Supabase keep the key — loaders clear local overrides.
    expectedMonthlySalary:
      typeof setup.expectedMonthlySalary === 'number' && setup.expectedMonthlySalary > 0
        ? setup.expectedMonthlySalary
        : null,
  };
}

/** Explicit owner-profile save only. A failed/unknown read must never be treated as a new row. */
export type HouseholdProfileBaseline = { ownerId: string; profile: Record<string, unknown> | null };
export async function persistHouseholdProfileSnapshot(args: {
  snapshot: HouseholdProfileSnapshot;
  supabase: NonNullable<typeof import('./supabaseClient').supabase>;
  ownerId: string;
  baseline: HouseholdProfileBaseline;
}): Promise<HouseholdProfileBaseline> {
  if (!args.ownerId || args.baseline.ownerId !== args.ownerId) throw new Error('Profile owner changed. Reload before saving.');
  if (!Number.isSafeInteger(args.snapshot.adults) || args.snapshot.adults < 1 ||
      !Number.isSafeInteger(args.snapshot.kids) || args.snapshot.kids < 0 ||
      (args.snapshot.expectedMonthlySalary != null && (!Number.isFinite(args.snapshot.expectedMonthlySalary) || args.snapshot.expectedMonthlySalary <= 0))) {
    throw new Error('Invalid household profile inputs.');
  }
  const payload = { ...(args.baseline.profile ?? {}), ...args.snapshot };
  // Insert only after a confirmed missing row. Compare the original JSONB on update:
  // another device/tab must not be silently overwritten, even if updated_at was not maintained.
  const table = args.supabase.from('household_budget_profiles');
  const result = args.baseline.profile === null
    ? await table.insert({ user_id: args.ownerId, profile: payload }).select('profile').maybeSingle()
    : await table.update({ profile: payload }).eq('user_id', args.ownerId)
      .eq('profile', JSON.stringify(args.baseline.profile)).select('profile').maybeSingle();
  if (result.error || !result.data?.profile) throw new Error('Profile was not saved. Reload to verify the latest profile and try again.');
  try { localStorage.setItem(`household-profile:${args.ownerId}`, JSON.stringify(result.data.profile)); } catch { /* cache optional */ }
  return { ownerId: args.ownerId, profile: result.data.profile as Record<string, unknown> };
}

export function resolveHouseholdAutoSetup(args: {
  currentProfile: HouseholdEngineProfile;
  riskProfileRaw?: string | null;
  monthlyActualIncome: number[];
  suggestedMonthlySalary: number;
  adults: number;
  kids: number;
}): HouseholdAutoSetupResult {
  const messages: string[] = [];
  const adults = Math.max(1, Math.round(Number(args.adults) || 1));
  const kids = Math.max(0, Math.round(Number(args.kids) || 0));

  const fromVariance = suggestProfileFromIncomeVariance(args.monthlyActualIncome);
  const fromRisk = deriveEngineProfileFromRiskProfile(
    args.currentProfile,
    String(args.riskProfileRaw || ''),
  );
  let profile: HouseholdEngineProfile = args.currentProfile;
  if (fromVariance) {
    profile = fromVariance;
    messages.push(`Profile → ${fromVariance} (income variance)`);
  } else if (fromRisk && fromRisk !== 'Moderate') {
    profile = fromRisk;
    messages.push(`Profile → ${fromRisk} (risk settings)`);
  } else if (args.currentProfile) {
    profile = args.currentProfile;
    messages.push(`Profile kept: ${args.currentProfile}`);
  }

  const suggested = Math.max(0, Math.round(Number(args.suggestedMonthlySalary) || 0));
  if (suggested > 0) {
    messages.push(`Salary → auto from income history (${suggested.toLocaleString()} SAR/mo)`);
  } else {
    messages.push('Salary: no income history yet — add salary transactions or set an override');
  }

  return {
    profile,
    expectedMonthlySalary: '',
    adults,
    kids,
    clearOverrides: true,
    bulkAddSalary: suggested > 0 ? suggested : '',
    messages,
  };
}
