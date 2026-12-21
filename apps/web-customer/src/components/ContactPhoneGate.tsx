'use client';

// "Your phone number" (OD-79, owner 2026-12-21), asked of every account that has none: straight
// after sign-up, after a first Google sign-in, and on the next visit of an account made before
// the question. The number is typed by the person and required; Suskii's safety and support team
// uses it, nobody signs in with it, and confirming it by a texted code comes later. Mirrors
// apps/mobile/lib/features/onboarding/contact_phone_page.dart.
//
// In the app's order: after the offer to keep an account scheduled for deletion and after the
// role question, so it never covers either. The page it covers is where the person carries on.
//
// It covers the header too, so it carries its own way out, as the app's does: signing out is the
// only way past it without giving a number (somebody in the wrong account, or at a shared computer).

import { useRouter } from 'next/navigation';
import { useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { authRepository, bootstrapRepository } from '@/lib/repositories';
import type { ContactPhone } from '@/mocks/types';
import { ContactPhoneForm } from './ContactPhoneForm';

export function ContactPhoneGate({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.contactPhone;
  const router = useRouter();
  const queryClient = useQueryClient();
  const bootstrap = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
    retry: false,
  });
  // Who saved a number in this visit: the bootstrap may still say there is none until it is read
  // again, and a different account signing in on this tab must still be asked.
  const [answeredBy, setAnsweredBy] = useState<string>();
  const [saving, setSaving] = useState(false);
  const [leaving, setLeaving] = useState(false);

  const user = bootstrap.data?.user;
  if (
    !user ||
    user.hasContactPhone !== false ||
    user.roleSelected === false ||
    bootstrap.data?.accountDeletionScheduledFor ||
    answeredBy === user.id
  ) {
    return null;
  }
  const userId = user.id;

  async function saved(phone: ContactPhone) {
    setAnsweredBy(userId);
    queryClient.setQueryData(['contactPhone'], phone);
    await Promise.all([
      queryClient.invalidateQueries({ queryKey: ['bootstrap'] }),
      queryClient.invalidateQueries({ queryKey: ['user', 'me'] }),
    ]);
  }

  async function signOut() {
    setLeaving(true);
    try {
      await authRepository.signOut();
    } catch {
      // Carried on regardless: if this browser is somehow still signed in, the bootstrap read
      // again below names the account and the question comes straight back.
    }
    setLeaving(false);
    // The cached bootstrap still names the account that left, and the page this opens shares this
    // layout, so nothing would read it again and the question would stay up. Every other cached
    // answer belongs to that account too, and should not outlive it on a shared computer.
    void queryClient.resetQueries();
    router.push(`/${locale}`);
    router.refresh();
  }

  return (
    <div
      role="dialog"
      aria-modal="true"
      aria-labelledby="contact-phone-title"
      data-testid="contact-phone"
      className="fixed inset-0 z-50 overflow-y-auto bg-surface px-lg py-xl dark:bg-surface-dark"
    >
      <div className="mx-auto flex w-full max-w-lg flex-col gap-lg">
        <div className="flex flex-col gap-xs text-center">
          <span aria-hidden="true" className="text-[48px] leading-none">
            📱
          </span>
          <h1 id="contact-phone-title" className="text-headline-small text-ink-primary dark:text-ink-dark-primary">
            {t.title}
          </h1>
          <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.body}</p>
          <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.signInNote}</p>
        </div>
        <ContactPhoneForm
          dict={dict}
          submitLabel={t.saveAndContinue}
          onSaved={saved}
          onBusyChange={setSaving}
        />
        {/* Held while a number is being saved, as the app holds it: a save that lands after the
            sign-out would put this account's number back into the cache the sign-out cleared. */}
        <button
          type="button"
          data-testid="contact-phone-sign-out"
          disabled={leaving || saving}
          onClick={() => void signOut()}
          className="rounded-md px-xl py-sm text-label-large text-ink-secondary transition-colors duration-normal ease-standard hover:text-ink-primary disabled:opacity-50 dark:text-ink-dark-secondary dark:hover:text-ink-dark-primary"
        >
          {dict.auth.signOut}
        </button>
      </div>
    </div>
  );
}
