import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/feature_switches.dart';
import '../../app/labels.dart';
import '../../app/meet_providers.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../provider/provider_verify_reminder.dart';
import '../shared/job_card.dart';
import '../shared/service_picker.dart';

/// Customer home: greeting, active jobs, quick category grid.
class CustomerHomePage extends ConsumerWidget {
  const CustomerHomePage({super.key});

  String _categoryLabelFor(
    AppLocalizations l10n,
    List<ServiceCategory> categories,
    String categoryId,
  ) {
    for (final ServiceCategory category in categories) {
      if (category.id == categoryId) return serviceName(l10n, category);
    }
    return l10n.catCustom;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final user =
        ref.watch(authStateProvider).value?.user ??
        ref.watch(bootstrapProvider).value?.user;
    final firstName = user?.displayName.trim().split(' ').first ?? '';
    final askSuskiiOn =
        ref.watch(bootstrapProvider).value?.askSuskiiOn ?? false;
    final jobs = ref.watch(activeJobsProvider);
    final categories = ref.watch(categoriesProvider);

    return Scaffold(
      body: SAuroraBackground(
        intensity: 0.55,
        child: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: () async {
              ref
                ..invalidate(activeJobsProvider)
                ..invalidate(categoriesProvider);
              await ref.read(activeJobsProvider.future);
            },
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                SSpacing.gutter,
                SSpacing.lg,
                SSpacing.gutter,
                SSpacing.xxl,
              ),
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const SBrandMark(size: 48, heroTag: null),
                    const SizedBox(width: SSpacing.md),
                    Expanded(
                      child: Text(
                        l10n.appName,
                        // Heavier and in the full text colour (owner,
                        // 2026-12-08). The font is variable, so the weight
                        // axis moves with fontWeight.
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.onSurface,
                          fontWeight: FontWeight.w800,
                          fontVariations: const <FontVariation>[
                            FontVariation.weight(800),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: SSpacing.xl),
                Semantics(
                  header: true,
                  child: Text(
                    firstName.isEmpty
                        ? l10n.homeGreetingNoName
                        : l10n.homeGreeting(firstName),
                    style: theme.textTheme.displaySmall,
                  ),
                ),
                const SizedBox(height: SSpacing.xl),
                const ProviderVerifyReminder(),
                // Three buttons straight on the wallpaper, each its own
                // thing, with no card holding them together (owner,
                // 2026-12-08).
                if (askSuskiiOn) ...<Widget>[
                  SHeroButton(
                    key: const ValueKey<String>('home.askSuskii'),
                    label: l10n.homeSuskiiAi,
                    semanticsHint: l10n.homeSuskiiAiHint,
                    // No sparkle icon: the lines have the button to themselves
                    // (owner, 2026-12-08).
                    onPressed: () => context.push(AppRoutes.customerConcierge),
                    // The owner's four lines, each dissolving into dust
                    // that gathers into the next.
                    child: SParticleText(
                      texts: <String>[
                        l10n.homeSuskiiAi,
                        l10n.homeAskSuskiiErrands,
                        l10n.homeAskSuskiiMeet,
                        l10n.homeAskSuskiiToday,
                      ],
                      stillText: l10n.homeAskSuskiiErrands,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                      page: context
                          .sColors
                          .gradient[context.sColors.gradient.length ~/ 2],
                      animate: ref.watch(decorativeMotionProvider),
                    ),
                  ),
                  const SizedBox(height: SSpacing.lg),
                ],
                // The owner's banner (2026-12-08): stickers pour in
                // round the name, and a finger pushes through them.
                SMeetBanner(
                  key: const ValueKey<String>('home.suskiiMeet'),
                  title: l10n.homeSuskiiMeet,
                  tagline: l10n.homeSuskiiMeetTagline,
                  hint: l10n.homeSuskiiMeetHint,
                  animate: ref.watch(decorativeMotionProvider),
                  // Meet v5 is its own shell, entered with go; with
                  // Meet off (or not known yet) /meet is today's
                  // meet-ups page, pushed as in 1.4.0.
                  onTap: () => (ref.read(meetAccessProvider).value?.v5 ?? false)
                      ? context.go(AppRoutes.meet)
                      : context.push(AppRoutes.meet),
                ),
                const SizedBox(height: SSpacing.lg),
                // Black like the services picker, over the tools of the
                // trades, faint (owner, 2026-12-08).
                SHeroButton(
                  key: const ValueKey<String>('home.newRequest'),
                  label: l10n.createTitle,
                  icon: Icons.add_rounded,
                  height: 72,
                  color: SColors.brandNavy,
                  foreground: Colors.white,
                  image: SArt.serviceTools,
                  imageOpacity: 0.18,
                  // A step bolder than the theme's label (owner, 2026-12-08).
                  labelWeight: FontWeight.w800,
                  onPressed: () => context.push(AppRoutes.customerRequestsNew),
                ),
                const SizedBox(height: SSpacing.xxl),
                // One dropdown of every service (owner, 2026-11-04), the same
                // picker as the request form: choosing a service starts a
                // request with it already selected.
                // A step heavier than the other headings, over a black field
                // with white words (owner, 2026-12-08).
                SSectionHeader(
                  title: l10n.servicesAllAvailable,
                  weight: FontWeight.w700,
                ),
                const SizedBox(height: SSpacing.md),
                categories.when(
                  loading: () => const SSkeletonCard(height: 56),
                  error: (Object error, _) => SErrorState(
                    title: l10n.stateErrorGeneric,
                    message: localizedError(l10n, error),
                    retryLabel: l10n.actionRetry,
                    onRetry: () => ref.invalidate(categoriesProvider),
                  ),
                  data: (List<ServiceCategory> data) => ServicePickerField(
                    key: const ValueKey<String>('home.services'),
                    categories: data,
                    selectedId: null,
                    dark: true,
                    onChanged: (String? id) {
                      if (id == null) return;
                      unawaited(
                        context.push(
                          '${AppRoutes.customerRequestsNew}?categoryId=$id',
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: SSpacing.xxl),
                SSectionHeader(title: l10n.homeActiveJobs),
                const SizedBox(height: SSpacing.sm),
                // Read again each time Home comes into view: what is on screen
                // stays when that fails.
                jobs.when(
                  skipLoadingOnReload: true,
                  skipError: true,
                  loading: () => const Column(
                    children: <Widget>[SSkeletonCard(), SSkeletonCard()],
                  ),
                  error: (Object error, _) => SErrorState(
                    title: l10n.stateErrorGeneric,
                    message: localizedError(l10n, error),
                    retryLabel: l10n.actionRetry,
                    onRetry: () => ref.invalidate(activeJobsProvider),
                  ),
                  data: (List<JobRequest> data) {
                    if (data.isEmpty) {
                      return SEmptyState(
                        icon: Icons.inbox_outlined,
                        title: l10n.homeNoActiveJobs,
                      );
                    }
                    final cats = categories.value ?? const <ServiceCategory>[];
                    return Column(
                      children: <Widget>[
                        for (final (int i, JobRequest job) in data.indexed)
                          SFadeSlideIn(
                            index: i,
                            child: JobCard(
                              job: job,
                              customerView: true,
                              categoryLabel: _categoryLabelFor(
                                l10n,
                                cats,
                                job.categoryId,
                              ),
                              onTap: () => context.push(
                                AppRoutes.customerRequestDetailPath(job.id),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
