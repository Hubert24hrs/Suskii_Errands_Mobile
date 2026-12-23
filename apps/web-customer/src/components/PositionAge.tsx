'use client';

import { useEffect, useState } from 'react';
import type { Dictionary } from '@/lib/i18n/en';
import { TRIP_POSITION_OLD_MINUTES, TRIP_REFRESH_MS, minutesSince, timeText } from '@/lib/sharedTrip';

/** When the provider was seen where the map shows them. The age grows by itself, also while no answer arrives. */
export function PositionAge({ at, dict }: { at: Date; dict: Dictionary }) {
  const t = dict.tripMap;
  const [now, setNow] = useState(() => new Date());
  useEffect(() => {
    setNow(new Date());
    const timer = setInterval(() => setNow(new Date()), TRIP_REFRESH_MS);
    return () => clearInterval(timer);
  }, [at]);
  const minutes = minutesSince(at, now);
  const age =
    minutes === 0 ? t.justNow : minutes === 1 ? t.oneMinute : t.minutes.replace('{n}', String(minutes));
  return (
    <>
      <span>{t.seen.replace('{time}', timeText(at)).replace('{age}', age)}</span>
      {minutes >= TRIP_POSITION_OLD_MINUTES ? <span className="mt-xs block">{t.old}</span> : null}
    </>
  );
}
