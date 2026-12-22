'use client';

import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { useEffect, useRef, useState, type ReactNode } from 'react';
import { SessionProvider, useSession } from './Session';

export function Providers({ children }: { children: ReactNode }) {
  return (
    <SessionProvider>
      <Answers>{children}</Answers>
    </SessionProvider>
  );
}

/** What the server told this page, kept for one person: a new one starts when they leave, so an
 * answer about them that comes late has nowhere to land. */
function Answers({ children }: { children: ReactNode }) {
  // Something pressed without a connection fails at once and says so. Left to itself the library
  // keeps it without a word and sends it when the connection is back, even after a Cancel.
  const [queryClient] = useState(
    () => new QueryClient({ defaultOptions: { mutations: { networkMode: 'always' } } }),
  );
  const { status } = useSession();
  const before = useRef(status);

  // A visitor who signs in keeps the page and what they typed, and the server has more to say to
  // them now than it told a visitor.
  useEffect(() => {
    if (before.current === 'signed_out' && status === 'signed_in') void queryClient.invalidateQueries();
    before.current = status;
  }, [status, queryClient]);

  return <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>;
}
