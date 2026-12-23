import type { Dictionary } from '@/lib/i18n/en';
import { REQUEST_MEDIA_BUCKETS } from '@/lib/privateObjects';
import { PrivateImage } from './PrivateImage';

/** The photos the customer put on an errand: for them, for the providers it is offered to, and for
 * whoever took it (the policies on `request-media`). Nothing when there are none. */
export function RequestPhotos({
  paths,
  dict,
  className = '',
}: {
  paths: readonly string[];
  dict: Dictionary;
  className?: string;
}) {
  if (paths.length === 0) return null;
  return (
    <div className={className}>
      <p className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">
        {dict.requests.detail.photos}
      </p>
      <ul className="mt-xs flex flex-wrap gap-sm">
        {paths.map((path, index) => {
          const name = path.split('/').pop() ?? path;
          return (
            <li key={`${path}-${index}`}>
              <PrivateImage
                buckets={REQUEST_MEDIA_BUCKETS}
                path={path}
                alt={name}
                label={name}
                testId={`request-photo-${index}`}
              />
            </li>
          );
        })}
      </ul>
    </div>
  );
}
