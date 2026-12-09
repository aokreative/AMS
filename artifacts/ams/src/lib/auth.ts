export const MIN_PASSWORD_LENGTH = 8;

/** Pages a signed-out visitor may stay on (the auth context does not bounce them to /login). */
const PUBLIC_AUTH_PATHS = ['/login', '/register', '/join', '/forgot-password', '/reset-password', '/privacy', '/terms', '/demo'];

export function isPublicAuthPath(path: string): boolean {
  return PUBLIC_AUTH_PATHS.includes(path);
}

/** Validation for choosing a new password; null when it is acceptable. */
export function newPasswordError(password: string, confirm: string): string | null {
  if (password.length < MIN_PASSWORD_LENGTH) return `Password must be at least ${MIN_PASSWORD_LENGTH} characters.`;
  if (password !== confirm) return "The passwords don't match.";
  return null;
}

/** What happened after supabase.auth.signUp. */
export function signUpOutcome(data: {
  user?: { identities?: unknown[] | null } | null;
  session?: unknown | null;
}): 'signed_in' | 'verify' | 'exists' {
  if (data.session) return 'signed_in';
  // Supabase hides an already-registered email by returning a user with no identities.
  if (data.user && Array.isArray(data.user.identities) && data.user.identities.length === 0) return 'exists';
  return 'verify';
}

export function isEmailNotConfirmed(message: string | null | undefined): boolean {
  return /email not confirmed/i.test(message ?? '');
}

/** Digits only, at most 8 (Supabase email codes are 6 by default, configurable up to 8). */
export function cleanCode(input: string): string {
  return input.replace(/\D/g, '').slice(0, 8);
}

export function isCompleteCode(code: string): boolean {
  return /^\d{6,8}$/.test(code);
}

/** Where the register page should send a visitor who is (or becomes) signed in. */
export function registerNextStep(s: {
  signedIn: boolean;
  hasProfile: boolean;
  busy: boolean;
  step: 'form' | 'code' | 'finish';
}): 'dashboard' | 'finish' | null {
  if (!s.signedIn || s.busy || s.step === 'code') return null;
  return s.hasProfile ? 'dashboard' : 'finish';
}

/** Signed in, profile already fetched for this user, and none exists: they still need to create the agency. */
export function needsAgencySetup(sessionUserId: string | null, profileLoadedFor: string | null, hasProfile: boolean): boolean {
  return !!sessionUserId && profileLoadedFor === sessionUserId && !hasProfile;
}

/**
 * Joining from an invite: what to do after sign-up (`outcome`) or after a
 * sign-in attempt (`signInError`). An unconfirmed email goes to the code step.
 */
export function joinNextStep(
  r: { outcome: 'signed_in' | 'verify' | 'exists' } | { signInError: string | null },
): 'accept' | 'code' | 'signin' | 'error' {
  if ('outcome' in r) {
    if (r.outcome === 'signed_in') return 'accept';
    if (r.outcome === 'verify') return 'code';
    return 'signin';
  }
  if (!r.signInError) return 'accept';
  return isEmailNotConfirmed(r.signInError) ? 'code' : 'error';
}

/**
 * The token in a password-reset link that points at amshub.app itself
 * (/reset-password?token_hash=…&type=recovery), or null for any other link.
 * Links on our own domain keep reset emails out of spam.
 */
export function recoveryTokenHash(search: string): string | null {
  const q = new URLSearchParams(search);
  const hash = q.get('token_hash');
  return hash && q.get('type') === 'recovery' ? hash : null;
}
