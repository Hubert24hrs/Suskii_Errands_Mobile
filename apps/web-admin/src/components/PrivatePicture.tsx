'use client';

import { useEffect, useState } from 'react';

/** An address for a file that works only while it is on the screen, so nothing can open it again. */
export function useFileUrl(file: Blob | null | undefined): string | undefined {
  const [url, setUrl] = useState<string>();
  useEffect(() => {
    if (!file) return;
    const made = URL.createObjectURL(file);
    setUrl(made);
    return () => {
      URL.revokeObjectURL(made);
      setUrl(undefined);
    };
  }, [file]);
  return url;
}

/** A picture out of a private bucket (gateway.privateFiles), of which the browser keeps no copy. */
export function PrivatePicture({
  file,
  alt,
  className,
}: {
  file: Blob;
  alt: string;
  className: string;
}) {
  const url = useFileUrl(file);
  if (!url) return null;
  return (
    <img
      src={url}
      alt={alt}
      draggable={false}
      onContextMenu={(event) => event.preventDefault()}
      className={`rounded-md border border-outline dark:border-outline-dark ${className}`}
    />
  );
}
