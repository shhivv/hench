import { act } from 'react';
import { createRoot, type Root, type TestInstance } from 'test-renderer';

import type { SignInEvent } from '@/link/protocol';

import { SignInCard } from '../SignInCard';

const NOW = 1_700_000_000_000;

const mockClock = { now: NOW };
const mockLink = {
  signIn: jest.fn<Promise<unknown>, unknown[]>(async () => ({})),
  cancelSignIn: jest.fn<Promise<unknown>, unknown[]>(async () => ({})),
};

// Read when used: the mock is made before this file's own variables are.
jest.mock('@/link/controller', () => ({
  get link() {
    return mockLink;
  },
}));
jest.mock('@/link/client', () => ({
  LinkError: class LinkError extends Error {
    readonly code: string;
    constructor(mockCode: string, message: string) {
      super(message);
      this.code = mockCode;
    }
  },
}));
jest.mock('@/state/store', () => ({
  useLink: (select: (state: { clockOffset: number }) => unknown) => select({ clockOffset: 0 }),
}));
jest.mock('@/state/hooks', () => ({ useNow: () => mockClock.now }));
// Host stand-ins: the card's own words and fields are what's tested here, not its symbols or press feedback.
jest.mock('../../Icon', () => ({ Icon: () => null }));
jest.mock('../../Moving', () => {
  const { createElement } = jest.requireActual<typeof import('react')>('react');
  return { PressableScale: (props: object & { children?: unknown }) => createElement('PressableScale', props) };
});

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

let root: Root;

beforeEach(() => {
  mockClock.now = NOW;
  mockLink.signIn.mockClear();
  mockLink.cancelSignIn.mockClear();
  root = createRoot();
});

afterEach(() => {
  act(() => root.unmount());
});

async function show(signIn: SignInEvent) {
  await act(async () => root.render(<SignInCard event={signIn} />));
}

const all = (type: string) => root.container.queryAll((node) => node.type === type);
const words = (node: TestInstance): string =>
  node.children.map((child) => (typeof child === 'string' ? child : words(child))).join('');
const text = () => all('Text').map(words);
const fields = () => all('TextInput');
const button = (label: string) => all('PressableScale').find((node) => node.props.accessibilityLabel?.startsWith(label))!;

async function type(field: TestInstance, value: string) {
  await act(async () => field.props.onChangeText(value));
}
async function press(node: TestInstance) {
  await act(async () => node.props.onPress());
}

describe('SignInCard', () => {
  it('asks to sign in to the site, with AutoFill fields, the reason and the time left', async () => {
    await show(event());
    expect(text()).toEqual(
      expect.arrayContaining(['github.com', '5:00', 'Sign in to github.com', 'To check your notifications']),
    );
    expect(text().join(' ')).not.toMatch(/Mac|computer/);
    expect(fields().map((field) => [field.props.textContentType, field.props.autoComplete, !!field.props.secureTextEntry])).toEqual([
      ['username', 'username', false],
      ['password', 'current-password', true],
    ]);
  });

  it('sends what was entered once both are filled, then clears it and waits', async () => {
    await show(event());
    expect(button('Sign in').props.disabled).toBe(true);
    await type(fields()[0], ' sam@example.com ');
    await type(fields()[1], 'correct horse');
    expect(button('Sign in').props.disabled).toBe(false);
    await press(button('Sign in'));

    expect(mockLink.signIn).toHaveBeenCalledWith('1', 1, { username: 'sam@example.com', password: 'correct horse' });
    expect(fields()).toHaveLength(0);
    expect(text()).toContain('Signing in…');
    // Nothing of it stays in the card.
    expect(JSON.stringify(root.container.toJSON())).not.toMatch(/sam@example|correct horse/);
  });

  it('asks again, empty, when it didn’t work', async () => {
    await show(event());
    await type(fields()[0], 'sam');
    await type(fields()[1], 'wrong');
    await press(button('Sign in'));
    await show(event({ attempt: 2, note: 'Didn’t work, try again' }));
    expect(text()).toContain('Didn’t work, try again');
    expect(fields().map((field) => field.props.value)).toEqual(['', '']);
  });

  it('says Signed in when it worked', async () => {
    await show(event({ status: 'signed_in', attempt: 2 }));
    expect(fields()).toHaveLength(0);
    expect(text().join(' ')).toContain('Signed in · github.com');
  });

  it('cancels', async () => {
    await show(event());
    await type(fields()[1], 'half typed');
    await press(button('Cancel'));
    expect(mockLink.cancelSignIn).toHaveBeenCalledWith('1');
    expect(text()).toContain('Cancelling…');
    await show(event({ status: 'cancelled' }));
    expect(text().join(' ')).toContain('Cancelled · github.com');
  });

  it('says Expired once its time is up', async () => {
    await show(event());
    mockClock.now = NOW + 300_000;
    await show(event());
    expect(fields()).toHaveLength(0);
    expect(text().join(' ')).toContain('Expired · github.com');
  });

  it('asks for only a one-time code when the site wants one next', async () => {
    await show(event({ id: 'T1-signin-2', sign_in_id: '2', fields: ['code'], title: 'Enter the code for github.com' }));
    expect(text()).toContain('Enter the code for github.com');
    expect(fields().map((field) => [field.props.textContentType, field.props.autoComplete, field.props.keyboardType])).toEqual([
      ['oneTimeCode', 'one-time-code', 'number-pad'],
    ]);
    await type(fields()[0], '731 905');
    await press(button('Sign in'));
    expect(mockLink.signIn).toHaveBeenCalledWith('2', 1, { code: '731905' });
  });

  it('lets them try again when it couldn’t be sent', async () => {
    mockLink.signIn.mockRejectedValueOnce(new Error('Hench is offline.'));
    await show(event({ fields: ['code'] }));
    await type(fields()[0], '731905');
    await press(button('Sign in'));
    expect(text()).toContain('Hench is offline.');
    expect(fields()).toHaveLength(1);
  });
});
