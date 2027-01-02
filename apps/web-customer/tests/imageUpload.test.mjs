// A photo of an ID goes up redrawn or not at all: a camera writes the place it was taken at into the
// file, and the store keeps what it is sent (src/lib/imageUpload.ts, kycFile in src/lib/idForm.ts).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { afterEach, beforeEach, test } from 'node:test';

import './support/site.mjs';

const { kycFile } = await import('../src/lib/idForm.ts');
const en = (await import('../src/lib/i18n/en.ts')).default;

const CAMERA = 'pixels and the place it was taken at';
const photo = (type, { name = 'id.png', text = CAMERA } = {}) => new File([text], name, { type });

/** A browser that can draw these types, and nothing that is damaged. */
function browser({ draws = ['image/jpeg', 'image/png'], encodes = true } = {}) {
  globalThis.createImageBitmap = async (file) => {
    if (!draws.includes(file.type) || (await file.text()) === 'damaged') throw new DOMException('not a picture', 'InvalidStateError');
    return { width: 4000, height: 3000, close() {} };
  };
  const canvas = {
    getContext: () => ({ fillRect() {}, drawImage() {} }),
    toBlob: (done, type) => done(encodes ? new Blob(['pixels'], { type }) : null),
  };
  globalThis.document = { createElement: () => canvas };
}
beforeEach(() => browser());
afterEach(() => {
  delete globalThis.document;
  delete globalThis.createImageBitmap;
});

const READ_IT_AGAIN = { problem: "This photo couldn't be prepared. Try another photo." };
const ANOTHER_KIND = { problem: 'Use a JPEG or PNG photo, or a PDF, of up to 15 MB.' };

test('a photo goes up redrawn, without what the camera wrote into it', async () => {
  const { file } = await kycFile(en, photo('image/png'));
  assert.deepEqual([file.name, file.type, await file.text()], ['id.jpg', 'image/jpeg', 'pixels']);
});

test('a photo that cannot be redrawn stays where it is', async () => {
  assert.deepEqual(await kycFile(en, photo('image/jpeg', { text: 'damaged' })), READ_IT_AGAIN);
  browser({ encodes: false });
  assert.deepEqual(await kycFile(en, photo('image/jpeg')), READ_IT_AGAIN);
  delete globalThis.createImageBitmap;
  assert.deepEqual(await kycFile(en, photo('image/jpeg')), READ_IT_AGAIN);
});

test('a kind of photo the store does not take goes up where the browser can draw it', async () => {
  const heic = photo('image/heic', { name: 'IMG_0001.HEIC' });
  assert.deepEqual(await kycFile(en, heic), ANOTHER_KIND);
  browser({ draws: ['image/heic'] });
  const { file } = await kycFile(en, heic);
  assert.deepEqual([file.name, file.type], ['IMG_0001.jpg', 'image/jpeg']);
});

test('a PDF goes up as it is, up to the size the store takes', async () => {
  const slip = photo('application/pdf', { name: 'slip.pdf' });
  assert.equal((await kycFile(en, slip)).file, slip);
  const large = new File([new Uint8Array(15 * 1024 * 1024 + 1)], 'large.pdf', { type: 'application/pdf' });
  assert.deepEqual(await kycFile(en, large), ANOTHER_KIND);
  assert.deepEqual(await kycFile(en, photo('application/pdf', { text: '' })), ANOTHER_KIND);
  assert.deepEqual(await kycFile(en, photo('', { name: 'notes' })), ANOTHER_KIND);
});
