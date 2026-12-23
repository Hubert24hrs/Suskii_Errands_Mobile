'use client';

import type { ReactNode } from 'react';
import { useDialog } from './useDialog';

export function Modal({
  open,
  onClose,
  title,
  closeLabel,
  children,
}: {
  open: boolean;
  onClose: () => void;
  title: string;
  closeLabel: string;
  children: ReactNode;
}) {
  const dialogRef = useDialog(open, onClose);

  if (!open) return null;

  return (
    <div
      className="fixed inset-0 z-50 flex items-end justify-center bg-ink-primary/40 p-md sm:items-center"
      onClick={onClose}
    >
      <div
        ref={dialogRef}
        role="dialog"
        aria-modal="true"
        aria-label={title}
        tabIndex={-1}
        className="max-h-full w-full max-w-md overflow-y-auto rounded-lg bg-surface-raised p-xl outline-none dark:bg-surface-dark-raised"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="flex items-center justify-between gap-md">
          <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{title}</h2>
          <button
            type="button"
            onClick={onClose}
            aria-label={closeLabel}
            className="rounded-sm px-sm py-xs text-label-large text-ink-secondary transition-colors duration-normal ease-standard hover:text-ink-primary dark:text-ink-dark-secondary dark:hover:text-ink-dark-primary"
          >
            ✕
          </button>
        </div>
        <div className="mt-lg">{children}</div>
      </div>
    </div>
  );
}
