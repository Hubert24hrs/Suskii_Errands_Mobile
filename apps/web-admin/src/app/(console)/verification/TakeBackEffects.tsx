import { dict } from '@/lib/i18n';
import { quiet, strong } from '../meet-safety/parts';

const t = dict.verification.takeBack;

/** What follows for the person whose approval is taken back, before anybody presses the button. */
export function TakeBackEffects({
  what,
  name,
  standing,
  more = [],
}: {
  /** The step, in words. */
  what: string;
  name: string;
  /** What it does to them as a provider. */
  standing: string;
  more?: ReadonlyArray<string | undefined>;
}) {
  return (
    <div className={`flex flex-col gap-sm text-body-medium ${strong}`}>
      <p className="text-title-medium">{t.which.replace('{what}', what).replace('{name}', () => name)}</p>
      <p className={`text-label-large ${quiet}`}>{t.follows}</p>
      <ul className="flex list-disc flex-col gap-sm pl-lg">
        {[standing, t.work, t.told, ...more]
          .filter((line) => line !== undefined)
          .map((line) => (
            <li key={line}>{line}</li>
          ))}
      </ul>
    </div>
  );
}
