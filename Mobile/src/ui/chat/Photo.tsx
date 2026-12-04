import { Image } from 'expo-image';
import { useEffect, useState } from 'react';
import { ActivityIndicator, StyleSheet, View } from 'react-native';

import { link } from '@/link/controller';
import type { ImageRef } from '@/link/protocol';
import { keepPhoto, localPhoto } from '@/state/photos';

import { usePalette } from '../theme';

/** Photos being fetched from the computer, once each however many bubbles show them. */
const fetching = new Map<string, Promise<string>>();

function fetchPhoto(id: string): Promise<string> {
  let pending = fetching.get(id);
  if (!pending) {
    pending = link.request('image.get', { image_id: id }).then((result) => keepPhoto(id, result.data));
    pending.catch(() => fetching.delete(id));
    fetching.set(id, pending);
  }
  return pending;
}

/** Where a photo is on this phone: at once if it's here, else once fetched from the computer. */
function usePhotoUri(id: string): string | null {
  const [uri, setUri] = useState(() => localPhoto(id));
  useEffect(() => {
    if (uri) return;
    let live = true;
    fetchPhoto(id).then(
      (found) => live && setUri(found),
      () => undefined,
    );
    return () => {
      live = false;
    };
  }, [id, uri]);
  return uri;
}

/** The largest a photo shows in the chat, as in Messages. */
const MOST_WIDTH = 230;
const MOST_HEIGHT = 300;

/** A photo in a message, rounded like a bubble, sized to its shape before it loads. */
export function Photo({ photo, dimmed }: { photo: ImageRef; dimmed?: boolean }) {
  const colors = usePalette();
  const uri = usePhotoUri(photo.id);
  const scale = Math.min(MOST_WIDTH / photo.width, MOST_HEIGHT / photo.height, 1);
  const size = { width: Math.round(photo.width * scale), height: Math.round(photo.height * scale) };
  return (
    <View style={[styles.photo, size, { backgroundColor: colors.incoming, opacity: dimmed ? 0.6 : 1 }]}>
      {uri ? (
        <Image source={{ uri }} style={StyleSheet.absoluteFill} contentFit="cover" transition={150} />
      ) : (
        <ActivityIndicator color={colors.secondaryLabel} />
      )}
    </View>
  );
}

/** A message's photos, stacked, on the sender's side. */
export function Photos({ photos, dimmed }: { photos: readonly ImageRef[]; dimmed?: boolean }) {
  return (
    <View style={styles.stack} accessible accessibilityRole="image" accessibilityLabel={photos.length === 1 ? 'Photo' : `${photos.length} photos`}>
      {photos.map((photo) => (
        <Photo key={photo.id} photo={photo} dimmed={dimmed} />
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  stack: { alignItems: 'flex-end', gap: 3 },
  photo: { borderRadius: 18, overflow: 'hidden', alignItems: 'center', justifyContent: 'center' },
});
