import type { SignInEvent, SignInField, SignInStatus } from '@/link/protocol';

/** What the person has typed or AutoFill has put in the card's fields. Held by the card only until it's sent. */
export type SignInValues = Partial<Record<SignInField, string>>;

/** How a sign-in ended, as the card says it. */
export type SignInOutcome = Extract<SignInStatus, 'signed_in' | 'sent' | 'failed' | 'cancelled' | 'expired'>;

/**
 * What the card shows:
 * - asking: the fields and Sign In / Cancel, with the time left (and `note` after a try that didn't work);
 * - busy: what they sent is on its way, or being entered on the site (or Cancel is on its way);
 * - ended: one line saying how it went.
 */
export type SignInCardState =
  | { kind: 'asking'; remaining: number; note?: string }
  | { kind: 'busy'; cancelling: boolean }
  | { kind: 'ended'; outcome: SignInOutcome };

/** What the card itself knows: the attempt it sent an answer for, and whether it asked to cancel. */
export type SignInLocal = { sentAttempt?: number; cancelling?: boolean };

/** The card's state for the event at `now` (the Mac's clock). Past `expires_at` it says Expired without waiting. */
export function signInCardState(event: SignInEvent, now: number, local: SignInLocal = {}): SignInCardState {
  switch (event.status) {
    case 'signed_in':
    case 'sent':
    case 'failed':
    case 'cancelled':
    case 'expired':
      return { kind: 'ended', outcome: event.status };
    case 'signing_in':
      return { kind: 'busy', cancelling: false };
    case 'pending':
      if (now >= event.expires_at) return { kind: 'ended', outcome: 'expired' };
      if (local.cancelling) return { kind: 'busy', cancelling: true };
      if (local.sentAttempt === event.attempt) return { kind: 'busy', cancelling: false };
      return { kind: 'asking', remaining: event.expires_at - now, note: event.note };
  }
}

/** The line a card that ended shows. */
export const OUTCOME_WORDS: Record<SignInOutcome, string> = {
  signed_in: 'Signed in',
  sent: 'Sent',
  failed: 'Didn’t work',
  cancelled: 'Cancelled',
  expired: 'Expired',
};

/** One field of the card: how iOS fills it (AutoFill from Apple Passwords) and the keyboard it brings. */
export type SignInFieldSpec = {
  field: SignInField;
  placeholder: string;
  textContentType: 'username' | 'password' | 'oneTimeCode';
  autoComplete: 'username' | 'current-password' | 'one-time-code';
  keyboardType: 'email-address' | 'default' | 'number-pad';
  secure: boolean;
};

const SPECS: Record<SignInField, SignInFieldSpec> = {
  username: {
    field: 'username',
    placeholder: 'Username or email',
    textContentType: 'username',
    autoComplete: 'username',
    keyboardType: 'email-address',
    secure: false,
  },
  password: {
    field: 'password',
    placeholder: 'Password',
    textContentType: 'password',
    autoComplete: 'current-password',
    keyboardType: 'default',
    secure: true,
  },
  code: {
    field: 'code',
    placeholder: 'Code',
    textContentType: 'oneTimeCode',
    autoComplete: 'one-time-code',
    keyboardType: 'number-pad',
    secure: false,
  },
};

/** The card's fields, in the order a sign-in form has them. */
export function signInFields(event: Pick<SignInEvent, 'fields'>): SignInFieldSpec[] {
  return (['username', 'password', 'code'] as const).filter((field) => event.fields.includes(field)).map((field) => SPECS[field]);
}

/**
 * What Sign In sends: only the fields the card asks for, the username trimmed and the code without spaces or dashes,
 * the password as typed. Null while one is empty.
 */
export function signInAnswer(event: Pick<SignInEvent, 'fields'>, values: SignInValues): SignInValues | null {
  const answer: SignInValues = {};
  for (const { field } of signInFields(event)) {
    const raw = values[field] ?? '';
    const value = field === 'username' ? raw.trim() : field === 'code' ? raw.replace(/[\s-]/g, '') : raw;
    if (!value) return null;
    answer[field] = value;
  }
  return answer;
}
