// The one pill above the input: T3's capsule (v34,
// floating-working-control.tsx:270-276, 348), 32 dp tall, round, never
// wider than what it says, drawn 3 dp above the input inside a 48 dp
// target, with the way to the end 16 dp beside it.
//
//   👥 2/11              the active agents of all of them
//
// Nothing when no agent is active: no «Guardar» here (owner, 30 nov:
// Hermes' agent decides and saves; the thread's «Cambios» keep theirs).
//
// A tap on the chip opens «Agentes» in its place (work_agents_sheet.dart):
// it grows from the chip up to the input's width and folds back into it.
// The same pill sits in a profile's chat (WorkChatBand), in a thread and in
// an agent's chat (WorkScreen, WorkAgentScreen); where something waits for
// the owner (a permission) that pill takes its place instead.
library;

import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart' show HermesScrim;
import '../../../design/tokens.dart' show HermesChrome, HermesSpace;
import '../../../models/connection.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/work_band_tokens.dart';
import '../../../widgets/pill_morph.dart' show PillMorphSurface;
import '../../../widgets/chat/console_capsule.dart'
    show ConsoleCapsule, ConsoleCapsuleArrow;
import '../../../widgets/chat/console_composer.dart'
    show kConsoleComposerSideInset, kConsoleComposerSurfaceInset;
import '../../console_agents_hub.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_agent_rows.dart';
import 'work_agents_sheet.dart';
import 'work_texts.dart';
import '../../../widgets/chat/chat_live_work.dart';
import 'work_thread_controller.dart';

/// Around the pill: the input's own inset while it is not focused (the
/// narrowest it gets), so the pill and what opens from it are never wider
/// than the input.
const EdgeInsets workPillMargin = EdgeInsets.symmetric(
  horizontal: kConsoleComposerSideInset + kConsoleComposerSurfaceInset,
);

/// The pill's numbers: [workAgentCount], the same as «Agentes».
typedef WorkPillState = WorkAgentCount;

/// What the pill says for [works]: how many of their team's agents are
/// active (at work, or waiting for something: a permission, an answer),
/// how many there are and how many work now; their helpers add nothing.
/// [controllers], by thread, add what their streams said (as «Agentes»).
WorkPillState workPillState(
  WorkFeed feed,
  Iterable<Work> works, {
  required WorkTexts t,
  Map<String, WorkThreadController> controllers = const {},
  Set<String> hidden = const {},
}) {
  final entries = [
    for (final work in works)
      if (work.state != WorkState.proposed)
        ...workAgentEntries(
          work,
          t: t,
          nameOf: feed.agentLabel,
          markOf: (a) => feed.agentOf(a)?.mark ?? '',
          needs: feed.needs.needs,
          controller: controllers[work.id],
        ),
  ];
  return workAgentCount(entries, hidden: hidden);
}

/// The pill above the input (see the library comment). Nothing when no
/// agent is active.
class WorkPill extends StatefulWidget {
  const WorkPill({
    required this.connection,
    required this.feed,
    required this.workIds,
    this.hub,
    this.live,
    this.controllers = const {},
    this.reading = false,
    super.key,
  });

  final SavedConnection connection;
  final WorkFeed feed;
  final List<String> workIds;
  final ConsoleAgentsHub? hub;

  /// The thread is reopened from the history to be read: the sheet and
  /// the agents entered from it write nothing.
  final bool reading;

  /// Controllers the screen already holds, by thread: «Agentes» uses them
  /// instead of opening the same sessions again.
  final Map<String, WorkThreadController> controllers;

  /// The chat's own live work (Hermes' subagents and background processes):
  /// counted in the same chip and shown in its sheet. No second pill.
  final ChatLiveWork? live;

  @override
  State<WorkPill> createState() => _WorkPillState();
}

class _WorkPillState extends State<WorkPill> {
  /// The drawn chip: «Agentes» grows from it.
  final GlobalKey _face = GlobalKey(debugLabel: 'work-pill-face');

  /// The pill's whole row, as wide as the input: «Agentes» never wider.
  final GlobalKey _bounds = GlobalKey(debugLabel: 'work-pill-bounds');
  bool _open = false;

  @override
  void initState() {
    super.initState();
    widget.live?.attachOpener(_show);
    unawaited(WorkAgentsHidden.load(widget.connection.id));
  }

  @override
  void didUpdateWidget(WorkPill old) {
    super.didUpdateWidget(old);
    if (old.live != widget.live) {
      old.live?.detachOpener(_show);
      widget.live?.attachOpener(_show);
    }
  }

  @override
  void dispose() {
    widget.live?.detachOpener(_show);
    super.dispose();
  }

  /// The header pill or the menu open the chat's work: with threads, this
  /// sheet (the chat's part included); without, the chat's own sheet.
  void _show() => unawaited(_openAgents());

  Future<void> _openAgents() async {
    if (_open) return;
    // Nothing of the threads to show: the chat's own sheet, whole.
    final threads = [for (final id in widget.workIds) ?widget.feed.work(id)];
    if (threads.every((w) => w.state == WorkState.proposed) &&
        (widget.live?.openOwn() ?? false)) {
      return;
    }
    setState(() => _open = true);
    try {
      await showWorkAgentsSheet(
        context,
        connection: widget.connection,
        workIds: widget.workIds,
        hub: widget.hub,
        anchorKey: _face,
        boundsKey: _bounds,
        controllers: widget.controllers,
        reading: widget.reading,
        extra: widget.live?.section,
        liveWork: widget.live,
      );
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.feed,
      for (final c in widget.controllers.values) c.live,
      ?widget.live,
      WorkAgentsHidden.changes,
    ]),
    builder: (context, _) {
      final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      final threads = workPillState(
        widget.feed,
        [for (final id in widget.workIds) ?widget.feed.work(id)],
        t: WorkTexts.of(context),
        controllers: widget.controllers,
        hidden: WorkAgentsHidden.of(widget.connection.id),
      );
      // The chat's own work draws its own chip (and this band none) when
      // it shows: here, the threads alone.
      final state = threads;
      final Widget face;
      // With only ended threads it stays, to reopen them (v30).
      if (state.active > 0 || state.ended > 0) {
        face = _agents(context, state);
      } else {
        face = const SizedBox.shrink(key: ValueKey('work-pill-none'));
      }
      final morph = still ? Duration.zero : HermesWorkBand.pillMorph;
      return SizedBox(
        key: _bounds,
        width: double.infinity,
        child: AnimatedSize(
          duration: morph,
          curve: Curves.easeOutCubic,
          alignment: Alignment.bottomCenter,
          child: AnimatedSwitcher(
            duration: morph,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.bottomCenter,
              children: [...previous, ?current],
            ),
            child: face,
          ),
        ),
      );
    },
  );

  /// ● 👥 2/11: tap = «Agentes».
  Widget _agents(BuildContext context, WorkPillState state) => workPillChip(
    context,
    active: state.active,
    total: state.total,
    ended: state.ended,
    working: state.working > 0,
    faceKey: _face,
    onTap: _open ? null : () => unawaited(_openAgents()),
  );
}

/// The one chip (👥 n/m), for the threads' pill and the chat's own.
Widget workPillChip(
  BuildContext context, {
  required int active,
  required int total,
  required bool working,
  int ended = 0,
  required GlobalKey faceKey,
  required VoidCallback? onTap,
  String label = '',
}) {
  final s = Strings.of(context);
  final colors = Theme.of(context).hermes;
  // Nothing active: what ended, to reopen it.
  final onlyEnded = active == 0 && ended > 0;
  final text = onlyEnded ? s.hilPilEnded(ended) : '$active/$total';
  // T3's capsule (v34, floating-working-control.tsx:270-276, 348): 32 dp,
  // round, 👥 13 dp and the count in 12/500; no dot. The way to the end
  // rides 16 dp beside it (:336-362).
  final chip = Semantics(
    button: true,
    // The count, then what the work says (tasks, a failure, what runs).
    label: [
      if (onlyEnded) text else s.hilPilActive(active, total),
      if (label.isNotEmpty) label,
    ].join('. '),
    excludeSemantics: true,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: const ValueKey('work-agents-pill'),
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: WorkPillSlot(
          height: ConsoleCapsule.height,
          child: KeyedSubtree(
            key: const ValueKey('work-agents-pill-face'),
            child: Container(
              key: faceKey,
              height: ConsoleCapsule.height,
              padding: const EdgeInsets.symmetric(
                horizontal: ConsoleCapsule.segmentPadding,
              ),
              decoration: ConsoleCapsule.decoration(context),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    HIcons.group_outlined,
                    size: ConsoleCapsule.icon,
                    color: colors.textSecondary,
                  ),
                  const SizedBox(width: ConsoleCapsule.agentsGap),
                  Text(
                    text,
                    maxLines: 1,
                    style: ConsoleCapsule.text(colors.textPrimary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return Center(
    key: const ValueKey('work-pill-agents'),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Flexible(child: chip),
        // Its circle on the capsule's line, [HermesWorkBand.pillGap] up:
        // the arrow's 48 dp target reaches past the 32 dp circle.
        Transform.translate(
          offset: const Offset(
            0,
            (ConsoleCapsule.tap - ConsoleCapsule.height) / 2 -
                HermesWorkBand.pillGap,
          ),
          child: const ConsoleCapsuleArrow(),
        ),
      ],
    ),
  );
}

/// A 48 dp target whose [child] is drawn [height] tall with its bottom
/// [HermesWorkBand.pillGap] above the target's: the target grows upwards,
/// never over the input below.
class WorkPillSlot extends StatelessWidget {
  const WorkPillSlot({
    required this.child,
    this.height = HermesWorkBand.pillHeight,
    this.drawn,
    super.key,
  });

  final Widget child;

  /// The pill's drawn height.
  final double height;

  /// The child's own height when it is not the pill's (a round button
  /// centred on it).
  final double? drawn;

  @override
  Widget build(BuildContext context) {
    final own = drawn ?? height;
    // The pill's centre, from the target's top.
    const tap = HermesSpace.tap;
    final centre = tap - HermesWorkBand.pillGap - height / 2;
    final top = centre - own / 2;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: tap),
      child: SizedBox(
        height: tap,
        child: Padding(
          padding: EdgeInsets.only(top: top, bottom: tap - top - own),
          child: Center(widthFactor: 1, child: child),
        ),
      ),
    );
  }
}

/// The pill's state dot; it beats while [beating], never with reduced
/// motion.
class WorkPillDot extends StatefulWidget {
  const WorkPillDot({required this.color, this.beating = false, super.key});

  final Color color;
  final bool beating;

  @override
  State<WorkPillDot> createState() => _WorkPillDotState();
}

class _WorkPillDotState extends State<WorkPillDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _beat = AnimationController(
    vsync: this,
    duration: HermesWorkBand.pillBeat,
  );

  void _sync() {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (widget.beating && !still) {
      if (!_beat.isAnimating) unawaited(_beat.repeat(reverse: true));
    } else {
      _beat
        ..stop()
        ..value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(WorkPillDot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _beat,
    builder: (context, child) => Opacity(
      key: const ValueKey('work-pill-dot'),
      opacity: lerpDouble(1, HermesWorkBand.pillBeatLow, _beat.value)!,
      child: child,
    ),
    child: Container(
      width: HermesWorkBand.pillDot,
      height: HermesWorkBand.pillDot,
      decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
    ),
  );
}

/// Opens [child] in a pill's place: it grows from the pill at [anchorKey]
/// up to the width of [boundsKey] (the input's), with its bottom where the
/// pill's was, and folds back into it. A tap outside it closes it. Without
/// an anchor it hangs above the bottom centre.
Future<T?> showWorkPillSheet<T>(
  BuildContext context, {
  required Widget child,
  GlobalKey? anchorKey,
  GlobalKey? boundsKey,
  Key? sheetKey,
  bool framed = true,
}) {
  Rect? rectOf(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
  }

  final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  return Navigator.of(context).push<T>(
    _PillSheetRoute<T>(
      anchor: rectOf(anchorKey),
      bounds: rectOf(boundsKey),
      reduceMotion: reduceMotion,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      sheetKey: sheetKey,
      framed: framed,
      sheet: child,
    ),
  );
}

class _PillSheetRoute<T> extends PopupRoute<T> {
  _PillSheetRoute({
    required this.anchor,
    required this.bounds,
    required this.reduceMotion,
    required this.barrierLabel,
    required this.sheetKey,
    required this.framed,
    required this.sheet,
  });

  final Rect? anchor;
  final Rect? bounds;
  final bool reduceMotion;
  final Key? sheetKey;
  final bool framed;
  final Widget sheet;

  @override
  final String barrierLabel;

  @override
  bool get barrierDismissible => true;

  @override
  Color get barrierColor => HermesScrim.sheet.color;

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : HermesWorkBand.sheetIn;

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : HermesWorkBand.sheetOut;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => _PillSheetFrame(
    anchor: anchor,
    bounds: bounds,
    animation: animation,
    reduceMotion: reduceMotion,
    sheetKey: sheetKey,
    framed: framed,
    child: sheet,
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

class _PillSheetFrame extends StatelessWidget {
  const _PillSheetFrame({
    required this.anchor,
    required this.bounds,
    required this.animation,
    required this.reduceMotion,
    required this.sheetKey,
    required this.framed,
    required this.child,
  });

  final Rect? anchor;
  final Rect? bounds;
  final Animation<double> animation;
  final bool reduceMotion;
  final Key? sheetKey;
  final bool framed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    const margin = PillMorphSurface.edgeMargin;
    final room = bounds;
    final double width;
    final double left;
    if (room != null && room.width > 0) {
      // As wide as the input, never wider (nor wider than a sheet).
      width = room.width.clamp(0.0, HermesWorkBand.sheetMaxWidth);
      left = room.left + (room.width - width) / 2;
    } else {
      width = (screen.width - 2 * margin).clamp(
        0.0,
        HermesWorkBand.sheetMaxWidth,
      );
      final centre = anchor?.center.dx ?? screen.width / 2;
      left = (centre - width / 2).clamp(
        margin,
        (screen.width - width - margin).clamp(margin, screen.width),
      );
    }
    // Its bottom where the pill's was: it takes the pill's place.
    final edge = anchor?.bottom ?? screen.height - media.padding.bottom - 96;
    final height = edge - media.padding.top - margin;
    final centre = anchor?.center.dx ?? left + width / 2;
    final pivot = Alignment(
      width <= 0 ? 0 : ((centre - left) / width) * 2 - 1,
      1,
    );
    // From the pill's own size: as narrow and as thin, then whole.
    final fromWidth = anchor == null || width <= 0
        ? 0.3
        : (anchor!.width / width).clamp(0.05, 1.0);
    final curve = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final chrome = HermesChrome.of(Theme.of(context).hermes);
    final sheet = framed
        ? Material(
            key: sheetKey,
            color: chrome.opaque,
            surfaceTintColor: Colors.transparent,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(PillMorphSurface.sheetRadius),
              side: BorderSide(color: chrome.line),
            ),
            child: child,
          )
        : Material(
            key: sheetKey,
            type: MaterialType.transparency,
            child: child,
          );
    return Stack(
      children: [
        Positioned(
          left: left,
          width: width,
          bottom: screen.height - edge,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: height < 0 ? 0 : height),
            child: reduceMotion
                ? sheet
                : AnimatedBuilder(
                    animation: curve,
                    child: sheet,
                    builder: (context, child) {
                      final t = curve.value;
                      return Opacity(
                        opacity: t.clamp(0.0, 1.0),
                        child: Transform(
                          alignment: pivot,
                          transform: Matrix4.diagonal3Values(
                            lerpDouble(fromWidth, 1, t)!,
                            lerpDouble(0.06, 1, t)!,
                            1,
                          ),
                          child: child,
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}
