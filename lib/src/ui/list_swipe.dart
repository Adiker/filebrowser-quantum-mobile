import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../appearance.dart';
import '../data/preferences_store.dart';

/// Leave the system back zones out of the gesture arena entirely.
class _RowDrag extends HorizontalDragGestureRecognizer {
  late double left;
  late double right;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event.position.dx > left &&
      event.position.dx < right &&
      super.isPointerAllowed(event);
}

class ListSwipe extends StatefulWidget {
  const ListSwipe({
    super.key,
    required this.child,
    required this.onDetails,
    required this.onActions,
  });

  final Widget child;
  final VoidCallback onDetails;
  final VoidCallback onActions;

  @override
  State<ListSwipe> createState() => _ListSwipeState();
}

class _ListSwipeState extends State<ListSwipe> {
  late Offset _start;
  Offset _distance = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final appearance = context.watch<AppearanceController?>();
    final prefs = context.read<PreferencesStore>();
    SwipeAction choice(bool right) =>
        appearance?.swipe(right: right) ?? prefs.swipe(right: right);
    if (choice(true) == SwipeAction.off && choice(false) == SwipeAction.off) {
      return widget.child;
    }
    final edges = MediaQuery.systemGestureInsetsOf(context);
    final width = MediaQuery.sizeOf(context).width;
    return RawGestureDetector(
      excludeFromSemantics: true, // The row menu exposes both actions.
      gestures: {
        _RowDrag: GestureRecognizerFactoryWithHandlers<_RowDrag>(
          _RowDrag.new,
          (drag) => drag
            ..left = math.max(24.0, edges.left)
            ..right = width - math.max(24.0, edges.right)
            ..dragStartBehavior = DragStartBehavior.down
            ..onStart = (event) {
              _start = event.globalPosition;
              _distance = Offset.zero;
            }
            ..onUpdate = (event) {
              _distance = event.globalPosition - _start;
            }
            ..onEnd = (_) {
              final dx = _distance.dx;
              if (dx.abs() < 72 || dx.abs() < _distance.dy.abs() * 2) return;
              switch (choice(dx > 0)) {
                case SwipeAction.details:
                  widget.onDetails();
                case SwipeAction.actions:
                  widget.onActions();
                case SwipeAction.off:
                  break;
              }
            },
        ),
      },
      child: widget.child,
    );
  }
}
