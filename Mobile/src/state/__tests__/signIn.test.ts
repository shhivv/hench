import type { SignInEvent } from '@/link/protocol';

import { OUTCOME_WORDS, signInAnswer, signInCardState, signInFields } from '../signIn';

const NOW = 1_700_000_000_000;

const event = (extra: Partial<SignInEvent> = {}): SignInEvent => ({
  id: 'T1-signin-1',
  seq: 1,
  at: NOW,
  task_id: 'T1',
  kind: 'sign_in',
  sign_in_id: '1',
  site: 'github.com',
  title: 'Sign in to github.com',
  detail: 'To check your notifications',
  fields: ['username', 'password'],
  attempt: 1,
  status: 'pending',
  expires_at: NOW + 300_000,
  ...extra,
});

describe('the sign-in card', () => {
  it('asks with the time left until it expires', () => {
    expect(signInCardState(event(), NOW + 60_000)).toEqual({ kind: 'asking', remaining: 240_000, note: undefined });
  });

  it('waits once Sign In sent this attempt, while it’s entered on the site', () => {
    expect(signInCardState(event(), NOW, { sentAttempt: 1 })).toEqual({ kind: 'busy', cancelling: false });
    expect(signInCardState(event({ status: 'signing_in', attempt: 2 }), NOW, { sentAttempt: 1 })).toEqual({
      kind: 'busy',
      cancelling: false,
    });
  });

  it('says it didn’t work and asks again when the site wanted another try', () => {
    const again = event({ attempt: 2, note: 'Didn’t work, try again' });
    expect(signInCardState(again, NOW, { sentAttempt: 1 })).toMatchObject({
      kind: 'asking',
      note: 'Didn’t work, try again',
    });
  });

  it('says how it ended', () => {
    expect(signInCardState(event({ status: 'signed_in' }), NOW)).toEqual({ kind: 'ended', outcome: 'signed_in' });
    expect(signInCardState(event({ status: 'failed' }), NOW)).toEqual({ kind: 'ended', outcome: 'failed' });
    expect(signInCardState(event({ status: 'sent' }), NOW)).toEqual({ kind: 'ended', outcome: 'sent' });
    expect(OUTCOME_WORDS.signed_in).toBe('Signed in');
  });

  it('cancels: waiting while Cancel is on its way, then Cancelled', () => {
    expect(signInCardState(event(), NOW, { cancelling: true })).toEqual({ kind: 'busy', cancelling: true });
    // Stop on the task cancels it the same way.
    expect(signInCardState(event({ status: 'cancelled' }), NOW)).toEqual({ kind: 'ended', outcome: 'cancelled' });
    expect(OUTCOME_WORDS.cancelled).toBe('Cancelled');
  });

  it('says Expired as soon as its time is up, before the computer says so', () => {
    expect(signInCardState(event(), NOW + 299_999).kind).toBe('asking');
    expect(signInCardState(event(), NOW + 300_000)).toEqual({ kind: 'ended', outcome: 'expired' });
    expect(signInCardState(event(), NOW + 300_000, { sentAttempt: 1 })).toEqual({ kind: 'ended', outcome: 'expired' });
    expect(signInCardState(event({ status: 'expired' }), NOW)).toEqual({ kind: 'ended', outcome: 'expired' });
    expect(OUTCOME_WORDS.expired).toBe('Expired');
  });

  it('has fields AutoFill fills from Apple Passwords', () => {
    const fields = signInFields(event({ fields: ['password', 'username'] }));
    expect(fields.map((field) => [field.field, field.textContentType, field.autoComplete, field.secure])).toEqual([
      ['username', 'username', 'username', false],
      ['password', 'password', 'current-password', true],
    ]);
  });

  it('asks for only a one-time code when that’s what the site wants next', () => {
    const code = event({ fields: ['code'], title: 'Enter the code for github.com' });
    expect(signInFields(code)).toEqual([
      expect.objectContaining({ field: 'code', textContentType: 'oneTimeCode', autoComplete: 'one-time-code', keyboardType: 'number-pad' }),
    ]);
    expect(signInAnswer(code, { code: ' 731-905 ' })).toEqual({ code: '731905' });
  });

  it('sends only what it asks for, once every field is filled', () => {
    const asked = event();
    expect(signInAnswer(asked, {})).toBeNull();
    expect(signInAnswer(asked, { username: '  sam@example.com ', password: '' })).toBeNull();
    expect(signInAnswer(asked, { username: '  sam@example.com ', password: ' pass word ', code: '123' })).toEqual({
      username: 'sam@example.com',
      password: ' pass word ',
    });
  });
});
