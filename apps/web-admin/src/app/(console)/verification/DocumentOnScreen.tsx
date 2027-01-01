'use client';

import { useEffect, useRef, useState } from 'react';
import { dict } from '@/lib/i18n';
import { PrivatePicture, useFileUrl } from '@/components/PrivatePicture';

/** The document itself: a picture that grows when it is pressed, or a PDF in a tab of its own. */
export function DocumentOnScreen({
  file,
  label,
  onSeen,
}: {
  file: Blob;
  label: string;
  /** It was really there to be looked at: the picture was drawn, or the PDF was opened. */
  onSeen?: () => void;
}) {
  const [large, setLarge] = useState(false);
  const [broken, setBroken] = useState(false);
  const pdf = useFileUrl(file.type === 'application/pdf' ? file : null);
  // The PDF's own tab goes when the document does: when the minute is over, or with the decision.
  const pdfTab = useRef<Window | null>(null);
  useEffect(() => () => pdfTab.current?.close(), []);
  if (file.type === 'application/pdf') {
    return pdf ? (
      <button
        type="button"
        data-testid="verification-pdf"
        onClick={() => {
          pdfTab.current?.close();
          pdfTab.current = window.open(pdf, '_blank');
          if (pdfTab.current) onSeen?.();
        }}
        className="w-fit text-body-medium text-brand-primary underline dark:text-brand-secondary"
      >
        {dict.verification.viewer.openPdf}
      </button>
    ) : null;
  }
  if (broken) {
    return (
      <p role="alert" className="text-body-medium text-error dark:text-error-dark">
        {dict.verification.viewer.cannotShow}
      </p>
    );
  }
  return (
    <button
      type="button"
      data-testid="verification-document"
      aria-label={dict.verification.viewer.resizeCta}
      aria-pressed={large}
      onClick={() => setLarge((v) => !v)}
      className={`block w-full overflow-auto rounded-md ${
        large ? 'max-h-[80vh] cursor-zoom-out' : 'cursor-zoom-in'
      }`}
    >
      <PrivatePicture
        file={file}
        alt={label}
        // Small enough that the buttons below it stay in sight, also for a picture taken upright.
        className={large ? 'max-w-none' : 'max-h-[60vh] w-full object-contain'}
        onShown={onSeen}
        onBroken={() => setBroken(true)}
      />
    </button>
  );
}
