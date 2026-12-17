// Photos are re-encoded in the browser before they are uploaded, as the app's captureImage does
// (apps/mobile/lib/app/media_capture.dart): at most 2048 px on the long edge, JPEG at 80%.
// Drawing the picture onto a canvas keeps the pixels and nothing else, so the camera's location
// and the rest of a photo's metadata never reach storage (the buckets keep what they are sent),
// and a phone photo of several megabytes lands well inside the buckets' 10 MB limit.

/** What the photo buckets accept (`request-media`, `receipts`, `job-proofs`). */
export const UPLOAD_IMAGE_TYPES: readonly string[] = ['image/jpeg', 'image/png', 'image/webp'];

/** The buckets' `file_size_limit`. */
export const UPLOAD_MAX_BYTES = 10 * 1024 * 1024;

const MAX_EDGE = 2048;
const JPEG_QUALITY = 0.8;

/**
 * The photo as it should be uploaded. A file this browser cannot draw (a format it does not
 * decode) comes back unchanged, and `isUploadableImage` then decides whether it may go.
 */
export async function prepareImageForUpload(file: File): Promise<File> {
  if (typeof document === 'undefined' || typeof createImageBitmap !== 'function') return file;
  let bitmap: ImageBitmap;
  try {
    bitmap = await createImageBitmap(file);
  } catch {
    return file;
  }
  try {
    const scale = Math.min(1, MAX_EDGE / Math.max(bitmap.width, bitmap.height));
    const width = Math.max(1, Math.round(bitmap.width * scale));
    const height = Math.max(1, Math.round(bitmap.height * scale));
    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    const context = canvas.getContext('2d');
    if (!context) return file;
    // JPEG has no transparency: a transparent PNG would otherwise turn black.
    context.fillStyle = '#ffffff';
    context.fillRect(0, 0, width, height);
    context.drawImage(bitmap, 0, 0, width, height);
    const blob = await new Promise<Blob | null>((resolve) =>
      canvas.toBlob(resolve, 'image/jpeg', JPEG_QUALITY),
    );
    if (!blob) return file;
    const base = file.name.replace(/\.[^.]*$/, '') || 'photo';
    return new File([blob], `${base}.jpg`, { type: 'image/jpeg', lastModified: file.lastModified });
  } catch {
    return file;
  } finally {
    bitmap.close();
  }
}

/** A type the buckets accept, with something in it, under their size limit. */
export function isUploadableImage(file: Blob): boolean {
  return UPLOAD_IMAGE_TYPES.includes(file.type) && file.size > 0 && file.size <= UPLOAD_MAX_BYTES;
}
