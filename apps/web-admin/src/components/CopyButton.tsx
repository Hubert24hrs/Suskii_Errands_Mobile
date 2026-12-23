'use client';

import { useEffect, useRef, useState } from 'react';

export function CopyButton({
  text,
  label,
  copiedLabel,
  what,
  className,
}: {
  text: string;
  label: string;
  copiedLabel: string;
  /** What is copied, for a screen reader: several of these buttons can stand together. */
  what?: string;
  className?: string;
}) {
  const [copied, setCopied] = useState(false);
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(() => {
    return () => {
      if (timerRef.current) clearTimeout(timerRef.current);
    };
  }, []);

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(text);
    } catch {
      return;
    }
    setCopied(true);
    if (timerRef.current) clearTimeout(timerRef.current);
    timerRef.current = setTimeout(() => setCopied(false), 2000);
  };

  return (
    <button
      type="button"
      onClick={copy}
      aria-label={what ? `${copied ? copiedLabel : label}: ${what}` : undefined}
      className={
        className ??
        'rounded-md border border-outline px-md py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted'
      }
    >
      {copied ? copiedLabel : label}
    </button>
  );
}
