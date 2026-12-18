'use client';

import { ErrorScreen } from '@/components/ErrorScreen';

// A console page that fails is replaced by this inside the console's frame, so the navigation and
// Sign out stay usable.
export default function ConsoleError({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  return <ErrorScreen digest={error.digest} onRetry={reset} />;
}
