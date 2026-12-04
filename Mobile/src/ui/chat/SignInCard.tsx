import { useRef, useState } from 'react';
import { ActivityIndicator, StyleSheet, Text, TextInput, View } from 'react-native';

import { LinkError } from '@/link/client';
import { link } from '@/link/controller';
import type { SignInEvent, SignInField } from '@/link/protocol';
import { formatClock } from '@/state/fold';
import { useNow } from '@/state/hooks';
import {
  OUTCOME_WORDS,
  signInAnswer,
  signInCardState,
  signInFields,
  type SignInLocal,
  type SignInOutcome,
  type SignInValues,
} from '@/state/signIn';
import { useLink } from '@/state/store';

import { Icon, type SymbolName } from '../Icon';
import { PressableScale } from '../Moving';
import { type, usePalette } from '../theme';

/**
 * Hench asks them to sign in to a site, in the conversation: native fields that AutoFill fills from Apple Passwords,
 * then Sign In or Cancel. What they enter stays in this card only until Sign In sends it, and is cleared then.
 */
export function SignInCard({ event }: { event: SignInEvent }) {
  const colors = usePalette();
  const clockOffset = useLink((state) => state.clockOffset);
  const [local, setLocal] = useState<SignInLocal>({});
  const [values, setValues] = useState<SignInValues>({});
  const [error, setError] = useState<string | null>(null);
  const inputs = useRef<Partial<Record<SignInField, React.ComponentRef<typeof TextInput> | null>>>({});
  const live = event.status === 'pending' || event.status === 'signing_in';
  const now = useNow(500, live);
  const state = signInCardState(event, now + clockOffset, local);

  if (state.kind === 'ended') return <SignInLine event={event} outcome={state.outcome} />;

  const fields = signInFields(event);
  const answer = signInAnswer(event, values);
  const asking = state.kind === 'asking';

  const submit = async () => {
    if (!asking || !answer) return;
    const attempt = event.attempt;
    setError(null);
    setLocal({ sentAttempt: attempt });
    // Nothing keeps it here once it's on its way.
    setValues({});
    try {
      await link.signIn(event.sign_in_id, attempt, answer);
    } catch (failure) {
      // `not_found`: it's over, or already sent; the card follows the sign-in as it changes.
      if (failure instanceof LinkError && failure.code === 'not_found') return;
      setLocal({});
      setError(failure instanceof Error ? failure.message : 'Couldn’t reach Hench. Try again.');
    }
  };

  const cancel = async () => {
    if (!asking) return;
    setError(null);
    setLocal({ cancelling: true });
    setValues({});
    try {
      await link.cancelSignIn(event.sign_in_id);
    } catch (failure) {
      if (failure instanceof LinkError && failure.code === 'not_found') return;
      setLocal({});
      setError(failure instanceof Error ? failure.message : 'Couldn’t reach Hench. Try again.');
    }
  };

  return (
    <View style={[styles.card, { backgroundColor: colors.raised }]}>
      <View style={styles.header}>
        <View style={styles.site}>
          <Icon name="key.fill" size={15} color={colors.secondaryLabel} />
          <Text style={[type.subheadline, styles.siteName, { color: colors.label }]} numberOfLines={1}>
            {event.site}
          </Text>
        </View>
        {asking ? (
          <View style={[styles.timer, { backgroundColor: colors.tertiaryFill }]}>
            <Icon name="timer" size={12} weight="semibold" color={colors.secondaryLabel} />
            <Text
              style={[type.footnote, styles.clock, { color: colors.secondaryLabel }]}
              accessibilityLabel={`Expires in ${Math.ceil(state.remaining / 1000)} seconds`}
            >
              {formatClock(state.remaining + 999)}
            </Text>
          </View>
        ) : null}
      </View>

      <Text style={[type.headline, { color: colors.label }]} accessibilityRole="header">
        {event.title}
      </Text>
      {event.detail ? (
        <Text style={[type.subheadline, styles.detail, { color: colors.secondaryLabel }]}>{event.detail}</Text>
      ) : null}

      {asking ? (
        <>
          {state.note ? <Text style={[type.footnote, styles.note, { color: colors.red }]}>{state.note}</Text> : null}
          <View style={styles.fields}>
            {fields.map((spec, index) => {
              const last = index === fields.length - 1;
              return (
                <TextInput
                  key={spec.field}
                  ref={(input) => {
                    inputs.current[spec.field] = input;
                  }}
                  value={values[spec.field] ?? ''}
                  onChangeText={(text) => setValues((current) => ({ ...current, [spec.field]: text }))}
                  placeholder={spec.placeholder}
                  placeholderTextColor={colors.tertiaryLabel}
                  accessibilityLabel={spec.placeholder}
                  textContentType={spec.textContentType}
                  autoComplete={spec.autoComplete}
                  keyboardType={spec.keyboardType}
                  secureTextEntry={spec.secure}
                  autoCapitalize="none"
                  autoCorrect={false}
                  spellCheck={false}
                  autoFocus={spec.field === 'code'}
                  returnKeyType={last ? 'go' : 'next'}
                  submitBehavior={last ? 'blurAndSubmit' : 'submit'}
                  onSubmitEditing={() => {
                    if (last) void submit();
                    else inputs.current[fields[index + 1].field]?.focus();
                  }}
                  style={[type.body, styles.input, { color: colors.label, backgroundColor: colors.tertiaryFill }]}
                />
              );
            })}
          </View>
          <Text style={[type.footnote, styles.privacy, { color: colors.secondaryLabel }]}>
            Goes only to {event.site}, and isn’t kept.
          </Text>
        </>
      ) : (
        <View style={styles.busy}>
          <ActivityIndicator color={colors.secondaryLabel} />
          <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>
            {state.cancelling ? 'Cancelling…' : event.fields.includes('password') ? 'Signing in…' : 'Sending…'}
          </Text>
        </View>
      )}

      {error ? <Text style={[type.footnote, styles.error, { color: colors.red }]}>{error}</Text> : null}

      {asking ? (
        <View style={styles.buttons}>
          <PressableScale
            onPress={() => void cancel()}
            accessibilityRole="button"
            accessibilityLabel={`Cancel signing in to ${event.site}`}
            style={[styles.button, { backgroundColor: colors.fill }]}
          >
            <Text style={[type.headline, { color: colors.label }]}>Cancel</Text>
          </PressableScale>
          <PressableScale
            onPress={() => void submit()}
            disabled={!answer}
            accessibilityRole="button"
            accessibilityLabel={`Sign in to ${event.site}`}
            accessibilityState={{ disabled: !answer }}
            style={[styles.button, { backgroundColor: colors.accent, opacity: answer ? 1 : 0.4 }]}
          >
            <Text style={[type.headline, { color: colors.onAccent }]}>
              {event.fields.includes('password') ? 'Sign In' : 'Send'}
            </Text>
          </PressableScale>
        </View>
      ) : null}
    </View>
  );
}

/** A sign-in that's over, in one line, as an approval that's been answered shows. */
function SignInLine({ event, outcome }: { event: SignInEvent; outcome: SignInOutcome }) {
  const colors = usePalette();
  const look: Record<SignInOutcome, { symbol: SymbolName; tint: string }> = {
    signed_in: { symbol: 'checkmark.shield.fill', tint: colors.green },
    sent: { symbol: 'arrow.right.circle.fill', tint: colors.accentText },
    failed: { symbol: 'exclamationmark.triangle.fill', tint: colors.orange },
    cancelled: { symbol: 'xmark.circle.fill', tint: colors.secondaryLabel },
    expired: { symbol: 'clock.badge.xmark', tint: colors.secondaryLabel },
  };
  const { symbol, tint } = look[outcome];
  const word = OUTCOME_WORDS[outcome];
  return (
    <View style={styles.line} accessible accessibilityLabel={`${word}: ${event.site}`}>
      <Icon name={symbol} size={14} color={tint} />
      <Text style={[type.footnote, { color: colors.secondaryLabel }]}>
        <Text style={{ color: colors.label, fontWeight: '600' }}>{word}</Text> · {event.site}
      </Text>
    </View>
  );
}

const styles = StyleSheet.create({
  card: { borderRadius: 16, padding: 14 },
  header: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginBottom: 10 },
  site: { flexDirection: 'row', alignItems: 'center', gap: 6, flexShrink: 1 },
  siteName: { fontWeight: '600', flexShrink: 1 },
  timer: { flexDirection: 'row', alignItems: 'center', gap: 4, paddingHorizontal: 9, height: 26, borderRadius: 13 },
  clock: { fontVariant: ['tabular-nums'], fontWeight: '600' },
  detail: { marginTop: 2 },
  note: { marginTop: 8 },
  fields: { gap: 8, marginTop: 12 },
  input: { height: 44, borderRadius: 10, paddingHorizontal: 12, paddingVertical: 0 },
  privacy: { marginTop: 8 },
  busy: { flexDirection: 'row', alignItems: 'center', gap: 8, marginTop: 12 },
  error: { marginTop: 10 },
  buttons: { flexDirection: 'row', gap: 12, marginTop: 14 },
  button: { flex: 1, height: 54, borderRadius: 27, alignItems: 'center', justifyContent: 'center' },
  line: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 6, paddingVertical: 2 },
});
