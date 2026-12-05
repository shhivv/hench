import { redirectSystemPath } from '@/app/+native-intent';
import { useLink } from '@/state/store';

describe('links that open the app', () => {
  it('sends a pairing code to Connect with the offer', () => {
    useLink.setState({ offer: null });
    expect(redirectSystemPath({ path: 'hench://pair?v=1&id=m&n=Mac&h=10.0.0.2&p=7000&fp=abc&c=123456', initial: true })).toBe(
      '/connect',
    );
    expect(useLink.getState().offer).not.toBeNull();
  });

  it('opens the conversation from the Live Activity', () => {
    expect(redirectSystemPath({ path: 'hench://work', initial: false })).toBe('/');
  });

  it('keeps the app’s own screens', () => {
    for (const path of ['/', '/connect', '/hench', '/hench/computer', '/live/t1', '/thread/abc?x=1']) {
      expect(redirectSystemPath({ path, initial: false })).toBe(path);
    }
  });

  it('opens the conversation for a link it doesn’t know, never a missing screen', () => {
    for (const path of ['hench://settings', 'hench://', '/nope', '/thread', 'https://example.com/x']) {
      expect(redirectSystemPath({ path, initial: true })).toBe('/');
    }
  });
});
