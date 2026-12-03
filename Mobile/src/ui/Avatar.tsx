import { Image } from 'expo-image';
import { StyleSheet } from 'react-native';

const ICON = require('../../assets/images/icon.png');

/** Aero's picture, as a contact's in Messages: the app icon in a circle. */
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
