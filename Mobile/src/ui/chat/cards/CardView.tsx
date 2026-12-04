import { SymbolView, type SymbolViewProps } from 'expo-symbols';
import type { ReactNode } from 'react';
import { Linking, Pressable, StyleSheet, Text, View } from 'react-native';

import type { Card, CardAirport, CardEvent } from '@/link/protocol';

import { Icon, type SymbolName } from '../../Icon';
import { type, usePalette, type Palette } from '../../theme';
import { BubbleBody } from '../Bubbles';
import { dayAndMonth, shortHour } from './dates';

type Of<K extends Card['kind']> = Extract<Card, { kind: K }>;

/**
 * Details Hench shows as a ready-made component: a flight, the weather, a place or an event, on Hench's side of the
 * conversation like a rich link in Messages. A kind this phone doesn't draw shows as words.
 */
export function CardView({ event }: { event: CardEvent }) {
  const colors = usePalette();
  const card = event.card;
  let body: ReactNode;
  switch (card.kind) {
    case 'flight':
      body = <FlightCard card={card} colors={colors} />;
      break;
    case 'weather':
      body = <WeatherCard card={card} colors={colors} />;
      break;
    case 'place':
      body = <PlaceCard card={card} colors={colors} />;
      break;
    case 'event':
      body = <EventCard card={card} colors={colors} />;
      break;
    default:
      return (
        <View style={styles.row}>
          <BubbleBody side="hench" text={event.text} position="single" colors={colors} />
        </View>
      );
  }
  return (
    <View style={styles.row}>
      <View
        style={[styles.card, { backgroundColor: colors.incoming }]}
        accessible
        accessibilityLabel={event.text}
        accessibilityRole="summary"
      >
        {body}
        {card.note ? <Text style={[type.footnote, styles.note, { color: colors.secondaryLabel }]}>{card.note}</Text> : null}
      </View>
    </View>
  );
}

// MARK: Flight

/** How a flight's status reads: its colour and its words. */
function flightStatus(card: Of<'flight'>, colors: Palette): { color: string; label: string } | null {
  const status = card.status?.toLowerCase();
  if (!status) return null;
  const label = status.charAt(0).toUpperCase() + status.slice(1) + (card.delay_minutes ? ` · ${delay(card.delay_minutes)}` : '');
  if (/cancel|divert/.test(status)) return { color: colors.red, label };
  if (/delay|late/.test(status) || card.delay_minutes) return { color: colors.orange, label };
  return { color: colors.green, label };
}

function delay(minutes: number): string {
  return minutes >= 60 ? `${Math.floor(minutes / 60)}h ${minutes % 60 ? `${minutes % 60}m` : ''}`.trim() : `${minutes} min`;
}

function FlightCard({ card, colors }: { card: Of<'flight'>; colors: Palette }) {
  const status = flightStatus(card, colors);
  const where = (airport: CardAirport) =>
    [airport.terminal ? `Terminal ${airport.terminal}` : null, airport.gate ? `Gate ${airport.gate}` : null]
      .filter(Boolean)
      .join(' · ');
  const facts = [card.date, card.stops, where(card.from), card.seat ? `Seat ${card.seat}` : null].filter(Boolean) as string[];
  return (
    <>
      <View style={styles.header}>
        <Icon name="airplane" size={13} weight="semibold" color={colors.secondaryLabel} />
        <Text style={[type.footnote, styles.flex, { color: colors.secondaryLabel }]} numberOfLines={1}>
          {[card.number, card.airline].filter(Boolean).join(' · ')}
        </Text>
        {status ? (
          <View style={[styles.pill, { backgroundColor: `${status.color}29` }]}>
            <Text style={[type.caption, styles.pillText, { color: status.color }]}>{status.label}</Text>
          </View>
        ) : card.price ? (
          // An option from a search: what it costs is what they compare.
          <Text style={[type.headline, { color: colors.label }]} numberOfLines={1}>
            {card.price}
          </Text>
        ) : null}
      </View>
      <View style={styles.route}>
        <Airport airport={card.from} align="left" colors={colors} />
        <View style={styles.path}>
          <View style={styles.pathLine}>
            <View style={[styles.rule, { backgroundColor: colors.fill }]} />
            <Icon name="airplane" size={14} color={colors.label} />
            <View style={[styles.rule, { backgroundColor: colors.fill }]} />
          </View>
          {card.duration ? <Text style={[type.caption, { color: colors.secondaryLabel }]}>{card.duration}</Text> : null}
        </View>
        <Airport airport={card.to} align="right" colors={colors} />
      </View>
      {facts.length ? (
        <View style={[styles.footer, { borderTopColor: colors.fill }]}>
          {facts.map((fact) => (
            <Text key={fact} style={[type.footnote, { color: colors.secondaryLabel }]}>
              {fact}
            </Text>
          ))}
        </View>
      ) : null}
    </>
  );
}

function Airport({ airport, align, colors }: { airport: CardAirport; align: 'left' | 'right'; colors: Palette }) {
  const textAlign = align;
  return (
    <View style={[styles.airport, { alignItems: align === 'left' ? 'flex-start' : 'flex-end' }]}>
      <Text style={[styles.code, { color: colors.label, textAlign }]}>{airport.code}</Text>
      {airport.time ? <Text style={[type.subheadline, styles.time, { color: colors.label, textAlign }]}>{airport.time}</Text> : null}
      {airport.city ? (
        <Text style={[type.caption, { color: colors.secondaryLabel, textAlign }]} numberOfLines={1}>
          {airport.city}
        </Text>
      ) : null}
      {airport.date ? (
        // Landing on another day than it leaves.
        <Text style={[type.caption, { color: colors.orange, textAlign }]} numberOfLines={1}>
          {airport.date}
        </Text>
      ) : null}
    </View>
  );
}

// MARK: Weather

/** The SF Symbol for a condition in words, in the system's weather colours. */
function weatherSymbol(condition = ''): SymbolName {
  const words = condition.toLowerCase();
  if (/thunder|storm/.test(words)) return 'cloud.bolt.rain.fill';
  if (/snow|sleet|flurr/.test(words)) return 'cloud.snow.fill';
  if (/rain|shower|drizzle/.test(words)) return 'cloud.rain.fill';
  if (/fog|mist|haze|smoke/.test(words)) return 'cloud.fog.fill';
  if (/wind|breez/.test(words)) return 'wind';
  if (/partly|mostly sunny|intervals|some sun/.test(words)) return 'cloud.sun.fill';
  if (/cloud|overcast|grey|gray/.test(words)) return 'cloud.fill';
  if (/night|clear.*evening/.test(words)) return 'moon.stars.fill';
  return 'sun.max.fill';
}

function WeatherSymbol({ condition, size }: { condition?: string; size: number }) {
  return (
    <SymbolView
      name={weatherSymbol(condition) as SymbolViewProps['name']}
      type="multicolor"
      size={size}
      style={{ width: size, height: size }}
      accessible={false}
    />
  );
}

function WeatherCard({ card, colors }: { card: Of<'weather'>; colors: Palette }) {
  // The weather now leads with the temperature now; a forecast with the day's high, and its low beside it.
  const forecast = !card.now;
  const range = [
    !forecast && card.high ? `H ${card.high}` : null,
    !forecast && card.low ? `L ${card.low}` : null,
    card.feels_like ? `Feels ${card.feels_like}` : null,
  ]
    .filter(Boolean)
    .join('   ');
  return (
    <>
      <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{[card.place, card.day].filter(Boolean).join(' · ')}</Text>
      <View style={styles.weatherNow}>
        <Text style={[styles.temperature, { color: colors.label }]}>
          {forecast ? card.high : card.now}
          {forecast && card.low ? <Text style={{ color: colors.secondaryLabel }}>{` ${card.low}`}</Text> : null}
        </Text>
        <View style={styles.flex}>
          <WeatherSymbol condition={card.condition} size={30} />
          <Text style={[type.subheadline, { color: colors.label }]}>{card.condition}</Text>
        </View>
      </View>
      {range ? <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{range}</Text> : null}
      {card.hourly?.length ? (
        <View style={[styles.hours, { borderTopColor: colors.fill }]}>
          {card.hourly.slice(0, 6).map((hour, index) => (
            <View key={`${index}-${hour.time}`} style={styles.hour}>
              <Text
                style={[type.caption, { color: colors.secondaryLabel }]}
                numberOfLines={1}
                adjustsFontSizeToFit
                minimumFontScale={0.8}
              >
                {shortHour(hour.time)}
              </Text>
              <WeatherSymbol condition={hour.condition ?? card.condition} size={20} />
              <Text style={[type.footnote, styles.hourTemp, { color: colors.label }]}>{hour.temp}</Text>
            </View>
          ))}
        </View>
      ) : null}
    </>
  );
}

// MARK: Place

function PlaceCard({ card, colors }: { card: Of<'place'>; colors: Palette }) {
  const kind = [card.category, card.price, card.distance].filter(Boolean).join(' · ');
  const directions = card.maps_url ?? (card.address ? `maps://?q=${encodeURIComponent(`${card.name}, ${card.address}`)}` : null);
  return (
    <>
      <Text style={[type.headline, { color: colors.label }]}>{card.name}</Text>
      {kind ? <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{kind}</Text> : null}
      {card.rating !== undefined || card.hours ? (
        <View style={styles.placeFacts}>
          {card.rating !== undefined ? (
            <View style={styles.rating}>
              <Icon name="star.fill" size={11} color={colors.orange} />
              <Text style={[type.footnote, { color: colors.label }]}>
                {card.rating.toFixed(1)}
                {card.reviews ? <Text style={{ color: colors.secondaryLabel }}> ({card.reviews.toLocaleString()})</Text> : null}
              </Text>
            </View>
          ) : null}
          {card.hours ? (
            <Text style={[type.footnote, { color: /closed/i.test(card.hours) ? colors.red : colors.green }]}>{card.hours}</Text>
          ) : null}
        </View>
      ) : null}
      {card.address ? <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{card.address}</Text> : null}
      {directions || card.url || card.phone ? (
        <View style={styles.actions}>
          {directions ? <CardButton icon="arrow.triangle.turn.up.right.circle.fill" label="Directions" url={directions} colors={colors} /> : null}
          {card.url ? <CardButton icon="safari" label="Website" url={card.url} colors={colors} /> : null}
          {card.phone ? <CardButton icon="phone.fill" label="Call" url={`tel:${card.phone.replace(/[^\d+]/g, '')}`} colors={colors} /> : null}
        </View>
      ) : null}
    </>
  );
}

function CardButton({ icon, label, url, colors }: { icon: SymbolName; label: string; url: string; colors: Palette }) {
  return (
    <View style={styles.slot}>
      <Pressable
        onPress={() => void Linking.openURL(url).catch(() => undefined)}
        accessibilityRole="button"
        accessibilityLabel={label}
        style={({ pressed }) => [styles.button, { backgroundColor: colors.fill, opacity: pressed ? 0.6 : 1 }]}
      >
        <Icon name={icon} size={17} color={colors.label} />
        <Text style={[type.caption, styles.buttonText, { color: colors.label }]} numberOfLines={1} maxFontSizeMultiplier={1.3}>
          {label}
        </Text>
      </Pressable>
    </View>
  );
}

// MARK: Event

function EventCard({ card, colors }: { card: Of<'event'>; colors: Palette }) {
  const tile = dayAndMonth(card.date);
  const when = [card.date, card.time].filter(Boolean).join(' · ');
  const content = (
    <View style={styles.event}>
      <View style={[styles.tile, { backgroundColor: colors.fill }]}>
        {tile ? (
          <>
            <Text style={[styles.tileMonth, { color: colors.red }]}>{tile.month}</Text>
            <Text style={[styles.tileDay, { color: colors.label }]}>{tile.day}</Text>
          </>
        ) : (
          <Icon name="calendar" size={22} color={colors.label} />
        )}
      </View>
      <View style={styles.flex}>
        <Text style={[type.headline, { color: colors.label }]}>{card.title}</Text>
        <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{when}</Text>
        {card.location || card.address ? (
          <Text style={[type.footnote, { color: colors.secondaryLabel }]} numberOfLines={2}>
            {[card.location, card.address].filter(Boolean).join(', ')}
          </Text>
        ) : null}
      </View>
    </View>
  );
  if (!card.url) return content;
  return (
    <Pressable onPress={() => void Linking.openURL(card.url!).catch(() => undefined)} accessibilityRole="link">
      {content}
    </Pressable>
  );
}

const styles = StyleSheet.create({
  row: { alignItems: 'flex-start', marginTop: 10 },
  card: { width: 290, maxWidth: '85%', borderRadius: 18, padding: 14, gap: 6 },
  note: { marginTop: 4 },
  flex: { flex: 1 },
  header: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  pill: { borderRadius: 8, paddingHorizontal: 7, paddingVertical: 2 },
  pillText: { fontWeight: '600' },
  route: { flexDirection: 'row', alignItems: 'flex-start', marginTop: 4 },
  airport: { minWidth: 70 },
  code: { fontSize: 30, fontWeight: '600', letterSpacing: 0.5 },
  time: { fontWeight: '600' },
  path: { flex: 1, alignItems: 'center', paddingTop: 13, paddingHorizontal: 6, gap: 3 },
  pathLine: { flexDirection: 'row', alignItems: 'center', alignSelf: 'stretch', gap: 4 },
  rule: { flex: 1, height: StyleSheet.hairlineWidth * 2 },
  footer: { flexDirection: 'row', flexWrap: 'wrap', columnGap: 12, rowGap: 2, borderTopWidth: StyleSheet.hairlineWidth, paddingTop: 8, marginTop: 4 },
  weatherNow: { flexDirection: 'row', alignItems: 'center', gap: 12 },
  temperature: { fontSize: 46, fontWeight: '300' },
  hours: { flexDirection: 'row', borderTopWidth: StyleSheet.hairlineWidth, paddingTop: 10, marginTop: 4 },
  // Equal columns, whatever each hour says.
  hour: { flex: 1, minWidth: 0, alignItems: 'center', gap: 4 },
  hourTemp: { fontWeight: '600' },
  placeFacts: { flexDirection: 'row', alignItems: 'center', gap: 10 },
  rating: { flexDirection: 'row', alignItems: 'center', gap: 3 },
  // As in Maps: side by side, the same width, the symbol over its name.
  actions: { flexDirection: 'row', gap: 8, marginTop: 6 },
  slot: { flex: 1, minWidth: 0 },
  button: { alignItems: 'center', gap: 4, borderRadius: 12, paddingHorizontal: 4, paddingVertical: 9 },
  buttonText: { fontWeight: '600' },
  event: { flexDirection: 'row', gap: 12, alignItems: 'center' },
  tile: { width: 48, height: 52, borderRadius: 10, alignItems: 'center', justifyContent: 'center' },
  tileMonth: { fontSize: 11, fontWeight: '700', letterSpacing: 0.5 },
  tileDay: { fontSize: 22, fontWeight: '600', marginTop: -2 },
});
