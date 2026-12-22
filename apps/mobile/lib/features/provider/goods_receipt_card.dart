import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/media_capture.dart';
import '../../app/providers.dart';
import '../customer/open_dispute_sheet.dart';
import '../shared/goods_money.dart';

/// The provider's side of a shopping errand's goods money (OD-04): what was
/// prepaid, the receipt they file for what the goods cost, and a top-up when
/// the goods cost more. The provider is reimbursed when the customer approves
/// the receipt, or when the server approves it for them; until then the job
/// cannot settle. The server takes a receipt until the customer confirms
/// the work, so the page asks for it before the job is marked complete; a
/// job confirmed without one may still file a first one, never a second.
class GoodsReceiptCard extends ConsumerStatefulWidget {
  const GoodsReceiptCard({
    required this.jobId,
    required this.status,
    required this.handedOver,
    this.highlight = false,
    this.onFiled,
    super.key,
  });

  final String jobId;
  final JobStatus status;

  /// Seen by the worker a business gave the job to. The server reimburses
  /// the business, so no line may promise the worker that money.
  final bool handedOver;

  /// The server refused to complete the job for want of this receipt.
  final bool highlight;

  final VoidCallback? onFiled;

  @override
  ConsumerState<GoodsReceiptCard> createState() => _GoodsReceiptCardState();
}

class _GoodsReceiptCardState extends ConsumerState<GoodsReceiptCard>
    with AutomaticKeepAliveClientMixin<GoodsReceiptCard> {
  final _ReceiptDraft _draft = _ReceiptDraft();

  // The draft has to outlive the list scrolling this card away behind the
  // sheet and the keyboard.
  @override
  bool get wantKeepAlive => true;

  /// The server takes a receipt while the work is open or marked complete,
  /// and a first one on a job confirmed or disputed without any (it refuses
  /// a dispute opened before the work began). Not while a top-up is
  /// waiting on the customer or paid; a declined or expired one has filed
  /// the prepaid amount as the receipt, which may still be corrected.
  bool _canFile(ItemFloat goods) {
    if (goods.isReleased) return false;
    final topUp = goods.topUp?.status;
    if (topUp == FloatTopUpStatus.requested ||
        topUp == FloatTopUpStatus.approved ||
        topUp == FloatTopUpStatus.paid) {
      return false;
    }
    return switch (widget.status) {
      JobStatus.inProgress || JobStatus.completedByProvider => true,
      JobStatus.confirmed || JobStatus.disputed => !goods.receiptFiled,
      _ => false,
    };
  }

  Future<void> _openSheet(ItemFloat goods) async {
    // True when the filing asked the customer for a top-up.
    final toppedUp = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _GoodsReceiptSheet(
        float: goods.float,
        handedOver: widget.handedOver,
        allowTopUp: goods.topUp == null,
        topUpMaxBps:
            ref.read(bootstrapProvider).value?.floatTopUpMaxBps ?? 10000,
        initialPhoto: _draft.photo,
        keptPath: _draft.photo == null ? goods.receiptPath : null,
        submit: _draft.submitter(
          jobId: widget.jobId,
          float: goods.float,
          floats: ref.read(itemFloatRepositoryProvider),
          uploads: ref.read(mediaUploadRepositoryProvider),
          l10n: AppLocalizations.of(context),
        ),
      ),
    );
    if (toppedUp == null || !mounted) return;
    widget.onFiled?.call();
    final l10n = AppLocalizations.of(context);
    showSToast(
      context,
      toppedUp ? l10n.goodsTopUpRequestedToast : l10n.goodsReceiptFiledToast,
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final goods = ref.watch(itemFloatProvider(widget.jobId)).value;
    if (goods == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final topUp = goods.topUp;
    final spent = goods.spent;
    final reimbursed = goods.reimbursed;
    final receiptPath = goods.receiptPath;
    final note = theme.textTheme.bodySmall;
    final handedOver = widget.handedOver;

    return Card(
      key: const Key('goods-receipt-card'),
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(l10n.goodsTitle, style: theme.textTheme.titleSmall),
            const SizedBox(height: SSpacing.xs),
            GoodsRow(
              label: l10n.detailItemFloatLabel,
              value: goods.float.format(locale: locale),
            ),
            if (spent != null)
              GoodsRow(
                label: l10n.goodsSpentLabel,
                value: spent.format(locale: locale),
              ),
            if (receiptPath != null) ...<Widget>[
              const SizedBox(height: SSpacing.xs),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: GoodsReceiptPhoto(path: receiptPath),
              ),
            ],
            const SizedBox(height: SSpacing.sm),
            if (!goods.receiptFiled && topUp == null)
              Text(switch (widget.status) {
                JobStatus.confirmed when handedOver =>
                  l10n.goodsWorkerIntroConfirmed,
                JobStatus.confirmed => l10n.goodsProviderIntroConfirmed,
                _ when handedOver => l10n.goodsWorkerIntro,
                _ => l10n.goodsProviderIntro,
              }, style: note),
            if (widget.highlight && !goods.receiptFiled && topUp == null)
              Padding(
                padding: const EdgeInsets.only(top: SSpacing.xs),
                child: Text(
                  l10n.goodsReceiptRequiredNote,
                  style: note?.copyWith(color: theme.colorScheme.error),
                ),
              ),
            if (topUp != null) ...<Widget>[
              ..._topUpLines(l10n, theme, goods, topUp, locale),
              const SizedBox(height: SSpacing.xs),
            ],
            if (goods.isReleased && reimbursed != null)
              Text(
                handedOver
                    ? l10n.goodsWorkerReleased(
                        reimbursed.format(locale: locale),
                      )
                    : l10n.goodsReleasedProvider(
                        reimbursed.format(locale: locale),
                      ),
                style: note,
              )
            else if (goods.awaitingApproval) ...<Widget>[
              Text(
                handedOver
                    ? l10n.goodsWorkerAwaitingApproval
                    : l10n.goodsAwaitingCustomerApproval,
                style: note,
              ),
              const SizedBox(height: SSpacing.xs),
              Text(goodsAutoApproveNote(context, ref, goods), style: note),
            ],
            if (_canFile(goods)) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              SButton(
                key: const Key('goods-file-receipt'),
                label: goods.receiptFiled
                    ? l10n.goodsChangeReceipt
                    : l10n.goodsAddReceipt,
                variant: goods.receiptFiled
                    ? SButtonVariant.secondary
                    : SButtonVariant.primary,
                icon: Icons.receipt_long_outlined,
                onPressed: () => _openSheet(goods),
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _topUpLines(
    AppLocalizations l10n,
    ThemeData theme,
    ItemFloat goods,
    FloatTopUp topUp,
    String locale,
  ) {
    final note = theme.textTheme.bodySmall;
    final amount = topUp.amount.format(locale: locale);
    final float = goods.float.format(locale: locale);
    final outcome = goodsTopUpOutcome(l10n, topUp);
    // After the work, when a dispute can do something with the difference.
    final canDispute =
        topUp.endedUnpaid &&
        (widget.status == JobStatus.completedByProvider ||
            widget.status == JobStatus.confirmed);
    return <Widget>[
      if (topUp.status == FloatTopUpStatus.requested)
        Text(
          l10n.goodsTopUpRequestedProvider(
            amount,
            localDateTime(context, topUp.respondBy),
          ),
          style: note,
        ),
      if (topUp.status == FloatTopUpStatus.approved)
        Text(l10n.goodsTopUpApprovedProvider, style: note),
      if (outcome != null) Text(outcome, style: note),
      if (topUp.endedUnpaid) ...<Widget>[
        const SizedBox(height: SSpacing.xs),
        Text(
          widget.handedOver
              ? l10n.goodsWorkerTopUpUnpaid(float, amount)
              : l10n.goodsTopUpUnpaidProvider(float, amount),
          style: note,
        ),
      ],
      if (canDispute) ...<Widget>[
        const SizedBox(height: SSpacing.sm),
        SButton(
          label: l10n.disputeOpenCta,
          variant: SButtonVariant.secondary,
          icon: Icons.gavel_outlined,
          onPressed: () => showOpenDisputeSheet(context, widget.jobId),
        ),
      ],
    ];
  }
}

/// What the provider has put together so far, kept between attempts: the
/// photo and where it was uploaded, so a retry never stores it twice, and
/// the key for this filing. The same amount and photo are the same filing
/// and replay; anything else is a new one with a new key (the server's
/// replay check covers the amount).
class _ReceiptDraft {
  CapturedMedia? photo;
  String? photoPath;
  ({int spent, String? path, bool topUp, String key})? _attempt;

  /// Files on the sheet's behalf with what the page held when it opened, so
  /// nothing depends on the card still being on screen. Answers null when it
  /// was filed, otherwise the message to show.
  _Submit submitter({
    required String jobId,
    required Money float,
    required ItemFloatRepository floats,
    required MediaUploadRepository uploads,
    required AppLocalizations l10n,
  }) => (Money spent, CapturedMedia? newPhoto, String? keptPath) async {
    try {
      // Bucket `receipts`, folder `<jobId>/`: the path both RPCs validate.
      var path = keptPath;
      if (newPhoto != null) {
        if (!identical(newPhoto, photo) || photoPath == null) {
          photo = newPhoto;
          photoPath = null;
          photoPath = await uploads.upload(
            bucket: UploadBucket.receipts,
            requestId: jobId,
            bytes: newPhoto.bytes,
            contentType: newPhoto.contentType,
          );
        }
        path = photoPath;
      }
      // Nothing bought needs no receipt; anything bought does.
      if (path == null && spent.minorUnits > 0) return l10n.goodsPhotoRequired;
      final topUp = spent > float;
      var attempt = _attempt;
      if (attempt == null ||
          attempt.spent != spent.minorUnits ||
          attempt.path != path ||
          attempt.topUp != topUp) {
        attempt = (
          spent: spent.minorUnits,
          path: path,
          topUp: topUp,
          key: newIdempotencyKey(),
        );
        _attempt = attempt;
      }
      if (topUp) {
        await floats.requestTopUp(
          jobId: jobId,
          spent: spent,
          receiptPath: path!,
          idempotencyKey: attempt.key,
        );
      } else {
        await floats.submitReceipt(
          jobId: jobId,
          spent: spent,
          receiptPath: path,
          idempotencyKey: attempt.key,
        );
      }
      _attempt = null;
      photo = null;
      photoPath = null;
      return null;
    } on Object catch (error) {
      return localizedError(l10n, error);
    }
  };
}

typedef _Submit = Future<String?> Function(
  Money spent,
  CapturedMedia? newPhoto,
  String? keptPath,
);

/// What the goods cost and the receipt for it. Above the float, the same
/// form asks the customer for a top-up instead, once per job.
class _GoodsReceiptSheet extends StatefulWidget {
  const _GoodsReceiptSheet({
    required this.float,
    required this.handedOver,
    required this.allowTopUp,
    required this.topUpMaxBps,
    required this.submit,
    this.initialPhoto,
    this.keptPath,
  });

  final Money float;
  final bool handedOver;
  final bool allowTopUp;

  /// `request_float_top_up` refuses more than this share of the float above
  /// it; said before the photo is uploaded rather than after.
  final int topUpMaxBps;

  final _Submit submit;
  final CapturedMedia? initialPhoto;

  /// The receipt already filed, kept unless a new photo replaces it.
  final String? keptPath;

  @override
  State<_GoodsReceiptSheet> createState() => _GoodsReceiptSheetState();
}

class _GoodsReceiptSheetState extends State<_GoodsReceiptSheet> {
  int? _spentMinor;
  CapturedMedia? _photo;
  Uint8List? _photoBytes;
  String? _keptPath;
  bool _busy = false;
  String? _amountError;
  String? _photoError;
  String? _error;

  @override
  void initState() {
    super.initState();
    _setPhoto(widget.initialPhoto);
    _keptPath = widget.keptPath;
  }

  // Decoded once: a new list on every rebuild would decode the picture again
  // on every keystroke.
  void _setPhoto(CapturedMedia? media) {
    _photo = media;
    final bytes = media?.bytes;
    _photoBytes = bytes == null
        ? null
        : bytes is Uint8List
        ? bytes
        : Uint8List.fromList(bytes);
  }

  Money? get _spent {
    final minor = _spentMinor;
    return minor == null ? null : Money(minor, widget.float.currencyCode);
  }

  // The limit as `private.apply_bps` works it out, half to even, so the
  // sheet refuses exactly what the server would.
  bool _tooLarge(Money spent) {
    final product = widget.float.minorUnits * widget.topUpMaxBps;
    final quotient = product ~/ 10000;
    final remainder = product - quotient * 10000;
    final max = remainder > 5000 || (remainder == 5000 && quotient.isOdd)
        ? quotient + 1
        : quotient;
    return spent.minorUnits - widget.float.minorUnits > max;
  }

  bool _blocked(Money spent) =>
      spent > widget.float && (!widget.allowTopUp || _tooLarge(spent));

  Future<void> _pickPhoto() async {
    final media = await captureImage(context);
    if (media == null || !mounted) return;
    setState(() {
      _setPhoto(media);
      _keptPath = null;
      _photoError = null;
    });
  }

  Future<void> _confirm() async {
    final l10n = AppLocalizations.of(context);
    final spent = _spent;
    if (spent == null) {
      setState(() => _amountError = l10n.goodsAmountRequired);
      return;
    }
    if (_blocked(spent)) return;
    final photo = _photo;
    // The server takes no receipt without its photo, unless nothing was
    // bought.
    if (photo == null && _keptPath == null && spent.minorUnits > 0) {
      setState(() => _photoError = l10n.goodsPhotoRequired);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.submit(
      spent,
      photo,
      photo == null ? _keptPath : null,
    );
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop(spent > widget.float);
    } else {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final float = widget.float.format(locale: locale);
    final spent = _spent;
    final over = spent != null && spent > widget.float;
    final blocked = spent != null && _blocked(spent);
    final photo = _photoBytes;
    final keptPath = _keptPath;
    final note = theme.textTheme.bodySmall;
    final error = note?.copyWith(color: theme.colorScheme.error);

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        SSpacing.lg,
        0,
        SSpacing.lg,
        MediaQuery.of(context).viewInsets.bottom + SSpacing.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(l10n.goodsSheetTitle, style: theme.textTheme.titleMedium),
          const SizedBox(height: SSpacing.xs),
          Text(l10n.goodsSheetBody, style: note),
          const SizedBox(height: SSpacing.xs),
          Text(l10n.goodsPrepaid(float), style: theme.textTheme.bodyMedium),
          const SizedBox(height: SSpacing.md),
          SMoneyField(
            key: const Key('goods-spent-field'),
            label: l10n.goodsSpentLabel,
            currencyCode: widget.float.currencyCode,
            errorText: _amountError,
            onChangedMinorUnits: (int? minor) => setState(() {
              _spentMinor = minor;
              _amountError = null;
            }),
          ),
          const SizedBox(height: SSpacing.xs),
          Text(l10n.goodsZeroNoPhoto, style: note),
          if (over) ...<Widget>[
            const SizedBox(height: SSpacing.xs),
            Text(
              !widget.allowTopUp
                  ? l10n.goodsTopUpOnlyOnce(float)
                  : blocked
                  ? l10n.errFloatTopUpTooLarge
                  : widget.handedOver
                  ? l10n.goodsWorkerOverFloatNote(float)
                  : l10n.goodsOverFloatNote(float),
              style: blocked ? error : note,
            ),
          ],
          const SizedBox(height: SSpacing.md),
          Text(l10n.goodsReceiptPhoto, style: theme.textTheme.labelLarge),
          const SizedBox(height: SSpacing.xs),
          if (photo != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: ClipRRect(
                borderRadius: SRadius.borderSm,
                child: Image.memory(
                  photo,
                  key: const Key('goods-photo-preview'),
                  width: 96,
                  height: 96,
                  cacheWidth: (96 * MediaQuery.devicePixelRatioOf(context))
                      .round(),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox.square(
                    dimension: 96,
                    child: Icon(Icons.receipt_long_outlined),
                  ),
                ),
              ),
            )
          else if (keptPath != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: GoodsReceiptPhoto(path: keptPath),
            ),
          const SizedBox(height: SSpacing.xs),
          SButton(
            key: const Key('goods-add-photo'),
            label: photo != null || keptPath != null
                ? l10n.goodsRetakePhoto
                : l10n.goodsAddPhoto,
            variant: SButtonVariant.secondary,
            icon: Icons.photo_camera_outlined,
            onPressed: _busy ? null : _pickPhoto,
          ),
          if (_photoError != null)
            Padding(
              padding: const EdgeInsets.only(top: SSpacing.xs),
              child: Text(_photoError!, style: error),
            ),
          const SizedBox(height: SSpacing.lg),
          SInlineError(message: _error),
          SButton(
            key: const Key('goods-submit'),
            label: over ? l10n.goodsSubmitTopUp : l10n.goodsSubmitReceipt,
            loading: _busy,
            onPressed: _busy || blocked ? null : _confirm,
          ),
        ],
      ),
    );
  }
}
