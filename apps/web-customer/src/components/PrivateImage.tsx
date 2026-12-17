'use client';

import { useEffect, useState } from 'react';
import { readPrivateObject } from '@/lib/privateObjects';

/**
 * A photo from a private bucket, read with the signed-in session and shown from memory; it opens
 * full size in a new tab. Until it arrives, on the mock backend (no storage), or when the policy
 * refuses it, the label stands in, so a screen always says a photo is there.
 */
export function PrivateImage({
  buckets,
  path,
  alt,
  label,
  testId,
}: {
  /** Module-level constants, so the read is not repeated on every render. */
  buckets: readonly string[];
  path: string;
  alt: string;
  label: string;
  testId?: string;
}) {
  const [url, setUrl] = useState<string | undefined>(undefined);

  useEffect(() => {
    let active = true;
    let objectUrl: string | undefined;
    setUrl(undefined);
    readPrivateObject(buckets, path)
      .then((blob) => {
        if (!active || blob === undefined) return;
        objectUrl = URL.createObjectURL(blob);
        setUrl(objectUrl);
      })
      .catch(() => undefined);
    return () => {
      active = false;
      if (objectUrl) URL.revokeObjectURL(objectUrl);
    };
  }, [buckets, path]);

  if (url === undefined) {
    return (
      <span
        data-testid={testId}
        className="inline-flex w-fit items-center rounded-pill border border-outline px-md py-xs text-body-small text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary"
      >
        {label}
      </span>
    );
  }
  return (
    <a href={url} target="_blank" rel="noreferrer" data-testid={testId} className="block w-fit">
      <img
        src={url}
        alt={alt}
        className="h-32 w-32 rounded-md border border-outline object-cover dark:border-outline-dark"
      />
    </a>
  );
}
