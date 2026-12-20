import { GOOGLE_PLAY_LISTING } from '@/lib/site';

/** Where to get the app. Google Play only: there is no iPhone app. */
export function StoreBadges({
  googlePlayLabel,
  downloadLabel,
}: {
  googlePlayLabel: string;
  downloadLabel: string;
}) {
  return (
    <div className="flex flex-wrap justify-center gap-md" aria-label={downloadLabel}>
      <a
        href={GOOGLE_PLAY_LISTING}
        className="rounded-md border border-outline bg-surface-raised px-xl py-md text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
      >
        {googlePlayLabel}
      </a>
    </div>
  );
}
