// How tall a floating piece of a thread's chat is, for the turns that run
// under it: the foot (pill, permission, box) and the notices under the
// header. The turns keep that much room at their end so the last one is
// never hidden.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Tells [onHeight] the height of its child after each layout where it
/// changed (after the frame: the turns are laid out before it).
class WorkMeasured extends SingleChildRenderObjectWidget {
  const WorkMeasured({required this.onHeight, super.child, super.key});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasured(onHeight);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderMeasured).onHeight = onHeight;
}

class _RenderMeasured extends RenderProxyBox {
  _RenderMeasured(this.onHeight);

  ValueChanged<double> onHeight;
  double? _told;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _told) return;
    _told = height;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached) onHeight(height);
    });
  }
}
