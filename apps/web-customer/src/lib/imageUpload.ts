// Photos are re-encoded in the browser before they are uploaded, as the app's captureImage does
// (apps/mobile/lib/app/media_capture.dart): at most 2048 px on the long edge, JPEG at 80%.
// Drawing the picture onto a canvas keeps the pixels and nothing else, so the camera's location
// and the rest of a photo's metadata never reach storage (the buckets keep what they are sent),
// and a phone photo of several megabytes lands well inside the buckets' 10 MB limit.

import type { UploadBucket } from '@/mocks/types';

/** What the photo buckets accept (`request-media`, `receipts`, `job-proofs`). */
export const UPLOAD_IMAGE_TYPES: readonly string[] = ['image/jpeg', 'image/png', 'image/webp'];

/** The buckets' `file_size_limit`. */
export const UPLOAD_MAX_BYTES = 10 * 1024 * 1024;

const PDF = 'application/pdf';

/**
 * Each bucket's `allowed_mime_types` and `file_size_limit`, as the migrations set them
 * (20260917120200_storage_buckets, 20260918120400_proofs_and_media, 20260922120200_scoped_reads).
 * Storage enforces them; checking first means a refused file is never sent, and nothing goes up
 * under a type the browser could not name.
 */
const BUCKETS: Record<UploadBucket, { types: readonly string[]; maxBytes: number }> = {
  avatars: { types: UPLOAD_IMAGE_TYPES, maxBytes: 5 * 1024 * 1024 },
  'kyc-docs': { types: ['image/jpeg', 'image/png', PDF], maxBytes: 15 * 1024 * 1024 },
  'request-media': { types: UPLOAD_IMAGE_TYPES, maxBytes: UPLOAD_MAX_BYTES },
  'job-proofs': { types: [...UPLOAD_IMAGE_TYPES, PDF], maxBytes: UPLOAD_MAX_BYTES },
  receipts: { types: [...UPLOAD_IMAGE_TYPES, PDF], maxBytes: UPLOAD_MAX_BYTES },
};

const MAX_EDGE = 2048;
const JPEG_QUALITY = 0.8;

/**
 * The photo as it should be uploaded. A file this browser cannot draw (a format it does not
 * decode) comes back unchanged, and `isUploadableImage` then decides whether it may go.
 */
export async function prepareImageForUpload(file: File): Promise<File> {
  return (await reencodeImage(file)) ?? file;
}

/**
 * The photo redrawn and re-encoded as JPEG, or null when that could not be done (no canvas, a
 * format this browser cannot decode, an encoder that gave nothing back). Use it where the
 * original must never be sent: dispute evidence, whose location and capture details would
 * otherwise reach the other side's dispute file.
 */
export async function reencodeImage(file: File): Promise<File | null> {
  if (typeof document === 'undefined' || typeof createImageBitmap !== 'function') return null;
  let bitmap: ImageBitmap;
  try {
    bitmap = await createImageBitmap(file);
  } catch {
    return null;
  }
  try {
    const scale = Math.min(1, MAX_EDGE / Math.max(bitmap.width, bitmap.height));
    const width = Math.max(1, Math.round(bitmap.width * scale));
    const height = Math.max(1, Math.round(bitmap.height * scale));
    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    const context = canvas.getContext('2d');
    if (!context) return null;
    // JPEG has no transparency: a transparent PNG would otherwise turn black.
    context.fillStyle = '#ffffff';
    context.fillRect(0, 0, width, height);
    context.drawImage(bitmap, 0, 0, width, height);
    const blob = await new Promise<Blob | null>((resolve) =>
      canvas.toBlob(resolve, 'image/jpeg', JPEG_QUALITY),
    );
    if (!blob) return null;
    const base = file.name.replace(/\.[^.]*$/, '') || 'photo';
    return new File([blob], `${base}.jpg`, { type: 'image/jpeg', lastModified: file.lastModified });
  } catch {
    return null;
  } finally {
    bitmap.close();
  }
}

/** A type the buckets accept, with something in it, under their size limit. */
export function isUploadableImage(file: Blob): boolean {
  return UPLOAD_IMAGE_TYPES.includes(file.type) && file.size > 0 && file.size <= UPLOAD_MAX_BYTES;
}

/** A type `bucket` accepts, with something in it, under its size limit. */
export function bucketAccepts(bucket: UploadBucket, file: Blob): boolean {
  const rules = BUCKETS[bucket];
  return rules.types.includes(file.type) && file.size > 0 && file.size <= rules.maxBytes;
}

/**
 * A document as it should be uploaded: a PDF as it is, anything else through
 * `prepareImageForUpload`, so a photo of a proof keeps its pixels and loses its metadata.
 * `bucketAccepts` then decides whether the result may go.
 */
export async function prepareDocumentForUpload(file: File): Promise<File> {
  return (await redrawnDocument(file)) ?? file;
}

/** The same for what must never go up as the camera made it: null when it cannot be redrawn. */
export async function redrawnDocument(file: File): Promise<File | null> {
  return file.type === PDF ? file : reencodeImage(file);
}
