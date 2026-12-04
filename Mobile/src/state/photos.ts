import { Directory, File, Paths } from 'expo-file-system';
import { ImageManipulator, SaveFormat } from 'expo-image-manipulator';
import * as ImagePicker from 'expo-image-picker';

/** A photo in a message: its id (its file's name, here and on the computer) and its size in pixels. */
export type Photo = { id: string; width: number; height: number };

/** Claude reads a photo best at this many pixels on its longest edge: larger costs more and shows it no more. */
const LONGEST_EDGE = 1568;
/** Under the computer's 1 MB a photo, with room, so each upload fits the local network and iCloud. */
const MOST_BYTES = 850_000;
/** The most photos one message carries. */
export const MOST_PHOTOS = 10;

/** Where this phone keeps the photos of the conversation: the ones it sent, and ones it fetched to show. */
function folder(): Directory {
  const photos = new Directory(Paths.document, 'photos');
  if (!photos.exists) photos.create({ intermediates: true });
  return photos;
}

export function photoFile(id: string): File {
  return new File(folder(), `${id}.jpg`);
}

/** A new photo's id: letters, digits and dashes, as the computer takes them. */
function newId(): string {
  const part = () => Math.random().toString(36).slice(2, 10).padEnd(8, '0');
  return `${Date.now().toString(36)}-${part()}-${part()}`;
}

/**
 * Lets them choose photos from their library (the system's picker: Hench sees only what they choose). Their files,
 * to ready with `preparePhoto`; empty if they cancel.
 */
export async function choosePhotos(limit: number): Promise<string[]> {
  const result = await ImagePicker.launchImageLibraryAsync({
    mediaTypes: ['images'],
    allowsMultipleSelection: true,
    selectionLimit: Math.max(1, limit),
    orderedSelection: true,
    quality: 1,
  });
  return result.canceled ? [] : result.assets.slice(0, limit).map((asset) => asset.uri);
}

/**
 * A photo as it is sent: upright, at most `LONGEST_EDGE` pixels on its longest edge, a JPEG under `MOST_BYTES`, kept in
 * the photos folder under a new id.
 */
export async function preparePhoto(uri: string): Promise<Photo> {
  const original = await ImageManipulator.manipulate(uri).renderAsync();
  const scale = Math.min(1, LONGEST_EDGE / Math.max(original.width, original.height));
  const image =
    scale < 1
      ? await ImageManipulator.manipulate(original)
          .resize({ width: Math.round(original.width * scale) })
          .renderAsync()
      : original;
  let compress = 0.8;
  let saved = await image.saveAsync({ format: SaveFormat.JPEG, compress });
  while ((new File(saved.uri).size ?? 0) > MOST_BYTES && compress > 0.35) {
    compress -= 0.15;
    saved = await image.saveAsync({ format: SaveFormat.JPEG, compress });
  }
  const photo: Photo = { id: newId(), width: saved.width, height: saved.height };
  new File(saved.uri).moveSync(photoFile(photo.id));
  return photo;
}

/** A photo kept on this phone, as base64, for uploading. */
export function photoData(id: string): Promise<string> {
  return photoFile(id).base64();
}

/** Keeps a photo fetched from the computer, and returns where it is. */
export function keepPhoto(id: string, base64: string): string {
  const file = photoFile(id);
  if (!file.exists) file.writeSync(base64, { encoding: 'base64' });
  return file.uri;
}

/** Where a photo is on this phone, if it is. */
export function localPhoto(id: string): string | null {
  const file = photoFile(id);
  return file.exists ? file.uri : null;
}
