import type { ReactNode } from 'react';

/** Something an officer has to read before they decide. */
export function WarningBox({ children, testId }: { children: ReactNode; testId?: string }) {
  return (
    <p
      role="alert"
      data-testid={testId}
      className="rounded-md border border-warning bg-warning/10 p-md text-body-medium text-ink-primary dark:border-warning-dark dark:bg-warning-dark/20 dark:text-ink-dark-primary"
    >
      {children}
    </p>
  );
}
