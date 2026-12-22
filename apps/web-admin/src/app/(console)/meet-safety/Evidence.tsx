'use client';

// What was saved when the report was made, as words: one short layout per kind of content, never
// the stored record itself. The pictures are apart, behind their own button. The person's profile
// as it is now (PersonNow.tsx) is shown by the same two pieces.

import { useCallback, useEffect, useState } from 'react';
import { useRouter } from 'next/navigation';
import { dict } from '@/lib/i18n';
import { PICTURE_SECONDS } from '@/lib/meetSafety';
import { meetSafetyRepository } from '@/lib/repositories';
import type { MeetEvidence, MeetEvidenceMessage, MeetReportDetail } from '@/mocks/types';
import { errorText, formatDateTime, isSessionError } from '../_shared';
import { Fact, Panel, Quote, alertText, plainButton, primaryButton, quiet, strong } from './parts';
import { word } from './words';

const t = dict.meetSafety.review.evidence;
const p = dict.meetSafety.review.pictures;
const meetup = dict.userReports.what;

export function Evidence({ report }: { report: MeetReportDetail }) {
  const dates = [
    // A meet-up was saved when it was reported, which is before this report of it was made.
    report.evidence.kind !== 'meetup' && report.capturedAt
      ? t.savedOn.replace('{date}', formatDateTime(report.capturedAt))
      : '',
    report.keptUntil ? t.keptUntil.replace('{date}', formatDateTime(report.keptUntil)) : '',
  ].filter(Boolean);
  return (
    <Panel title={t.title}>
      <Content evidence={report.evidence} />
      <Pictures paths={report.picturePaths} words={p.saved} />
      <div className="flex flex-col gap-sm">
        <h4 className={`text-label-large ${quiet}`}>{t.reporterWords}</h4>
        {report.details ? (
          <Quote>{report.details}</Quote>
        ) : (
          <p className={`text-body-medium ${quiet}`}>{t.noWords}</p>
        )}
      </div>
      {dates.length > 0 ? (
        <p className={`text-body-small ${quiet}`}>{dates.join(' ')}</p>
      ) : null}
    </Panel>
  );
}

export function Content({
  evidence,
  writer = t.from.subject,
}: {
  evidence: MeetEvidence;
  /** Who a message is by, in words: nobody was reported when our own filter held it. */
  writer?: string;
}) {
  switch (evidence.kind) {
    case 'message':
      return (
        <div className="flex flex-col gap-md">
          <p className={`text-label-large ${quiet}`}>{t.message}</p>
          <Message message={evidence.message} writer={writer} />
          {evidence.before.length > 0 ? (
            <>
              <p className={`text-label-large ${quiet}`}>{t.before}</p>
              <ol className="flex flex-col gap-md">
                {evidence.before.map((message, i) => (
                  <li key={i}>
                    <Message message={message} writer={writer} />
                  </li>
                ))}
              </ol>
            </>
          ) : null}
        </div>
      );
    case 'profile': {
      const empty =
        !evidence.firstName &&
        !evidence.bio &&
        evidence.prompts.length === 0 &&
        !evidence.photoCount;
      if (empty) return <p className={`text-body-large ${strong}`}>{t.emptyProfile}</p>;
      return (
        <dl className="flex flex-col gap-md">
          <Fact name={t.firstName}>{evidence.firstName}</Fact>
          <Fact name={t.bio}>{evidence.bio}</Fact>
          <Fact name={t.intent}>
            {evidence.intent ? word(t.intents, evidence.intent) : undefined}
          </Fact>
          {evidence.prompts.map((prompt, i) => (
            <Fact key={i} name={word(t.prompts, prompt.key)}>
              {prompt.answer}
            </Fact>
          ))}
          <Fact name={t.photoCount}>
            {evidence.photoCount === undefined ? undefined : String(evidence.photoCount)}
          </Fact>
        </dl>
      );
    }
    case 'photo':
      return (
        <p className={`text-body-large ${strong}`}>
          {evidence.position === undefined
            ? t.photoOnly
            : t.photo.replace('{n}', String(evidence.position + 1))}
          {evidence.refusedAsUnder18 ? ` ${t.photoRefused}` : ''}
        </p>
      );
    case 'prompt':
      return (
        <dl>
          <Fact name={word(t.prompts, evidence.key)}>
            {evidence.answer ?? t.noAnswer}
          </Fact>
        </dl>
      );
    case 'status':
      return (
        <div className="flex flex-col gap-sm">
          <p className={`text-label-large ${quiet}`}>
            {evidence.photo ? t.photoStatus : t.textStatus}
            {evidence.audience ? `. ${word(t.audiences, evidence.audience)}` : ''}
            {evidence.postedAt ? `. ${formatDateTime(evidence.postedAt)}` : ''}
          </p>
          {evidence.body ? <Quote>{evidence.body}</Quote> : null}
          {evidence.refusedAsUnder18 ? (
            <p className={`text-body-large ${strong}`}>{t.photoRefused}</p>
          ) : null}
        </div>
      );
    case 'game_answer':
      return (
        <dl className="flex flex-col gap-md">
          <Fact name={word(t.games, evidence.gameKey)}>{evidence.question}</Fact>
          <Fact name={t.answer}>{evidence.answer ?? t.noAnswer}</Fact>
        </dl>
      );
    case 'verification':
      return (
        <div className="flex flex-col gap-md">
          <dl>
            <Fact name={t.firstName}>{evidence.firstName}</Fact>
          </dl>
          <p className={`text-body-large ${strong}`}>{t.verification}</p>
        </div>
      );
    case 'meetup':
      return (
        <div className="flex flex-col gap-md">
          <p className={`text-body-large ${strong}`}>{t.meetupDown}</p>
          <dl className="flex flex-col gap-md">
            <Fact name={meetup.meetup}>{evidence.title}</Fact>
            <Fact name={meetup.words}>{evidence.text}</Fact>
            <Fact name={meetup.venue}>{evidence.venue}</Fact>
            <Fact name={meetup.when}>
              {evidence.startsAt && evidence.endsAt
                ? meetup.fromTo
                    .replace('{start}', formatDateTime(evidence.startsAt))
                    .replace('{end}', formatDateTime(evidence.endsAt))
                : undefined}
            </Fact>
            <Fact name={meetup.going}>{String(evidence.going)}</Fact>
            <Fact name={meetup.host}>{evidence.firstName}</Fact>
          </dl>
        </div>
      );
    default:
      return <p className={`text-body-large ${strong}`}>{t[evidence.kind]}</p>;
  }
}

function Message({ message, writer }: { message: MeetEvidenceMessage; writer: string }) {
  return (
    <div className="flex flex-col gap-xs">
      <p className={`text-body-small ${quiet}`}>
        {message.from === 'subject' ? writer : t.from[message.from]}
        {message.at ? `, ${formatDateTime(message.at)}` : ''}
      </p>
      {message.body ? (
        <Quote>{message.body}</Quote>
      ) : (
        <p className={`text-body-medium ${quiet}`}>
          {word(t.messageKinds, message.kind)}
        </p>
      )}
    </div>
  );
}

/**
 * The pictures live in this component's state and nowhere else: not in the query cache, and not in
 * the browser's (gateway.privateFiles). They go after five minutes, when somebody hides them, and
 * when the report is left.
 */
export function Pictures({
  paths,
  words,
  captions,
}: {
  paths: string[];
  words: { title: string; show: string; hide: string };
  /** What each one is, when they are not simply more of the same. */
  captions?: readonly string[];
}) {
  const router = useRouter();
  const [opened, setOpened] = useState<Array<Blob | null> | null>(null);
  const [expired, setExpired] = useState(false);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);

  useEffect(() => {
    if (!opened) return;
    const timer = setTimeout(() => {
      setOpened(null);
      setExpired(true);
    }, PICTURE_SECONDS * 1000);
    return () => clearTimeout(timer);
  }, [opened]);

  const show = useCallback(async () => {
    setBusy(true);
    setProblem(null);
    try {
      setOpened(await meetSafetyRepository.openPictures(paths));
      setExpired(false);
    } catch (error) {
      if (isSessionError(error)) router.replace('/sign-in');
      else setProblem(errorText(error));
    } finally {
      setBusy(false);
    }
  }, [paths, router]);

  if (paths.length === 0) return null;
  return (
    <div className="flex flex-col gap-md">
      <h4 className={`text-label-large ${quiet}`}>{words.title}</h4>
      <p className={`text-body-medium ${quiet}`}>{expired ? p.expired : p.note}</p>
      {opened ? (
        <ul aria-label={words.title} className="grid gap-md sm:grid-cols-2">
          {opened.map((picture, i) => (
            <li key={i} className="flex flex-col gap-xs">
              {captions?.[i] ? (
                <p aria-hidden={Boolean(picture)} className={`text-label-large ${quiet}`}>
                  {captions[i]}
                </p>
              ) : null}
              {picture ? (
                <Picture
                  file={picture}
                  alt={
                    captions?.[i] ??
                    p.alt.replace('{n}', String(i + 1)).replace('{total}', String(opened.length))
                  }
                />
              ) : (
                <p className={`text-body-medium ${quiet}`}>{p.unavailable}</p>
              )}
            </li>
          ))}
        </ul>
      ) : null}
      {problem ? (
        <p role="alert" className={`text-body-medium ${alertText}`}>
          {problem}
        </p>
      ) : null}
      <div>
        {opened ? (
          <button type="button" className={plainButton} onClick={() => setOpened(null)}>
            {words.hide}
          </button>
        ) : (
          <button type="button" className={primaryButton} disabled={busy} onClick={() => void show()}>
            {busy ? dict.common.loading : words.show}
          </button>
        )}
      </div>
    </div>
  );
}

/** Its address works only while it is on the screen, so nothing can open it again afterwards. */
function Picture({ file, alt }: { file: Blob; alt: string }) {
  const [url, setUrl] = useState<string>();
  useEffect(() => {
    const made = URL.createObjectURL(file);
    setUrl(made);
    return () => URL.revokeObjectURL(made);
  }, [file]);
  if (!url) return null;
  return (
    <img
      src={url}
      alt={alt}
      draggable={false}
      onContextMenu={(event) => event.preventDefault()}
      className="w-full rounded-md border border-outline object-contain dark:border-outline-dark"
    />
  );
}
