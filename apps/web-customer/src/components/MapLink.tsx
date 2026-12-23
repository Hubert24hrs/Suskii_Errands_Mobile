// A place on Google Maps, in a tab of its own: the page keeps what was typed into it.

export function MapLink({
  href,
  label,
  place,
  className = '',
}: {
  href: string;
  label: string;
  /** Which place it is, read out before the label where a page has several. */
  place?: string;
  className?: string;
}) {
  return (
    <a
      href={href}
      target="_blank"
      rel="noreferrer"
      aria-label={place ? `${place}: ${label}` : undefined}
      className={`w-fit text-label-large text-brand-primary hover:underline dark:text-brand-secondary ${className}`}
    >
      {label}
    </a>
  );
}
