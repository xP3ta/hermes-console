import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../design/modal.dart' show showHermesSurface;
import '../theme/app_theme.dart';
import '../theme/hermes_tokens.dart';
import '../theme/motion.dart';
import '../theme/theme_contrast.dart';
import 'chat_status_pill.dart';
import 'island.dart';

/// Severidad de un aviso. El color sale siempre de los tokens del tema
/// (`accent`, `success`, `warning`, `error`), asi funciona en los 26 temas.
enum HermesNoticeKind { info, success, warning, error }

/// Prioridad dentro del carril unico de avisos.
///
/// [high] es para avisos que llegan de otra parte de la app y piden atencion
/// (aprobaciones, respuesta lista en otro chat). Un aviso [normal] (feedback de
/// una accion) puede tomar el carril un momento, pero el [high] vuelve despues.
enum HermesNoticePriority { normal, high }

/// Boton unico de un aviso ("Deshacer", "Ir", "Reintentar").
@immutable
class HermesNoticeAction {
  const HermesNoticeAction({
    required this.label,
    required this.onPressed,
    this.closesNotice = true,
  });

  final String label;
  final VoidCallback onPressed;

  /// Si pulsar la accion tambien retira el aviso (por defecto si). Un aviso
  /// cuyo destino puede fallar al abrirse (cross-chat) lo cierra su propietario.
  final bool closesNotice;
}

/// Duraciones por defecto (mas largas cuando hay que actuar o algo fallo).
/// Un `SnackBar` explicito con `duration` propia la conserva.
abstract final class HermesNoticeDurations {
  /// Confirmaciones ("Copiado", "Guardado"): se leen de un vistazo.
  static const Duration success = Duration(seconds: 3);
  static const Duration info = Duration(seconds: 4);
  static const Duration alert = Duration(seconds: 6);
  static const Duration action = Duration(seconds: 8);

  /// Tiempo minimo de lectura de un aviso cuando otros esperan su turno.
  static const Duration minWhenQueued = Duration(milliseconds: 2500);

  /// Minimum time a notice with an action (Undo...) stays when others are
  /// waiting: long enough to read it and reach the button.
  static const Duration actionMinWhenQueued = Duration(seconds: 6);
}

/// Asa de un aviso ya mostrado: permite retirarlo antes de tiempo.
class HermesNoticeHandle {
  HermesNoticeHandle._(this._slot, this._notice);

  final _NoticeSlot _slot;
  final _Notice _notice;

  /// Retira el aviso (con salida animada). No hace nada si ya se cerro.
  void dismiss() => _slot.close(_notice);

  /// True mientras el aviso esta en pantalla (o aparcado esperando su turno).
  bool get isActive => !_notice.closed;
}

/// API unica de avisos transitorios de la app.
///
/// Sustituye a `ScaffoldMessenger...showSnackBar`. Un carril unico: como
/// mucho un aviso visible, duplicados fusionados (mismo `id`), una cola corta
/// para los avisos distintos (los errores pasan delante de la informacion) y
/// un aviso importante que nunca queda tapado por feedback.
///
/// Donde se pintan: en una pantalla con ISLA (los chats y las salas) el aviso
/// sale en la isla, que crece para decirlo en una linea con como mucho una
/// accion; nada flota sobre el chat ni sobre el compositor. En el resto de
/// pantallas flotan ARRIBA, bajo la fila de la AppBar ([laneTop]), con la
/// misma forma. Se
/// apoyan en el `Overlay` raiz, asi que funcionan en cualquier pantalla y por
/// encima de hojas y dialogos ya abiertos.
///
/// ```dart
/// HermesNotice.show(context, message: s.copied, kind: HermesNoticeKind.success);
/// final notices = HermesNotice.of(context); // capturable antes de un await
/// ```
abstract final class HermesNotice {
  /// Borde superior del carril de avisos, medido desde el final de la barra
  /// de estado: donde acaba la fila de la AppBar ([kToolbarHeight]). La zona
  /// táctil de 48 dp de la píldora empieza ahí, así que nunca tapa ni se traga
  /// el toque de la «×» ni de las acciones de la barra (ronda 150).
  static const double laneTop = kToolbarHeight;

  /// Controlador ligado al `Overlay` raiz de [context]. Se puede capturar antes
  /// de un `await` (igual que `ScaffoldMessenger.of`). Si no hay `Overlay`
  /// (por ejemplo un contexto por encima del Navigator) degrada a un
  /// `SnackBar` del `ScaffoldMessenger` mas cercano.
  static HermesNoticeController of(BuildContext context) =>
      maybeOf(context) ?? const HermesNoticeController._detached();

  /// Como [of], pero null si no hay ni `Overlay` ni `ScaffoldMessenger`.
  static HermesNoticeController? maybeOf(BuildContext context) {
    final overlay = _rootOverlay(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (overlay == null && messenger == null) return null;
    return HermesNoticeController._(overlay, messenger);
  }

  /// Controlador ligado a un `Overlay` concreto (p. ej. el del Navigator raiz
  /// cuando el llamador no tiene `BuildContext` propio).
  static HermesNoticeController? ofOverlay(OverlayState? overlay) =>
      overlay == null ? null : HermesNoticeController._(overlay, null);

  /// Atajo para el Navigator raiz de la app.
  static HermesNoticeController? ofNavigator(NavigatorState? navigator) =>
      ofOverlay(navigator?.overlay);

  /// The notices of [context]'s app as an island sees them: what to show
  /// now and how many wait. Null when there is no `Overlay` to carry them.
  /// The lane keeps owning the queue, the priorities and the timers.
  static IslandNoticeFeed? feedOf(BuildContext context) {
    final overlay = _rootOverlay(context);
    return overlay == null ? null : _NoticeSlot.of(overlay).feed;
  }

  /// Muestra un aviso. Ver [HermesNoticeController.show].
  static HermesNoticeHandle? show(
    BuildContext context, {
    required String message,
    String? title,
    HermesNoticeKind kind = HermesNoticeKind.info,
    bool busy = false,
    HermesNoticeAction? action,
    Duration? duration,
  }) => of(context).show(
    message: message,
    title: title,
    kind: kind,
    busy: busy,
    action: action,
    duration: duration,
  );

  static OverlayState? _rootOverlay(BuildContext context) {
    // El contexto del propio Navigator (p. ej. `navigatorKey.currentContext`)
    // queda POR ENCIMA de su Overlay: se resuelve por su estado.
    if (context is StatefulElement) {
      final state = context.state;
      if (state is NavigatorState) return state.overlay;
    }
    return Overlay.maybeOf(context, rootOverlay: true);
  }
}

/// Controlador de avisos ligado a un `Overlay` (o al `ScaffoldMessenger` de
/// respaldo). Los metodos `showSnackBar`/`hide*`/`clearSnackBars` existen para
/// migrar llamadas antiguas sin tocar su forma.
class HermesNoticeController {
  const HermesNoticeController._(this._overlay, this._fallback);

  const HermesNoticeController._detached() : _overlay = null, _fallback = null;

  final OverlayState? _overlay;
  final ScaffoldMessengerState? _fallback;

  /// Muestra un aviso: en la isla de la pantalla a la vista, o en el carril
  /// superior si esa pantalla no tiene isla.
  ///
  /// - [message] es el texto; con [title] va detras de el, en la misma linea.
  ///   Lo que no cabe se lee tocando el aviso.
  /// - [kind] fija icono y color (tokens del tema); [icon]/[tint] lo sustituyen
  ///   para avisos con identidad propia (aprobacion, run...).
  /// - [action] es el unico boton; [onTap] es el gesto de todo el aviso (por
  ///   defecto lo cierra).
  /// - [duration] null = por defecto segun severidad/accion; [sticky] = no se
  ///   cierra solo (se retira deslizando o al actuar).
  /// - [showDismiss] en un aviso [sticky] dibuja ademas su propia salida
  ///   (una ✕ que dice [dismissLabel]). Con titulo, accion y ✕ el aviso pasa
  ///   a dos lineas cuando no caben enteros en una: nunca se corta el titulo
  ///   ni la accion.
  /// - [id] fusiona duplicados: mismo id visible = se refresca sin reanimar.
  HermesNoticeHandle? show({
    required String message,
    String? title,
    HermesNoticeKind kind = HermesNoticeKind.info,
    IconData? icon,
    Color? tint,
    bool busy = false,
    HermesNoticeAction? action,
    VoidCallback? onTap,
    Duration? duration,
    bool sticky = false,
    HermesNoticePriority priority = HermesNoticePriority.normal,
    String? id,
    Key? noticeKey,
    bool showDismiss = false,
    String? dismissLabel,
    VoidCallback? onClosed,
  }) {
    final overlay = _overlay;
    if (overlay == null) {
      // Sin Overlay (contexto por encima del Navigator): respaldo nativo.
      _fallback?.showSnackBar(
        SnackBar(
          content: Text(title == null ? message : '$title. $message'),
          duration: duration ?? const Duration(seconds: 4),
          action: action == null
              ? null
              : SnackBarAction(
                  label: action.label,
                  onPressed: action.onPressed,
                ),
        ),
      );
      return null;
    }
    if (!overlay.mounted) return null;
    final notice = _Notice(
      id: id ?? '${kind.name}|${title ?? ''}|$message',
      kind: kind,
      icon: icon,
      tint: tint,
      busy: busy,
      title: title,
      message: message,
      action: action,
      onTap: onTap,
      duration: duration,
      sticky: sticky,
      priority: priority,
      noticeKey: noticeKey,
      showDismiss: showDismiss,
      dismissLabel: dismissLabel,
      onClosed: onClosed,
    );
    return _NoticeSlot.of(overlay).present(notice);
  }

  /// Compatibilidad con `ScaffoldMessenger.showSnackBar`: traduce un
  /// [SnackBar] de texto simple (con accion y duracion opcionales) al aviso.
  /// [kind] fija la severidad (por defecto informativo); el fondo del SnackBar
  /// original se ignora: el color sale de los tokens del tema.
  HermesNoticeHandle? showSnackBar(
    SnackBar snackBar, {
    HermesNoticeKind? kind,
  }) {
    final content = snackBar.content;
    final text = content is Text
        ? (content.data ?? content.textSpan?.toPlainText())
        : null;
    if (text == null) {
      // Contenido que no es texto: los avisos son texto; se deja al SnackBar
      // nativo para no perder el mensaje (no queda ningun uso en la app).
      _fallback?.showSnackBar(snackBar);
      return null;
    }
    final action = snackBar.action;
    final explicitDuration =
        snackBar.duration == const Duration(milliseconds: 4000)
        ? null
        : snackBar.duration;
    final handle = show(
      message: text,
      kind: kind ?? HermesNoticeKind.info,
      action: action == null
          ? null
          : HermesNoticeAction(
              label: action.label,
              onPressed: action.onPressed,
            ),
      duration: explicitDuration,
      noticeKey: snackBar.key,
      showDismiss: snackBar.showCloseIcon ?? false,
    );
    if (handle != null) snackBar.onVisible?.call();
    return handle;
  }

  /// Retira el aviso visible (solo prioridad normal; nunca una aprobacion); el
  /// siguiente de la cola, si lo hay, ocupa su lugar.
  void hideCurrentSnackBar() => _overlay == null
      ? _fallback?.hideCurrentSnackBar()
      : _NoticeSlot.of(_overlay).closeNormal(animated: true);

  /// Retira el aviso visible sin animacion.
  void removeCurrentSnackBar() => _overlay == null
      ? _fallback?.removeCurrentSnackBar()
      : _NoticeSlot.of(_overlay).closeNormal(animated: false);

  /// Retira el aviso normal visible y toda la cola de espera.
  void clearSnackBars() => _overlay == null
      ? _fallback?.clearSnackBars()
      : _NoticeSlot.of(_overlay).closeNormal(animated: false, clearQueue: true);
}

// ── Estado del carril ────────────────────────────────────────────────────────

class _Notice {
  _Notice({
    required this.id,
    required this.kind,
    required this.message,
    required this.priority,
    required this.sticky,
    this.icon,
    this.tint,
    this.busy = false,
    this.title,
    this.action,
    this.onTap,
    this.duration,
    this.noticeKey,
    this.showDismiss = false,
    this.dismissLabel,
    this.onClosed,
  });

  final String id;
  HermesNoticeKind kind;
  IconData? icon;
  Color? tint;
  bool busy;
  String? title;
  String message;
  HermesNoticeAction? action;
  VoidCallback? onTap;
  Duration? duration;
  bool sticky;
  final HermesNoticePriority priority;
  Key? noticeKey;
  bool showDismiss;
  String? dismissLabel;
  VoidCallback? onClosed;

  /// Sube cada vez que un duplicado refresca este aviso (reinicia el temporizador).
  int revision = 0;
  bool closing = false;
  bool closed = false;

  /// The reader opened it: it does not expire while it is being read.
  bool held = false;

  /// Who goes first in the queue: what failed, then what warns, then the
  /// rest (confirmations and information).
  int get rank => switch (kind) {
    HermesNoticeKind.error => 2,
    HermesNoticeKind.warning => 1,
    HermesNoticeKind.success || HermesNoticeKind.info => 0,
  };

  /// How the island frames it. A notice that waits for a decision (an
  /// approval somewhere else) needs you; errors stay errors and info without
  /// an action (or busy) stays info.
  IslandTone get tone => switch (kind) {
    HermesNoticeKind.error => IslandTone.error,
    HermesNoticeKind.warning =>
      priority == HermesNoticePriority.high && sticky
          ? IslandTone.needsYou
          : IslandTone.warning,
    HermesNoticeKind.success => IslandTone.success,
    HermesNoticeKind.info =>
      priority == HermesNoticePriority.high &&
              sticky &&
              action != null &&
              !busy
          ? IslandTone.needsYou
          : IslandTone.info,
  };

  void refreshFrom(_Notice other) {
    kind = other.kind;
    icon = other.icon;
    tint = other.tint;
    busy = other.busy;
    title = other.title;
    message = other.message;
    action = other.action;
    onTap = other.onTap;
    duration = other.duration;
    sticky = other.sticky;
    noticeKey = other.noticeKey;
    showDismiss = other.showDismiss;
    dismissLabel = other.dismissLabel;
    onClosed = other.onClosed;
    revision++;
  }

  void fireClosed() {
    if (closed) return;
    closed = true;
    final callback = onClosed;
    onClosed = null;
    callback?.call();
  }
}

/// Carril unico de un `Overlay`: un aviso visible, una cola corta de normales
/// y, como maximo, un aviso importante aparcado.
class _NoticeSlot extends ChangeNotifier {
  _NoticeSlot(this.overlay);

  final OverlayState overlay;
  static final Expando<_NoticeSlot> _slots = Expando<_NoticeSlot>(
    'HermesNotice',
  );

  /// Avisos normales en espera; si se desborda se descartan los mas antiguos.
  static const int maxPending = 3;

  static _NoticeSlot of(OverlayState overlay) =>
      _slots[overlay] ??= _NoticeSlot(overlay);

  /// This lane as an island reads it.
  late final _NoticeFeed feed = _NoticeFeed(this);

  _Notice? current;
  final List<_Notice> _pending = <_Notice>[];

  /// Aviso de prioridad alta desplazado por un feedback normal; vuelve despues.
  _Notice? _parked;
  OverlayEntry? _entry;

  /// Cada entrada nueva del Overlay lleva una generacion: un carril que ya fue
  /// retirado (pero sigue montado hasta el proximo frame) ignora el estado.
  int _generation = 0;
  int _attachedGeneration = -1;

  bool get hasPending => _pending.isNotEmpty;

  /// Notices behind the one shown: the queue and a parked important one.
  int get waiting => _pending.length + (_parked == null ? 0 : 1);

  HermesNoticeHandle? present(_Notice incoming) {
    if (!overlay.mounted) return null;
    final shown = current;
    final live = shown != null && !shown.closing ? shown : null;
    // 1. Duplicados: se refrescan en su sitio (texto, accion, temporizador).
    if (live != null && live.id == incoming.id) {
      live.refreshFrom(incoming);
      notifyListeners();
      return HermesNoticeHandle._(this, live);
    }
    for (final queued in _pending) {
      if (queued.id == incoming.id) {
        queued.refreshFrom(incoming);
        return HermesNoticeHandle._(this, queued);
      }
    }
    // 2. Un aviso importante toma el carril: lo pendiente ya no es actual.
    if (incoming.priority == HermesNoticePriority.high) {
      for (final stale in _pending) {
        stale.fireClosed();
      }
      _pending.clear();
      _parked?.fireClosed();
      _parked = null;
      shown?.fireClosed();
      return _show(incoming);
    }
    // 3. Feedback normal.
    if (shown == null) return _show(incoming);
    if (live != null && live.priority == HermesNoticePriority.high) {
      // Sobre un aviso importante: este se aparca y vuelve al terminar.
      _parked?.fireClosed();
      _parked = live;
      return _show(incoming);
    }
    // Sobre otro normal: cola corta. What failed goes before what merely
    // informs; among equals, the order in which they were said.
    var at = _pending.length;
    while (at > 0 && _pending[at - 1].rank < incoming.rank) {
      at--;
    }
    _pending.insert(at, incoming);
    while (_pending.length > maxPending) {
      // The oldest of the least important ones gives way.
      final least = _pending.last.rank;
      _pending
          .removeAt(_pending.indexWhere((n) => n.rank == least))
          .fireClosed();
    }
    notifyListeners();
    return HermesNoticeHandle._(this, incoming);
  }

  HermesNoticeHandle _show(_Notice notice) {
    current = notice;
    if (_entry == null) {
      final generation = ++_generation;
      final entry = OverlayEntry(
        builder: (_) => _NoticeLane(slot: this, generation: generation),
      );
      _entry = entry;
      overlay.insert(entry);
    }
    notifyListeners();
    return HermesNoticeHandle._(this, notice);
  }

  void close(_Notice notice) {
    if (notice.closed) return;
    if (_pending.remove(notice)) {
      notice.fireClosed();
      notifyListeners();
      return;
    }
    if (identical(_parked, notice)) {
      _parked = null;
      notice.fireClosed();
      notifyListeners();
      return;
    }
    if (!identical(current, notice) || notice.closing) return;
    notice.closing = true;
    notifyListeners();
    if (!_laneAttached) finishClose(notice);
  }

  /// The reader opened [notice] in the island (or closed it again): its
  /// timer waits meanwhile.
  void hold(_Notice notice, bool held) {
    if (notice.held == held || notice.closed) return;
    notice.held = held;
    notifyListeners();
  }

  /// Retira el aviso normal visible (nunca uno de prioridad alta). Con
  /// [clearQueue] tambien vacia la cola de espera.
  void closeNormal({required bool animated, bool clearQueue = false}) {
    if (clearQueue) {
      final queued = List<_Notice>.of(_pending);
      _pending.clear();
      for (final notice in queued) {
        notice.fireClosed();
      }
    }
    final shown = current;
    if (shown == null || shown.priority != HermesNoticePriority.normal) return;
    if (animated) {
      close(shown);
    } else {
      finishClose(shown);
    }
  }

  bool get _laneAttached => _attachedGeneration == _generation;

  /// El carril termino la animacion de salida: el aviso ya no esta.
  void finishClose(_Notice notice) {
    if (!identical(current, notice)) return;
    notice.fireClosed();
    final _Notice? next;
    if (_pending.isNotEmpty) {
      next = _pending.removeAt(0);
    } else {
      next = _parked;
      _parked = null;
      if (next != null) {
        // Vuelve el aviso importante con temporizador nuevo.
        next.closing = false;
        next.revision++;
      }
    }
    current = next;
    notifyListeners();
    if (next != null) return;
    final entry = _entry;
    _entry = null;
    if (entry != null && overlay.mounted) {
      entry.remove();
      entry.dispose();
    }
  }

  /// [notice] as an island event, with its action and its tap wired to this
  /// lane. The same event feeds the island and the top lane.
  IslandEvent eventOf(_Notice notice) {
    final action = notice.action;
    final title = notice.title?.trim() ?? '';
    final message = notice.message.trim();
    final titled = title.isNotEmpty;
    return IslandEvent(
      id: notice.id,
      line: titled ? title : notice.message,
      detail: titled && message.isNotEmpty ? notice.message : null,
      tone: notice.tone,
      icon: notice.icon,
      tint: notice.tint,
      busy: notice.busy,
      sticky: notice.sticky,
      speaksTone: true,
      // What expires by itself needs no button to leave.
      showDismiss: notice.showDismiss && notice.sticky,
      dismissLabel: notice.dismissLabel,
      onTap: notice.onTap,
      action: action == null
          ? null
          : IslandAction(
              label: action.label,
              // The lane closes it (or leaves it to its owner).
              closes: false,
              onPressed: () {
                action.onPressed();
                if (action.closesNotice) close(notice);
              },
            ),
    );
  }
}

/// A lane's notices for the island of the screen in view.
class _NoticeFeed implements IslandNoticeFeed {
  _NoticeFeed(this._slot);

  final _NoticeSlot _slot;

  _Notice? get _shown {
    final notice = _slot.current;
    return notice == null || notice.closing ? null : notice;
  }

  @override
  IslandEvent? get current {
    final notice = _shown;
    return notice == null ? null : _slot.eventOf(notice);
  }

  @override
  int get waiting => _slot.waiting;

  @override
  Widget present(BuildContext context, IslandEvent event, Widget tile) {
    final notice = _shown;
    return HermesNoticeCard.inIsland(
      noticeKey:
          notice?.noticeKey ?? ValueKey('hermes-notice-${notice?.id ?? ''}'),
      kind: notice?.kind ?? HermesNoticeKind.info,
      event: event,
      child: tile,
    );
  }

  @override
  Widget presentSubtle(
    BuildContext context,
    IslandEvent event, {
    required int waiting,
    required VoidCallback onDismiss,
    required ValueChanged<bool> onHold,
  }) {
    final notice = _shown;
    return HermesNoticeCard._subtleInHeader(
      noticeKey:
          notice?.noticeKey ?? ValueKey('hermes-notice-${notice?.id ?? ''}'),
      kind: notice?.kind ?? HermesNoticeKind.info,
      event: event,
      waiting: waiting,
      onDismissed: onDismiss,
      onHold: onHold,
    );
  }

  @override
  void dismiss(IslandEvent event) {
    final notice = _shown;
    if (notice != null && notice.id == event.id) _slot.close(notice);
  }

  @override
  void hold(IslandEvent event, bool held) {
    final notice = _slot.current;
    if (notice != null && notice.id == event.id) _slot.hold(notice, held);
  }

  @override
  void addListener(VoidCallback listener) => _slot.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _slot.removeListener(listener);
}

/// Entrada del `Overlay`: lleva los temporizadores del aviso actual y, cuando
/// ninguna isla lo esta mostrando, lo coloca arriba, bajo la barra de estado,
/// con la forma de la isla y entrada/salida cortas. Los temporizadores se
/// cancelan al desmontar el arbol.
class _NoticeLane extends StatefulWidget {
  const _NoticeLane({required this.slot, required this.generation});

  final _NoticeSlot slot;
  final int generation;

  @override
  State<_NoticeLane> createState() => _NoticeLaneState();
}

class _NoticeLaneState extends State<_NoticeLane>
    with SingleTickerProviderStateMixin {
  late final AnimationController _visibility = AnimationController(vsync: this);
  Timer? _timer;
  Timer? _dwell;
  bool _dwellDone = false;
  _Notice? _shown;
  int _shownRevision = -1;
  bool _shownHeld = false;
  bool _presented = false;
  bool _exiting = false;
  bool _reduceMotion = false;
  bool _accessibleNavigation = false;
  bool _synced = false;

  @override
  void initState() {
    super.initState();
    widget.slot._attachedGeneration = widget.generation;
    widget.slot.addListener(_onSlotChanged);
    IslandPresenters.revision.addListener(_onPresentersChanged);
  }

  /// An island came into view or left it: the notice moves into it, or
  /// back up here. Whoever was reading it there (or here) is gone with the
  /// place it was drawn in, so its clock runs again.
  void _onPresentersChanged() {
    if (!mounted) return;
    final notice = _shown;
    if (notice != null && notice.held) widget.slot.hold(notice, false);
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _accessibleNavigation =
        MediaQuery.maybeAccessibleNavigationOf(context) ?? false;
    if (!_synced) {
      _synced = true;
      _sync(rebuild: false);
    }
  }

  @override
  void dispose() {
    widget.slot.removeListener(_onSlotChanged);
    IslandPresenters.revision.removeListener(_onPresentersChanged);
    if (widget.slot._attachedGeneration == widget.generation) {
      widget.slot._attachedGeneration = -1;
    }
    _timer?.cancel();
    _dwell?.cancel();
    _visibility.dispose();
    super.dispose();
  }

  void _onSlotChanged() {
    if (!mounted || widget.generation != widget.slot._generation) return;
    _sync();
  }

  void _sync({bool rebuild = true}) {
    final notice = widget.slot.current;
    if (notice == null) return;
    if (!identical(notice, _shown)) {
      _shown = notice;
      _shownRevision = notice.revision;
      _shownHeld = notice.held;
      _exiting = false;
      _armTimer(notice);
      if (!_presented) {
        _presented = true;
        _visibility.duration = Motion.base;
        if (_reduceMotion) {
          _visibility.value = 1;
        } else {
          _visibility.forward(from: 0);
        }
      } else {
        _visibility.value = 1;
      }
    } else if (notice.revision != _shownRevision) {
      _shownRevision = notice.revision;
      _exiting = false;
      _visibility.value = 1;
      _armTimer(notice);
    }
    if (notice.held != _shownHeld) {
      _shownHeld = notice.held;
      // Being read: no timer. Closed again: a fresh one.
      if (!notice.closing) _armTimer(notice);
    }
    if (notice.closing && !_exiting) {
      _exiting = true;
      _timer?.cancel();
      _dwell?.cancel();
      _visibility.duration = _reduceMotion ? Duration.zero : Motion.fast;
      _visibility.reverse().whenComplete(() {
        if (!identical(_shown, notice)) return;
        _presented = false;
        _shown = null;
        if (!mounted || widget.generation != widget.slot._generation) return;
        widget.slot.finishClose(notice);
      });
    }
    _yieldToQueue(notice);
    if (rebuild && mounted) setState(() {});
  }

  /// Con avisos esperando, el visible cede el turno pasado su tiempo minimo de
  /// lectura, en vez de agotar su duracion completa.
  void _yieldToQueue(_Notice notice) {
    if (_dwellDone &&
        !notice.closing &&
        !notice.sticky &&
        !notice.held &&
        notice.priority == HermesNoticePriority.normal &&
        widget.slot.hasPending) {
      widget.slot.close(notice);
    }
  }

  void _armTimer(_Notice notice) {
    _timer?.cancel();
    _dwell?.cancel();
    _timer = null;
    _dwellDone = false;
    if (notice.held) return;
    _dwell = Timer(
      notice.action != null
          ? HermesNoticeDurations.actionMinWhenQueued
          : HermesNoticeDurations.minWhenQueued,
      () {
        _dwellDone = true;
        _yieldToQueue(notice);
      },
    );
    if (notice.sticky) return;
    final duration = notice.duration ?? _defaultDuration(notice);
    // Con navegacion accesible una accion no debe caducar antes de poder usarla.
    if (notice.action != null &&
        notice.duration == null &&
        _accessibleNavigation) {
      return;
    }
    _timer = Timer(duration, () => widget.slot.close(notice));
  }

  static Duration _defaultDuration(_Notice notice) {
    if (notice.action != null) return HermesNoticeDurations.action;
    return switch (notice.kind) {
      HermesNoticeKind.warning ||
      HermesNoticeKind.error => HermesNoticeDurations.alert,
      HermesNoticeKind.success => HermesNoticeDurations.success,
      HermesNoticeKind.info => HermesNoticeDurations.info,
    };
  }

  @override
  Widget build(BuildContext context) {
    final notice = _shown;
    if (notice == null) return const SizedBox.shrink();
    // The island of the screen in view says it: nothing floats up here.
    // This entry stays for the timers.
    if (IslandPresenters.any) {
      return const SizedBox.shrink(key: ValueKey('hermes-notice-in-island'));
    }
    final padding = MediaQuery.paddingOf(context);
    final slot = widget.slot;
    final card = HermesNoticeCard.island(
      noticeKey: notice.noticeKey ?? ValueKey('hermes-notice-${notice.id}'),
      kind: notice.kind,
      event: slot.eventOf(notice),
      waiting: slot.waiting,
      onDismissed: () => slot.close(notice),
      // Swiped off sideways it is already gone: no exit animation, which
      // would only show the card sliding back in while it fades. An exit
      // already under way is left to finish: cutting it short would also
      // cancel the callback that frees the lane.
      onSwipedAway: () {
        if (!notice.closing) _visibility.value = 0;
        slot.close(notice);
      },
      onHold: (held) => slot.hold(notice, held),
    );
    // Arriba, nunca sobre el composer, el teclado ni el dock, que viven abajo.
    // Ronda 150: y bajo la fila de la AppBar ([HermesNotice.laneTop]), no
    // dentro: la zona táctil de 48 dp de la píldora tapaba la «×» y las
    // acciones de la barra mientras el aviso seguía a la vista.
    return Positioned(
      key: const ValueKey('hermes-notice-lane'),
      top: 0,
      left: 0,
      right: 0,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          HermesSpace.x4 + padding.left,
          padding.top + HermesNotice.laneTop,
          HermesSpace.x4 + padding.right,
          0,
        ),
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: IslandMetrics.maxWidth),
            // El carril vive en una entrada del `Overlay` raiz: nada por encima
            // (ni Scaffold ni Material) pinta un `DefaultTextStyle`, y sin el
            // Flutter pinta el texto de la píldora con su respaldo sin estilo
            // (monoespaciada, subrayado amarillo doble). El carril da el estilo
            // heredado él mismo; cada `Text` de la píldora lleva su estilo
            // explicito (`HermesType.support`), asi que el dibujo no cambia.
            child: DefaultTextStyle(
              style:
                  Theme.of(context).textTheme.bodyMedium ?? const TextStyle(),
              child: AnimatedBuilder(
                animation: _visibility,
                child: card,
                builder: (context, child) {
                  final value =
                      Curves.easeOutCubic.transform(_visibility.value);
                  return Opacity(
                    opacity: value,
                    child: Transform.translate(
                      offset: Offset(0, -12 * (1 - value)),
                      child: child,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Tarjeta ──────────────────────────────────────────────────────────────────

/// Un aviso, dibujado. Tres formas:
///
/// * la tarjeta ([HermesNoticeCard.new]) para un aviso que vive DENTRO de una
///   pantalla (copias de seguridad, modelos): insignia circular tintada +
///   texto + una accion, en varias lineas;
/// * la isla ([HermesNoticeCard.island]) para el carril superior: la misma
///   forma que la isla de los chats, una linea y como mucho una accion;
/// * dentro de la isla de un chat ([HermesNoticeCard.inIsland]): solo el
///   contenido, la isla pone la superficie.
///
/// Superficie neutra del tema con filete y sombra suave; el estado lo llevan
/// solo el glifo y su circulo (nunca una barra lateral ni un relleno de color).
/// Es publica para poder probarla y reutilizarla; en la app se usa a traves de
/// [HermesNotice].
class HermesNoticeCard extends StatelessWidget {
  const HermesNoticeCard({
    required this.noticeKey,
    required this.message,
    required this.onDismissed,
    this.onSwipedAway,
    this.kind = HermesNoticeKind.info,
    this.icon,
    this.tint,
    this.title,
    this.action,
    this.onTap,
    this.showDismiss = false,
    this.dismissLabel,
    this.kindLabel,
    super.key,
  }) : event = null,
       waiting = 0,
       onHold = null,
       _inIsland = null;

  /// The notice as an island event with its own floating surface: what the
  /// top lane shows on a screen without an island.
  HermesNoticeCard.island({
    required this.noticeKey,
    required IslandEvent this.event,
    required this.onDismissed,
    this.onSwipedAway,
    this.kind = HermesNoticeKind.info,
    this.waiting = 0,
    this.onHold,
    super.key,
  }) : message = event.detail ?? event.line,
       title = event.detail == null ? null : event.line,
       icon = event.icon,
       tint = event.tint,
       action = null,
       onTap = event.onTap,
       showDismiss = false,
       dismissLabel = event.dismissLabel,
       kindLabel = null,
       _inIsland = null;

  /// The notice inside the chat header lane (ronda 150, v71 C): the same
  /// 30 dp subtle status pill as the top lane, as wide as what it says and
  /// centred in the lane (tanda 1: «● Copiado» no longer fills it).
  HermesNoticeCard._subtleInHeader({
    required this.noticeKey,
    required IslandEvent this.event,
    required this.onDismissed,
    this.kind = HermesNoticeKind.info,
    this.waiting = 0,
    this.onHold,
  }) : message = event.detail ?? event.line,
       title = event.detail == null ? null : event.line,
       icon = event.icon,
       tint = event.tint,
       action = null,
       onTap = event.onTap,
       onSwipedAway = null,
       showDismiss = false,
       dismissLabel = event.dismissLabel,
       kindLabel = null,
       _inIsland = null;

  /// The notice inside a chat's island, which already drew [child] and
  /// gives it its surface.
  HermesNoticeCard.inIsland({
    required this.noticeKey,
    required IslandEvent this.event,
    required Widget child,
    this.kind = HermesNoticeKind.info,
    super.key,
  }) : message = event.detail ?? event.line,
       title = event.detail == null ? null : event.line,
       icon = event.icon,
       tint = event.tint,
       action = null,
       onTap = event.onTap,
       onDismissed = _nothing,
       onSwipedAway = null,
       showDismiss = false,
       dismissLabel = event.dismissLabel,
       kindLabel = null,
       waiting = 0,
       onHold = null,
       _inIsland = child;

  static void _nothing() {}

  /// Clave del `Dismissible` (los tests deslizan sobre ella).
  final Key noticeKey;
  final HermesNoticeKind kind;
  final IconData? icon;
  final Color? tint;
  final String? title;
  final String message;
  final HermesNoticeAction? action;
  final VoidCallback? onTap;
  final VoidCallback onDismissed;

  /// Called instead of [onDismissed] when the card was swiped off sideways.
  /// It is already out of view then, and it slides back to its place once
  /// the swipe is answered: an owner that animates its removal must skip
  /// that animation here, or the card is seen coming back while it leaves.
  final VoidCallback? onSwipedAway;
  final bool showDismiss;
  final String? dismissLabel;

  /// Prefijo solo para lectores de pantalla ("Error", "Aviso"...).
  final String? kindLabel;

  /// Set for the two island shapes: what the notice says there.
  final IslandEvent? event;

  /// Island shape: notices waiting behind this one.
  final int waiting;

  /// Island shape: the reader opened it (true) or closed it again.
  final ValueChanged<bool>? onHold;
  final Widget? _inIsland;

  static IconData iconFor(HermesNoticeKind kind) => switch (kind) {
    HermesNoticeKind.info => HIcons.info_outline_rounded,
    HermesNoticeKind.success => HIcons.check_circle_outline_rounded,
    HermesNoticeKind.warning => HIcons.warning_amber_rounded,
    HermesNoticeKind.error => HIcons.error_outline_rounded,
  };

  static Color tintFor(HermesNoticeKind kind, ThemeData theme) {
    final colors = theme.hermes;
    return switch (kind) {
      HermesNoticeKind.info => colors.accent,
      HermesNoticeKind.success => colors.success,
      HermesNoticeKind.warning => colors.warning,
      HermesNoticeKind.error => colors.error,
    };
  }

  Widget _buildIsland(BuildContext context, IslandEvent event) {
    final inIsland = _inIsland;
    if (inIsland != null) {
      return KeyedSubtree(key: noticeKey, child: inIsland);
    }
    final reduced = Motion.reduced(context);
    final pill = _SubtleNoticePill(
      key: ValueKey('subtle-notice-${event.id}'),
      event: event,
      waiting: waiting,
      onDismiss: onDismissed,
      // Como siempre: tocar un aviso sin destino lo retira.
      onPlainTap: onDismissed,
      onHold: onHold,
      actionKey: const ValueKey('hermes-notice-action'),
    );
    return Dismissible(
      key: noticeKey,
      // Horizontal solo hacia el borde final: no compite con el gesto Android
      // de volver, que nace en el borde inicial de la pantalla.
      direction: DismissDirection.endToStart,
      resizeDuration: reduced ? Duration.zero : Motion.fast,
      movementDuration: reduced ? Duration.zero : Motion.fast,
      confirmDismiss: (_) async {
        // El propietario retira el aviso de inmediato. Devolver false evita
        // que Dismissible intente reconstruirse ya marcado como borrado en el
        // mismo frame en que desaparece el overlay.
        (onSwipedAway ?? onDismissed)();
        return false;
      },
      // The pill is as wide as its text and centred; Dismissible stays as
      // wide as the lane so swiping a short pill («Copiado») tracks the
      // finger across the screen.
      child: Align(
        alignment: Alignment.topCenter,
        heightFactor: 1,
        child: pill,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (event case final event?) return _buildIsland(context, event);
    final theme = Theme.of(context);
    final colors = theme.hermes;
    final chrome = HermesChrome.of(colors);
    final fill = chrome.opaque;
    final borderColor = _subtleNoticeBorder(chrome);
    const radius = HermesRadius.card;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    // Con texto muy grande la accion baja a su propia fila de ancho completo:
    // el texto conserva el ancho y nada se desborda a 320 dp.
    final stackAction = textScale > 1.3;

    final rawTint = tint ?? tintFor(kind, theme);
    // El punto de estado mantiene contraste >= 3:1 sobre la superficie neutra
    // en los 26 temas (claro y oscuro).
    final dotColor = ThemeContrast.adjustForContrast(
      rawTint,
      [fill],
      minimum: 3.0,
    );

    final hasTitle = title != null && title!.trim().isNotEmpty;
    final primary = hasTitle ? title! : message;
    final secondary = hasTitle && message.trim().isNotEmpty ? message : null;

    final dot = Padding(
      padding: const EdgeInsets.only(top: HermesSpace.x1),
      child: DecoratedBox(
        key: const ValueKey('hermes-notice-dot'),
        decoration: BoxDecoration(shape: BoxShape.circle, color: dotColor),
        child: const SizedBox.square(dimension: _cardDotSize),
      ),
    );

    final texts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          primary,
          maxLines: hasTitle ? (stackAction ? 3 : 2) : 5,
          overflow: TextOverflow.ellipsis,
          style: hasTitle
              ? HermesType.value.copyWith(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                )
              : HermesType.support.copyWith(
                  color: colors.textPrimary,
                  height: 1.35,
                ),
        ),
        if (secondary != null) ...[
          const SizedBox(height: HermesSpace.x1),
          Text(
            secondary,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: HermesType.support.copyWith(
              color: colors.textSecondary,
              height: 1.35,
            ),
          ),
        ],
      ],
    );

    final label = [?kindLabel, primary, ?secondary].join('. ');

    // Texto + punto: un unico nodo semantico anunciado como region viva.
    final content = Semantics(
      container: true,
      liveRegion: true,
      label: label,
      excludeSemantics: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          dot,
          const SizedBox(width: HermesSpace.gap),
          Expanded(child: texts),
        ],
      ),
    );

    final actionButton = action == null
        ? null
        : _NoticeActionButton(
            key: const ValueKey('hermes-notice-action'),
            action: action!,
            surfaceFill: fill,
          );
    final dismissButton = showDismiss
        ? IconButton(
            key: const ValueKey('hermes-notice-dismiss'),
            onPressed: onDismissed,
            tooltip: dismissLabel ?? Strings.of(context).inAppDismiss,
            constraints: const BoxConstraints.tightFor(
              width: HermesSize.tap,
              height: HermesSize.tap,
            ),
            icon: Icon(
              HIcons.close_rounded,
              color: colors.textSecondary,
              size: HermesIcon.md,
            ),
          )
        : null;

    final Widget body;
    if (stackAction && actionButton != null) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              HermesSpace.x3,
              HermesSpace.x3,
              dismissButton == null ? HermesSpace.x3 : 0,
              0,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: content),
                ?dismissButton,
              ],
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                start: HermesSpace.x3,
                end: HermesSpace.x2,
              ),
              child: actionButton,
            ),
          ),
        ],
      );
    } else if (actionButton != null) {
      // Variante A (K2): punto + titulo + detalle y fila de botones debajo,
      // a la izquierda del boton de cierre cuando existe.
      body = Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          HermesSpace.x3,
          HermesSpace.x3,
          dismissButton != null ? HermesSpace.x1 : HermesSpace.x3,
          0,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  content,
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: HermesSpace.x4,
                    ),
                    child: actionButton,
                  ),
                ],
              ),
            ),
            ?dismissButton,
          ],
        ),
      );
    } else {
      body = ConstrainedBox(
        constraints: const BoxConstraints(minHeight: HermesSize.tap),
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            HermesSpace.x3,
            HermesSpace.x3,
            dismissButton != null ? HermesSpace.x1 : HermesSpace.x3,
            HermesSpace.x3,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: content),
              ?dismissButton,
            ],
          ),
        ),
      );
    }

    final card = Semantics(
      container: true,
      button: onTap != null,
      onDismiss: onDismissed,
      child: Material(
        color: fill,
        surfaceTintColor: Colors.transparent,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: borderColor),
              borderRadius: BorderRadius.circular(radius),
            ),
            child: body,
          ),
        ),
      ),
    );

    return GestureDetector(
      // Deslizar hacia arriba (hacia donde nacio) tambien lo retira.
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) < -250) onDismissed();
      },
      child: Dismissible(
        key: noticeKey,
        // Horizontal solo hacia el borde final: no compite con el gesto Android
        // de volver, que nace en el borde inicial de la pantalla.
        direction: DismissDirection.endToStart,
        resizeDuration: Motion.reduced(context) ? Duration.zero : Motion.fast,
        movementDuration: Motion.reduced(context) ? Duration.zero : Motion.fast,
        confirmDismiss: (_) async {
          // El propietario retira el aviso de inmediato. Devolver false evita
          // que Dismissible intente reconstruirse ya marcado como borrado en el
          // mismo frame en que desaparece el overlay.
          (onSwipedAway ?? onDismissed)();
          return false;
        },
        child: card,
      ),
    );
  }
}

const double _cardDotSize = 7;
const double _noticeActionPillHeight = 24;
const double _noticeActionFillOpacity = 0.14;

/// Borde fino de los avisos (variante A): mismo tono que [HermesChrome.line]
/// pero a media opacidad para no competir con el contenido ni con la cabecera.
Color _subtleNoticeBorder(HermesChrome chrome) =>
    chrome.line.withValues(alpha: chrome.line.a * 0.5);

/// Color de texto de la accion sobre su fondo acento al 14 % encima de [fill].
Color _noticeActionInk(HermesThemeColors colors, Color fill) {
  final ground = Color.alphaBlend(
    colors.accent.withValues(alpha: _noticeActionFillOpacity),
    fill,
  );
  return ThemeContrast.adjustForContrast(
    colors.accentText,
    [ground],
    minimum: 4.5,
  );
}

/// Accion unica de un aviso (variante A): boton compacto de 24 dp de alto,
/// radio completo y fondo acento al 14 %, dentro de un objetivo tactil de 48 dp.
class _NoticeActionButton extends StatelessWidget {
  const _NoticeActionButton({
    required this.action,
    required this.surfaceFill,
    super.key,
  });

  final HermesNoticeAction action;
  final Color surfaceFill;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final ink = _noticeActionInk(colors, surfaceFill);
    return Semantics(
      button: true,
      label: action.label,
      excludeSemantics: true,
      onTap: action.onPressed,
      child: InkWell(
        onTap: action.onPressed,
        customBorder: const StadiumBorder(),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: HermesSize.tap,
            minHeight: HermesSize.tap,
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: DecoratedBox(
              key: const ValueKey('hermes-notice-action-pill'),
              decoration: ShapeDecoration(
                color: colors.accent.withValues(alpha: _noticeActionFillOpacity),
                shape: const StadiumBorder(),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: _noticeActionPillHeight,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: HermesSpace.gap,
                  ),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Text(
                      action.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ChatStatusPill.labelStyle.copyWith(
                        color: ink,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Píldora sutil de cabecera (ronda 150, v71 C) ────────────────────────────

const Set<String> _noticeTrailingPunctuation = {':', ',', ';', '-', '·', '—'};

/// Shortens [text] so it fits inside [maxWidth] on one line, cutting only at
/// the last space before the limit and appending [ellipsis] after a whole word.
///
/// Returns the trimmed text when it already fits whole, or `null` when not even
/// the first whole word plus [ellipsis] fits in [maxWidth].
String? fitNoticeDetailAtWordBoundary({
  required String text,
  required double maxWidth,
  required TextStyle style,
  required TextScaler textScaler,
  required TextDirection textDirection,
  String ellipsis = '…',
}) {
  final normalized = text.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (normalized.isEmpty || maxWidth <= 0) return null;
  if (!maxWidth.isFinite) return normalized;

  double measure(String candidate) {
    final painter = TextPainter(
      text: TextSpan(text: candidate, style: style),
      maxLines: 1,
      textScaler: textScaler,
      textDirection: textDirection,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  // Small subpixel guard so RenderParagraph never triggers ellipsis on rounding.
  final limit = math.max(0.0, maxWidth - 0.5);
  if (measure(normalized) <= limit) return normalized;

  var cut = normalized.length;
  while (cut > 0) {
    final space = normalized.lastIndexOf(' ', cut - 1);
    if (space <= 0) return null;
    var head = normalized.substring(0, space).trimRight();
    while (head.isNotEmpty &&
        _noticeTrailingPunctuation.contains(head[head.length - 1])) {
      head = head.substring(0, head.length - 1).trimRight();
    }
    if (head.isNotEmpty) {
      final candidate = '$head$ellipsis';
      if (measure(candidate) <= limit) return candidate;
    }
    cut = space;
  }
  return null;
}

Color _subtleStateColor(HermesThemeColors colors, IslandTone tone) =>
    switch (tone) {
      IslandTone.needsYou || IslandTone.warning => colors.warning,
      IslandTone.error => colors.error,
      IslandTone.success => colors.success,
      IslandTone.info => colors.accent,
    };

Strings? _noticeStrings(BuildContext context) =>
    Localizations.of<Strings>(context, Strings);

/// Subtle 30 dp notice pill for the chat header lane and top notice lane
/// (ronda 150, v71 C): matte fill tinted with the state, neutral hairline (no
/// amber rim, no liquid glass), 6 dp state dot (or small spinner while busy),
/// [HermesType.support] ink, detail shortened only at word boundaries before
/// the accent action, and ≥48 dp transparent touch targets without inflating
/// the 30 dp drawn capsule.
class _SubtleNoticePill extends StatefulWidget {
  const _SubtleNoticePill({
    required this.event,
    this.onDismiss,
    this.onPlainTap,
    this.onHold,
    this.waiting = 0,
    this.actionKey = const ValueKey('hermes-notice-action'),
    super.key,
  });

  final IslandEvent event;
  final VoidCallback? onDismiss;
  final VoidCallback? onPlainTap;
  final ValueChanged<bool>? onHold;
  final int waiting;
  final Key actionKey;

  @override
  State<_SubtleNoticePill> createState() => _SubtleNoticePillState();
}

class _SubtleNoticePillState extends State<_SubtleNoticePill> {
  static const double _dotSize = 6;
  static const double _spinnerSize = 10;
  static const double _spinnerStroke = 1.5;

  bool _open = false;
  bool _cut = false;
  bool _announced = false;
  double _pulled = 0;

  bool get _canOpen => widget.event.opens || _cut;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_announced) return;
    _announced = true;
    final event = widget.event;
    if (!event.tone.assertive) return;
    final view = View.maybeOf(context);
    if (view == null) return;
    unawaited(
      SemanticsService.sendAnnouncement(
        view,
        event.spoken(_noticeStrings(context)),
        Directionality.of(context),
        assertiveness: Assertiveness.assertive,
      ),
    );
  }

  void _setOpen(bool value) {
    if (_open == value) return;
    setState(() => _open = value);
    widget.onHold?.call(value);
  }

  void _tap() {
    final event = widget.event;
    if (_open) return _setOpen(false);
    // When detail was shortened and an explicit action button is visible, a tap
    // on the text reveals the whole detail rather than losing it.
    if (_canOpen && (event.onTap == null || event.action != null)) {
      return _setOpen(true);
    }
    if (event.onTap != null) return event.onTap!();
    if (_canOpen) return _setOpen(true);
    widget.onPlainTap?.call();
  }

  void _act(IslandAction action) {
    action.onPressed?.call();
  }

  void _dragEnd(DragEndDetails details) {
    final up = _pulled;
    _pulled = 0;
    if (widget.onDismiss == null) return;
    if (up < -24 || (details.primaryVelocity ?? 0) < -250) {
      widget.onDismiss!();
    }
  }

  double _measureWidth(
    BuildContext context,
    String text,
    TextStyle style,
    TextScaler scaler,
  ) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      maxLines: 1,
      textScaler: scaler,
      textDirection: Directionality.of(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  bool _fitsTitleAndControls(
    BuildContext context, {
    required String title,
    required TextStyle titleStyle,
    required String actionLabel,
    required TextStyle actionStyle,
    required double maxWidth,
    required TextScaler scaler,
  }) {
    if (!maxWidth.isFinite) return true;
    final lead = HermesSpace.x3 + _dotSize + HermesSpace.x2;
    final titleW = _measureWidth(context, title, titleStyle, scaler);
    final actionTextW = _measureWidth(context, actionLabel, actionStyle, scaler);
    final actionW = math.max(
      HermesSize.tap,
      actionTextW + 2 * HermesSpace.gap + 2 * HermesSpace.x1,
    );
    return lead + titleW + actionW + HermesSize.tap <= maxWidth;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final chrome = HermesChrome.of(colors);
    final strings = _noticeStrings(context);
    final event = widget.event;
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    // Variante A (K2): superficie neutra del tema sin tinte de estado, borde
    // suave de baja opacidad; el color de estado vive solo en el punto con
    // contraste >= 3:1 en los 26 temas (claro y oscuro).
    final fill = chrome.opaque;
    final borderColor = _subtleNoticeBorder(chrome);
    final rawStateColor = event.tint ?? _subtleStateColor(colors, event.tone);
    final stateColor = ThemeContrast.adjustForContrast(
      rawStateColor,
      [fill],
      minimum: 3.0,
    );
    final drawnHeight = ChatStatusPill.visibleHeight(scaler);
    final textScale =
        scaler.scale(HermesType.supportSize) / HermesType.supportSize;
    // Un solo peso de letra (w400, sin negrita) en el aviso corto.
    final titleStyle = ChatStatusPill.labelStyle.copyWith(
      color: colors.textPrimary,
      fontWeight: FontWeight.w400,
      height: 1.2,
    );
    final detailStyle = ChatStatusPill.labelStyle.copyWith(
      color: colors.textSecondary,
      fontWeight: FontWeight.w400,
      height: 1.2,
    );
    // Tarjeta de error con detalle o aviso abierto: titulo 13 w600 + detalle 12.5.
    final cardTitleStyle = HermesType.value.copyWith(
      color: colors.textPrimary,
      fontWeight: FontWeight.w600,
      height: 1.3,
    );
    final cardDetailStyle = HermesType.support.copyWith(
      color: colors.textSecondary,
      fontWeight: FontWeight.w400,
      height: 1.35,
    );
    final actionStyle = ChatStatusPill.labelStyle.copyWith(
      color: _noticeActionInk(colors, fill),
      fontWeight: FontWeight.w600,
      height: 1.2,
    );
    final rest = event.more ?? event.detail;
    final isErrorCard =
        event.tone == IslandTone.error &&
        event.detail != null &&
        event.detail!.trim().isNotEmpty;
    final waiting = widget.waiting;
    final spokenLabel = [
      event.spoken(strings),
      if (waiting > 0) strings?.islandWaiting(waiting) ?? '+$waiting',
    ].join('. ');
    final dismiss = widget.onDismiss;
    final dismissLabel =
        event.dismissLabel ?? strings?.inAppDismiss ?? 'Dismiss';
    final action = event.action;

    final indicator = ExcludeSemantics(
      child: event.busy
          ? SizedBox.square(
              key: const ValueKey('hermes-notice-spinner'),
              dimension: _spinnerSize,
              child: CircularProgressIndicator(
                value: Motion.reduced(context) ? 0.28 : null,
                strokeWidth: _spinnerStroke,
                color: stateColor,
              ),
            )
          : DecoratedBox(
              key: const ValueKey('hermes-notice-dot'),
              decoration: BoxDecoration(
                color: stateColor,
                shape: BoxShape.circle,
              ),
              child: const SizedBox.square(dimension: _dotSize),
            ),
    );

    Widget spoken(Widget child) => Semantics(
      container: true,
      liveRegion: !event.tone.assertive,
      button: true,
      label: spokenLabel,
      onTap: _tap,
      excludeSemantics: true,
      child: child,
    );

    Widget actionButton(
      IslandAction a, {
      Key? key,
      double maxWidth = 190,
      bool whole = false,
    }) => _NoticePillAction(
      key: key,
      action: a,
      style: actionStyle,
      disabledColor: colors.textDisabled,
      maxWidth: maxWidth,
      whole: whole,
      onPressed: a.onPressed == null ? null : () => _act(a),
    );

    final Widget? dismissControl = event.showDismiss && dismiss != null
        ? _NoticePillDismiss(label: dismissLabel, onPressed: dismiss)
        : null;

    final Widget body;
    if (_open || isErrorCard) {
      final height = MediaQuery.sizeOf(context).height;
      final keyboard = MediaQuery.viewInsetsOf(context).bottom;
      final room = (height - keyboard) * 0.36;
      final hasButtons =
          action != null || event.secondary != null || dismissControl != null;
      final overhead =
          HermesSpace.x4 + (hasButtons ? HermesSize.tap : HermesSpace.x2);
      final lineH = scaler.scale(HermesType.supportSize) * 1.35;
      final fits = ((room - overhead) / lineH).floor();
      final lines = math.max(2, math.min(12, fits));
      final lineRows = rest == null ? lines : math.min(2, lines - 1);
      body = DecoratedBox(
        key: const ValueKey('hermes-notice-pill-surface'),
        decoration: ShapeDecoration(
          color: fill,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(HermesRadius.card),
            side: BorderSide(color: borderColor),
          ),
        ),
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            HermesSpace.x3,
            HermesSpace.x3,
            HermesSpace.x2,
            hasButtons ? 0 : HermesSpace.x3,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: _tap,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: HermesSpace.x1),
                      child: indicator,
                    ),
                    const SizedBox(width: HermesSpace.gap),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          end: HermesSpace.x2,
                        ),
                        child: spoken(
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                event.line,
                                key: const ValueKey('island-event-line'),
                                maxLines: lineRows,
                                overflow: TextOverflow.ellipsis,
                                style: cardTitleStyle,
                              ),
                              if (rest != null) ...[
                                const SizedBox(height: HermesSpace.x1),
                                Text(
                                  rest,
                                  key: const ValueKey('island-event-more'),
                                  maxLines: lines - lineRows,
                                  overflow: TextOverflow.ellipsis,
                                  style: cardDetailStyle,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (hasButtons)
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: HermesSpace.x4,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.start,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: HermesSpace.x1,
                    children: [
                      if (event.secondary case final second?)
                        actionButton(
                          second,
                          key: second.key ?? const ValueKey('island-secondary'),
                        ),
                      if (action != null)
                        actionButton(
                          action,
                          key: action.key ?? widget.actionKey,
                        ),
                      ?dismissControl,
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    } else {
      body = LayoutBuilder(
        builder: (context, box) {
          final stackOnTwoLines =
              action != null &&
              (textScale > 1.3 ||
                  (dismissControl != null &&
                      !_fitsTitleAndControls(
                        context,
                        title: event.line,
                        titleStyle: titleStyle,
                        actionLabel: action.label,
                        actionStyle: actionStyle,
                        maxWidth: box.maxWidth,
                        scaler: scaler,
                      )));
          if (stackOnTwoLines) {
            _cut = rest != null;
            return DecoratedBox(
              key: const ValueKey('hermes-notice-pill-surface'),
              decoration: ShapeDecoration(
                color: fill,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(HermesRadius.card),
                  side: BorderSide(color: borderColor),
                ),
              ),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  HermesSpace.x3,
                  HermesSpace.x2,
                  HermesSpace.x1,
                  0,
                ),
                child: Column(
                  key: const ValueKey('island-event-two-lines'),
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      excludeFromSemantics: true,
                      onTap: _tap,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: HermesSpace.x1),
                            child: indicator,
                          ),
                          const SizedBox(width: HermesSpace.x2),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsetsDirectional.only(
                                end: HermesSpace.x2,
                              ),
                              child: spoken(
                                Text(
                                  event.line,
                                  key: const ValueKey('island-event-line'),
                                  maxLines: 4,
                                  overflow: TextOverflow.ellipsis,
                                  style: titleStyle,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          actionButton(
                            action,
                            key: action.key ?? widget.actionKey,
                            maxWidth: box.maxWidth.isFinite
                                ? math.max(
                                    HermesSize.tap,
                                    box.maxWidth - HermesSpace.x4,
                                  )
                                : 320,
                            whole: true,
                          ),
                          ?dismissControl,
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          final hasTrailing =
              action != null || dismissControl != null || event.trailing != null;
          final textZone = GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: _tap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: HermesSize.tap),
              child: Padding(
                padding: EdgeInsetsDirectional.only(
                  start: HermesSpace.x3,
                  end: hasTrailing ? HermesSpace.x1 : HermesSpace.x3,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    indicator,
                    const SizedBox(width: HermesSpace.x2),
                    Flexible(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final baseStyle = DefaultTextStyle.of(context).style;
                          final mergedTitle = baseStyle.merge(titleStyle);
                          final mergedDetail = baseStyle.merge(detailStyle);
                          final detail = event.detail;
                          const lineKey = ValueKey('island-event-line');
                          if (detail == null) {
                            final painter = TextPainter(
                              text: TextSpan(
                                text: event.line,
                                style: mergedTitle,
                              ),
                              maxLines: 1,
                              textScaler: scaler,
                              textDirection: direction,
                            )..layout(maxWidth: constraints.maxWidth);
                            _cut = painter.didExceedMaxLines;
                            painter.dispose();
                            return spoken(
                              Text(
                                event.line,
                                key: lineKey,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: titleStyle,
                              ),
                            );
                          }

                          final titleW = _measureWidth(
                            context,
                            event.line,
                            titleStyle,
                            scaler,
                          );
                          const sep = ' · ';
                          final sepW = _measureWidth(
                            context,
                            sep,
                            detailStyle,
                            scaler,
                          );
                          final detailRoom =
                              constraints.maxWidth - titleW - sepW;
                          final fittedDetail = fitNoticeDetailAtWordBoundary(
                            text: detail,
                            maxWidth: detailRoom,
                            style: mergedDetail,
                            textScaler: scaler,
                            textDirection: direction,
                          );
                          if (fittedDetail != null) {
                            _cut =
                                fittedDetail !=
                                detail.trim().replaceAll(RegExp(r'\s+'), ' ');
                            return spoken(
                              Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(text: event.line),
                                    TextSpan(
                                      text: '$sep$fittedDetail',
                                      style: detailStyle,
                                    ),
                                  ],
                                ),
                                key: lineKey,
                                style: titleStyle,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.clip,
                              ),
                            );
                          }

                          // Not even the first whole word of detail fits: show
                          // title whole (or word-cut) and keep full detail on tap.
                          final fittedTitle = fitNoticeDetailAtWordBoundary(
                            text: event.line,
                            maxWidth: constraints.maxWidth,
                            style: mergedTitle,
                            textScaler: scaler,
                            textDirection: direction,
                          );
                          _cut = true;
                          return spoken(
                            Text(
                              fittedTitle ?? event.line,
                              key: lineKey,
                              maxLines: 1,
                              softWrap: false,
                              overflow: fittedTitle == null
                                  ? TextOverflow.ellipsis
                                  : TextOverflow.clip,
                              style: titleStyle,
                            ),
                          );
                        },
                      ),
                    ),
                    if (waiting > 0) ...[
                      const SizedBox(width: HermesSpace.x1),
                      ExcludeSemantics(
                        child: KeyedSubtree(
                          key: const ValueKey('island-waiting'),
                          child: Text(
                            '+$waiting',
                            maxLines: 1,
                            softWrap: false,
                            style: detailStyle,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );

          final row = Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Flexible(child: textZone),
              if (event.trailing case final trailing?) ...[
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    end: HermesSpace.x3,
                  ),
                  child: ExcludeSemantics(child: trailing),
                ),
              ],
              if (action != null)
                actionButton(
                  action,
                  key: action.key ?? widget.actionKey,
                  maxWidth: box.maxWidth.isFinite
                      ? math.max(HermesSize.tap, box.maxWidth * 0.45)
                      : 190,
                ),
              ?dismissControl,
            ],
          );

          // The drawn 30 dp capsule sits centred behind the transparent 48 dp
          // touch row, matching ChatStatusPill and the header capsules.
          return Stack(
            alignment: Alignment.center,
            children: [
              Positioned(
                left: 0,
                right: 0,
                child: DecoratedBox(
                  key: const ValueKey('hermes-notice-pill-surface'),
                  decoration: ShapeDecoration(
                    color: fill,
                    shape: StadiumBorder(side: BorderSide(color: borderColor)),
                  ),
                  child: SizedBox(height: drawnHeight),
                ),
              ),
              row,
            ],
          );
        },
      );
    }

    return Semantics(
      container: true,
      explicitChildNodes: true,
      onDismiss: dismiss,
      customSemanticsActions: dismiss == null
          ? null
          : {CustomSemanticsAction(label: dismissLabel): dismiss},
      child: GestureDetector(
        key: const ValueKey('island-event'),
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        onVerticalDragUpdate: (d) => _pulled += d.delta.dy,
        onVerticalDragEnd: _dragEnd,
        onVerticalDragCancel: () => _pulled = 0,
        child: body,
      ),
    );
  }
}

/// Compact accent pill button (24 dp height, full radius, 14 % accent fill)
/// inside [_SubtleNoticePill]: transparent >=48 dp touch target without
/// inflating the 30 dp drawn pill.
class _NoticePillAction extends StatelessWidget {
  const _NoticePillAction({
    required this.action,
    required this.style,
    required this.disabledColor,
    required this.onPressed,
    this.maxWidth = 190,
    this.whole = false,
    super.key,
  });

  final IslandAction action;
  final TextStyle style;
  final Color disabledColor;
  final VoidCallback? onPressed;
  final double maxWidth;
  final bool whole;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final enabled = onPressed != null;
    final inkStyle = enabled ? style : style.copyWith(color: disabledColor);
    final pillFill = enabled
        ? colors.accent.withValues(alpha: _noticeActionFillOpacity)
        : colors.textDisabled.withValues(alpha: 0.12);
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      label: action.label,
      excludeSemantics: true,
      onTap: onPressed,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onPressed,
          customBorder: const StadiumBorder(),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: HermesSize.tap,
              minHeight: HermesSize.tap,
              maxWidth: math.max(HermesSize.tap, maxWidth),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x1),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: DecoratedBox(
                  key: const ValueKey('hermes-notice-action-pill'),
                  decoration: ShapeDecoration(
                    color: pillFill,
                    shape: const StadiumBorder(),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: _noticeActionPillHeight,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: HermesSpace.gap,
                      ),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Text(
                          action.label,
                          maxLines: whole ? 3 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: inkStyle,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Quiet ✕ dismiss control inside [_SubtleNoticePill]: transparent 48×48 dp
/// touch target without inflating the 30 dp drawn pill.
class _NoticePillDismiss extends StatelessWidget {
  const _NoticePillDismiss({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onPressed,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: const ValueKey('island-event-dismiss'),
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: SizedBox.square(
            dimension: HermesSize.tap,
            child: Tooltip(
              message: label,
              child: Center(
                child: Icon(
                  HIcons.close_rounded,
                  size: HermesIcon.sm,
                  color: colors.textSecondary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Hoja de detalle de aviso (K2 variante A) ─────────────────────────────────

/// Opens a structured detail sheet ([HermesNoticeDetailSheet]) inside
/// [showHermesSurface] for notices with multi-item detail.
Future<void> showHermesNoticeDetail({
  required BuildContext context,
  required String title,
  required List<String> items,
  String? subtitle,
  IconData icon = HIcons.auto_awesome_rounded,
  String? copyText,
  Key surfaceKey = const ValueKey('hermes-notice-detail'),
  Key Function(int index)? itemKeyBuilder,
  double maxWidth = 560,
}) => showHermesSurface<void>(
  context: context,
  surfaceKey: surfaceKey,
  maxWidth: maxWidth,
  builder: (context) => HermesNoticeDetailSheet(
    title: title,
    subtitle: subtitle,
    icon: icon,
    items: items,
    copyText: copyText,
    itemKeyBuilder: itemKeyBuilder,
  ),
);

/// Structured detail body for opened notices (K2 variant A): header with
/// 30 dp accent-18 % icon circle + title + optional subtitle, subtle-filled
/// rows with success checkmark and inline code chips, and footer with
/// «Copiar» and «Cerrar» buttons.
class HermesNoticeDetailSheet extends StatelessWidget {
  const HermesNoticeDetailSheet({
    required this.title,
    required this.items,
    this.subtitle,
    this.icon = HIcons.auto_awesome_rounded,
    this.copyText,
    this.itemKeyBuilder,
    super.key,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final List<String> items;
  final String? copyText;
  final Key Function(int index)? itemKeyBuilder;

  static const double _iconCircleSize = 30;
  static const double _iconBgOpacity = 0.18;
  static const double _rowBgOpacity = 0.04;
  static const double _codeBgOpacity = 0.16;
  static const double _secondaryBtnOpacity = 0.07;
  static const double _primaryBtnOpacity = 0.20;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final chrome = HermesChrome.of(colors);
    final strings = _noticeStrings(context);
    final materialStrings = MaterialLocalizations.of(context);
    final copyLabel = strings?.commonCopy ?? materialStrings.copyButtonLabel;
    final closeLabel =
        strings?.commonClose ?? materialStrings.closeButtonTooltip;

    final iconFill = colors.accent.withValues(alpha: _iconBgOpacity);
    final iconGround = Color.alphaBlend(iconFill, chrome.opaque);
    final iconInk = ThemeContrast.adjustForContrast(
      colors.accent,
      [iconGround],
      minimum: 3.0,
    );

    final rowFill = colors.textPrimary.withValues(alpha: _rowBgOpacity);
    final rowGround = Color.alphaBlend(rowFill, chrome.opaque);
    final checkInk = ThemeContrast.adjustForContrast(
      colors.success,
      [rowGround],
      minimum: 3.0,
    );

    final codeFill = colors.accent.withValues(alpha: _codeBgOpacity);
    final codeGround = Color.alphaBlend(codeFill, rowGround);
    final codeInk = ThemeContrast.adjustForContrast(
      colors.accentText,
      [codeGround],
      minimum: 4.5,
    );

    final closeFill = colors.accent.withValues(alpha: _primaryBtnOpacity);
    final closeGround = Color.alphaBlend(closeFill, chrome.opaque);
    final closeInk = ThemeContrast.adjustForContrast(
      colors.accentText,
      [closeGround],
      minimum: 4.5,
    );

    final textToCopy =
        copyText ??
        [if (title.isNotEmpty) title, ...items].join('\n');

    void onCopy() {
      Clipboard.setData(ClipboardData(text: textToCopy));
      final copiedMsg = strings?.chaCopied;
      if (copiedMsg != null) {
        HermesNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(copiedMsg),
            duration: const Duration(seconds: 1),
          ),
          kind: HermesNoticeKind.success,
        );
      }
    }

    final scaler = MediaQuery.textScalerOf(context);
    final bigText =
        scaler.scale(HermesType.readingSize) / HermesType.readingSize > 1.3;

    final header = Row(
      key: const ValueKey('notice-detail-header'),
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox.square(
          key: const ValueKey('notice-detail-icon'),
          dimension: _iconCircleSize,
          child: DecoratedBox(
            decoration: BoxDecoration(shape: BoxShape.circle, color: iconFill),
            child: Center(
              child: Icon(icon, size: HermesIcon.sm, color: iconInk),
            ),
          ),
        ),
        const SizedBox(width: HermesSpace.gap),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: HermesType.reading.copyWith(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w600,
                    height: 1.25,
                  ),
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: HermesSpace.x1),
                Text(
                  subtitle!,
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                    height: 1.25,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );

    final itemWidgets = [
      for (final (index, rawItem) in items.indexed)
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x2),
          child: DecoratedBox(
            key:
                itemKeyBuilder?.call(index) ??
                ValueKey(('notice-detail-item', index)),
            decoration: BoxDecoration(
              color: rowFill,
              borderRadius: BorderRadius.circular(HermesRadius.row),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: HermesSpace.gap,
                vertical: HermesSpace.x2,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: HermesSpace.x1),
                    child: ExcludeSemantics(
                      child: Icon(
                        HIcons.check_rounded,
                        key: ValueKey(('notice-detail-check', index)),
                        size: HermesIcon.sm,
                        color: checkInk,
                      ),
                    ),
                  ),
                  const SizedBox(width: HermesSpace.gap),
                  Expanded(
                    child: _NoticeDetailItemText(
                      text: rawItem,
                      colors: colors,
                      codeFill: codeFill,
                      codeInk: codeInk,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
    ];

    final footer = Align(
      key: const ValueKey('notice-detail-footer'),
      alignment: AlignmentDirectional.centerEnd,
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: HermesSpace.x2,
        runSpacing: HermesSpace.x1,
        children: [
          _NoticeDetailFooterButton(
            key: const ValueKey('notice-detail-copy'),
            label: copyLabel,
            fill: colors.textPrimary.withValues(alpha: _secondaryBtnOpacity),
            ink: colors.textPrimary,
            onPressed: onCopy,
          ),
          _NoticeDetailFooterButton(
            key: const ValueKey('notice-detail-close'),
            label: closeLabel,
            fill: closeFill,
            ink: closeInk,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );

    if (bigText) {
      return SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(HermesSpace.x4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              if (itemWidgets.isNotEmpty) ...[
                const SizedBox(height: HermesSpace.x2),
                ...itemWidgets,
              ],
              const SizedBox(height: HermesSpace.x3),
              footer,
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(HermesSpace.x4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          if (itemWidgets.isNotEmpty) ...[
            const SizedBox(height: HermesSpace.x2),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: itemWidgets,
                ),
              ),
            ),
          ],
          const SizedBox(height: HermesSpace.x3),
          footer,
        ],
      ),
    );
  }
}

/// Parses one detail line into its primary text (with inline code chips for
/// `'...'` or `` `...` ``) and an optional secondary subtitle (`Heading: rest`
/// or trailing `(detail)`).
class _NoticeDetailItemText extends StatelessWidget {
  const _NoticeDetailItemText({
    required this.text,
    required this.colors,
    required this.codeFill,
    required this.codeInk,
  });

  final String text;
  final HermesThemeColors colors;
  final Color codeFill;
  final Color codeInk;

  static final RegExp _trailingParens = RegExp(r'^(.*?)\s+\(([^()]+)\)$');
  static final RegExp _inlineCode = RegExp(
    r"`([^`\s][^`]*?)`|'([A-Za-z0-9._/@:-]+)'",
  );

  (String, String?) _splitParts(String input) {
    final trimmed = input.trim();
    final paren = _trailingParens.firstMatch(trimmed);
    if (paren != null) {
      final head = paren.group(1)!.trim();
      final tail = paren.group(2)!.trim();
      if (head.isNotEmpty && tail.isNotEmpty) return (head, tail);
    }
    final colon = trimmed.indexOf(': ');
    if (colon > 0 && colon < trimmed.length - 2) {
      final head = trimmed.substring(0, colon).trim();
      final tail = trimmed.substring(colon + 2).trim();
      if (head.isNotEmpty && tail.isNotEmpty) return (head, tail);
    }
    return (trimmed, null);
  }

  Widget _buildMain(String mainText, TextStyle style) {
    final matches = _inlineCode.allMatches(mainText).toList();
    if (matches.isEmpty) {
      return Text(mainText, style: style);
    }
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final match in matches) {
      if (match.start > cursor) {
        spans.add(
          TextSpan(text: mainText.substring(cursor, match.start), style: style),
        );
      }
      final code = match.group(1) ?? match.group(2)!;
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: DecoratedBox(
            key: const ValueKey('notice-detail-code-chip'),
            decoration: BoxDecoration(
              color: codeFill,
              borderRadius: BorderRadius.circular(HermesRadius.chip),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x2),
              child: Text(
                code,
                style: HermesType.mono.copyWith(
                  fontSize: HermesType.sectionSize,
                  color: codeInk,
                  height: 1.35,
                ),
              ),
            ),
          ),
        ),
      );
      cursor = match.end;
    }
    if (cursor < mainText.length) {
      spans.add(TextSpan(text: mainText.substring(cursor), style: style));
    }
    return Text.rich(TextSpan(style: style, children: spans));
  }

  @override
  Widget build(BuildContext context) {
    final (mainText, subText) = _splitParts(text);
    final mainStyle = HermesType.value.copyWith(
      color: colors.textPrimary,
      height: 1.35,
    );
    final subStyle = HermesType.support.copyWith(
      color: colors.textSecondary,
      height: 1.3,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildMain(mainText, mainStyle),
        if (subText != null) ...[
          const SizedBox(height: HermesSpace.x1),
          Text(subText, style: subStyle),
        ],
      ],
    );
  }
}

class _NoticeDetailFooterButton extends StatelessWidget {
  const _NoticeDetailFooterButton({
    required this.label,
    required this.fill,
    required this.ink,
    required this.onPressed,
    super.key,
  });

  final String label;
  final Color fill;
  final Color ink;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    label: label,
    excludeSemantics: true,
    onTap: onPressed,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onPressed,
        customBorder: const StadiumBorder(),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: HermesSize.tap,
            minHeight: HermesSize.tap,
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: fill,
                shape: const StadiumBorder(),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: HermesSpace.x8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: HermesSpace.rowH,
                  ),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.value.copyWith(
                        color: ink,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
