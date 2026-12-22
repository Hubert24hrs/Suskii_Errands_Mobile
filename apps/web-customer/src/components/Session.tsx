'use client';

// Who this browser is signed in as, watched once for the whole site: enough to know whether to
// open a page, without waiting for the profile. When that person leaves, by whichever button and
// in whichever tab, everything the page held about them goes too.

import { createContext, Fragment, useContext, useEffect, useState, type ReactNode } from 'react';
import { authRepository, visitorsSignIn } from '@/lib/repositories';
import { forgetPersonInTab, nextSession, somebodyLeft, type Session } from '@/lib/session';

const SessionContext = createContext<Session>({ status: 'unknown' });

export function SessionProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session>({ status: 'unknown' });
  const [departures, setDepartures] = useState(0);

  useEffect(() => {
    let current: Session = { status: 'unknown' };
    return authRepository.watchSession((userId) => {
      const next = nextSession(current, userId);
      if (next === current) return;
      if (somebodyLeft(current, next)) {
        forgetPersonInTab();
        setDepartures((n) => n + 1);
      }
      current = next;
      setSession(next);
    });
  }, []);

  return (
    <SessionContext.Provider value={session}>
      {/* A new key takes down everything drawn for the person who left: the server's answers
          (Providers keeps them under here), the forms they filled in, the questions they
          answered. */}
      <Fragment key={departures}>{children}</Fragment>
    </SessionContext.Provider>
  );
}

export function useSession(): Session {
  return useContext(SessionContext);
}

/** Nobody is signed in, on a site whose server needs somebody. */
export function useIsVisitor(): boolean {
  return useSession().status === 'signed_out' && visitorsSignIn();
}
