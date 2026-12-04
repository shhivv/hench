import { StyleSheet, Text, View } from 'react-native';

import type { ApprovalEvent, AssistantEvent, NoticeEvent, UserEvent } from '@/link/protocol';

import { Icon, type SymbolName } from './Icon';
import { type, usePalette } from './theme';

export function UserBubble({ event }: { event: UserEvent }) {
  const colors = usePalette();
  return (
    <View style={[styles.bubble, { backgroundColor: colors.myBubble }]}>
      <Text style={[type.body, { color: colors.onMyBubble }]} selectable>
        {event.text}
      </Text>
    </View>
  );
}

export function AssistantText({ event }: { event: AssistantEvent }) {
  const colors = usePalette();
  return (
    <Text style={[type.body, styles.assistant, { color: colors.label }]} selectable>
      {event.text}
      {event.streaming ? <Text style={{ color: colors.tertiaryLabel }}> ●</Text> : null}
    </Text>
  );
}

/** "Allowed · Send in Mail": the decision, kept in the thread after the sheet is gone. */
export function ApprovalLine({ event }: { event: ApprovalEvent }) {
  const colors = usePalette();
  const what = event.title.replace(/\?+\s*$/, '');
  const look: Record<ApprovalEvent['status'], { symbol: SymbolName; tint: string; word: string }> = {
    pending: { symbol: 'hand.raised.fill', tint: colors.orange, word: 'Waiting for you' },
    approved: { symbol: 'checkmark.shield.fill', tint: colors.green, word: 'Allowed' },
    denied: { symbol: 'xmark.shield.fill', tint: colors.red, word: 'Not allowed' },
    expired: { symbol: 'clock.badge.xmark', tint: colors.secondaryLabel, word: 'Expired' },
  };
  const { symbol, tint, word } = look[event.status];
  return (
    <View style={styles.decision} accessible accessibilityLabel={`${word}: ${what}`}>
      <Icon name={symbol} size={14} color={tint} />
      <Text style={[type.footnote, { color: colors.secondaryLabel }]}>
        <Text style={{ color: colors.label, fontWeight: '600' }}>{word}</Text> · {what}
      </Text>
    </View>
  );
}

const PANES = {
  accessibility: 'Accessibility',
  screen_recording: 'Screen Recording',
  automation: 'Automation',
} as const;

export function NoticeCard({ event }: { event: NoticeEvent }) {
  const colors = usePalette();
  const look = {
    info: { symbol: 'info.circle.fill' as const, tint: colors.accentText },
    warning: { symbol: 'exclamationmark.triangle.fill' as const, tint: colors.orange },
    error: { symbol: 'xmark.octagon.fill' as const, tint: colors.red },
  }[event.level];
  return (
    <View style={[styles.notice, { backgroundColor: colors.raised }]}>
      <Icon name={look.symbol} size={17} color={look.tint} style={styles.noticeIcon} />
      <View style={styles.noticeText}>
        <Text style={[type.subheadline, { color: colors.label }]}>{event.text}</Text>
        {event.action?.kind === 'open_settings_on_mac' ? (
          <Text style={[type.footnote, { color: colors.secondaryLabel, marginTop: 4 }]}>
            On your computer: System Settings › Privacy & Security › {PANES[event.action.pane] ?? 'Privacy'}
          </Text>
        ) : null}
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  bubble: {
    alignSelf: 'flex-end',
    maxWidth: '82%',
    borderRadius: 20,
    paddingHorizontal: 14,
    paddingVertical: 9,
  },
  assistant: { alignSelf: 'stretch' },
  decision: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 6, paddingVertical: 2 },
  notice: { flexDirection: 'row', gap: 10, borderRadius: 16, padding: 14 },
  noticeIcon: { marginTop: 1 },
  noticeText: { flex: 1 },
});
