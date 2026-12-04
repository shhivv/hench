import { Image } from 'expo-image';
import { StyleSheet } from 'react-native';

/** The icon's middle, without the glass rim (Scripts/make-icon.sh). */
const ICON = require('../../assets/images/avatar.png');

/** Hench's picture, as a contact's in Messages: its icon in a circle. */
export function Avatar({ size }: { size: number }) {
  return (
    <Image
      source={ICON}
      style={[styles.avatar, { width: size, height: size, borderRadius: size / 2 }]}
      accessible={false}
      accessibilityIgnoresInvertColors
    />
  );
}

const styles = StyleSheet.create({
  avatar: { overflow: 'hidden' },
});
