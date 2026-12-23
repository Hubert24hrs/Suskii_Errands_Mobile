'use client';

import { useEffect, useRef } from 'react';

/** Everything open at the moment, the one on top last. A window can stand over a side panel. */
const openOnes: Array<() => void> = [];

function closeTheTopOne(e: KeyboardEvent) {
  if (e.key === 'Escape') openOnes.at(-1)?.();
}

/**
 * What a modal and a drawer share: focus moves in when they open, and Escape closes the one on
 * top. One listener serves them all, so a single press never closes the panel underneath too.
 */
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
    const closeMe = () => close.current();
    openOnes.push(closeMe);
    if (openOnes.length === 1) document.addEventListener('keydown', closeTheTopOne);
    ref.current?.focus();
    return () => {
      openOnes.splice(openOnes.indexOf(closeMe), 1);
      if (openOnes.length === 0) document.removeEventListener('keydown', closeTheTopOne);
    };
  }, [open]);

  return ref;
}
