'use client';

import { useEffect, useState } from 'react';
import { readPrivateObject } from '@/lib/privateObjects';

/**
 * A photo from a private bucket, read with the signed-in session and shown from memory; it opens
 * full size in a new tab. Until it arrives, on the mock backend (no storage), or when the policy
 * refuses it, the label stands in, so a screen always says a photo is there. With `failedLabel`
 * a photo that could not be read says that instead, and pressing it reads it again. The receipt
 * and proof buckets also take a PDF, which opens from its label.
 */
export function PrivateImage({
  buckets,
  path,
  alt,
  label,
  failedLabel,
  testId,
}: {
  /** Module-level constants, so the read is not repeated on every render. */
  buckets: readonly string[];
  path: string;
  alt: string;
  label: string;
  failedLabel?: string;
  testId?: string;
}) {
  const [object, setObject] = useState<{ url: string; pdf: boolean } | undefined>(undefined);
  const [failed, setFailed] = useState(false);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    let active = true;
    let objectUrl: string | undefined;
    setObject(undefined);
    setFailed(false);
    readPrivateObject(buckets, path)
      .then((blob) => {
        if (!active || blob === undefined) return;
        objectUrl = URL.createObjectURL(blob);
        setObject({ url: objectUrl, pdf: blob.type === 'application/pdf' });
      })
      .catch(() => {
        if (active) setFailed(true);
      });
    return () => {
      active = false;
      if (objectUrl) URL.revokeObjectURL(objectUrl);
    };
  }, [buckets, path, attempt]);

  const chip =
    'inline-flex w-fit items-center rounded-pill border border-outline px-md py-xs text-body-small text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary';
  if (object === undefined) {
    return failed && failedLabel !== undefined ? (
      <button
        type="button"
        data-testid={testId}
        onClick={() => setAttempt((n) => n + 1)}
        className={`${chip} min-h-12 text-left underline`}
      >
        {failedLabel}
      </button>
    ) : (
      <span data-testid={testId} className={chip}>
        {label}
      </span>
    );
  }
  return (
    <a
      href={object.url}
      target="_blank"
      rel="noreferrer"
      data-testid={testId}
      className={object.pdf ? `${chip} min-h-12 underline` : 'block w-fit'}
    >
      {object.pdf ? (
        label
      ) : (
        <img
          src={object.url}
          alt={alt}
          className="h-32 w-32 rounded-md border border-outline object-cover dark:border-outline-dark"
        />
      )}
    </a>
  );
}
