import type { Metadata } from 'next';
import { dict } from '@/lib/i18n';
import { OnboardingClient } from './OnboardingClient';

export const metadata: Metadata = { title: dict.onboarding.title };

export default function OnboardingPage() {
  return <OnboardingClient />;
}
