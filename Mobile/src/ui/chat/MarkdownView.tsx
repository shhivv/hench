import { useMemo, type ReactNode } from 'react';
import { Linking, StyleSheet, Text, View } from 'react-native';

import { type, type Palette } from '../theme';
import { parseMarkdown, type Block, type Inline } from './markdown';

/** Hench's words in a bubble, with the markdown it wrote drawn rather than shown: bold, lists, links, code. */
export function Markdown({ text, color, colors }: { text: string; color: string; colors: Palette }) {
  const blocks = useMemo(() => parseMarkdown(text), [text]);
  const only = blocks.length === 1 ? blocks[0] : null;
  if (blocks.length === 0 || (only?.kind === 'paragraph' && only.inlines.every((run) => run.kind === 'text'))) {
    // Plain words: one Text, laid out exactly as before.
    return <Text style={[type.body, { color }]}>{text.trim()}</Text>;
  }
  return (
    <View style={styles.blocks}>
      {blocks.map((block, index) => (
        <BlockView key={index} block={block} color={color} colors={colors} />
      ))}
    </View>
  );
}

function BlockView({ block, color, colors }: { block: Block; color: string; colors: Palette }) {
  switch (block.kind) {
    case 'paragraph':
      return <Text style={[type.body, { color }]}>{runs(block.inlines, colors)}</Text>;
    case 'heading':
      return <Text style={[type.body, styles.bold, { color }]}>{runs(block.inlines, colors)}</Text>;
    case 'quote':
      return (
        <View style={[styles.quote, { borderLeftColor: colors.tertiaryLabel }]}>
          <Text style={[type.body, { color: colors.secondaryLabel }]}>{runs(block.inlines, colors)}</Text>
        </View>
      );
    case 'code':
      return (
        <View style={[styles.codeBlock, { backgroundColor: colors.fill }]}>
          <Text style={[styles.mono, { color }]}>{block.text}</Text>
        </View>
      );
    case 'list':
      return (
        <View style={styles.list}>
          {block.items.map((item, index) => (
            <View key={index} style={[styles.item, { marginLeft: item.level * 14 }]}>
              <Text style={[type.body, styles.marker, block.ordered && styles.number, { color }]}>{item.marker}</Text>
              <Text style={[type.body, styles.itemText, { color }]}>{runs(item.inlines, colors)}</Text>
            </View>
          ))}
        </View>
      );
  }
}

function runs(inlines: Inline[], colors: Palette): ReactNode[] {
  return inlines.map((run, index) => {
    switch (run.kind) {
      case 'text':
        return run.text;
      case 'bold':
        return (
          <Text key={index} style={styles.bold}>
            {runs(run.children, colors)}
          </Text>
        );
      case 'italic':
        return (
          <Text key={index} style={styles.italic}>
            {runs(run.children, colors)}
          </Text>
        );
      case 'strike':
        return (
          <Text key={index} style={styles.strike}>
            {runs(run.children, colors)}
          </Text>
        );
      case 'code':
        return (
          <Text key={index} style={[styles.mono, { backgroundColor: colors.fill }]}>
            {run.text}
          </Text>
        );
      case 'link':
        return (
          <Text
            key={index}
            style={styles.link}
            accessibilityRole="link"
            onPress={() => void Linking.openURL(run.url).catch(() => {})}
          >
            {runs(run.children, colors)}
          </Text>
        );
    }
  });
}

const styles = StyleSheet.create({
  blocks: { gap: 8 },
  bold: { fontWeight: '600' },
  italic: { fontStyle: 'italic' },
  strike: { textDecorationLine: 'line-through' },
  link: { textDecorationLine: 'underline' },
  mono: { fontFamily: 'ui-monospace', fontSize: 15, lineHeight: 21 },
  quote: { borderLeftWidth: 3, paddingLeft: 9 },
  codeBlock: { borderRadius: 8, paddingHorizontal: 10, paddingVertical: 8 },
  list: { gap: 3 },
  item: { flexDirection: 'row' },
  marker: { width: 16 },
  number: { width: 24, fontVariant: ['tabular-nums'] },
  // Shrinks to the room beside the marker, measured at its own width: `flex: 1` measured it from nothing, in a bubble
  // whose width comes from its words, so it wrapped into more lines than the bubble made room for and spilled out.
  itemText: { flexShrink: 1 },
});
