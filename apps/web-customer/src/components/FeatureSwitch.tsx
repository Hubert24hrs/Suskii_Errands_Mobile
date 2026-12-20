'use client';

// What a customer sees of a feature behind a server switch (lib/featureSwitches.ts): a link to
// it only while the switch is on, and its page only while the switch is on.

import { useEffect, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { featureOn, type FeatureSwitch } from '@/lib/featureSwitches';
import { bootstrapRepository, supabaseGateway } from '@/lib/repositories';
import { StateBlock } from './StateBlock';

/**
 * `mockOnly` is for what a switch opens that no real backend can serve yet. A real backend
 * keeps it off whatever the server sends, the way Ask Suskii's voice button is kept off there
 * (ConciergeClient); on the mock it follows the switch like anything else.
 */
function useFeature(feature: FeatureSwitch, mockOnly = false): { on: boolean; pending: boolean } {
  const bootstrap = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
  });
  if (mockOnly && supabaseGateway !== null) return { on: false, pending: false };
  return { on: featureOn(bootstrap.data, feature), pending: bootstrap.isPending };
}

/** Renders its children only while the switch is on: a card or a link to the feature. */
export function WhenSwitchedOn({
  feature,
  mockOnly,
  children,
}: {
  feature: FeatureSwitch;
  mockOnly?: boolean;
  children: ReactNode;
}) {
  return useFeature(feature, mockOnly).on ? <>{children}</> : null;
}

/**
 * A page behind a switch. While the switch is off the page is not shown, and an address typed
 * or bookmarked goes to `home` instead. A bootstrap that fails counts as off.
 */
export function SwitchedPage({
  feature,
  mockOnly,
  home,
  children,
}: {
  feature: FeatureSwitch;
  mockOnly?: boolean;
  home: string;
  children: ReactNode;
}) {
  const router = useRouter();
  const { on, pending } = useFeature(feature, mockOnly);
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
