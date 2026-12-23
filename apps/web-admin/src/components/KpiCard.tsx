type Tone = 'neutral' | 'success' | 'warning' | 'error';

const valueClasses: Record<Tone, string> = {
  neutral: 'text-ink-primary dark:text-ink-dark-primary',
  success: 'text-success dark:text-success-dark',
  warning: 'text-warning dark:text-warning-dark',
  error: 'text-error dark:text-error-dark',
};

export function KpiCard({
  label,
  value,
  hint,
  tone = 'neutral',
}: {
  label: string;
  value: string;
  hint?: string;
  tone?: Tone;
}) {
  return (
    <div className="rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised">
      <p className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">{label}</p>
      <p className={`mt-sm text-headline-medium ${valueClasses[tone]}`}>{value}</p>
      {hint ? (
        <p className="mt-xs text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {hint}
        </p>
      ) : null}
    </div>
  );
}
