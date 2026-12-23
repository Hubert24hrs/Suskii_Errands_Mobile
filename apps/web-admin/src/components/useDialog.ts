'use client';

import { useEffect, useRef } from 'react';

/** What a modal and a drawer share: focus moves in when they open, and Escape closes them. */
export function useDialog(open: boolean, onClose: () => void) {
  const ref = useRef<HTMLDivElement>(null);
  const close = useRef(onClose);
  useEffect(() => {
    close.current = onClose;
  });

  // Only opening moves the focus. Callers pass a new onClose on every render, and taking the
  // focus again then would pull it out of the field somebody is typing in.
  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') close.current();
    };
    document.addEventListener('keydown', onKeyDown);
    ref.current?.focus();
    return () => document.removeEventListener('keydown', onKeyDown);
  }, [open]);

  return ref;
}
