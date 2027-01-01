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
  onShown,
  onBroken,
}: {
  file: Blob;
  alt: string;
  className: string;
  /** The browser has drawn it. */
  onShown?: () => void;
  /** The file came, and is no picture a browser can draw. */
  onBroken?: () => void;
}) {
  const url = useFileUrl(file);
  if (!url) return null;
  return (
    <img
      src={url}
      alt={alt}
      draggable={false}
      onLoad={onShown}
      onError={onBroken}
      onContextMenu={(event) => event.preventDefault()}
      className={`rounded-md border border-outline dark:border-outline-dark ${className}`}
    />
  );
}
