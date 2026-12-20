'use client';

// What a customer sees of a feature behind a server switch (lib/featureSwitches.ts): a link to
// it only while the switch is on, and its page only while the switch is on.

import { useEffect, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { featureOn, type FeatureSwitch } from '@/lib/featureSwitches';
import { bootstrapRepository } from '@/lib/repositories';
import { StateBlock } from './StateBlock';

function useFeature(feature: FeatureSwitch): { on: boolean; pending: boolean } {
  const bootstrap = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
  });
  return { on: featureOn(bootstrap.data, feature), pending: bootstrap.isPending };
}

/** Renders its children only while the switch is on: a card or a link to the feature. */
export function WhenSwitchedOn({ feature, children }: { feature: FeatureSwitch; children: ReactNode }) {
  return useFeature(feature).on ? <>{children}</> : null;
}

/**
 * A page behind a switch. While the switch is off the page is not shown, and an address typed
 * or bookmarked goes to `home` instead. A bootstrap that fails counts as off.
 */
export function SwitchedPage({
  feature,
  home,
  children,
}: {
  feature: FeatureSwitch;
  home: string;
  children: ReactNode;
}) {
  const router = useRouter();
  const { on, pending } = useFeature(feature);
  const off = !pending && !on;
  useEffect(() => {
    if (off) router.replace(home);
  }, [off, home, router]);

  if (on) return <>{children}</>;
  return pending ? (
    <div className="mx-auto w-full max-w-5xl px-lg py-xxxl">
      <StateBlock variant="loading" />
    </div>
  ) : null;
}
