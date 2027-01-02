import 'package:flutter/widgets.dart';

/// A part of a page that can be seen and not changed while [resting]: it takes
/// no touch and no key, and a screen reader passes over it, as over something
/// `inert` on the website. For as long as a tap that sends what is in it is on
/// its way.
class RestWhile extends StatelessWidget {
  const RestWhile({required this.resting, required this.child, super.key});

  final bool resting;
  final Widget child;

  // Always there, so that what is in it keeps its state when it rests.
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    excluding: resting,
    child: ExcludeFocus(
      excluding: resting,
      child: AbsorbPointer(absorbing: resting, child: child),
    ),
  );
}
