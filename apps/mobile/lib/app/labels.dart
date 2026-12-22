import 'package:flutter/material.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// A server time as the reader's own clock shows it: the day and the hour.
/// Timestamps arrive in UTC, which is an hour or two behind the person.
String localDateTime(BuildContext context, DateTime at) {
  final dates = MaterialLocalizations.of(context);
  final local = at.toLocal();
  return '${dates.formatMediumDate(local)}, '
      '${dates.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
}

/// The day of a server time on the reader's own calendar.
String localDate(BuildContext context, DateTime at) =>
    MaterialLocalizations.of(context).formatShortDate(at.toLocal());

/// Enum/key → localized label helpers. Labels live in ARB files only.
String jobStatusLabel(AppLocalizations l10n, JobStatus status) =>
    switch (status) {
      JobStatus.draft => l10n.statusDraft,
      JobStatus.published => l10n.statusPublished,
      JobStatus.offersReceived => l10n.statusOffersReceived,
      JobStatus.negotiating => l10n.statusNegotiating,
      JobStatus.agreed => l10n.statusAgreed,
      JobStatus.paymentPending => l10n.statusPaymentPending,
      JobStatus.paidHeld => l10n.statusPaidHeld,
      JobStatus.assigned => l10n.statusAssigned,
      JobStatus.enRoute => l10n.statusEnRoute,
      JobStatus.arrived => l10n.statusArrived,
      JobStatus.inProgress => l10n.statusInProgress,
      JobStatus.completedByProvider => l10n.statusCompletedByProvider,
      JobStatus.confirmed => l10n.statusConfirmed,
      JobStatus.settlementPending => l10n.statusSettlementPending,
      JobStatus.settled => l10n.statusSettled,
      JobStatus.closed => l10n.statusClosed,
      JobStatus.cancelled => l10n.statusCancelled,
      JobStatus.expired => l10n.statusExpired,
      JobStatus.disputed => l10n.statusDisputed,
      JobStatus.refunded => l10n.statusRefunded,
    };

/// The label a customer sees. Once they confirm, the job is done for them:
/// settling the provider's earnings is between Suskii and the provider, so
/// the states after confirmation all read as completed (owner, 2026-12-08).
String customerJobStatusLabel(AppLocalizations l10n, JobStatus status) =>
    switch (status) {
      JobStatus.confirmed ||
      JobStatus.settlementPending ||
      JobStatus.settled ||
      JobStatus.closed => l10n.statusCompleted,
      _ => jobStatusLabel(l10n, status),
    };

String categoryLabel(AppLocalizations l10n, String labelKey) =>
    switch (labelKey) {
      'catErrandsDelivery' => l10n.catErrandsDelivery,
      'catShopping' => l10n.catShopping,
      'catCleaningLaundry' => l10n.catCleaningLaundry,
      'catMoving' => l10n.catMoving,
      'catRepairs' => l10n.catRepairs,
      'catPersonalAssistance' => l10n.catPersonalAssistance,
      'catDocumentDelivery' => l10n.catDocumentDelivery,
      'catFoodPickup' => l10n.catFoodPickup,
      'catTransportation' => l10n.catTransportation,
      'catTechBusiness' => l10n.catTechBusiness,
      'catEventAssistance' => l10n.catEventAssistance,
      'catMechanics' => l10n.catMechanics,
      'catFashionDesign' => l10n.catFashionDesign,
      'catBeautyHair' => l10n.catBeautyHair,
      'catPlumbing' => l10n.catPlumbing,
      'catElectrical' => l10n.catElectrical,
      'catCarpentry' => l10n.catCarpentry,
      'catCatering' => l10n.catCatering,
      'catPhotography' => l10n.catPhotography,
      'catTutoring' => l10n.catTutoring,
      _ => l10n.catCustom,
    };

/// A service's name as the person reads it. The catalogue's stored name comes
/// first (20261103120100): it is what an admin edits, and the only name a
/// service added after this release has. The translation is the fallback for
/// a catalogue that predates stored names.
String serviceName(AppLocalizations l10n, ServiceCategory category) {
  final language = l10n.localeName.split('_').first;
  return category.displayNames[language] ??
      category.displayNames['en'] ??
      categoryLabel(l10n, category.labelKey);
}

/// The service's short description in the reader's language, or null.
String? serviceDescription(AppLocalizations l10n, ServiceCategory category) {
  final language = l10n.localeName.split('_').first;
  return category.descriptions[language] ?? category.descriptions['en'];
}

/// The name of the service with [categoryId] (the catalogue key), from a
/// loaded catalogue; "Something else" when it is not in it.
String serviceNameById(
  AppLocalizations l10n,
  List<ServiceCategory> categories,
  String categoryId,
) {
  for (final c in categories) {
    if (c.id == categoryId) return serviceName(l10n, c);
  }
  return l10n.catCustom;
}

/// The catalogue's `icon_key` as an icon. A key no release knows yet gets the
/// generic one rather than nothing.
IconData serviceIcon(String iconKey) => switch (iconKey) {
  'package' => Icons.local_shipping_outlined,
  'cart' || 'basket' => Icons.shopping_cart_outlined,
  'sparkles' || 'sparkle' => Icons.auto_awesome_outlined,
  'truck' => Icons.local_shipping_outlined,
  'wrench' || 'tools' => Icons.build_outlined,
  'mechanic' => Icons.car_repair_outlined,
  'fashion' => Icons.checkroom_outlined,
  'beauty' => Icons.content_cut_rounded,
  'plumbing' => Icons.plumbing_outlined,
  'electric' => Icons.electrical_services_outlined,
  'carpentry' => Icons.carpenter_outlined,
  'catering' => Icons.restaurant_menu_outlined,
  'camera' => Icons.photo_camera_outlined,
  'school' => Icons.school_outlined,
  'person' => Icons.person_outline,
  'document' => Icons.description_outlined,
  'food' => Icons.restaurant_outlined,
  'car' => Icons.directions_car_outlined,
  'laptop' => Icons.laptop_outlined,
  'calendar' => Icons.event_outlined,
  'paw' => Icons.pets_outlined,
  _ => Icons.auto_fix_high_outlined,
};

String providerStatusLabel(AppLocalizations l10n, ProviderStatus status) =>
    switch (status) {
      ProviderStatus.notRegistered => l10n.providerStatusNotRegistered,
      ProviderStatus.pendingVerification =>
        l10n.providerStatusPendingVerification,
      ProviderStatus.pendingApproval => l10n.providerStatusPendingApproval,
      ProviderStatus.approved => l10n.providerStatusApproved,
      ProviderStatus.rejected => l10n.providerStatusRejected,
      ProviderStatus.suspended => l10n.providerStatusSuspended,
    };

/// `doc<KycStepKind>` keys from `provider_home_summary` reuse the step labels.
String documentTypeLabel(AppLocalizations l10n, String key) => switch (key) {
  'docPoliceClearance' => l10n.docPoliceClearance,
  'docGovernmentId' => l10n.kycStepGovernmentId,
  'docIdDocumentCapture' => l10n.kycStepIdDocumentCapture,
  'docProviderFacial' => l10n.kycStepProviderFacial,
  'docCustomerFacial' => l10n.kycStepCustomerFacial,
  'docAddress' => l10n.kycStepAddress,
  'docGuarantor' => l10n.kycStepGuarantor,
  'docPayoutAccount' => l10n.kycStepPayoutAccount,
  'docVehicleDocuments' => l10n.kycStepVehicleDocuments,
  'docCredentials' => l10n.kycStepCredentials,
  _ => key,
};

/// What a wallet line is about. A key this version does not know still gets
/// words, never the key itself.
String transactionLabel(AppLocalizations l10n, WalletTransaction transaction) =>
    switch (transaction.descriptionKey) {
      'txnPayoutCleaning' => l10n.txnPayoutCleaning,
      'txnTip' => l10n.txnTip,
      'txnReferral' => l10n.txnReferral,
      'txnRefundItemFloat' => l10n.txnRefundItemFloat,
      'txnWithdrawal' => l10n.txnWithdrawal,
      'txnWithdrawalAwaitingApproval' => l10n.txnWithdrawalAwaitingApproval,
      'txnReferralWithdrawal' => l10n.txnReferralWithdrawal,
      'txnInstantPayout' => l10n.txnInstantPayout,
      'txnJobEarnings' => l10n.txnJobEarnings,
      'txnFloatReimbursed' => l10n.txnFloatReimbursed,
      'txnAdjustment' => l10n.txnAdjustment,
      'txnChargeback' => l10n.txnChargeback,
      _ =>
        transaction.kind == WalletTransactionKind.payout
            ? l10n.txnPayout
            : l10n.txnAdjustment,
    };

/// Null for a line that simply went through.
String? transactionStatusLabel(
  AppLocalizations l10n,
  WalletTransactionStatus status,
) => switch (status) {
  WalletTransactionStatus.pending => l10n.txnStatusPending,
  WalletTransactionStatus.completed => null,
  WalletTransactionStatus.failed => l10n.txnStatusFailed,
  WalletTransactionStatus.reversed => l10n.txnStatusReversed,
};

/// Why money the person was to receive did not reach their account: the key
/// staff refused it with, or none when the bank did.
String payoutFailureLabel(AppLocalizations l10n, String? reasonKey) =>
    switch (reasonKey) {
      null => l10n.txnPayoutFailed,
      'withdrawal_name_mismatch' => l10n.withdrawalNameMismatch,
      'withdrawal_account_invalid' => l10n.withdrawalAccountInvalid,
      _ => l10n.withdrawalRejectedOther,
    };

String kycStepKindLabel(AppLocalizations l10n, KycStepKind kind) =>
    switch (kind) {
      KycStepKind.customerFacial => l10n.kycStepCustomerFacial,
      KycStepKind.governmentId => l10n.kycStepGovernmentId,
      KycStepKind.providerFacial => l10n.kycStepProviderFacial,
      KycStepKind.idDocumentCapture => l10n.kycStepIdDocumentCapture,
      KycStepKind.policeClearance => l10n.kycStepPoliceClearance,
      KycStepKind.address => l10n.kycStepAddress,
      KycStepKind.guarantor => l10n.kycStepGuarantor,
      KycStepKind.payoutAccount => l10n.kycStepPayoutAccount,
      KycStepKind.vehicleDocuments => l10n.kycStepVehicleDocuments,
      KycStepKind.credentials => l10n.kycStepCredentials,
    };

String kycStepKindBody(AppLocalizations l10n, KycStepKind kind) =>
    switch (kind) {
      KycStepKind.customerFacial => l10n.kycStepCustomerFacialBody,
      KycStepKind.governmentId => l10n.kycStepGovernmentIdBody,
      KycStepKind.providerFacial => l10n.kycStepProviderFacialBody,
      KycStepKind.idDocumentCapture => l10n.kycStepIdDocumentCaptureBody,
      KycStepKind.policeClearance => l10n.kycStepPoliceClearanceBody,
      KycStepKind.address => l10n.kycStepAddressBody,
      KycStepKind.guarantor => l10n.kycStepGuarantorBody,
      KycStepKind.payoutAccount => l10n.kycStepPayoutAccountBody,
      KycStepKind.vehicleDocuments => l10n.kycStepVehicleDocumentsBody,
      KycStepKind.credentials => l10n.kycStepCredentialsBody,
    };

String kycStepStatusLabel(AppLocalizations l10n, KycStepStatus status) =>
    switch (status) {
      KycStepStatus.notStarted => l10n.kycStatusNotStarted,
      KycStepStatus.consentPending => l10n.kycStatusConsentPending,
      KycStepStatus.inProgress => l10n.kycStatusInProgress,
      KycStepStatus.inReview => l10n.verificationInReview,
      KycStepStatus.verified => l10n.verificationVerified,
      KycStepStatus.rejected => l10n.verificationRejected,
      KycStepStatus.expired => l10n.verificationExpired,
    };

/// A kind of ID as a person reads it. A kind with no translation still reads
/// as words, never as a raw key.
String idTypeLabel(AppLocalizations l10n, String idType) =>
    switch (_comparableIdType(idType)) {
      'nin' => l10n.idNin,
      'bvn' => l10n.idBvn,
      'voterscard' => l10n.idVotersCard,
      'driverslicence' || 'driverslicense' => l10n.idDriversLicence,
      'passport' ||
      'intlpassport' ||
      'internationalpassport' => l10n.idPassport,
      'nationalid' => l10n.idNationalId,
      'ghanacard' => l10n.idGhanaCard,
      'said' => l10n.idSaId,
      _ => _humanisedIdType(idType),
    };

/// Kinds compare the way the server compares them
/// (`private.canonical_id_type`): case and anything but letters are ignored,
/// so the pack's `voters_card` and the older `votersCard` are one kind.
String _comparableIdType(String idType) =>
    idType.toLowerCase().replaceAll(RegExp('[^a-z]'), '');

/// `alien_id` reads "Alien ID" and `residencePermit` "Residence permit".
String _humanisedIdType(String idType) {
  final words = idType
      .replaceAllMapped(
        RegExp('([a-z])([A-Z])'),
        (Match m) => '${m[1]} ${m[2]}',
      )
      .split(RegExp('[^A-Za-z0-9]+'))
      .where((String word) => word.isNotEmpty)
      .map((String word) => word.toLowerCase())
      .map((String word) => word == 'id' ? 'ID' : word)
      .toList();
  if (words.isEmpty) return idType;
  words[0] = words[0][0].toUpperCase() + words[0].substring(1);
  return words.join(' ');
}

String verificationStatusLabel(
  AppLocalizations l10n,
  VerificationStatus status,
) => switch (status) {
  VerificationStatus.unverified => l10n.verificationUnverified,
  VerificationStatus.pending => l10n.verificationPending,
  VerificationStatus.inReview => l10n.verificationInReview,
  VerificationStatus.verified => l10n.verificationVerified,
  VerificationStatus.rejected => l10n.verificationRejected,
  VerificationStatus.suspended => l10n.verificationSuspended,
  VerificationStatus.expired => l10n.verificationExpired,
};

String vehicleTypeLabel(AppLocalizations l10n, VehicleType type) =>
    switch (type) {
      VehicleType.walking => l10n.vehicleWalking,
      VehicleType.bicycle => l10n.vehicleBicycle,
      VehicleType.motorcycle => l10n.vehicleMotorcycle,
      VehicleType.tricycle => l10n.vehicleTricycle,
      VehicleType.car => l10n.vehicleCar,
      VehicleType.van => l10n.vehicleVan,
      VehicleType.truck => l10n.vehicleTruck,
    };

/// KYC rejection reasons arrive as localization keys, never free text.
String kycRejectionReasonLabel(AppLocalizations l10n, String? key) =>
    switch (key) {
      'kycRejectPoliceClearanceExpired' => l10n.kycRejectPoliceClearanceExpired,
      'kycRejectDocUnreadable' => l10n.kycRejectDocUnreadable,
      'kycRejectDocExpired' => l10n.kycRejectDocExpired,
      'kycRejectMismatch' => l10n.kycRejectMismatch,
      'kycRejectFailedLiveness' => l10n.kycRejectFailedLiveness,
      'kycRejectOther' => l10n.kycRejectOther,
      _ => key ?? l10n.errUnknown,
    };

String urgencyLabel(AppLocalizations l10n, Urgency urgency) =>
    switch (urgency) {
      Urgency.flexible => l10n.urgencyFlexible,
      Urgency.standard => l10n.urgencyStandard,
      Urgency.urgent => l10n.urgencyUrgent,
      Urgency.emergency => l10n.urgencyEmergency,
    };

String offerStatusLabel(AppLocalizations l10n, OfferStatus status) =>
    switch (status) {
      OfferStatus.pending => l10n.offersPendingStatus,
      OfferStatus.countered => l10n.offersCounter,
      OfferStatus.accepted => l10n.offersAcceptedStatus,
      OfferStatus.declined => l10n.offersDeclinedStatus,
      OfferStatus.withdrawn => l10n.offersWithdrawnStatus,
      OfferStatus.expired => l10n.offersExpired,
    };

/// Emergency-number labels arrive as localization keys from the country pack.
String emergencyNumberLabel(AppLocalizations l10n, String key) => switch (key) {
  'emergencyPolice' => l10n.emergencyPolice,
  'emergencyAmbulance' => l10n.emergencyAmbulance,
  'emergencyFire' => l10n.emergencyFire,
  'emergencyGbv' => l10n.emergencyGbv,
  'emergencyChildHelpline' => l10n.emergencyChildHelpline,
  _ => l10n.emergencyGeneral,
};

/// Request-cancellation reasons are localization keys sent to the server,
/// never free text.
String cancelReasonLabel(AppLocalizations l10n, String key) => switch (key) {
  'changedMind' => l10n.cancelReasonChangedMind,
  'priceTooHigh' => l10n.cancelReasonPriceTooHigh,
  'foundElsewhere' => l10n.cancelReasonFoundElsewhere,
  _ => l10n.cancelReasonOther,
};

/// A rate in basis points as people read it: 500 is "5%", 250 is "2.5%",
/// 1250 is "12.5%". For labels only; no amount is ever worked out from it.
String formatBpsPercent(int bps) {
  final whole = bps ~/ 100;
  final fraction = (bps % 100)
      .toString()
      .padLeft(2, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return fraction.isEmpty ? '$whole%' : '$whole.$fraction%';
}

String paymentMethodLabel(AppLocalizations l10n, PaymentMethod method) =>
    switch (method) {
      PaymentMethod.card => l10n.payMethodCard,
      PaymentMethod.bankTransfer => l10n.payMethodBankTransfer,
      PaymentMethod.mobileMoney => l10n.payMethodMobileMoney,
      PaymentMethod.ussd => l10n.payMethodUssd,
    };

/// Rating quick-tag keys → localized labels.
String ratingTagLabel(AppLocalizations l10n, String key) => switch (key) {
  'ratingTagPunctual' => l10n.ratingTagPunctual,
  'ratingTagCareful' => l10n.ratingTagCareful,
  'ratingTagCommunicative' => l10n.ratingTagCommunicative,
  'ratingTagProfessional' => l10n.ratingTagProfessional,
  'ratingTagSlow' => l10n.ratingTagSlow,
  _ => l10n.ratingTagRude,
};

String disputeStatusLabel(AppLocalizations l10n, DisputeStatus status) =>
    switch (status) {
      DisputeStatus.open => l10n.disputeStatusOpen,
      DisputeStatus.inReview => l10n.disputeStatusInReview,
      DisputeStatus.resolved => l10n.disputeStatusResolved,
      DisputeStatus.rejected => l10n.disputeStatusRejected,
      DisputeStatus.withdrawn => l10n.disputeStatusWithdrawn,
    };

/// Dispute reasons are localization keys sent to the server, never free text.
/// A dispute's outcome, from the key the admin console resolves it with.
String disputeResolutionLabel(AppLocalizations l10n, String key) =>
    switch (key) {
      'disputeResolvedPartialRefund' => l10n.disputeResolvedPartialRefund,
      'disputeResolvedFullRefund' => l10n.disputeResolvedFullRefund,
      'disputeResolvedReleased' => l10n.disputeResolvedReleased,
      'disputeResolvedRejected' => l10n.disputeResolvedRejected,
      'disputeResolvedChargedBack' => l10n.disputeResolvedChargedBack,
      _ => l10n.disputeStockOther,
    };

/// The decision in two or three words, from the wire resolution key.
String disputeOutcomeLabel(AppLocalizations l10n, String resolutionKey) =>
    switch (resolutionKey) {
      'full_refund' => l10n.disputeOutcomeFullRefund,
      'partial_refund' => l10n.disputeOutcomePartialRefund,
      'released_to_provider' => l10n.disputeOutcomeReleased,
      'dispute_rejected' => l10n.disputeOutcomeRejected,
      'charged_back' => l10n.disputeOutcomeChargedBack,
      _ => l10n.disputeOutcomeOther,
    };

/// What both sides read when the officer wrote no reason of their own:
/// decisions made before reasons were recorded have none.
String disputeStockReason(AppLocalizations l10n, String resolutionKey) =>
    switch (resolutionKey) {
      'full_refund' => l10n.disputeStockFullRefund,
      'partial_refund' => l10n.disputeStockPartialRefund,
      'released_to_provider' => l10n.disputeStockReleased,
      'dispute_rejected' => l10n.disputeStockRejected,
      'charged_back' => l10n.disputeStockChargedBack,
      _ => l10n.disputeStockOther,
    };

String disputeFaultLabel(AppLocalizations l10n, DisputeFault fault) =>
    switch (fault) {
      DisputeFault.customer => l10n.disputeFaultCustomer,
      DisputeFault.provider => l10n.disputeFaultProvider,
      DisputeFault.platform => l10n.disputeFaultPlatform,
      DisputeFault.none => l10n.disputeFaultNone,
    };

String disputeReasonLabel(AppLocalizations l10n, String key) => switch (key) {
  'disputeReasonNotDelivered' => l10n.disputeReasonNotDelivered,
  'disputeReasonDamaged' => l10n.disputeReasonDamaged,
  'disputeReasonLate' => l10n.disputeReasonLate,
  'disputeReasonStalledJob' => l10n.disputeReasonStalledJob,
  _ => l10n.disputeReasonOther,
};

String userReportReasonLabel(AppLocalizations l10n, UserReportReason reason) =>
    switch (reason) {
      UserReportReason.threatOrViolence => l10n.reportReasonThreat,
      UserReportReason.unsafeBehaviour => l10n.reportReasonUnsafe,
      UserReportReason.harassment => l10n.reportReasonHarassment,
      UserReportReason.sexualContent => l10n.reportReasonSexual,
      UserReportReason.scamOrMoneyRequest => l10n.reportReasonScam,
      UserReportReason.fakeOrImpersonation => l10n.reportReasonFake,
      UserReportReason.hate => l10n.reportReasonHate,
      UserReportReason.underage => l10n.reportReasonUnderage,
      UserReportReason.childSafety => l10n.reportReasonChildSafety,
      UserReportReason.other => l10n.reportReasonOther,
    };

String ticketStatusLabel(AppLocalizations l10n, SupportTicketStatus status) =>
    switch (status) {
      SupportTicketStatus.open => l10n.supportStatusOpen,
      SupportTicketStatus.awaitingUser => l10n.supportStatusAwaitingUser,
      SupportTicketStatus.awaitingSupport => l10n.supportStatusAwaitingSupport,
      SupportTicketStatus.resolved => l10n.supportStatusResolved,
      SupportTicketStatus.closed => l10n.supportStatusClosed,
    };

/// Business-role labels (M6 business console).
String businessRoleLabel(AppLocalizations l10n, BusinessRole role) =>
    switch (role) {
      BusinessRole.owner => l10n.orgRoleOwner,
      BusinessRole.dispatcher => l10n.orgRoleDispatcher,
      BusinessRole.worker => l10n.orgRoleWorker,
    };

/// `business_type` labels.
String businessTypeLabel(AppLocalizations l10n, BusinessType type) =>
    switch (type) {
      BusinessType.limitedCompany => l10n.businessTypeLimitedCompany,
      BusinessType.publicCompany => l10n.businessTypePublicCompany,
      BusinessType.soleProprietorship => l10n.businessTypeSoleProprietorship,
      BusinessType.partnership => l10n.businessTypePartnership,
      BusinessType.ngo => l10n.businessTypeNgo,
      BusinessType.government => l10n.businessTypeGovernment,
      BusinessType.other => l10n.businessTypeOther,
    };

/// Earnings-goal period labels (M6 provider tools).
String goalPeriodLabel(AppLocalizations l10n, GoalPeriod period) =>
    switch (period) {
      GoalPeriod.weekly => l10n.toolsGoalWeekly,
      GoalPeriod.monthly => l10n.toolsGoalMonthly,
    };

/// Weekday short labels; [dayOfWeek] is 1 = Monday … 7 = Sunday.
String weekdayLabel(AppLocalizations l10n, int dayOfWeek) =>
    switch (dayOfWeek) {
      1 => l10n.toolsDayMon,
      2 => l10n.toolsDayTue,
      3 => l10n.toolsDayWed,
      4 => l10n.toolsDayThu,
      5 => l10n.toolsDayFri,
      6 => l10n.toolsDaySat,
      _ => l10n.toolsDaySun,
    };

String trustLevelLabel(AppLocalizations l10n, TrustLevel level) =>
    switch (level) {
      TrustLevel.new_ => l10n.trustLevelNew,
      TrustLevel.verified => l10n.trustLevelVerified,
      TrustLevel.trusted => l10n.trustLevelTrusted,
      TrustLevel.elite => l10n.trustLevelElite,
    };
