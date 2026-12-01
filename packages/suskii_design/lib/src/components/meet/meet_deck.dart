import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../../tokens/meet_colors.dart';
import '../../tokens/motion.dart';
import 'meet_card.dart';

/// Which way a card left the deck.
enum SDeckSwipe { like, pass, superInterest }

/// Drives an [SCardDeck] from buttons (the action rail): the same
/// animation and the same callback as a swipe.
class SCardDeckController extends ChangeNotifier {
  SDeckSwipe? _pending;

  /// The swipe the deck should play next; read once by the deck.
  SDeckSwipe? takePending() {
    final p = _pending;
    _pending = null;
    return p;
  }

  void like() => _request(SDeckSwipe.like);
  void pass() => _request(SDeckSwipe.pass);
  void superInterest() => _request(SDeckSwipe.superInterest);

  void _request(SDeckSwipe swipe) {
    _pending = swipe;
    notifyListeners();
  }
}

/// A stack of up to three cards (design §6.4). Drag right to like, left to
/// pass, up for super interest: the card rotates up to 12 degrees, a LIKE or
/// PASS stamp fades in past a quarter of the width, and a release past 35% of
/// the width (or a fling over 800 px/s) commits. Reduced motion drops the
/// rotation and the fly-out. The top card carries "Like" and "Pass"
/// semantics actions, so screen readers and anyone who cannot swipe can act;
/// the [controller] lets buttons do the same.
class SCardDeck<T extends Object> extends StatefulWidget {
  const SCardDeck({
    super.key,
    required this.items,
    required this.keyOf,
    required this.cardBuilder,
    required this.onSwipe,
    required this.likeLabel,
    required this.passLabel,
    this.superInterestLabel,
    this.controller,
  });

  final List<T> items;
  final String Function(T item) keyOf;
  final Widget Function(BuildContext context, T item) cardBuilder;

  /// Called once per card as it leaves. The caller removes it from [items].
  final void Function(T item, SDeckSwipe swipe) onSwipe;
  final String likeLabel;
  final String passLabel;

  /// Null disables the up-swipe and the semantics action.
  final String? superInterestLabel;
  final SCardDeckController? controller;

  @override
  State<SCardDeck<T>> createState() => _SCardDeckState<T>();
}

class _SCardDeckState<T extends Object> extends State<SCardDeck<T>>
    with SingleTickerProviderStateMixin {
  Offset _drag = Offset.zero;
  late final AnimationController _fly = AnimationController(vsync: this)
    ..addListener(() => setState(() {}));
  Offset _flyFrom = Offset.zero;
  Offset _flyTo = Offset.zero;
  bool _thresholdBuzzed = false;
  bool _busy = false;

  /// A Like/Pass asked for (by a semantics action) while a card was still
  /// flying; played once the deck has moved on. Button requests wait in the
  /// controller instead.
  SDeckSwipe? _queued;

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_onController);
  }

  @override
  void didUpdateWidget(SCardDeck<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_onController);
      widget.controller?.addListener(_onController);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onController);
    _fly.dispose();
    super.dispose();
  }

  void _onController() {
    // Leave the request in the controller while a card is flying: taking it
    // now would drop it, and a tapped button would look dead.
    if (_busy) return;
    final swipe = widget.controller?.takePending();
    if (swipe != null) unawaited(_commit(swipe, MediaQuery.sizeOf(context)));
  }

  void _request(SDeckSwipe swipe, Size size) {
    if (_busy) {
      _queued = swipe;
      return;
    }
    unawaited(_commit(swipe, size));
  }

  /// After a card has left and the caller has rebuilt without it, plays what
  /// arrived meanwhile.
  void _replayAfterFrame() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || _busy) return;
        final next = _queued ?? widget.controller?.takePending();
        _queued = null;
        if (next != null) unawaited(_commit(next, MediaQuery.sizeOf(context)));
      })
      ..ensureVisualUpdate();
  }

  Offset get _offset => _fly.isAnimating || _fly.value > 0
      ? Offset.lerp(_flyFrom, _flyTo, Curves.easeIn.transform(_fly.value))!
      : _drag;

  Future<void> _commit(SDeckSwipe swipe, Size size) async {
    if (_busy) return;
    if (widget.items.isEmpty) {
      _queued = null;
      widget.controller?.takePending();
      return;
    }
    _busy = true;
    final item = widget.items.first;
    unawaited(HapticFeedback.mediumImpact());
    final duration = SMotion.of(context, SMotion.normal);
    _flyFrom = _drag;
    _flyTo = switch (swipe) {
      SDeckSwipe.like => Offset(size.width * 1.4, _drag.dy),
      SDeckSwipe.pass => Offset(-size.width * 1.4, _drag.dy),
      SDeckSwipe.superInterest => Offset(_drag.dx, -size.height * 1.2),
    };
    if (duration > Duration.zero) {
      _fly.duration = duration;
      await _fly.forward(from: 0);
    }
    if (!mounted) return;
    setState(() {
      _drag = Offset.zero;
      _fly.value = 0;
      _thresholdBuzzed = false;
      _busy = false;
    });
    widget.onSwipe(item, swipe);
    _replayAfterFrame();
  }

  void _onPanUpdate(DragUpdateDetails d, Size size) {
    if (_busy) return;
    setState(() => _drag += d.delta);
    final past = _drag.dx.abs() > size.width * 0.25;
    if (past && !_thresholdBuzzed) {
      _thresholdBuzzed = true;
      unawaited(HapticFeedback.selectionClick());
    } else if (!past) {
      _thresholdBuzzed = false;
    }
  }

  void _onPanEnd(DragEndDetails d, Size size) {
    if (_busy) return;
    final v = d.velocity.pixelsPerSecond;
    if (widget.superInterestLabel != null &&
        (_drag.dy < -size.height * 0.35 || v.dy < -800) &&
        _drag.dy.abs() > _drag.dx.abs()) {
      unawaited(_commit(SDeckSwipe.superInterest, size));
    } else if (_drag.dx > size.width * 0.35 || v.dx > 800) {
      unawaited(_commit(SDeckSwipe.like, size));
    } else if (_drag.dx < -size.width * 0.35 || v.dx < -800) {
      unawaited(_commit(SDeckSwipe.pass, size));
    } else {
      setState(() => _drag = Offset.zero);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      final m = context.meetColors;
      final reduce = SMotion.of(context, SMotion.fast) == Duration.zero;
      final visible = widget.items.take(3).toList();
      final offset = _offset;
      final progress = (offset.dx / (size.width * 0.25)).clamp(-1.0, 1.0);
      final children = <Widget>[];
      for (var i = visible.length - 1; i >= 0; i--) {
        final item = visible[i];
        final card = KeyedSubtree(
          key: ValueKey<String>('meet.deck.${widget.keyOf(item)}'),
          child: widget.cardBuilder(context, item),
        );
        if (i > 0) {
          children.add(
            Positioned.fill(
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: Transform.scale(
                    scale: 1 - 0.04 * i,
                    alignment: Alignment.bottomCenter,
                    child: Opacity(opacity: i == 1 ? 0.6 : 0.3, child: card),
                  ),
                ),
              ),
            ),
          );
          continue;
        }
        final angle = reduce
            ? 0.0
            : (offset.dx / size.width) * (12 * math.pi / 180);
        children.add(
          Positioned.fill(
            child: Semantics(
              container: true,
              customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
                CustomSemanticsAction(label: widget.likeLabel): () =>
                    _request(SDeckSwipe.like, size),
                CustomSemanticsAction(label: widget.passLabel): () =>
                    _request(SDeckSwipe.pass, size),
                if (widget.superInterestLabel != null)
                  CustomSemanticsAction(
                    label: widget.superInterestLabel!,
                  ): () =>
                      _request(SDeckSwipe.superInterest, size),
              },
              child: GestureDetector(
                onPanUpdate: (d) => _onPanUpdate(d, size),
                onPanEnd: (d) => _onPanEnd(d, size),
                child: Transform.translate(
                  offset: offset,
                  child: Transform.rotate(
                    angle: angle,
                    alignment: const Alignment(0, 1.6),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        card,
                        if (progress > 0)
                          _Stamp(
                            label: widget.likeLabel,
                            color: m.likeStamp,
                            opacity: progress,
                            left: true,
                          ),
                        if (progress < 0)
                          _Stamp(
                            label: widget.passLabel,
                            color: m.passStamp,
                            opacity: -progress,
                            left: false,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
      return Stack(children: children);
    },
  );
}

class _Stamp extends StatelessWidget {
  const _Stamp({
    required this.label,
    required this.color,
    required this.opacity,
    required this.left,
  });

  final String label;
  final Color color;
  final double opacity;
  final bool left;

  @override
  Widget build(BuildContext context) => Positioned(
    top: 120,
    left: left ? 26 : null,
    right: left ? null : 26,
    child: IgnorePointer(
      child: ExcludeSemantics(
        child: Opacity(
          opacity: opacity,
          child: Transform.rotate(
            angle: (left ? -16 : 16) * math.pi / 180,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              decoration: BoxDecoration(
                border: Border.all(color: color, width: 4),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                label.toUpperCase(),
                style: meetDisplayStyle(34, color),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
