import type { User } from '@supabase/supabase-js';

/** The server profile is the only authority. A missing, stale, rejected, pending,
 * or malformed approval field must never create effective access. */
export function approvalFlagsFromUserRow(data: Record<string, unknown> | null): {
  approved: boolean;
  signupRejected: boolean;
} | null {
  if (data == null) return null;
  const signupRejected = data.signup_rejected === true;
  const role = typeof data.role === 'string' ? data.role.trim().toLowerCase() : '';
  const validRole = ['admin','restricted','viewer','member','user'].includes(role);
  return { approved: validRole && data.approved === true && data.signup_rejected === false, signupRejected };
}

/** Authenticated real-data routes require an explicitly approved server profile in all builds. */
export function isSignupApprovalEnforced(): boolean {
  return true;
}
export type EffectiveAppAccess = {
  approved: boolean;
  signupRejected: boolean;
  hardBlockShell: boolean;
};
export function resolveEffectiveAppAccess(
  row: Record<string, unknown> | null,
  _authUser: User | null,
): EffectiveAppAccess {
  const flags = approvalFlagsFromUserRow(row);
  const approved = flags?.approved === true;
  return { approved, signupRejected: flags?.signupRejected === true, hardBlockShell: !approved };
}
