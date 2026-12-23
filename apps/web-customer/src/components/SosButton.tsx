'use client';

// Emergency SOS during a job, as the mobile app offers it on the request and
// tracking screens: confirm, then `raise_sos` with the current location when
// the browser shares it in time. The alert reaches Suskii's safety console
// only: no worker reads the `sos` outbox events, so no partner and no trusted
// contact is messaged, and the copy must not say they are. The country's
// emergency numbers stay on the sheet whatever happens to the alert.

import { useCallback, useEffect, useRef, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { bootstrapRepository, safetyRepository, userRepository } from '@/lib/repositories';
import { withDeadline } from '@/lib/deadline';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isOnErrand } from '@/lib/jobPeople';
import { AppError, ErrorCodes } from '@/mocks/errors';
import type { GeoPoint, JobRequest, JobStatus, SosAlert } from '@/mocks/types';
import { Modal } from './Modal';

/** The longest a send waits for a position before going without one. The browser's own limit is
 * not enough: it does not run while its location question is on the screen. */
const LOCATION_BUDGET_MS = 5_000;

/** A connection that accepts and never answers still ends in the failure message. The app's. */
const SEND_DEADLINE_MS = 20_000;

/** Where the two sides of an errand can be together, or on their way to it: a dispute is often opened
 * at the door. The app's `sosStates`. */
const SOS_STATUSES: ReadonlySet<JobStatus> = new Set([
  'agreed',
  'payment_pending',
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'disputed',
]);

function currentPoint(): Promise<GeoPoint | undefined> {
  return new Promise((resolve) => {
    if (typeof navigator === 'undefined' || !navigator.geolocation) return resolve(undefined);
    navigator.geolocation.getCurrentPosition(
      (p) => resolve({ latitude: p.coords.latitude, longitude: p.coords.longitude }),
      () => resolve(undefined),
      { enableHighAccuracy: true, timeout: LOCATION_BUDGET_MS, maximumAge: 30_000 },
    );
  });
}

/** SOS for the two sides of an errand. A colleague sees an errand of their business without being on
 * it, and the server takes an alert about an errand only from somebody who is. While the page does
 * not know who is looking, the button is there. */
export function SosButton({ job, dict }: { job: JobRequest; dict: Dictionary }) {
  const me = useQuery({ queryKey: ['user', 'me'], queryFn: () => userRepository.getProfile() }).data?.id;
  if (!SOS_STATUSES.has(job.status) || (me !== undefined && !isOnErrand(job, me))) return null;
  return <SosControl jobId={job.id} dict={dict} />;
}

function SosControl({ jobId, dict }: { jobId: string; dict: Dictionary }) {
  const t = dict.sos;
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const [active, setActive] = useState<SosAlert>();
  const [failed, setFailed] = useState(false);
  // One alert per press, with the position read for it: a retry after a failure is the same press
  // and sends both again, so it never raises a second alert.
  const press = useRef<{ key: string; location?: GeoPoint }>(undefined);
  const openAlert = useRef<SosAlert>(undefined);
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  const numbers = bootstrap.data?.countryPack.emergencyNumbers ?? [];
  const labels = dict.concierge.emergencyNumbers as Record<string, string>;

  const show = useCallback((alert: SosAlert | undefined) => {
    openAlert.current = alert;
    setActive(alert);
    // An open alert is what every press asked for, one reported as failed that arrived late
    // included. The next press is a new one.
    if (alert) {
      press.current = undefined;
      setFailed(false);
    }
  }, []);
  useEffect(() => safetyRepository.watchActiveSos(jobId, show), [jobId, show]);

  async function attempt(): Promise<SosAlert> {
    press.current ??= {
      location: await withDeadline(currentPoint(), LOCATION_BUDGET_MS, () => undefined),
      key: newIdempotencyKey(),
    };
    const { key, location } = press.current;
    return withDeadline(
      safetyRepository.triggerSos({ jobId, idempotencyKey: key, location }),
      SEND_DEADLINE_MS,
      () => {
        throw new AppError(ErrorCodes.network);
      },
    );
  }

  async function send() {
    setBusy(true);
    setFailed(false);
    try {
      let alert = await attempt();
      // The key of an attempt that arrived late brings back that alert, which the safety team may
      // have closed since: then this press is a new one.
      if (alert.status !== 'active') {
        press.current = undefined;
        alert = await attempt();
      }
      show(alert.status === 'active' ? alert : undefined);
    } catch {
      if (!openAlert.current) {
        setFailed(true);
        // It can be closed while the alert is on its way, and this is said on it.
        setOpen(true);
      }
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <button
        type="button"
        data-testid="sos-button"
        onClick={() => setOpen(true)}
        className="rounded-md bg-error px-xl py-sm text-label-large text-white transition-colors duration-normal ease-standard hover:opacity-90 dark:bg-error-dark"
      >
        {active ? t.activeTitle : t.cta}
      </button>
      <Modal open={open} onClose={() => setOpen(false)} title={active ? t.activeTitle : t.title} closeLabel={dict.common.close}>
        <div className="flex flex-col gap-md" data-testid="sos-sheet">
          <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{active ? t.activeBody : t.confirmBody}</p>
          {!active ? (
            <button
              type="button"
              data-testid="sos-send"
              disabled={busy}
              onClick={() => void send()}
              className="rounded-md bg-error px-xl py-sm text-label-large text-white disabled:opacity-50 dark:bg-error-dark"
            >
              {busy ? t.sending : t.send}
            </button>
          ) : active.location === undefined ? (
            <p data-testid="sos-no-location" className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
              {t.locationNotSent}
            </p>
          ) : null}
          {failed ? (
            <p role="alert" data-testid="sos-failed" className="text-body-medium text-error dark:text-error-dark">
              {t.sendFailed}
            </p>
          ) : null}
          {numbers.length > 0 ? (
            <div className="flex flex-col gap-xs">
              <span className="text-label-large text-ink-primary dark:text-ink-dark-primary">{t.emergencyNumbers}</span>
              <ul className="flex flex-col text-body-medium">
                {numbers.map((n) => (
                  <li key={`${n.labelKey}-${n.number}`}>
                    <a
                      href={`tel:${n.number}`}
                      className="flex min-h-12 items-center gap-xs text-ink-primary underline hover:no-underline dark:text-ink-dark-primary"
                    >
                      {labels[n.labelKey] ?? n.labelKey}: <span className="font-semibold">{n.number}</span>
                    </a>
                  </li>
                ))}
              </ul>
            </div>
          ) : null}
        </div>
      </Modal>
    </>
  );
}
