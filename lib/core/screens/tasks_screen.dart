// Kanban de Hermes — board del agente (local o remoto), no almacenamiento local.
//
// Todo tira del agente: las columnas, tarjetas y cambios en vivo provienen del
// plugin Kanban del dashboard (/api/plugins/kanban/) vía [KanbanClient]. El
// tablero antiguo en SharedPreferences se ha retirado; esta pantalla requiere
// una conexión activa (el drawer la deshabilita sin instancia).
//
// Sin dependencias nuevas — drag & drop con LongPressDraggable + DragTarget;
// tiempo real con dart:io WebSocket dentro de KanbanClient.
import '../services/screen_read_timing.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../widgets/ssh_gateway_unavailable_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/app_localizations.dart';
import '../../main.dart';
import '../models/agent_profile.dart';
import '../models/connection.dart';
import '../models/dock_config.dart' show DockItemId;
import '../models/kanban.dart';
import '../models/kanban_orchestration.dart';
import '../services/kanban_client.dart';
import '../services/kanban_watch_board.dart';
import '../services/screen_snapshots.dart';
import '../services/launcher_widget_tasks.dart';
import '../services/connection_manager.dart'
    show ConnectionManager, DashboardHttpException;
import '../home/home_feed_cache.dart';
import '../models/session.dart' show Session;
import '../design/content.dart' show HermesLogPage, HermesToggleRow;
import '../design/edges.dart'
    show HermesBottomFade, HermesOpenTopClip, HermesStickyControls;
import '../design/floating.dart' show HermesFloatingIconButton;
import '../design/modal.dart'
    show
        HermesAction,
        HermesDialogAction,
        HermesDialogActionStyle,
        HermesMenuButton,
        HermesModelChoice,
        HermesModelGroup,
        hermesOriginOf,
        showHermesDialog,
        showHermesMenu,
        showHermesModelPicker;
import '../theme/app_theme.dart';
import '../theme/hermes_tokens.dart';
import '../utils/api_error.dart';
import '../utils/relative_time.dart';
import '../widgets/dock_anchored_popover.dart';
import '../widgets/general_dock_shell.dart';
import '../widgets/dock_scroll_clearance.dart';
import '../widgets/hermes_app_bar.dart';
import '../widgets/hermes_reasoning_pill.dart';
import '../widgets/hermes_notice.dart';
import '../widgets/form_page.dart';
import '../widgets/hermes_premium_ui.dart';
import '../widgets/hermes_ui.dart' show HermesField;
import '../widgets/kanban_card.dart';
import '../widgets/kanban_column_header.dart';
import '../widgets/kanban_empty_state.dart';
import '../widgets/kanban_header_row.dart';
import '../widgets/kanban_selection_bar.dart';
import '../widgets/kanban_skin_style.dart';
import '../widgets/kanban_task_detail_surface.dart';
import '../widgets/save_to_device_feedback.dart' show saveBytesToDevice;
import 'lock_screen.dart';
import '../widgets/console_loader.dart';
import '../feedback/feedback_policy.dart';

/// Las dos formas de mirar el mismo board: bandeja agrupada (una columna,
/// prioriza atención) o tablero por columnas (para arrastrar entre estados).
/// "Consola" del mockup no es una tercera pestaña: en el diseño real es el
/// selector de tablero que ya existe en la AppBar (icono de Kanban), así que
/// no se reproduce aquí para no duplicar esa función con otro aspecto.
enum _TasksView { list, board }

class TasksScreen extends StatefulWidget {
  final SavedConnection connection;
  final KanbanClient? clientOverride;
  final Stream<KanbanEvent>? eventStreamOverride;
  final String? initialBoard;
  final String? initialTaskId;
  final String? initialAssignee;

  /// Cuando no es null, envuelve esta pantalla con [GeneralDockShell] (mismo
  /// dock flotante de Ajustes/Sesiones), con el "+" contextual abriendo una
  /// creación rápida anclada al propio botón. Null en call sites sin un
  /// `ConnectionManager` a mano (p.ej. dentro de una conversación abierta):
  /// la pantalla funciona igual, solo sin el dock.
  final ConnectionManager? connManager;

  const TasksScreen({
    required this.connection,
    this.connManager,
    this.clientOverride,
    this.eventStreamOverride,
    this.initialBoard,
    this.initialTaskId,
    this.initialAssignee,
    super.key,
  });

  @override
  State<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends State<TasksScreen> with WidgetsBindingObserver {
  late final KanbanClient _client;
  KanbanBoard? _board;

  /// [_board] came from the phone ([HomeFeedCache.keptTasks]) and no read
  /// of this opening has confirmed it yet.
  bool _boardFromKept = false;
  bool _loading = true;
  String? _error;
  String _searchQuery = '';
  KanbanMobileGroup? _taskFilter;
  String? _assigneeFilter;
  bool _includeArchived = false;
  _TasksView _view = _TasksView.list;

  // Piel nueva del Kanban (ajuste interno, activada por defecto) y selección
  // múltiple de la barra de acciones masivas.
  bool _newSkin = true;
  bool _selecting = false;
  final Set<String> _selectedIds = <String>{};

  List<KanbanBoardRef> _boards = const [];
  late String? _selectedBoard;
  bool _watchedBoardRestored = false;
  bool _boardCapabilityChecked = false;
  bool _initialTaskOpened = false;

  StreamSubscription<KanbanEvent>? _eventsSub;
  Timer? _refreshDebounce;
  Timer? _reconnectTimer;
  bool _disposed = false;
  int _readGeneration = 0;

  // Backoff de reconexión del WS (3s→60s). Sin esto, con el dashboard caído
  // la pantalla reintentaba cada 3s para siempre (reload + ticket + connect
  // con la radio despierta), incluso con la app en background (spec 028).
  Duration _reconnectDelay = const Duration(seconds: 3);
  bool _paused = false;

  // Perfiles asignables (quién EJECUTA la tarea). Se cargan una vez al abrir
  // la pantalla; el formulario los ofrece para que la tarea sea ejecutable.
  List<AgentProfile> _profiles = const [];

  @override
  void initState() {
    super.initState();
    // `[lecturas]`: every way in (menu, Home cards, dock, notifications,
    // a restored tab) starts this screen's load; the menu's mark is reused.
    ScreenReadTiming.opened('kanban', owner: this);
    _selectedBoard = widget.initialBoard;
    _assigneeFilter = switch (widget.initialAssignee?.trim()) {
      final value? when value.isNotEmpty => value,
      _ => null,
    };
    _client = widget.clientOverride ?? KanbanClient(widget.connection);
    if (widget.connection.sshGateway) return;
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadSkin());
    final seeded = _seedFromFeedCache();
    _load(quiet: seeded).whenComplete(() {
      if (mounted) {
        _subscribeEvents();
        _scheduleInitialTaskOpen();
      }
    });
  }

  void _scheduleInitialTaskOpen() {
    final taskId = widget.initialTaskId?.trim();
    if (_initialTaskOpened || taskId == null || taskId.isEmpty) return;
    _initialTaskOpened = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        KanbanTask? task;
        for (final column in _board?.columns ?? const <KanbanColumn>[]) {
          for (final candidate in column.tasks) {
            if (candidate.id == taskId) {
              task = candidate;
              break;
            }
          }
          if (task != null) break;
        }
        task ??= await _client.getTask(taskId, board: _selectedBoard);
        if (mounted) await _openTaskSheet(task);
      } catch (error) {
        if (mounted) _snack(_humanError(error));
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Los Timer de Dart SIGUEN disparando con la app pausada (solo los
    // Tickers vsync se congelan): sin esto, el bucle de reconexión seguía
    // gastando red y batería en background.
    switch (state) {
      case AppLifecycleState.resumed:
        if (_paused) {
          _paused = false;
          _reconnectDelay = const Duration(seconds: 3);
          _silentReload().whenComplete(() {
            if (!_disposed && !_paused) _subscribeEvents();
          });
        }
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _paused = true;
        _reconnectTimer?.cancel();
        _eventsSub?.cancel();
        _eventsSub = null;
    }
  }

  /// Carga perezosa de perfiles. NO se hace en paralelo con el board: el
  /// dashboard inicia sesión por cookie y dos peticiones concurrentes con la
  /// cookie aún vacía disparan dos logins que se pisan (uno gana, el otro
  /// cae con 401) → la lista de perfiles quedaba vacía. Se llama tras el
  /// board (cookie ya establecida) y como red de seguridad al abrir el form.
  Future<void> _ensureProfiles() async {
    if (_profiles.isNotEmpty) return;
    final profiles = await _client.getProfiles();
    if (!mounted) return;
    setState(() => _profiles = profiles);
  }

  /// Perfil sugerido por defecto al crear: el del gateway activo, si no el
  /// `default`, si no el primero. Vacío si no hay perfiles (degrada a anotación).
  String _defaultAssignee() {
    final contextual = widget.initialAssignee?.trim() ?? '';
    if (contextual.isNotEmpty) return contextual;
    if (_profiles.isEmpty) return '';
    final running = _profiles.where((p) => p.gatewayRunning);
    if (running.isNotEmpty) return running.first.name;
    final def = _profiles.where((p) => p.isDefault);
    if (def.isNotEmpty) return def.first.name;
    return _profiles.first.name;
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _refreshDebounce?.cancel();
    _reconnectTimer?.cancel();
    _eventsSub?.cancel();
    _client.close();
    super.dispose();
  }

  // Both visible and silent reads share publication authority. A late result
  // must not overwrite a newer board, error, loading state or selection.
  bool _ownsRead(int generation, String? board, bool includeArchived) =>
      mounted &&
      !_disposed &&
      generation == _readGeneration &&
      board == _selectedBoard &&
      includeArchived == _includeArchived;

  /// The board Home (or this screen) read last of the watched board paints
  /// at once and the first read refreshes it behind (the owner, 8 dic: a
  /// spinner on every opening). Desktop paints its react-query cache, kept
  /// warm by its status-bar pill under the same key
  /// (apps/desktop/src/plugins/kanban/plugin.tsx:41-51), and shows its
  /// loader only without board data (plugins/kanban/board.tsx:1394-1397).
  ///
  /// Else the board kept on the phone (after a relaunch too): at once when
  /// this process already holds it, else as soon as the phone gives it
  /// while this opening still shows its loader.
  bool _seedFromFeedCache() {
    final manager = widget.connManager;
    if (manager == null || _selectedBoard != null) return false;
    final watched = KanbanWatchBoard.read(manager.prefs, widget.connection.id);
    final cached = HomeFeedCache.shared.tasks(_feedScope(manager));
    if (cached != null && cached.boardId == watched) {
      _seed(watched, cached);
      return true;
    }
    final owner = Session.profileOwner(
      manager.activeProfileFor(widget.connection.id),
    );
    final scope = HomeFeedCache.keptTasksScope(watched);
    final kept = ScreenSnapshots.peek(
      HomeFeedCache.keptTasks,
      widget.connection,
      owner,
      scope: scope,
    );
    if (kept != null && kept.boardId == watched) {
      _seed(watched, kept);
      _boardFromKept = true;
      return true;
    }
    final generation = _readGeneration;
    unawaited(
      ScreenSnapshots.load(
        HomeFeedCache.keptTasks,
        widget.connection,
        owner,
        scope: scope,
      ).then((kept) {
        if (kept == null ||
            kept.boardId != watched ||
            !mounted ||
            _disposed ||
            // The first read (or another one) is past its start: only it
            // paints now.
            _readGeneration > generation + 1 ||
            !_loading ||
            _board != null ||
            _error != null ||
            _selectedBoard != watched ||
            _includeArchived ||
            Session.profileOwner(
                  manager.activeProfileFor(widget.connection.id),
                ) !=
                owner) {
          return;
        }
        setState(() {
          _board = kept;
          _boardFromKept = true;
          _loading = false;
        });
      }),
    );
    return false;
  }

  void _seed(String? watched, KanbanBoard board) {
    _selectedBoard = watched;
    _watchedBoardRestored = true;
    _board = board;
    _loading = false;
  }

  /// The key Home keeps the watched board under in [HomeFeedCache].
  String _feedScope(ConnectionManager manager) => HomeFeedCache.scopeOf(
    widget.connection.id,
    Session.profileOwner(manager.activeProfileFor(widget.connection.id)),
  );

  /// The next opening (and Home) paint [board] at once: the watched one,
  /// read as Home reads it (no archived tasks).
  void _rememberBoard(
    KanbanBoard board,
    String? selectedBoard,
    bool includeArchived,
  ) {
    final manager = widget.connManager;
    if (manager != null &&
        !includeArchived &&
        selectedBoard ==
            KanbanWatchBoard.read(manager.prefs, widget.connection.id)) {
      HomeFeedCache.shared.putTasks(_feedScope(manager), board);
      // ...after a relaunch too.
      ScreenSnapshots.save(
        HomeFeedCache.keptTasks,
        widget.connection,
        manager.activeProfileFor(widget.connection.id),
        board,
        scope: HomeFeedCache.keptTasksScope(selectedBoard),
      );
    }
  }

  /// With [quiet] (a board already painted from the cache) no spinner is
  /// shown while it is read.
  Future<void> _load({bool quiet = false}) async {
    if (_disposed || !mounted) return;
    final generation = ++_readGeneration;
    if (!quiet && !_loading) setState(() => _loading = true);
    await _restoreWatchedBoard();
    if (!mounted || _disposed || generation != _readGeneration) return;
    final selectedBoard = _selectedBoard;
    final includeArchived = _includeArchived;
    try {
      final board = await _client.getBoard(
        includeArchived: includeArchived,
        board: selectedBoard,
      );
      if (!_ownsRead(generation, selectedBoard, includeArchived)) return;
      _offerToLauncherWidget(board);
      _rememberBoard(board, selectedBoard, includeArchived);
      setState(() {
        _board = board;
        _boardFromKept = false;
        _error = null;
        _loading = false;
      });
      // Cookie ya establecida por getBoard: descubrir capacidades y perfiles
      // secuencialmente para no disparar logins paralelos que se pisen.
      await _discoverBoards(generation);
      if (!mounted || _disposed || generation != _readGeneration) return;
      await _ensureProfiles();
    } catch (e) {
      if (!_ownsRead(generation, selectedBoard, includeArchived)) return;
      // A board painted from the cache is not proof the server answers: a
      // failed first read shows its error (and its retry), as before.
      setState(() {
        // A board kept on the phone carries only what its cards paint: it
        // does not stay behind the error.
        if (_boardFromKept) _board = null;
        _boardFromKept = false;
        _error = _humanError(e);
        _loading = false;
      });
    }
  }

  /// Opens on the board picked last (the one background notifications
  /// watch) unless the caller asked for a specific board.
  /// The Tareas launcher widget shows this same board (no request of its
  /// own).
  void _offerToLauncherWidget(KanbanBoard board) {
    unawaited(
      LauncherWidgetTasksPublisher.instance.offer(
        connectionId: widget.connection.id,
        tasks: [for (final column in board.columns) ...column.tasks],
      ),
    );
  }

  Future<void> _restoreWatchedBoard() async {
    if (_watchedBoardRestored) return;
    _watchedBoardRestored = true;
    if (_selectedBoard != null) return;
    try {
      // Bounded: a preferences store that never answers must not keep the
      // board from loading.
      final prefs = await SharedPreferences.getInstance().timeout(
        const Duration(seconds: 1),
      );
      _selectedBoard ??= KanbanWatchBoard.read(prefs, widget.connection.id);
    } catch (_) {
      // Without preferences the server's current board is the default.
    }
  }

  Future<void> _rememberWatchedBoard(String slug) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await KanbanWatchBoard.write(prefs, widget.connection.id, slug);
    } catch (_) {
      // Best effort: the board still opens; notifications keep the old one.
    }
  }

  Future<void> _discoverBoards(int generation) async {
    if (_boardCapabilityChecked) return;
    try {
      final catalog = await _client.getBoardsIfSupported();
      if (!mounted || _disposed || generation != _readGeneration) return;
      if (catalog == null) {
        _boardCapabilityChecked = true;
        return;
      }
      final requested = _selectedBoard;
      final selected =
          requested != null &&
              catalog.boards.any((board) => board.slug == requested)
          ? requested
          : catalog.current ?? catalog.boards.first.slug;
      setState(() {
        _boards = catalog.boards;
        _selectedBoard = selected;
        _boardCapabilityChecked = true;
      });
    } catch (_) {
      // No degrada el tablero base por una capacidad opcional. Un refresh
      // manual vuelve a sondear si el fallo fue transitorio.
    }
  }

  void _subscribeEvents() {
    _eventsSub?.cancel();
    final stream =
        widget.eventStreamOverride ??
        _client.events(
          since: _board?.latestEventId ?? 0,
          board: _selectedBoard,
        );
    _eventsSub = stream.listen(
      (_) {
        // Señal de vida: el próximo corte reintenta rápido otra vez.
        _reconnectDelay = const Duration(seconds: 3);
        _scheduleRefresh();
      },
      onError: (_) => _scheduleReconnect(),
      onDone: _scheduleReconnect,
      cancelOnError: true,
    );
  }

  /// Reabre el WS si se cae (ticket de un solo uso caducado, red, etc.) para
  /// que el board siga actualizándose solo. Refresca una vez al reconectar por
  /// si nos perdimos algún evento mientras estábamos desconectados.
  void _scheduleReconnect() {
    if (_disposed || _paused) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(_reconnectDelay, () {
      if (_disposed || _paused) return;
      _silentReload().whenComplete(() {
        if (!_disposed && !_paused) _subscribeEvents();
      });
    });
    // Duplica hasta 60s; se rearma a 3s cuando el stream vuelve a dar señal
    // de vida (evento recibido) o al volver de background.
    final next = _reconnectDelay * 2;
    _reconnectDelay = next > const Duration(seconds: 60)
        ? const Duration(seconds: 60)
        : next;
  }

  // Agrupa ráfagas de eventos en un solo refresco del board.
  void _scheduleRefresh() {
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 450), () {
      if (!_disposed) _silentReload();
    });
  }

  Future<void> _silentReload() async {
    if (_disposed || !mounted) return;
    final generation = ++_readGeneration;
    final selectedBoard = _selectedBoard;
    final includeArchived = _includeArchived;
    try {
      final board = await _client.getBoard(
        includeArchived: includeArchived,
        board: selectedBoard,
      );
      if (!_ownsRead(generation, selectedBoard, includeArchived)) return;
      _offerToLauncherWidget(board);
      _rememberBoard(board, selectedBoard, includeArchived);
      setState(() {
        _board = board;
        _boardFromKept = false;
        _error = null;
        _loading = false;
      });
    } catch (_) {
      // Mantiene el board actual si un refresco puntual falla.
      if (_ownsRead(generation, selectedBoard, includeArchived) && _loading) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _move(KanbanTask task, String toStatus) async {
    if (task.status == toStatus || _boardFromKept) return;
    if (!kKanbanMovableStatuses.contains(toStatus)) {
      _snack(
        Strings.of(context).kanbanManagedByAgent(kanbanColumnLabel(toStatus)),
      );
      return;
    }
    // Optimista: mueve la tarjeta en memoria y confirma contra el agente.
    final previous = _board;
    setState(() => _board = _withMovedTask(_board, task, toStatus));
    try {
      await _client.moveTask(task.id, toStatus, board: _selectedBoard);
      _scheduleRefresh();
    } catch (e) {
      if (!mounted) return;
      setState(() => _board = previous);
      _snack(_humanError(e));
    }
  }

  KanbanBoard? _withMovedTask(
    KanbanBoard? board,
    KanbanTask task,
    String toStatus,
  ) {
    if (board == null) return board;
    final cols = <KanbanColumn>[];
    for (final c in board.columns) {
      final filtered = c.tasks.where((t) => t.id != task.id).toList();
      if (c.name == toStatus) {
        filtered.insert(0, task.copyWith(status: toStatus));
      }
      cols.add(KanbanColumn(name: c.name, tasks: filtered));
    }
    return KanbanBoard(columns: cols, latestEventId: board.latestEventId);
  }

  Future<void> _delete(KanbanTask task) async {
    try {
      await _client.deleteTask(task.id, board: _selectedBoard);
      if (!mounted) return;
      _scheduleRefresh();
    } catch (e) {
      if (!mounted) return;
      _snack(_humanError(e));
    }
  }

  /// Limpia la sección "Hechas": archiva (no borra) cada tarea hecha. El
  /// historial sigue en el servidor; solo desaparecen del tablero.
  Future<void> _confirmClearDone(List<KanbanTask> done) async {
    if (done.isEmpty || _boardFromKept) return;
    final s = Strings.of(context);
    final ok = await showHermesDialog<bool>(
      context: context,
      title: s.kanbanClearDoneTitle,
      message: s.kanbanClearDoneConfirm(done.length),
      actions: [
        HermesDialogAction(
          label: s.kanbanCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('kanban-clear-done-confirm'),
          label: s.kanbanClearDone,
          value: true,
        ),
      ],
    );
    if (ok != true) return;
    if (!await _verifyAppLock(s.kanbanClearDoneTitle) || !mounted) return;
    try {
      try {
        final result = await _client.bulkUpdate(
          done.map((task) => task.id),
          archive: true,
          board: _selectedBoard,
        );
        if (result.failed.isNotEmpty) {
          if (!mounted) return;
          final copy = _Kanban020Copy.forContext(context);
          await _showBulkFailures(result, copy);
          if (!mounted) return;
          _scheduleRefresh();
          return;
        }
      } on DashboardHttpException catch (error) {
        if (error.statusCode != 404 && error.statusCode != 405) rethrow;
        // Legacy seguro: una ruta inexistente no pudo aplicar cambios. Solo en
        // ese caso se conserva el archivo secuencial anterior.
        for (final task in done) {
          await _client.archiveTask(task.id, board: _selectedBoard);
        }
      }
      if (!mounted) return;
      _snack(s.kanbanCleared, FeedbackKind.routine);
      _scheduleRefresh();
    } catch (e) {
      if (!mounted) return;
      _snack(_humanError(e));
    }
  }

  /// El endpoint bulk es deliberadamente parcial: un 200 no implica que todas
  /// las tarjetas se hayan archivado. Muestra cada fallo en vez de reducirlo a
  /// un contador que obligaría al usuario a adivinar qué tarea sigue pendiente.
  Future<void> _showBulkFailures(
    KanbanBulkResult result,
    _Kanban020Copy copy,
  ) async {
    final colors = Theme.of(context).hermes;
    await showHermesFloatingSurface<void>(
      context: context,
      surfaceKey: const ValueKey('kanban-bulk-partial-surface'),
      maxWidth: 540,
      maxHeightFactor: 0.72,
      builder: (_) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 22),
        children: [
          Text(
            copy.bulkPartialTitle,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            copy.bulkPartial(result.succeeded.length, result.failed.length),
            style: TextStyle(
              fontSize: HermesType.supportSize,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: 14),
          for (final failure in result.failed)
            Container(
              key: ValueKey('kanban-bulk-failure-${failure.id}'),
              margin: const EdgeInsets.only(bottom: HermesSpace.x2),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: colors.error.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colors.error.withValues(alpha: 0.32)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    failure.id,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: HermesType.captionSize,
                      fontWeight: FontWeight.w700,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    failure.error?.trim().isNotEmpty == true
                        ? failure.error!
                        : copy.actionUnavailable,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _create(
    String title,
    String? body,
    String? priority,
    String? assignee,
    _KanbanModelChoice? model,
    String? reasoningEffort,
  ) async {
    try {
      await _client.createTask(
        title: title,
        body: body,
        priority: priority,
        assignee: assignee,
        board: _selectedBoard,
        modelOverride: model?.model,
        providerOverride: model?.provider,
        reasoningEffort: reasoningEffort,
      );
      if (!mounted) return;
      _scheduleRefresh();
    } catch (e) {
      if (!mounted) return;
      _snack(_humanError(e));
    }
  }

  Future<void> _update(
    String id,
    String title,
    String? body,
    String? priority,
    String? assignee,
  ) async {
    try {
      await _client.updateTask(
        id,
        title: title,
        body: body,
        priority: priority,
        assignee: assignee,
        board: _selectedBoard,
      );
      if (!mounted) return;
      _scheduleRefresh();
    } catch (e) {
      if (!mounted) return;
      _snack(_humanError(e));
    }
  }

  void _snack(String msg, [FeedbackKind kind = FeedbackKind.error]) {
    if (!mounted) return;
    if (FeedbackPolicy.isVisual(kind)) {
      HermesNotice.of(context).clearSnackBars();
    }
    AppFeedback.notify(context, kind, msg);
  }

  String _humanError(Object e) {
    final s = localizedApiError(Strings.of(context), humanizeApiError(e));
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  /// Las operaciones de recuperación, borrado y configuración cambian estado
  /// persistente del servidor. Si el usuario activó App Lock, se vuelven a
  /// verificar justo antes de la red para que un diálogo dejado abierto no
  /// pueda confirmar una mutación después de que la app haya quedado bloqueada.
  Future<bool> _verifyAppLock(String reason) async {
    if (!mounted || widget.connection.readOnly) return false;
    final lock = context.findAncestorStateOfType<HermesAppState>()?.appLock;
    if (lock == null || !lock.enabled) return true;
    final verified = await LockScreen.verify(context, lock, reason: reason);
    return verified && mounted;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    if (widget.connection.sshGateway) {
      return SshGatewayUnavailablePage(title: s.kanbanTitle);
    }
    return Scaffold(
      backgroundColor: colors.background,
      appBar: HermesAppBar(
        title: Text(
          s.kanbanTitle,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 15,
            letterSpacing: 1,
          ),
        ),
        actions: [
          // This screen's own way to add a task lives up here, with the
          // dock on, off or hidden (the dock's "+" is a new chat). It comes
          // first so it is the one that stays when the rest go behind "more".
          if (!_newSkin &&
              _board != null &&
              _error == null &&
              !widget.connection.readOnly &&
              _taskFilter != KanbanMobileGroup.archived)
            IconButton(
              key: const ValueKey('kanban-create'),
              tooltip: s.kanbanNewTask,
              icon: const Icon(HIcons.add_rounded),
              onPressed: () => _openTaskForm(),
            ),
          if (!_newSkin && _boards.length > 1)
            HermesMenuButton<String>(
              key: const ValueKey('kanban-board-selector'),
              tooltip: s.kanbanBoardLabel,
              onSelected: _selectBoard,
              icon: const Icon(HIcons.view_kanban_outlined),
              actions: (context) => [
                for (final board in _boards)
                  HermesAction(
                    value: board.slug,
                    label: board.name,
                    selected: board.slug == _selectedBoard,
                  ),
              ],
            ),
          IconButton(
            tooltip: s.kanbanHelpTooltip,
            icon: const Icon(HIcons.help_outline_rounded),
            onPressed: _showHelp,
          ),
          IconButton(
            tooltip: s.kanbanRefresh,
            icon: const Icon(HIcons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _wrapWithDock(
        (bottomClearance) => _buildBody(colors, bottomClearance),
      ),
    );
  }

  Widget _wrapWithDock(Widget Function(double) buildBody) {
    final connManager = widget.connManager;
    if (connManager == null) return buildBody(0);
    return GeneralDockShell(
      connection: widget.connection,
      connManager: connManager,
      onCreateAnchored: widget.connection.readOnly
          ? null
          : _showAnchoredQuickCreate,
      currentDestination: DockItemId.tasks,
      bodyBuilder: (_, bottomClearance) => buildBody(bottomClearance),
    );
  }

  bool get _hasActiveFilters =>
      _searchQuery.trim().isNotEmpty ||
      _taskFilter != null ||
      _assigneeFilter != null;

  Future<void> _selectBoard(String slug) async {
    if (slug == _selectedBoard) return;
    _refreshDebounce?.cancel();
    _eventsSub?.cancel();
    _eventsSub = null;
    setState(() {
      _selectedBoard = slug;
      _board = null;
      _loading = true;
      _error = null;
      _searchQuery = '';
      _taskFilter = null;
      _includeArchived = false;
      _selectedIds.clear();
    });
    unawaited(_rememberWatchedBoard(slug));
    await _load();
    if (mounted) _subscribeEvents();
  }

  Future<void> _openFilters() async {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final queryCtrl = TextEditingController(text: _searchQuery);
    final selected = await showHermesFloatingSurface<String>(
      context: context,
      surfaceKey: const ValueKey('kanban-filter-surface'),
      maxWidth: 560,
      builder: (sheetCtx) => DisposeControllersOnUnmount(
        controllers: [queryCtrl],
        child: StatefulBuilder(
          builder: (sheetCtx, setSheet) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, HermesSpace.x6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.kanbanFilterTitle,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  key: const ValueKey('kanban-search-field'),
                  controller: queryCtrl,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    labelText: s.kanbanSearch,
                    prefixIcon: const Icon(HIcons.search_rounded),
                    suffixIcon: queryCtrl.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: s.kanbanClearFilters,
                            onPressed: () {
                              queryCtrl.clear();
                              setState(() => _searchQuery = '');
                              setSheet(() {});
                            },
                            icon: const Icon(HIcons.close_rounded),
                          ),
                  ),
                  onChanged: (value) {
                    setState(() => _searchQuery = value);
                    setSheet(() {});
                  },
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _filterChip(
                      sheetCtx,
                      key: 'all',
                      label: s.kanbanFilterAll,
                      selected: _taskFilter == null,
                    ),
                    for (final group in KanbanMobileGroup.values)
                      _filterChip(
                        sheetCtx,
                        key: group.name,
                        label: _filterLabel(s, group),
                        selected: _taskFilter == group,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (selected == null || !mounted) return;
    await _applyTaskFilter(selected);
  }

  Widget _filterChip(
    BuildContext sheetCtx, {
    required String key,
    required String label,
    required bool selected,
  }) {
    return FilterChip(
      key: ValueKey('kanban-filter-$key'),
      selected: selected,
      label: Text(label),
      onSelected: (_) => Navigator.of(sheetCtx).pop(key),
    );
  }

  Future<void> _applyTaskFilter(String value) async {
    final filter = value == 'all'
        ? null
        : KanbanMobileGroup.values
              .where((candidate) => candidate.name == value)
              .firstOrNull;
    final needsArchiveFetch =
        filter == KanbanMobileGroup.archived && !_includeArchived;
    final leavingArchive =
        _includeArchived && filter != KanbanMobileGroup.archived;
    if (leavingArchive) ++_readGeneration;
    setState(() {
      _taskFilter = filter;
      _includeArchived = filter == KanbanMobileGroup.archived;
      if (leavingArchive) _loading = false;
    });
    if (needsArchiveFetch) await _load();
  }

  void _clearFilters() {
    setState(() {
      _searchQuery = '';
      _taskFilter = null;
      _assigneeFilter = null;
      _includeArchived = false;
    });
  }

  String _filterLabel(Strings s, KanbanMobileGroup group) {
    switch (group) {
      case KanbanMobileGroup.attention:
        return s.kanbanGroupAttention;
      case KanbanMobileGroup.working:
        return s.kanbanGroupWorking;
      case KanbanMobileGroup.queued:
        return s.kanbanGroupQueued;
      case KanbanMobileGroup.notes:
        return s.kanbanGroupNotes;
      case KanbanMobileGroup.done:
        return s.kanbanGroupDone;
      case KanbanMobileGroup.archived:
        return s.kanbanFilterArchived;
    }
  }

  /// Hoja de ayuda: explica el modelo del tablero (tarea + perfil → el agente
  /// la ejecuta). Resuelve el "no sé sacarle partido / no entiendo cómo está
  /// distribuido": el problema era de comprensión, no solo de diseño.
  Future<void> _showHelp() async {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    KanbanOrchestration? orchestration;
    List<AgentProfile> profiles = _profiles;
    try {
      orchestration = await _client.getOrchestration();
    } catch (_) {
      orchestration = null;
    }
    try {
      profiles = await _client.getProfilesAuthoritative();
    } catch (_) {
      // Keep the already loaded roster; help itself remains available.
    }
    if (!mounted) return;
    await showHermesFloatingSurface<void>(
      context: context,
      surfaceKey: const ValueKey('kanban-help-surface'),
      maxWidth: 560,
      builder: (sheetCtx) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.x5,
          18,
          HermesSpace.x5,
          HermesSpace.x6,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  HIcons.dashboard_customize_outlined,
                  size: 20,
                  color: colors.accent,
                ),
                const SizedBox(width: 8),
                Text(
                  s.kanbanHelpTitle,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              s.kanbanHelpBody,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.5,
                color: colors.textSecondary,
              ),
            ),
            if (orchestration != null) ...[
              const SizedBox(height: 14),
              HermesListRow(
                key: const ValueKey('kanban-orchestration-row'),
                icon: HIcons.account_tree_outlined,
                title: s.kanbanOrchestrationTitle,
                subtitle: s.kanbanOrchestrationSubtitle,
                onTap: () =>
                    unawaited(_showOrchestration(orchestration!, profiles)),
              ),
            ],
            const SizedBox(height: HermesSpace.x3),
            StatefulBuilder(
              builder: (_, setSheet) => HermesToggleRow(
                key: const ValueKey('kanban-skin-toggle'),
                switchKey: const ValueKey('kanban-skin-switch'),
                title: s.kanbanSkinSettingTitle,
                subtitle: s.kanbanSkinSettingSubtitle,
                value: _newSkin,
                onChanged: (value) {
                  unawaited(_setSkin(value));
                  setSheet(() {});
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showOrchestration(
    KanbanOrchestration initial,
    List<AgentProfile> profiles,
  ) async {
    final s = Strings.of(context);
    final readOnly = widget.connection.readOnly;
    var state = initial;
    final baselines = {
      for (final profile in profiles) profile.name: profile.description.trim(),
    };
    final controllers = {
      for (final profile in profiles)
        profile.name: TextEditingController(text: profile.description),
    };
    final busy = <String>{};
    // Every PUT answers with the whole orchestration, so writes to different
    // fields run one at a time: an older reply landing after a newer one
    // would otherwise revert the newer field on screen.
    Future<void> writes = Future<void>.value();

    await showHermesFloatingSurface<void>(
      context: context,
      surfaceKey: const ValueKey('kanban-orchestration-surface'),
      maxWidth: 620,
      maxHeightFactor: 0.9,
      builder: (sheetCtx) => DisposeControllersOnUnmount(
        controllers: controllers.values.toList(growable: false),
        child: StatefulBuilder(
          builder: (sheetCtx, setSheet) {
            Future<void> runWrite(
              String field,
              Future<KanbanOrchestration> Function() write,
            ) async {
              try {
                final next = await write();
                if (sheetCtx.mounted) setSheet(() => state = next);
              } on DashboardHttpException catch (error) {
                if (!sheetCtx.mounted) return;
                _snack(_dashboardDetail(error));
                if (error.statusCode == 400) {
                  final refreshed = await _client.getOrchestration();
                  if (sheetCtx.mounted && refreshed != null) {
                    setSheet(() => state = refreshed);
                  }
                }
              } catch (error) {
                if (mounted && sheetCtx.mounted) _snack(_humanError(error));
              } finally {
                if (sheetCtx.mounted) setSheet(() => busy.remove(field));
              }
            }

            Future<void> updateState(
              String field,
              Future<KanbanOrchestration> Function() write,
            ) {
              if (busy.contains(field)) return Future<void>.value();
              setSheet(() => busy.add(field));
              final run = writes.then((_) => runWrite(field, write));
              // A failed write must not stall the ones queued behind it, nor
              // escape to the unawaited tap handlers; runWrite has already
              // reported it.
              writes = run.then((_) {}, onError: (_) {});
              return writes;
            }

            Future<void> pickProfile({required bool orchestrator}) async {
              final field = orchestrator ? 'orchestrator' : 'assignee';
              if (busy.contains(field) || readOnly) return;
              final current = orchestrator
                  ? state.orchestratorProfile ?? ''
                  : state.defaultAssignee ?? '';
              final picked = await _pickOption(
                title: orchestrator
                    ? s.kanbanOrchestratorProfile
                    : s.kanbanDefaultAssignee,
                current: current,
                options: [
                  (value: '', label: s.kanbanOrchestrationDefault),
                  for (final profile in profiles)
                    (value: profile.name, label: profile.name),
                ],
              );
              if (picked == null || !sheetCtx.mounted) return;
              await updateState(
                field,
                () => orchestrator
                    ? _client.setOrchestration(orchestratorProfile: picked)
                    : _client.setOrchestration(defaultAssignee: picked),
              );
            }

            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, HermesSpace.x6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.kanbanOrchestrationTitle,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(sheetCtx).hermes.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  HermesListRow(
                    key: const ValueKey('kanban-orchestrator-profile'),
                    icon: HIcons.account_tree_outlined,
                    title: s.kanbanOrchestratorProfile,
                    subtitle:
                        state.orchestratorProfile ??
                        s.kanbanOrchestrationDefault,
                    onTap: readOnly || busy.contains('orchestrator')
                        ? null
                        : () => unawaited(pickProfile(orchestrator: true)),
                  ),
                  HermesListRow(
                    key: const ValueKey('kanban-default-assignee'),
                    icon: HIcons.person_outline_rounded,
                    title: s.kanbanDefaultAssignee,
                    subtitle:
                        state.defaultAssignee ?? s.kanbanOrchestrationDefault,
                    onTap: readOnly || busy.contains('assignee')
                        ? null
                        : () => unawaited(pickProfile(orchestrator: false)),
                  ),
                  HermesToggleRow(
                    key: const ValueKey('kanban-auto-decompose'),
                    icon: HIcons.call_split_rounded,
                    title: s.kanbanAutoDecompose,
                    subtitle: s.kanbanAutoDecomposeSubtitle,
                    value: state.autoDecompose,
                    onChanged: readOnly || busy.contains('auto_decompose')
                        ? null
                        : (value) => unawaited(
                            updateState(
                              'auto_decompose',
                              () => _client.setOrchestration(
                                autoDecompose: value,
                              ),
                            ),
                          ),
                  ),
                  if (profiles.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    Text(
                      s.kanbanProfileDescriptions,
                      style: TextStyle(
                        fontSize: HermesType.valueSize,
                        fontWeight: FontWeight.w700,
                        color: Theme.of(sheetCtx).hermes.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final profile in profiles)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Expanded(
                              child: TextField(
                                key: ValueKey(
                                  'kanban-profile-description-${profile.name}',
                                ),
                                controller: controllers[profile.name],
                                enabled: !readOnly,
                                minLines: 1,
                                maxLines: 3,
                                onChanged: (_) => setSheet(() {}),
                                decoration: InputDecoration(
                                  labelText: profile.name,
                                  helperText: [
                                    profile.provider,
                                    profile.model,
                                  ].where((v) => v.isNotEmpty).join(' · '),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (!readOnly) ...[
                              TextButton(
                                key: ValueKey(
                                  'kanban-profile-description-save-${profile.name}',
                                ),
                                onPressed:
                                    busy.contains(
                                          'description-${profile.name}',
                                        ) ||
                                        controllers[profile.name]!.text
                                                .trim() ==
                                            baselines[profile.name]
                                    ? null
                                    : () => unawaited(
                                        _saveProfileDescription(
                                          sheetCtx,
                                          setSheet,
                                          profile.name,
                                          controllers[profile.name]!,
                                          baselines,
                                          busy,
                                        ),
                                      ),
                                child: Text(s.kanbanDescriptionSave),
                              ),
                              Builder(
                                builder: (anchorContext) => IconButton(
                                  key: ValueKey(
                                    'kanban-profile-description-menu-${profile.name}',
                                  ),
                                  tooltip: s.kanbanDescriptionAuto,
                                  onPressed:
                                      busy.contains(
                                        'description-${profile.name}',
                                      )
                                      ? null
                                      : () async {
                                          final action =
                                              await showHermesMenu<String>(
                                                context: sheetCtx,
                                                originRect: hermesOriginOf(
                                                  anchorContext,
                                                ),
                                                surfaceKey: ValueKey(
                                                  'kanban-profile-description-menu-surface-${profile.name}',
                                                ),
                                                actions: [
                                                  HermesAction(
                                                    value: 'auto',
                                                    icon: HIcons.auto_awesome,
                                                    label:
                                                        s.kanbanDescriptionAuto,
                                                  ),
                                                ],
                                              );
                                          if (action != 'auto' ||
                                              !sheetCtx.mounted) {
                                            return;
                                          }
                                          unawaited(
                                            _autoDescribeProfile(
                                              sheetCtx,
                                              setSheet,
                                              profile.name,
                                              controllers[profile.name]!,
                                              baselines,
                                              busy,
                                            ),
                                          );
                                        },
                                  icon: const Icon(HIcons.more_vert_rounded),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _saveProfileDescription(
    BuildContext sheetContext,
    StateSetter setSheet,
    String profile,
    TextEditingController controller,
    Map<String, String> baselines,
    Set<String> busy,
  ) async {
    final field = 'description-$profile';
    if (busy.contains(field)) return;
    setSheet(() => busy.add(field));
    try {
      final result = await _client.setProfileDescription(
        profile,
        controller.text,
      );
      if (!sheetContext.mounted) return;
      setSheet(() {
        controller.text = result.description;
        baselines[profile] = result.description.trim();
      });
    } on DashboardHttpException catch (error) {
      if (sheetContext.mounted) _snack(_dashboardDetail(error));
    } catch (error) {
      if (mounted && sheetContext.mounted) _snack(_humanError(error));
    } finally {
      if (sheetContext.mounted) setSheet(() => busy.remove(field));
    }
  }

  Future<void> _autoDescribeProfile(
    BuildContext sheetContext,
    StateSetter setSheet,
    String profile,
    TextEditingController controller,
    Map<String, String> baselines,
    Set<String> busy,
  ) async {
    final s = Strings.of(sheetContext);
    final confirmed = await showHermesConfirmDialog(
      context: sheetContext,
      title: s.kanbanDescriptionAutoConfirmTitle,
      message: s.kanbanDescriptionAutoConfirmBody(profile),
      confirmLabel: s.kanbanDescriptionAuto,
      cancelLabel: s.roomCancel,
    );
    if (!confirmed || !sheetContext.mounted) return;
    final field = 'description-$profile';
    if (busy.contains(field)) return;
    setSheet(() => busy.add(field));
    try {
      final result = await _client.autoDescribeProfile(profile);
      if (!sheetContext.mounted) return;
      if (!result.ok) {
        AppFeedback.of(sheetContext).notify(
          FeedbackKind.error,
          result.reason ?? s.kanbanDescriptionAutoFailed,
          warning: true,
        );
        return;
      }
      setSheet(() {
        controller.text = result.description;
        baselines[profile] = result.description.trim();
      });
    } on DashboardHttpException catch (error) {
      if (sheetContext.mounted) _snack(_dashboardDetail(error));
    } catch (error) {
      if (mounted && sheetContext.mounted) _snack(_humanError(error));
    } finally {
      if (sheetContext.mounted) setSheet(() => busy.remove(field));
    }
  }

  String _dashboardDetail(DashboardHttpException error) {
    try {
      final decoded = jsonDecode(error.body);
      if (decoded is Map && decoded['detail'] is String) {
        final detail = (decoded['detail'] as String).trim();
        if (detail.isNotEmpty) return detail;
      }
    } catch (_) {
      // Fall through to the stable status text.
    }
    return error.toString();
  }

  Widget _buildBody(HermesThemeColors colors, double bottomClearance) {
    if (_newSkin) return _buildSkinBody(colors, bottomClearance);
    final s = Strings.of(context);
    final board = _board;
    final Widget state;
    List<_TaskGroup>? groups;
    if (_loading) {
      state = const Center(child: ConsoleLoader.large());
    } else if (_error != null) {
      state = _ErrorState(colors: colors, message: _error!, onRetry: _load);
    } else if (board == null || (board.taskCount == 0 && !_hasActiveFilters)) {
      state = _EmptyState(
        colors: colors,
        readOnly: widget.connection.readOnly,
        onCreate: () => _openTaskForm(),
        onHelp: _showHelp,
      );
    } else {
      // Bandeja agrupada: los 8 estados técnicos del motor de Hermes se
      // proyectan a 5 grupos que un humano entiende; las secciones vacías no
      // se muestran. La "Lista" prioriza atención (una columna); el "Tablero"
      // muestra los mismos grupos como columnas horizontales, con arrastre
      // opcional entre ellas. Mover/reasignar también sigue disponible
      // tocando la tarjeta (hoja de detalle) en ambas vistas.
      groups = _buildGroups(board, s);
      state = _view == _TasksView.list
          ? _buildListView(colors, s, groups, bottomClearance)
          : _buildBoardView(colors, s, groups);
    }
    // The view switch and the filter float in place; the list scrolls under
    // them and under the header. The filter lives here, not in the top bar,
    // so its tint (a filter is on) is always in sight, with one board or
    // with several, and it is there in every state of the page.
    return HermesStickyControls(
      controls: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (groups != null) ...[
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: HermesSegmentedControl<_TasksView>(
                  floating: true,
                  value: _view,
                  semanticLabel: s.kanbanTitle,
                  onChanged: (v) => setState(() => _view = v),
                  segments: [
                    HermesSegment(
                      key: const ValueKey('kanban-view-list'),
                      value: _TasksView.list,
                      label: s.kanbanViewList,
                    ),
                    HermesSegment(
                      key: const ValueKey('kanban-view-board'),
                      value: _TasksView.board,
                      label: s.kanbanViewBoard,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          HermesFloatingIconButton(
            key: const ValueKey('kanban-filter-button'),
            tooltip: s.kanbanFilterTitle,
            icon: _hasActiveFilters
                ? HIcons.filter_alt_rounded
                : HIcons.filter_alt_outlined,
            color: _hasActiveFilters ? colors.accent : null,
            onPressed: _openFilters,
          ),
        ],
      ),
      child: groups != null
          ? state
          : Padding(
              padding: EdgeInsets.only(
                top: HermesStickyControls.extent,
                bottom: bottomClearance,
              ),
              child: state,
            ),
    );
  }

  Widget _buildListView(
    HermesThemeColors colors,
    Strings s,
    List<_TaskGroup> groups,
    double bottomClearance,
  ) {
    return RefreshIndicator(
      edgeOffset: HermesStickyControls.extent,
      onRefresh: _silentReload,
      child: ListView(
        clipBehavior: hermesUnderHeader,
        padding: EdgeInsets.fromLTRB(
          14,
          6 + HermesStickyControls.extent,
          14,
          100 + bottomClearance,
        ),
        children: [
          if (_hasActiveFilters) ...[
            _FilterSummary(
              colors: colors,
              label: _assigneeFilter != null
                  ? '@$_assigneeFilter'
                  : _taskFilter == null
                  ? s.kanbanFilterAll
                  : _filterLabel(s, _taskFilter!),
              query: _searchQuery.trim(),
              clearLabel: s.kanbanClearFilters,
              onClear: _clearFilters,
            ),
            const SizedBox(height: 12),
          ],
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(
                vertical: 56,
                horizontal: HermesSpace.x5,
              ),
              child: Text(
                s.kanbanNoMatches,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.textSecondary),
              ),
            ),
          for (final g in groups) ...[
            _GroupHeader(
              colors: colors,
              group: g,
              // Solo "Hechas" ofrece limpiar en bloque (archivar, no borra).
              onClear:
                  g.key == 'done' &&
                      !widget.connection.readOnly &&
                      !_boardFromKept
                  ? () => _confirmClearDone(g.tasks)
                  : null,
              clearLabel: s.kanbanClearDone,
            ),
            const SizedBox(height: 8),
            _TaskListGroupCard(
              colors: colors,
              group: g,
              trailingFor: (t) => _cardTrailing(s, g, t),
              trailingColor: _cardTrailingColor(colors, g),
              onTapTask: (t) => _openTaskSheet(t),
            ),
            const SizedBox(height: 14),
          ],
        ],
      ),
    );
  }

  Widget _buildBoardView(
    HermesThemeColors colors,
    Strings s,
    List<_TaskGroup> groups,
  ) {
    if (groups.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: HermesStickyControls.extent),
        child: Center(
          child: Text(
            s.kanbanNoMatches,
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textSecondary),
          ),
        ),
      );
    }
    // The board takes the whole page, like the list: every column is a list
    // that scrolls under the floating controls and under the header, its
    // name the first row of it. Sideways the board ends at its own edges
    // (a rail beside it stays clean); upwards it is open.
    return HermesOpenTopClip(
      child: ListView.builder(
        key: const ValueKey('kanban-board-columns'),
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final group = groups[index];
          return Padding(
            padding: EdgeInsets.only(
              right: index == groups.length - 1 ? 0 : HermesSpace.x3,
            ),
            child: _BoardColumn(
              colors: colors,
              group: group,
              // A kept board is no proof of where a card is now.
              canDrop: !widget.connection.readOnly && !_boardFromKept,
              trailingFor: (t) => _cardTrailing(s, group, t),
              trailingColor: _cardTrailingColor(colors, group),
              onTapTask: (t) => _openTaskSheet(t),
              onDropTask: (t) => _handleBoardDrop(t, group),
            ),
          );
        },
      ),
    );
  }

  // ── Piel nueva ────────────────────────────────────────────────────────
  // Solo presentación: la pantalla sigue usando los mismos _move, _load y
  // bulkUpdate de siempre; la piel anterior queda intacta como respaldo
  // (ajuste "Nuevo diseño del Kanban", en la ayuda del tablero).

  Future<void> _loadSkin() async {
    final bool value;
    try {
      value = KanbanSkinSetting.read(await SharedPreferences.getInstance());
    } catch (_) {
      return; // Sin almacenamiento: queda la piel por defecto.
    }
    if (!mounted || value == _newSkin) return;
    setState(() => _newSkin = value);
  }

  Future<void> _setSkin(bool value) async {
    setState(() {
      _newSkin = value;
      _selecting = false;
      _selectedIds.clear();
    });
    try {
      await KanbanSkinSetting.write(
        await SharedPreferences.getInstance(),
        value,
      );
    } catch (_) {
      // El cambio vale para esta sesión aunque no se pueda guardar.
    }
  }

  void _toggleSelecting() => setState(() {
    _selecting = !_selecting;
    _selectedIds.clear();
  });

  void _toggleSelected(String id) => setState(() {
    if (!_selectedIds.remove(id)) _selectedIds.add(id);
  });

  List<KanbanTask> _selectedTasks() {
    final board = _board;
    if (board == null || _selectedIds.isEmpty) return const [];
    // Sólo cuentan las tareas que se ven: con un filtro o una búsqueda activos
    // las marcadas que quedan fuera no entran en una acción masiva.
    return [
      for (final column in _skinColumns(board))
        for (final task in column.tasks)
          if (_selectedIds.contains(task.id)) task,
    ];
  }

  /// Hijos que cada tarea tiene en el tablero más su enlace al padre: lo que
  /// cuenta la tarjeta, calculado desde el campo `parent` que ya llega.
  Map<String, int> _linkCounts(KanbanBoard board) {
    final counts = <String, int>{};
    for (final column in board.columns) {
      for (final task in column.tasks) {
        final parent = task.parent;
        if (parent == null || parent.isEmpty) continue;
        counts[parent] = (counts[parent] ?? 0) + 1;
        counts[task.id] = (counts[task.id] ?? 0) + 1;
      }
    }
    return counts;
  }

  /// Columnas en el orden del backend, con los filtros aplicados. Una columna
  /// vacía se conserva (es un destino al arrastrar) salvo las archivadas.
  List<KanbanColumn> _skinColumns(KanbanBoard board) {
    return [
      for (final column in board.columns)
        KanbanColumn(
          name: column.name,
          tasks: [
            for (final task in column.tasks)
              if ((_assigneeFilter == null ||
                      task.assignee?.trim() == _assigneeFilter) &&
                  kanbanTaskMatchesFilter(
                    task,
                    query: _searchQuery,
                    group: _taskFilter,
                  ))
                task,
          ],
        ),
    ].where((c) => c.name != 'archived' || c.tasks.isNotEmpty).toList();
  }

  String _skinTrailing(Strings s, KanbanTask task) {
    if (task.isBlocked) return _colLabel(s, 'blocked');
    if (task.hasProgress) {
      return s.kanbanCardProgress(task.progressDone, task.progressTotal);
    }
    final ts =
        task.completedAt ??
        task.lastHeartbeatAt ??
        task.startedAt ??
        task.createdAt;
    if (ts != null && ts > 0) {
      final lang = Localizations.localeOf(context).languageCode;
      final rel = relativeTime(ts.toDouble(), languageCode: lang);
      if (rel.isNotEmpty) return rel;
    }
    return _colLabel(s, task.status);
  }

  Widget _skinCard(
    HermesThemeColors colors,
    Strings s,
    KanbanTask task,
    Map<String, int> links, {
    Key? key,
    bool elevated = false,
  }) {
    return KanbanCard(
      key: key,
      task: task,
      trailing: _skinTrailing(s, task),
      trailingColor: task.isBlocked ? colors.error : colors.textSecondary,
      linkCount: links[task.id] ?? 0,
      selectionMode: _selecting,
      selected: _selectedIds.contains(task.id),
      elevated: elevated,
      onTap: () => _selecting ? _toggleSelected(task.id) : _openTaskSheet(task),
    );
  }

  Future<void> _openSkinSettings() async {
    final s = Strings.of(context);
    KanbanOrchestration? orchestration;
    try {
      orchestration = await _client.getOrchestration();
    } catch (_) {
      orchestration = null;
    }
    if (!mounted) return;
    if (orchestration == null) {
      _snack(s.kanbanSkinSettingsUnavailable, FeedbackKind.routine);
      return;
    }
    var profiles = _profiles;
    try {
      profiles = await _client.getProfilesAuthoritative();
    } catch (_) {
      // Keep the already loaded roster.
    }
    if (!mounted) return;
    await _showOrchestration(orchestration, profiles);
  }

  Widget _buildSkinBody(HermesThemeColors colors, double bottomClearance) {
    final s = Strings.of(context);
    final board = _board;
    final Widget state;
    var showsBoard = false;
    var visible = 0;
    if (_loading) {
      state = const Center(child: ConsoleLoader.large());
    } else if (_error != null) {
      state = _ErrorState(colors: colors, message: _error!, onRetry: _load);
    } else if (board == null || (board.taskCount == 0 && !_hasActiveFilters)) {
      state = _EmptyState(
        colors: colors,
        readOnly: widget.connection.readOnly,
        onCreate: () => _openTaskForm(),
        onHelp: _showHelp,
      );
    } else {
      showsBoard = true;
      final columns = _skinColumns(board);
      visible = columns.fold(0, (sum, c) => sum + c.tasks.length);
      final links = _linkCounts(board);
      state = visible == 0
          ? Padding(
              padding: const EdgeInsets.only(top: HermesStickyControls.extent),
              child: KanbanEmptyState(
                message: s.kanbanNoMatches,
                actionLabel: s.kanbanClearFilters,
                onAction: _clearFilters,
              ),
            )
          : _view == _TasksView.list
          ? _buildSkinList(colors, s, board, links, bottomClearance)
          : _buildSkinBoard(colors, s, columns, links);
    }
    final readOnly = widget.connection.readOnly;
    final canCreate =
        board != null &&
        _error == null &&
        !readOnly &&
        _taskFilter != KanbanMobileGroup.archived;
    final List<KanbanTask> selected = showsBoard && _selecting
        ? _selectedTasks()
        : const <KanbanTask>[];
    return HermesStickyControls(
      controls: KanbanHeaderRow(
        count: visible,
        boardSelector: _boards.length > 1
            ? HermesMenuButton<String>(
                key: const ValueKey('kanban-board-selector'),
                tooltip: s.kanbanBoardLabel,
                onSelected: _selectBoard,
                icon: const Icon(HIcons.view_kanban_outlined),
                actions: (context) => [
                  for (final b in _boards)
                    HermesAction(
                      value: b.slug,
                      label: b.name,
                      selected: b.slug == _selectedBoard,
                    ),
                ],
              )
            : null,
        boardView: _view == _TasksView.board,
        onToggleView: showsBoard && visible > 0
            ? () => setState(
                () => _view = _view == _TasksView.list
                    ? _TasksView.board
                    : _TasksView.list,
              )
            : null,
        query: _searchQuery,
        onQueryChanged: (value) => setState(() => _searchQuery = value),
        filtersActive: _hasActiveFilters,
        onFilter: _openFilters,
        onSettings: board != null && _error == null ? _openSkinSettings : null,
        onCreate: canCreate ? () => _openTaskForm() : null,
        selecting: _selecting,
        // A kept board is no proof of what each card is now.
        onToggleSelect: showsBoard && !readOnly && !_boardFromKept
            ? _toggleSelecting
            : null,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          showsBoard
              ? state
              : Padding(
                  padding: EdgeInsets.only(
                    top: HermesStickyControls.extent,
                    bottom: bottomClearance,
                  ),
                  child: state,
                ),
          if (showsBoard && _selecting)
            Positioned(
              left: HermesSpace.x3,
              right: HermesSpace.x3,
              bottom:
                  bottomClearance +
                  MediaQuery.paddingOf(context).bottom +
                  HermesSpace.x3,
              child: KanbanSelectionBar(
                count: selected.length,
                onMove: () => _bulkMove(selected),
                onAssign: () => _bulkAssign(selected),
                onArchive: () => _bulkArchive(selected),
                onDelete: () => _bulkDelete(selected),
                onClose: _toggleSelecting,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSkinList(
    HermesThemeColors colors,
    Strings s,
    KanbanBoard board,
    Map<String, int> links,
    double bottomClearance,
  ) {
    final groups = _buildGroups(board, s);
    return RefreshIndicator(
      edgeOffset: HermesStickyControls.extent,
      onRefresh: _silentReload,
      child: ListView(
        clipBehavior: hermesUnderHeader,
        padding: EdgeInsets.fromLTRB(
          HermesSpace.x3,
          HermesSpace.x2 + HermesStickyControls.extent,
          HermesSpace.x3,
          // Room for the bulk bar over the last card.
          100 + bottomClearance + (_selecting ? 72 : 0),
        ),
        children: [
          if (_hasActiveFilters) ...[
            _FilterSummary(
              colors: colors,
              label: _assigneeFilter != null
                  ? '@$_assigneeFilter'
                  : _taskFilter == null
                  ? s.kanbanFilterAll
                  : _filterLabel(s, _taskFilter!),
              query: _searchQuery.trim(),
              clearLabel: s.kanbanClearFilters,
              onClear: _clearFilters,
            ),
            const SizedBox(height: HermesSpace.x3),
          ],
          for (final g in groups) ...[
            KanbanColumnHeader(
              key: ValueKey('kanban-skin-group-${g.key}'),
              title: g.label,
              count: g.tasks.length,
              tone: g.color,
              trailing:
                  g.key == 'done' &&
                      !widget.connection.readOnly &&
                      !_boardFromKept
                  ? TextButton(
                      key: ValueKey('kanban-clear-${g.key}'),
                      onPressed: () => _confirmClearDone(g.tasks),
                      child: Text(s.kanbanClearDone),
                    )
                  : null,
            ),
            const SizedBox(height: HermesSpace.x2),
            for (final task in g.tasks) ...[
              _skinCard(colors, s, task, links),
              const SizedBox(height: HermesSpace.x2),
            ],
            const SizedBox(height: HermesSpace.x3),
          ],
        ],
      ),
    );
  }

  Widget _buildSkinBoard(
    HermesThemeColors colors,
    Strings s,
    List<KanbanColumn> columns,
    Map<String, int> links,
  ) {
    return HermesOpenTopClip(
      child: ListView.builder(
        key: const ValueKey('kanban-board-columns'),
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
        itemCount: columns.length,
        itemBuilder: (context, index) {
          final column = columns[index];
          final style = kanbanColumnStyle(colors, s, column.name);
          return Padding(
            padding: EdgeInsets.only(
              right: index == columns.length - 1 ? 0 : HermesSpace.x3,
            ),
            child: _SkinBoardColumn(
              column: column,
              title: _colLabel(s, column.name),
              style: style,
              emptyLabel: s.kanbanSkinColumnEmpty,
              canDrag:
                  !widget.connection.readOnly &&
                  !_selecting &&
                  !_boardFromKept,
              cardFor: (task, {bool elevated = false}) => _skinCard(
                colors,
                s,
                task,
                links,
                key: elevated ? null : ValueKey('kanban-board-task-${task.id}'),
                elevated: elevated,
              ),
              onDropTask: (task) => _move(task, column.name),
            ),
          );
        },
      ),
    );
  }

  // ── Acciones masivas ──────────────────────────────────────────────────

  Future<void> _bulkApply(
    List<KanbanTask> tasks, {
    String? status,
    String? assignee,
    bool archive = false,
  }) async {
    if (tasks.isEmpty || _boardFromKept) return;
    try {
      var failed = <String>{};
      try {
        final result = await _client.bulkUpdate(
          tasks.map((task) => task.id),
          status: status,
          assignee: assignee,
          archive: archive,
          board: _selectedBoard,
        );
        failed = result.failed.map((item) => item.id).toSet();
        if (failed.isNotEmpty) {
          if (!mounted) return;
          await _showBulkFailures(result, _Kanban020Copy.forContext(context));
        }
      } on DashboardHttpException catch (error) {
        if (error.statusCode != 404 && error.statusCode != 405) rethrow;
        // Legacy seguro: una ruta inexistente no aplicó nada; se conserva el
        // camino tarea a tarea.
        for (final task in tasks) {
          try {
            if (archive) {
              await _client.archiveTask(task.id, board: _selectedBoard);
            } else if (assignee != null) {
              await _client.updateTask(
                task.id,
                assignee: assignee,
                board: _selectedBoard,
              );
            } else if (status != null) {
              await _client.moveTask(task.id, status, board: _selectedBoard);
            }
          } catch (_) {
            failed.add(task.id);
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _selectedIds
          ..clear()
          ..addAll(failed);
        _selecting = failed.isNotEmpty;
      });
      final done = tasks.length - failed.length;
      if (done > 0) {
        _snack(
          Strings.of(context).kanbanSkinBulkDone(done),
          FeedbackKind.routine,
        );
      }
      _scheduleRefresh();
    } catch (e) {
      if (!mounted) return;
      _snack(_humanError(e));
    }
  }

  Future<void> _bulkMove(List<KanbanTask> tasks) async {
    if (tasks.isEmpty) return;
    final s = Strings.of(context);
    final target = await _pickOption(
      title: s.kanbanMove,
      current: '',
      options: [
        for (final st in kKanbanColumnOrder)
          if (kKanbanMovableStatuses.contains(st))
            (value: st, label: _colLabel(s, st)),
      ],
    );
    if (target == null || !mounted) return;
    await _bulkApply(
      tasks.where((task) => task.status != target).toList(),
      status: target,
    );
  }

  Future<void> _bulkAssign(List<KanbanTask> tasks) async {
    if (tasks.isEmpty) return;
    final s = Strings.of(context);
    try {
      await _ensureProfiles();
    } catch (error) {
      if (mounted) _snack(_humanError(error));
      return;
    }
    if (!mounted) return;
    final names = tasks.map((task) => (task.assignee ?? '').trim()).toSet();
    final target = await _pickOption(
      title: s.kanbanSkinBulkAssign,
      current: names.length == 1 ? names.first : ' ',
      options: [
        (value: '', label: s.kanbanAssigneeNone),
        for (final profile in _profiles)
          (value: profile.name, label: profile.name),
      ],
    );
    if (target == null || !mounted) return;
    await _bulkApply(tasks, assignee: target);
  }

  Future<void> _bulkArchive(List<KanbanTask> tasks) async {
    if (tasks.isEmpty) return;
    final s = Strings.of(context);
    final ok = await showHermesDialog<bool>(
      context: context,
      title: s.kanbanSkinBulkArchiveTitle,
      message: s.kanbanSkinBulkArchiveConfirm(tasks.length),
      actions: [
        HermesDialogAction(
          label: s.kanbanCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('kanban-bulk-archive-confirm'),
          label: s.kanbanArchive,
          value: true,
        ),
      ],
    );
    if (ok != true) return;
    if (!await _verifyAppLock(s.kanbanSkinBulkArchiveTitle) || !mounted) return;
    await _bulkApply(tasks, archive: true);
  }

  Future<void> _bulkDelete(List<KanbanTask> tasks) async {
    if (tasks.isEmpty || _boardFromKept) return;
    final s = Strings.of(context);
    final ok = await showHermesDialog<bool>(
      context: context,
      title: s.kanbanSkinBulkDeleteTitle,
      message: s.kanbanSkinBulkDeleteConfirm(tasks.length),
      actions: [
        HermesDialogAction(
          label: s.kanbanCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('kanban-bulk-delete-confirm'),
          label: s.kanbanSkinBulkDelete,
          value: true,
          style: HermesDialogActionStyle.destructive,
        ),
      ],
    );
    if (ok != true) return;
    if (!await _verifyAppLock(s.kanbanSkinBulkDeleteTitle) || !mounted) return;
    final failed = <String>{};
    Object? lastError;
    for (final task in tasks) {
      try {
        await _client.deleteTask(task.id, board: _selectedBoard);
      } catch (error) {
        failed.add(task.id);
        lastError = error;
      }
    }
    if (!mounted) return;
    setState(() {
      _selectedIds
        ..clear()
        ..addAll(failed);
      _selecting = failed.isNotEmpty;
    });
    if (failed.isNotEmpty) {
      _snack(
        '${s.kanbanSkinBulkDeleteFailed(failed.length)}: ${_humanError(lastError!)}',
      );
    }
    _scheduleRefresh();
  }

  /// Arrastrar una tarjeta a otra columna reutiliza exactamente [_move]: no
  /// hay una ruta de movimiento nueva, solo un disparador visual más para la
  /// que ya existe (la misma que usa la hoja "mover" del detalle).
  void _handleBoardDrop(KanbanTask task, _TaskGroup targetGroup) {
    final target = _boardDropStatus(targetGroup.key);
    if (target == null || target == task.status) return;
    _move(task, target);
  }

  /// Cada grupo móvil agrega varios estados reales; al soltar una tarjeta se
  /// necesita UN estado destino concreto. Se elige el más representativo de
  /// cada columna; "Trabajando ahora" apunta a 'running', que el propio
  /// [_move] ya rechaza con el aviso existente ("lo gestiona el agente"),
  /// así que soltar ahí no inventa un estado nuevo, solo confirma que no se
  /// puede.
  String? _boardDropStatus(String groupKey) {
    switch (groupKey) {
      case 'attention':
        return 'blocked';
      case 'working':
        return 'running';
      case 'queued':
      case 'notes':
        return 'todo';
      case 'done':
        return 'done';
    }
    return null;
  }

  /// Texto secundario de cada tarjeta: estado si necesita atención, progreso
  /// si lo tiene, si no la fecha relativa más reciente disponible, y como
  /// último recurso la etiqueta corta del grupo.
  String _cardTrailing(Strings s, _TaskGroup group, KanbanTask task) {
    if (group.key == 'attention') return _colLabel(s, task.status);
    if (task.hasProgress) {
      return s.kanbanCardProgress(task.progressDone, task.progressTotal);
    }
    final ts =
        task.completedAt ??
        task.lastHeartbeatAt ??
        task.startedAt ??
        task.createdAt;
    if (ts != null && ts > 0) {
      final lang = Localizations.localeOf(context).languageCode;
      final rel = relativeTime(ts.toDouble(), languageCode: lang);
      if (rel.isNotEmpty) return rel;
    }
    return group.shortLabel;
  }

  Color _cardTrailingColor(HermesThemeColors colors, _TaskGroup group) =>
      group.key == 'attention' ? colors.error : colors.textSecondary;

  /// Proyecta los estados del board a grupos humanos, en orden de prioridad de
  /// atención. Sólo devuelve grupos no vacíos.
  List<_TaskGroup> _buildGroups(KanbanBoard board, Strings s) {
    final attention = <KanbanTask>[];
    final working = <KanbanTask>[];
    final queued = <KanbanTask>[];
    final notes = <KanbanTask>[];
    final done = <KanbanTask>[];
    final archived = <KanbanTask>[];

    for (final col in board.columns) {
      for (final t in col.tasks) {
        if (_assigneeFilter != null && t.assignee?.trim() != _assigneeFilter) {
          continue;
        }
        if (!kanbanTaskMatchesFilter(
          t,
          query: _searchQuery,
          group: _taskFilter,
        )) {
          continue;
        }
        switch (kanbanMobileGroupFor(t)) {
          case KanbanMobileGroup.attention:
            attention.add(t);
          case KanbanMobileGroup.working:
            working.add(t);
          case KanbanMobileGroup.queued:
            queued.add(t);
          case KanbanMobileGroup.notes:
            notes.add(t);
          case KanbanMobileGroup.done:
            done.add(t);
          case KanbanMobileGroup.archived:
            archived.add(t);
        }
      }
    }

    final colors = Theme.of(context).hermes;
    final groups = <_TaskGroup>[
      _TaskGroup(
        'attention',
        s.kanbanGroupAttention,
        s.kanbanColBlocked,
        HIcons.warning_amber_rounded,
        colors.error,
        attention,
      ),
      _TaskGroup(
        'working',
        s.kanbanGroupWorking,
        s.kanbanColRunning,
        HIcons.settings_suggest_outlined,
        colors.accent,
        working,
      ),
      _TaskGroup(
        'queued',
        s.kanbanGroupQueued,
        s.kanbanGroupQueued,
        HIcons.schedule_rounded,
        colors.accent,
        queued,
      ),
      _TaskGroup(
        'notes',
        s.kanbanGroupNotes,
        s.kanbanUnassigned,
        HIcons.sticky_note_2_outlined,
        colors.textSecondary,
        notes,
      ),
      _TaskGroup(
        'done',
        s.kanbanGroupDone,
        s.kanbanColDone,
        HIcons.check_circle_outline_rounded,
        colors.success,
        done,
      ),
    ];
    if (_taskFilter == KanbanMobileGroup.archived) {
      return [
        _TaskGroup(
          'archived',
          s.kanbanFilterArchived,
          s.kanbanFilterArchived,
          HIcons.archive_outlined,
          colors.textSecondary,
          archived,
        ),
      ].where((g) => g.tasks.isNotEmpty).toList();
    }
    return groups.where((g) => g.tasks.isNotEmpty).toList();
  }

  /// Selector de destino para mover una tarjeta (sustituye al drag&drop, poco
  /// práctico en móvil con columnas fuera de pantalla). Solo ofrece estados a
  /// los que el cliente puede mover (el agente gestiona 'running').
  Future<void> _pickMove(KanbanTask task) async {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final target = await showHermesFloatingSurface<String>(
      context: context,
      surfaceKey: const ValueKey('kanban-move-surface'),
      maxWidth: 520,
      builder: (sheetCtx) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 10),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, HermesSpace.x4, 18, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                s.kanbanMove,
                style: TextStyle(
                  fontSize: HermesType.valueSize,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
            ),
          ),
          for (final st in kKanbanColumnOrder)
            if (kKanbanMovableStatuses.contains(st) && st != task.status)
              ListTile(
                dense: true,
                leading: Icon(
                  HIcons.arrow_forward_rounded,
                  size: 18,
                  color: colors.accent,
                ),
                title: Text(
                  _colLabel(s, st),
                  style: TextStyle(color: colors.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop(st),
              ),
        ],
      ),
    );
    if (target != null) _move(task, target);
  }

  /// Etiqueta localizada (es/en) de una columna/estado del board de Hermes.
  String _colLabel(Strings s, String name) {
    switch (name) {
      case 'triage':
        return s.kanbanColTriage;
      case 'todo':
        return s.kanbanColTodo;
      case 'scheduled':
        return s.kanbanColScheduled;
      case 'ready':
        return s.kanbanColReady;
      case 'running':
        return s.kanbanColRunning;
      case 'blocked':
        return s.kanbanColBlocked;
      case 'review':
        return s.kanbanColReview;
      case 'done':
        return s.kanbanColDone;
      case 'archived':
        return s.kanbanFilterArchived;
    }
    return kanbanColumnLabel(name);
  }

  // ── Sheets ────────────────────────────────────────────────────────────

  /// Formulario de tarea: crea ([existing]==null) o edita una tarjeta. Al crear
  /// ofrece plantillas rápidas (bug/feature/investigar) que rellenan título y
  /// descripción.
  /// Creación rápida anclada al "+" del dock: formulario mínimo (título +
  /// prioridad) en vez del sheet completo de `_openTaskForm` (con
  /// plantillas y selector de asignado) — el usuario que quiera esas
  /// opciones sigue teniendo el FAB/CTA de la pantalla cuando no hay dock,
  /// o puede abrir la tarea recién creada para completarla. Reutiliza
  /// `_create` (misma llamada a `_client.createTask`) que ya usa el sheet
  /// completo.
  Future<void> _showAnchoredQuickCreate(GlobalKey anchorKey) async {
    await _ensureProfiles();
    if (!mounted) return;
    final titleCtrl = TextEditingController();
    var priority = 'normal';
    await showDockAnchoredPopover<void>(
      context: context,
      anchorKey: anchorKey,
      maxWidth: 320,
      builder: (popoverContext) => DisposeControllersOnUnmount(
        controllers: [titleCtrl],
        child: StatefulBuilder(
          builder: (popoverContext, setPopover) {
            final colors = Theme.of(popoverContext).hermes;
            final s = Strings.of(popoverContext);
            void submit() {
              final title = titleCtrl.text.trim();
              if (title.isEmpty) return;
              Navigator.of(popoverContext).pop();
              _create(title, null, priority, _defaultAssignee(), null, null);
            }

            return Padding(
              padding: const EdgeInsets.fromLTRB(
                HermesSpace.x4,
                HermesSpace.x4,
                HermesSpace.x4,
                HermesSpace.x3,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.kanbanNewTask,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: titleCtrl,
                    autofocus: true,
                    decoration: InputDecoration(labelText: s.kanbanFieldTitle),
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => submit(),
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'low',
                        label: Text(s.kanbanPriorityLow),
                      ),
                      ButtonSegment(
                        value: 'normal',
                        label: Text(s.kanbanPriorityNormal),
                      ),
                      ButtonSegment(
                        value: 'high',
                        label: Text(s.kanbanPriorityHigh),
                      ),
                    ],
                    selected: {priority},
                    showSelectedIcon: false,
                    onSelectionChanged: (selection) =>
                        setPopover(() => priority = selection.first),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(popoverContext).pop(),
                        child: Text(
                          MaterialLocalizations.of(
                            popoverContext,
                          ).cancelButtonLabel,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: colors.accent,
                        ),
                        onPressed: submit,
                        child: Text(
                          s.kanbanCreate,
                          style: TextStyle(color: colors.onAccent),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _openTaskForm({KanbanTask? existing}) async {
    // Red de seguridad: asegura los perfiles antes de calcular el sugerido.
    await _ensureProfiles();
    if (!mounted) return;
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final editing = existing != null;
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final bodyCtrl = TextEditingController(text: existing?.body ?? '');
    String priority = existing?.priority ?? 'normal';
    // assignee = perfil que EJECUTA la tarea. Al crear se sugiere el activo
    // para que la tarea se trabaje sola; '' = sin asignar (sólo anotación).
    String assignee = existing?.assignee ?? _defaultAssignee();
    _KanbanModelChoice? createModel;
    String createEffort = '';
    KanbanModelOptions? createModelOptions;
    var modelOptionsSupported = true;
    var modelOptionsLoading = false;

    void applyTemplate(String title, String body) {
      titleCtrl.text = title;
      titleCtrl.selection = TextSelection.collapsed(offset: title.length);
      bodyCtrl.text = body;
    }

    final initialTitle = titleCtrl.text;
    final initialBody = bodyCtrl.text;
    final initialPriority = priority;
    final initialAssignee = assignee;

    void submit(BuildContext sheetCtx) {
      final title = titleCtrl.text.trim();
      if (title.isEmpty) return;
      Navigator.of(sheetCtx).pop();
      final body = bodyCtrl.text.trim().isEmpty ? null : bodyCtrl.text.trim();
      if (editing) {
        _update(existing.id, title, body, priority, assignee);
      } else {
        _create(
          title,
          body,
          priority,
          assignee,
          createModel,
          createEffort.isEmpty ? null : createEffort,
        );
      }
    }

    await pushHermesFormPage<void>(
      context,
      name: 'kanban-task-form',
      builder: (sheetCtx) => DisposeControllersOnUnmount(
        controllers: [titleCtrl, bodyCtrl],
        child: StatefulBuilder(
          builder: (sheetCtx, setSheet) => HermesFormPage(
            bodyKey: const ValueKey('kanban-task-form-surface'),
            title: editing ? s.kanbanEditTask : s.kanbanNewTask,
            submitLabel: editing ? s.kanbanSave : s.kanbanCreate,
            submitKey: const ValueKey('kanban-task-form-submit'),
            onSubmit: titleCtrl.text.trim().isEmpty
                ? null
                : () => submit(sheetCtx),
            dirty:
                titleCtrl.text.trim() != initialTitle.trim() ||
                bodyCtrl.text.trim() != initialBody.trim() ||
                priority != initialPriority ||
                assignee != initialAssignee ||
                createModel != null,
            children: [
              if (!editing) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _taskTemplateChip(
                      colors,
                      HIcons.bug_report_outlined,
                      s.kanbanTplBugName,
                      () {
                        applyTemplate(s.kanbanTplBugName, s.kanbanTplBugBody);
                        setSheet(() {});
                      },
                    ),
                    _taskTemplateChip(
                      colors,
                      HIcons.auto_awesome_outlined,
                      s.kanbanTplFeatureName,
                      () {
                        applyTemplate(
                          s.kanbanTplFeatureName,
                          s.kanbanTplFeatureBody,
                        );
                        setSheet(() {});
                      },
                    ),
                    _taskTemplateChip(
                      colors,
                      HIcons.search,
                      s.kanbanTplResearchName,
                      () {
                        applyTemplate(s.kanbanTplResearchName, '');
                        setSheet(() {});
                      },
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 18),
              HermesField(
                fieldKey: const ValueKey('kanban-task-form-title'),
                controller: titleCtrl,
                label: s.kanbanFieldTitle,
                autofocus: !editing,
                onChanged: (_) => setSheet(() {}),
              ),
              const SizedBox(height: 16),
              HermesField(
                fieldKey: const ValueKey('kanban-task-form-body'),
                controller: bodyCtrl,
                label: s.kanbanFieldDesc,
                keyboardType: TextInputType.multiline,
                minLines: 5,
                maxLines: null,
                onChanged: (_) => setSheet(() {}),
              ),
              const SizedBox(height: 16),
              _formSelector(
                colors: colors,
                label: s.kanbanFieldPriority,
                valueText: _priorityLabel(s, priority),
                onTap: () async {
                  final v = await _pickOption(
                    title: s.kanbanFieldPriority,
                    current: priority,
                    options: [
                      (value: 'low', label: s.kanbanPriorityLow),
                      (value: 'normal', label: s.kanbanPriorityNormal),
                      (value: 'high', label: s.kanbanPriorityHigh),
                    ],
                  );
                  if (v != null) setSheet(() => priority = v);
                },
              ),
              const SizedBox(height: 12),
              _formSelector(
                colors: colors,
                label: s.kanbanFieldAssignee,
                valueText: assignee.isEmpty ? s.kanbanAssigneeNone : assignee,
                valueColor: assignee.isEmpty
                    ? colors.textSecondary
                    : colors.accent,
                onTap: () async {
                  final v = await _pickOption(
                    title: s.kanbanFieldAssignee,
                    current: assignee,
                    options: [
                      (value: '', label: s.kanbanAssigneeNone),
                      for (final p in _profiles) (value: p.name, label: p.name),
                    ],
                  );
                  if (v != null) setSheet(() => assignee = v);
                },
              ),
              const SizedBox(height: 8),
              _assigneeHint(colors, s, assignee.isNotEmpty),
              if (!editing && modelOptionsSupported) ...[
                const SizedBox(height: 12),
                HermesListRow(
                  key: const ValueKey('kanban-create-model'),
                  icon: HIcons.memory_rounded,
                  title: s.kanbanCreateModel,
                  subtitle: createModel?.model.isNotEmpty == true
                      ? '${createModel!.provider}: ${createModel!.model}'
                      : s.kanbanProfileDefault,
                  onTap: modelOptionsLoading
                      ? null
                      : () async {
                          setSheet(() => modelOptionsLoading = true);
                          try {
                            createModelOptions ??= await _client
                                .getModelOptions();
                          } on DashboardHttpException catch (error) {
                            if (error.statusCode == 404 ||
                                error.statusCode == 405) {
                              if (sheetCtx.mounted) {
                                setSheet(() => modelOptionsSupported = false);
                              }
                              return;
                            }
                            rethrow;
                          } finally {
                            if (sheetCtx.mounted) {
                              setSheet(() => modelOptionsLoading = false);
                            }
                          }
                          if (!sheetCtx.mounted) return;
                          final options = createModelOptions!;
                          final picked = await showHermesModelPicker(
                            context: sheetCtx,
                            surfaceKey: const ValueKey(
                              'kanban-create-model-options-surface',
                            ),
                            keyPrefix: 'kanban-create-model',
                            title: s.kanbanCreateModel,
                            defaultLabel: s.kanbanProfileDefault,
                            defaultSubtitle: s.modelsBotAutoMainSlot,
                            current: createModel == null
                                ? const HermesModelChoice.defaultModel()
                                : HermesModelChoice(
                                    createModel!.provider,
                                    createModel!.model,
                                  ),
                            groups: [
                              for (final provider in options.providers)
                                HermesModelGroup(
                                  slug: provider.slug,
                                  name: provider.label,
                                  models: provider.models,
                                ),
                            ],
                          );
                          if (picked == null || !sheetCtx.mounted) return;
                          final effort = await _pickReasoning(
                            title: s.kanbanCreateReasoning,
                            current: createEffort,
                            inheritLabel: s.kanbanProfileDefault,
                            label: _Kanban020Copy.forContext(
                              sheetCtx,
                            ).effortLabel,
                          );
                          if (effort == null || !sheetCtx.mounted) return;
                          setSheet(() {
                            createModel = _KanbanModelChoice(
                              provider: picked.provider,
                              model: picked.model,
                            );
                            createEffort = effort;
                          });
                        },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _priorityLabel(Strings s, String value) {
    switch (value) {
      case 'low':
        return s.kanbanPriorityLow;
      case 'high':
        return s.kanbanPriorityHigh;
      default:
        return s.kanbanPriorityNormal;
    }
  }

  /// Nota bajo el selector de perfil: explica si la tarea se ejecutará o es
  /// solo una anotación. Sin perfil el dispatcher nunca la coge.
  Widget _assigneeHint(HermesThemeColors colors, Strings s, bool assigned) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          assigned ? HIcons.play_circle_outline : HIcons.sticky_note_2_outlined,
          size: 14,
          color: assigned ? colors.accent : colors.textSecondary,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            assigned ? s.kanbanAssigneeHintRun : s.kanbanAssigneeHintNote,
            style: TextStyle(
              fontSize: HermesType.captionSize,
              color: colors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  /// Campo de formulario con aspecto de input pero que abre un selector en
  /// hoja inferior al tocarlo. Evita el `DropdownButton` (texto en negrita del
  /// tema + el menú se solapaba sobre el título de la hoja). Texto en peso
  /// normal, legible.
  Widget _formSelector({
    required HermesThemeColors colors,
    required String label,
    required String valueText,
    required VoidCallback onTap,
    Color? valueColor,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: Icon(HIcons.expand_more_rounded, color: colors.accent),
        ),
        child: Text(
          valueText,
          style: TextStyle(
            fontSize: HermesType.textSize,
            fontWeight: FontWeight.w500,
            letterSpacing: 0,
            color: valueColor ?? colors.textPrimary,
          ),
        ),
      ),
    );
  }

  /// The reasoning level of a task with the shared pill; `''` follows the
  /// profile. Null if cancelled.
  Future<String?> _pickReasoning({
    required String title,
    required String current,
    required String inheritLabel,
    required String Function(String value) label,
  }) => showHermesReasoningPicker(
    context: context,
    surfaceKey: const ValueKey('kanban-option-surface'),
    title: title,
    selected: current,
    inheritLabel: inheritLabel,
    defaultLabel: inheritLabel,
    levels: [
      for (final value in kKanbanReasoningEfforts)
        HermesReasoningLevel(value, label(value)),
    ],
  );

  /// Selector genérico en hoja inferior (radio). Devuelve el valor elegido o
  /// null si se cancela. Tipografía controlada, sin solapamientos.
  Future<String?> _pickOption({
    required String title,
    required String current,
    required List<({String value, String label})> options,
  }) {
    final colors = Theme.of(context).hermes;
    return showHermesFloatingSurface<String>(
      context: context,
      surfaceKey: const ValueKey('kanban-option-surface'),
      maxWidth: 520,
      builder: (sheetCtx) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 10),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              HermesSpace.x5,
              HermesSpace.x4,
              HermesSpace.x5,
              HermesSpace.x2,
            ),
            child: Text(
              title,
              style: TextStyle(
                fontSize: HermesType.valueSize,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
          ),
          for (final o in options)
            ListTile(
              dense: true,
              title: Text(
                o.label,
                style: TextStyle(
                  fontSize: HermesType.textSize,
                  fontWeight: FontWeight.w500,
                  color: colors.textPrimary,
                ),
              ),
              trailing: o.value == current
                  ? Icon(HIcons.check_rounded, size: 18, color: colors.accent)
                  : null,
              onTap: () => Navigator.of(sheetCtx).pop(o.value),
            ),
        ],
      ),
    );
  }

  Widget _taskTemplateChip(
    HermesThemeColors colors,
    IconData icon,
    String label,
    VoidCallback onTap,
  ) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: colors.surfaceVariant.withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.divider.withValues(alpha: 0.5)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: colors.accent),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openTaskSheet(KanbanTask task) async {
    final colors = Theme.of(context).hermes;
    final copy = _Kanban020Copy.forContext(context);
    Future<KanbanTaskDetail> detailFuture = _client.getTaskDetail(
      task.id,
      board: _selectedBoard,
    );
    // Spec 080: the task detail is a full page with ONE scroll (the rich
    // content owns it), not a floating surface with nested scrolls.
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (sheetCtx) => Scaffold(
          key: const ValueKey('kanban-task-detail-surface'),
          appBar: HermesAppBar(
            centerTitle: false,
            title: Text(Strings.of(sheetCtx).kanbanUiTaskTitle),
          ),
          body: StatefulBuilder(
            builder: (sheetCtx, setSheet) => FutureBuilder<KanbanTaskDetail>(
              future: detailFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const SizedBox(
                    key: ValueKey('kanban-task-detail-loading'),
                    height: 220,
                    child: Center(child: ConsoleLoader.medium(showLabel: true)),
                  );
                }
                if (snapshot.hasError || snapshot.data == null) {
                  return _TaskDetailError(
                    colors: colors,
                    message: _humanError(snapshot.error ?? 'invalid task'),
                    onRetry: () {
                      setSheet(() {
                        detailFuture = _client.getTaskDetail(
                          task.id,
                          board: _selectedBoard,
                        );
                      });
                    },
                  );
                }
                final detail = snapshot.data!;

                void refreshDetail() {
                  if (!sheetCtx.mounted) return;
                  setSheet(() {
                    detailFuture = _client.getTaskDetail(
                      detail.task.id,
                      board: _selectedBoard,
                    );
                  });
                }

                Future<void> mutate(Future<void> Function() action) async {
                  try {
                    await action();
                    _scheduleRefresh();
                    refreshDetail();
                  } catch (error) {
                    if (!mounted) return;
                    _snack(_humanError(error));
                    if (error is DashboardHttpException &&
                        error.statusCode == 409) {
                      refreshDetail();
                    }
                  }
                }

                Future<void> guarded(Future<void> Function() action) async {
                  try {
                    await action();
                  } catch (error) {
                    if (mounted) _snack(_humanError(error));
                  }
                }

                final hydratedTask = detail.task;
                final notif = context
                    .findAncestorStateOfType<HermesAppState>()
                    ?.notifications;
                return KanbanTaskDetailSurface(
                  detail: detail,
                  readOnly: widget.connection.readOnly,
                  onAddComment: widget.connection.readOnly
                      ? null
                      : (body) => mutate(
                          () => _client.addComment(
                            hydratedTask.id,
                            body,
                            board: _selectedBoard,
                          ),
                        ),
                  onUploadAttachment: widget.connection.readOnly
                      ? null
                      : () => mutate(
                          () => _uploadTaskAttachment(hydratedTask.id),
                        ),
                  onDownloadAttachment: (attachment) =>
                      guarded(() => _downloadTaskAttachment(attachment)),
                  onDeleteAttachment: widget.connection.readOnly
                      ? null
                      : (attachment) =>
                            mutate(() => _deleteTaskAttachment(attachment)),
                  onInspectRun: (run) => guarded(() => _showRunInspection(run)),
                  onTerminateRun: widget.connection.readOnly
                      ? null
                      : (run) => mutate(() => _terminateRun(run)),
                  onShowLog: () => guarded(() => _showTaskLog(hydratedTask.id)),
                  onReclaim: widget.connection.readOnly
                      ? null
                      : () => mutate(() => _reclaimTask(hydratedTask)),
                  onReassign: widget.connection.readOnly
                      ? null
                      : () => mutate(() => _reassignTask(hydratedTask)),
                  onSpecify: widget.connection.readOnly
                      ? null
                      : () => mutate(() async {
                          if (!await _confirm020(
                            title: copy.specifyTitle,
                            body: copy.specifyBody,
                            confirmLabel: copy.specify,
                          )) {
                            return;
                          }
                          if (!await _verifyAppLock(copy.specifyTitle)) return;
                          final result = await _client.specifyTask(
                            hydratedTask.id,
                            author: 'mobile',
                            board: _selectedBoard,
                          );
                          if (!mounted) return;
                          _snack(
                            result.ok
                                ? copy.specifyStarted
                                : (result.reason ?? copy.actionUnavailable),
                            result.ok
                                ? FeedbackKind.routine
                                : FeedbackKind.error,
                          );
                        }),
                  onDecompose: widget.connection.readOnly
                      ? null
                      : () => mutate(() async {
                          if (!await _confirm020(
                            title: copy.decomposeTitle,
                            body: copy.decomposeBody,
                            confirmLabel: copy.decompose,
                          )) {
                            return;
                          }
                          if (!await _verifyAppLock(copy.decomposeTitle)) {
                            return;
                          }
                          final result = await _client.decomposeTask(
                            hydratedTask.id,
                            author: 'mobile',
                            board: _selectedBoard,
                          );
                          if (!mounted) return;
                          _snack(
                            result.ok
                                ? copy.decomposeResult(result.childIds.length)
                                : (result.reason ?? copy.actionUnavailable),
                            result.ok
                                ? FeedbackKind.routine
                                : FeedbackKind.error,
                          );
                        }),
                  onConfigureModel: detail.capabilities.isEmpty
                      ? null
                      : () => mutate(() => _configureTaskModel(hydratedTask)),
                  onOpenLinkedTask: (id) async {
                    Navigator.of(sheetCtx).pop();
                    await Future<void>.delayed(
                      const Duration(milliseconds: 350),
                    );
                    if (!mounted) return;
                    await _openTaskSheet(
                      KanbanTask(id: id, title: id, body: '', status: 'todo'),
                    );
                  },
                  onArchive: widget.connection.readOnly
                      ? null
                      : () async {
                          if (await _confirmArchive(hydratedTask) &&
                              sheetCtx.mounted) {
                            Navigator.of(sheetCtx).pop();
                          }
                        },
                  onDelete: widget.connection.readOnly
                      ? null
                      : () async {
                          if (await _confirmDelete(hydratedTask) &&
                              sheetCtx.mounted) {
                            Navigator.of(sheetCtx).pop();
                          }
                        },
                  onMove: widget.connection.readOnly
                      ? null
                      : () {
                          Navigator.of(sheetCtx).pop();
                          _pickMove(hydratedTask);
                        },
                  onEdit: widget.connection.readOnly
                      ? null
                      : () {
                          Navigator.of(sheetCtx).pop();
                          _openTaskForm(existing: hydratedTask);
                        },
                  notificationsMuted:
                      notif?.muteStore.kanbanMuted(
                        connId: widget.connection.id,
                        taskId: hydratedTask.id,
                      ) ??
                      false,
                  onToggleNotificationsMuted: notif == null
                      ? null
                      : (muted) async {
                          await notif.muteStore.setKanbanMuted(
                            connId: widget.connection.id,
                            taskId: hydratedTask.id,
                            muted: muted,
                          );
                          if (sheetCtx.mounted) setSheet(() {});
                        },
                  notifyWhenDone:
                      notif?.muteStore.kanbanNotifyDone(
                        connId: widget.connection.id,
                        taskId: hydratedTask.id,
                      ) ??
                      false,
                  onToggleNotifyWhenDone: notif == null
                      ? null
                      : (value) async {
                          await notif.muteStore.setKanbanNotifyDone(
                            connId: widget.connection.id,
                            taskId: hydratedTask.id,
                            value: value,
                          );
                          if (sheetCtx.mounted) setSheet(() {});
                        },
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Future<bool> _confirm020({
    required String title,
    required String body,
    required String confirmLabel,
    bool destructive = false,
  }) {
    final s = Strings.of(context);
    // Shared floating dialog shell (see hermes_premium_ui.dart) instead of a
    // raw AlertDialog: opaque surface, radius 22, no divider above the
    // actions, destructive action as a filled red pill.
    return showHermesConfirmDialog(
      context: context,
      title: title,
      message: body,
      confirmLabel: confirmLabel,
      cancelLabel: s.kanbanCancel,
      destructive: destructive,
    );
  }

  Future<void> _uploadTaskAttachment(String taskId) async {
    final copy = _Kanban020Copy.forContext(context);
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: false,
      withData: false,
    );
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.single;
    if (picked.size > kKanbanAttachmentMaxBytes) {
      _snack(copy.attachmentTooLarge);
      return;
    }
    final path = picked.path;
    if (path == null || path.isEmpty) {
      _snack(copy.attachmentUnavailable);
      return;
    }
    await _client.uploadAttachment(
      taskId,
      filePath: path,
      filename: picked.name,
      uploadedBy: 'mobile',
      board: _selectedBoard,
    );
    if (mounted) _snack(copy.attachmentUploaded, FeedbackKind.routine);
  }

  Future<void> _downloadTaskAttachment(KanbanAttachment attachment) async {
    final download = await _client.downloadAttachment(
      attachment.id,
      board: _selectedBoard,
    );
    if (!mounted) return;
    // Already in memory (the API caps it): written straight to the place
    // chosen, block by block; the result, or why it failed, is said.
    await saveBytesToDevice(
      context,
      download.bytes,
      name: attachment.safeFilename,
      source: 'tasks',
    );
  }

  Future<void> _deleteTaskAttachment(KanbanAttachment attachment) async {
    final copy = _Kanban020Copy.forContext(context);
    final confirmed = await _confirm020(
      title: copy.deleteAttachment,
      body: copy.deleteAttachmentBody(attachment.safeFilename),
      confirmLabel: copy.delete,
      destructive: true,
    );
    if (!confirmed) return;
    if (!await _verifyAppLock(copy.deleteAttachment)) return;
    await _client.deleteAttachment(attachment.id, board: _selectedBoard);
    if (mounted) _snack(copy.attachmentDeleted, FeedbackKind.routine);
  }

  Future<void> _showTaskLog(String taskId) async {
    final copy = _Kanban020Copy.forContext(context);
    final future = _client.getTaskLog(
      taskId,
      tailBytes: 65536,
      board: _selectedBoard,
    );
    // Spec 080: the worker log is a full page (HermesLogPage) with ONE
    // scroll, never a capped pane inside a floating surface.
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => KeyedSubtree(
          key: const ValueKey('kanban-log-surface'),
          child: FutureBuilder<KanbanTaskLog>(
            future: future,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return Scaffold(
                  appBar: HermesAppBar(title: Text(copy.workerLog)),
                  body: const Center(child: ConsoleLoader.large()),
                );
              }
              if (snapshot.hasError || snapshot.data == null) {
                return HermesLogPage(
                  title: copy.workerLog,
                  mono: false,
                  text: _humanError(snapshot.error ?? copy.actionUnavailable),
                );
              }
              final log = snapshot.data!;
              final hasLog = log.exists && log.content.isNotEmpty;
              return HermesLogPage(
                title: copy.workerLog,
                mono: hasLog,
                notice: log.truncated ? copy.logTruncated : null,
                text: hasLog ? log.content : copy.noLog,
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _showRunInspection(KanbanRun run) async {
    final colors = Theme.of(context).hermes;
    final copy = _Kanban020Copy.forContext(context);
    final future = _client.inspectRun(run.id, board: _selectedBoard);
    await showHermesFloatingSurface<void>(
      context: context,
      surfaceKey: const ValueKey('kanban-run-inspection-surface'),
      maxWidth: 520,
      builder: (_) => FutureBuilder<KanbanRunInspection>(
        future: future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox(
              height: 180,
              child: Center(child: ConsoleLoader.medium(showLabel: true)),
            );
          }
          if (snapshot.hasError || snapshot.data == null) {
            return Padding(
              padding: const EdgeInsets.all(22),
              child: Text(
                _humanError(snapshot.error ?? copy.actionUnavailable),
              ),
            );
          }
          final inspection = snapshot.data!;
          return Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${copy.runInspection} #${run.id}',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 14),
                _inspectionRow(
                  copy.alive,
                  inspection.alive ? copy.yes : copy.no,
                ),
                if (inspection.pid != null)
                  _inspectionRow('PID', '${inspection.pid}'),
                if (inspection.status?.isNotEmpty == true)
                  _inspectionRow(copy.status, inspection.status!),
                if (inspection.cpuPercent != null)
                  _inspectionRow('CPU', '${inspection.cpuPercent}%'),
                if (inspection.memoryRssBytes != null)
                  _inspectionRow(
                    copy.memory,
                    _formatBytes020(inspection.memoryRssBytes!),
                  ),
                if (inspection.numThreads != null)
                  _inspectionRow(copy.threads, '${inspection.numThreads}'),
                if (inspection.reason?.isNotEmpty == true)
                  _inspectionRow(copy.reason, inspection.reason!),
                if (inspection.error?.isNotEmpty == true)
                  _inspectionRow(copy.error, inspection.error!),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _inspectionRow(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 90,
          child: Text(
            label,
            style: const TextStyle(fontSize: HermesType.captionSize),
          ),
        ),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );

  Future<void> _terminateRun(KanbanRun run) async {
    final copy = _Kanban020Copy.forContext(context);
    if (!await _confirm020(
      title: copy.terminateTitle,
      body: copy.terminateBody(run.id),
      confirmLabel: copy.terminate,
      destructive: true,
    )) {
      return;
    }
    if (!await _verifyAppLock(copy.terminateTitle)) return;
    await _client.terminateRun(
      run.id,
      reason: 'Terminated from Hermes Console',
      board: _selectedBoard,
    );
    if (mounted) _snack(copy.runTerminated, FeedbackKind.routine);
  }

  Future<void> _reclaimTask(KanbanTask task) async {
    final copy = _Kanban020Copy.forContext(context);
    if (!await _confirm020(
      title: copy.reclaimTitle,
      body: copy.reclaimBody,
      confirmLabel: copy.reclaim,
      destructive: true,
    )) {
      return;
    }
    if (!await _verifyAppLock(copy.reclaimTitle)) return;
    await _client.reclaimTask(
      task.id,
      reason: 'Reclaimed from Hermes Console',
      board: _selectedBoard,
    );
    if (mounted) _snack(copy.taskReclaimed, FeedbackKind.routine);
  }

  Future<void> _reassignTask(KanbanTask task) async {
    final copy = _Kanban020Copy.forContext(context);
    await _ensureProfiles();
    if (!mounted) return;
    if (_profiles.isEmpty) {
      _snack(copy.actionUnavailable);
      return;
    }
    final profile = await _pickOption(
      title: copy.chooseProfile,
      current: task.assignee ?? '',
      options: [
        for (final profile in _profiles)
          (value: profile.name, label: profile.name),
      ],
    );
    if (profile == null || !mounted) return;
    if (!await _confirm020(
      title: copy.reassignTitle,
      body: copy.reassignBody(profile, task.status == 'running'),
      confirmLabel: copy.reassign,
    )) {
      return;
    }
    if (!await _verifyAppLock(copy.reassignTitle)) return;
    await _client.reassignTask(
      task.id,
      profile: profile,
      reclaimFirst: task.status == 'running',
      reason: 'Reassigned from Hermes Console',
      board: _selectedBoard,
    );
    if (mounted) _snack(copy.taskReassigned, FeedbackKind.routine);
  }

  Future<void> _configureTaskModel(KanbanTask task) async {
    final copy = _Kanban020Copy.forContext(context);
    KanbanModelOptions options;
    try {
      options = await _client.getModelOptions();
    } on DashboardHttpException catch (error) {
      if (error.statusCode == 404 || error.statusCode == 405) {
        _snack(copy.modelOptionsUnavailable);
        return;
      }
      rethrow;
    }
    if (!mounted) return;
    if (options.providers.isEmpty && task.modelOverride == null) {
      _snack(copy.modelOptionsUnavailable);
      return;
    }
    final picked = await showHermesModelPicker(
      context: context,
      surfaceKey: const ValueKey('kanban-model-options-surface'),
      keyPrefix: 'kanban-model',
      title: copy.chooseModel,
      defaultLabel: copy.inheritModel,
      defaultSubtitle: Strings.of(context).modelsBotAutoMainSlot,
      current: task.modelOverride?.isNotEmpty == true
          ? HermesModelChoice(task.providerOverride ?? '', task.modelOverride!)
          : const HermesModelChoice.defaultModel(),
      groups: [
        for (final provider in options.providers)
          HermesModelGroup(
            slug: provider.slug,
            name: provider.label,
            models: provider.models,
          ),
      ],
    );
    final selection = picked == null
        ? null
        : _KanbanModelChoice(provider: picked.provider, model: picked.model);
    if (selection == null || !mounted) return;
    final effort = await _pickReasoning(
      title: copy.reasoningEffort,
      current: task.reasoningEffort ?? '',
      inheritLabel: copy.inheritEffort,
      label: copy.effortLabel,
    );
    if (effort == null || !mounted) return;
    final modelLabel = selection.model.isEmpty
        ? copy.inheritModel
        : '${selection.provider}: ${selection.model}';
    if (!await _confirm020(
      title: copy.applyModelTitle,
      body: copy.applyModelBody(modelLabel, effort),
      confirmLabel: copy.apply,
    )) {
      return;
    }
    if (!await _verifyAppLock(copy.applyModelTitle)) return;
    await _client.updateTaskOverrides(
      task.id,
      model: selection.model,
      provider: selection.provider,
      reasoningEffort: effort,
      clearModel: selection.model.isEmpty,
      clearReasoningEffort: effort.isEmpty,
      board: _selectedBoard,
    );
    if (mounted) _snack(copy.modelApplied, FeedbackKind.routine);
  }

  String _formatBytes020(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }

  Future<bool> _confirmArchive(KanbanTask task) async {
    final s = Strings.of(context);
    final ok = await showHermesDialog<bool>(
      context: context,
      title: s.kanbanArchiveTitle,
      message: s.kanbanArchiveConfirm(task.title),
      actions: [
        HermesDialogAction(
          label: s.kanbanCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('kanban-archive-confirm'),
          label: s.kanbanArchive,
          value: true,
        ),
      ],
    );
    if (ok != true || !mounted) return false;
    if (!await _verifyAppLock(s.kanbanArchiveTitle) || !mounted) return false;
    try {
      await _client.archiveTask(task.id, board: _selectedBoard);
      if (!mounted) return true;
      _snack(s.kanbanArchived, FeedbackKind.routine);
      _scheduleRefresh();
      return true;
    } catch (e) {
      if (!mounted) return false;
      _snack(_humanError(e));
      return false;
    }
  }

  Future<bool> _confirmDelete(KanbanTask task) async {
    final s = Strings.of(context);
    final ok = await showHermesDialog<bool>(
      context: context,
      title: s.kanbanDeleteTitle,
      message: s.kanbanDeletePermanentConfirm(task.title),
      actions: [
        HermesDialogAction(
          label: s.kanbanCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('kanban-delete-confirm'),
          label: s.kanbanDeletePermanent,
          value: true,
          style: HermesDialogActionStyle.destructive,
        ),
      ],
    );
    if (ok != true || !mounted) return false;
    if (!await _verifyAppLock(s.kanbanDeleteTitle) || !mounted) return false;
    await _delete(task);
    return true;
  }
}

/// Un grupo humano de la bandeja (proyección de varios estados del motor).
class _TaskGroup {
  final String key;
  final String label;
  final String shortLabel; // etiqueta corta para el badge de cada tarjeta
  final IconData icon;
  final Color color;
  final List<KanbanTask> tasks;

  const _TaskGroup(
    this.key,
    this.label,
    this.shortLabel,
    this.icon,
    this.color,
    this.tasks,
  );
}

class _FilterSummary extends StatelessWidget {
  final HermesThemeColors colors;
  final String label;
  final String query;
  final String clearLabel;
  final VoidCallback onClear;

  const _FilterSummary({
    required this.colors,
    required this.label,
    required this.query,
    required this.clearLabel,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x3,
        HermesSpace.x2,
        6,
        HermesSpace.x2,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceVariant.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.divider.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          Icon(HIcons.filter_alt_rounded, size: 16, color: colors.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              query.isEmpty ? label : '$label · $query',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: HermesType.supportSize,
                color: colors.textSecondary,
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('kanban-clear-filters'),
            tooltip: clearLabel,
            visualDensity: VisualDensity.compact,
            onPressed: onClear,
            icon: const Icon(HIcons.close_rounded, size: 18),
          ),
        ],
      ),
    );
  }
}

class _TaskDetailError extends StatelessWidget {
  final HermesThemeColors colors;
  final String message;
  final VoidCallback onRetry;

  const _TaskDetailError({
    required this.colors,
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    return Padding(
      key: const ValueKey('kanban-task-detail-error'),
      padding: const EdgeInsets.all(HermesSpace.x6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(HIcons.cloud_off_rounded, size: 34, color: colors.textSecondary),
          const SizedBox(height: 12),
          Text(
            s.kanbanDetailLoadError,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: colors.textSecondary),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const ValueKey('kanban-task-detail-retry'),
            style: FilledButton.styleFrom(backgroundColor: colors.accent),
            onPressed: onRetry,
            icon: Icon(HIcons.refresh_rounded, color: colors.onAccent),
            label: Text(
              s.kanbanRetry,
              style: TextStyle(color: colors.onAccent),
            ),
          ),
        ],
      ),
    );
  }
}

/// Cabecera de sección de la bandeja: icono + nombre + recuento. Opcionalmente
/// una acción "Limpiar" a la derecha (solo en Hechas).
/// Cabecera de sección: nombre + recuento, sin caja. Opcionalmente una
/// acción "Limpiar" a la derecha (solo en Hechas).
class _GroupHeader extends StatelessWidget {
  final HermesThemeColors colors;
  final _TaskGroup group;
  final VoidCallback? onClear;
  final String? clearLabel;

  const _GroupHeader({
    required this.colors,
    required this.group,
    this.onClear,
    this.clearLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(
            child: Text(
              group.label.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
                color: colors.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${group.tasks.length}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: colors.textSecondary.withValues(alpha: 0.75),
            ),
          ),
          if (onClear != null) ...[
            const SizedBox(width: 6),
            TextButton.icon(
              key: ValueKey('kanban-clear-${group.key}'),
              onPressed: onClear,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x2),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: Icon(
                HIcons.cleaning_services_outlined,
                size: 14,
                color: colors.textSecondary,
              ),
              label: Text(
                clearLabel ?? '',
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Círculo con la inicial de quien lleva la tarea (perfil/bot). Sin avatar
/// real: es una etiqueta visual ligera, no una carga de imagen de perfil.
class _TaskAvatar extends StatelessWidget {
  final HermesThemeColors colors;
  final String assignee;

  const _TaskAvatar({required this.colors, required this.assignee});

  @override
  Widget build(BuildContext context) {
    final initial = assignee.isNotEmpty ? assignee[0].toUpperCase() : '';
    return Container(
      width: 20,
      height: 20,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.textPrimary.withValues(alpha: 0.10),
        shape: BoxShape.circle,
      ),
      child: initial.isEmpty
          ? Icon(
              HIcons.sticky_note_2_outlined,
              size: 11,
              color: colors.textSecondary,
            )
          : Text(
              initial,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
    );
  }
}

/// Contenido de una fila de tarea (título + quién la lleva + estado/tiempo).
/// Se reutiliza tal cual dentro de la tarjeta agrupada de "Lista" y dentro de
/// la tarjeta suelta de "Tablero"; sólo cambia lo que la envuelve por fuera.
class _TaskRowTile extends StatelessWidget {
  final HermesThemeColors colors;
  final KanbanTask task;
  final String trailing;
  final Color trailingColor;
  final VoidCallback onTap;

  const _TaskRowTile({
    required this.colors,
    required this.task,
    required this.trailing,
    required this.trailingColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final assignee = (task.assignee ?? '').trim();
    final hasAssignee = assignee.isNotEmpty;
    final highPrio = task.priority == 'high';
    return InkWell(
      key: ValueKey('kanban-task-${task.id}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.x4,
          13,
          HermesSpace.x4,
          13,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    task.title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      height: 1.35,
                      letterSpacing: -0.1,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                if (highPrio) ...[
                  const SizedBox(width: 6),
                  Icon(
                    HIcons.priority_high_rounded,
                    size: 14,
                    color: colors.error,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                _TaskAvatar(colors: colors, assignee: assignee),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    hasAssignee ? '@$assignee' : s.kanbanUnassigned,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: HermesType.supportSize,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
                if (task.commentCount > 0) ...[
                  Icon(
                    HIcons.mode_comment_outlined,
                    size: 12,
                    color: colors.textSecondary,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '${task.commentCount}',
                    style: TextStyle(
                      fontSize: HermesType.captionSize,
                      color: colors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Text(
                  trailing,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: HermesType.supportSize,
                    color: trailingColor,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Vista "Lista": un grupo entero es una única superficie redondeada con las
/// tareas separadas por líneas finas, en vez de tarjetas sueltas.
class _TaskListGroupCard extends StatelessWidget {
  final HermesThemeColors colors;
  final _TaskGroup group;
  final String Function(KanbanTask) trailingFor;
  final Color trailingColor;
  final ValueChanged<KanbanTask> onTapTask;

  const _TaskListGroupCard({
    required this.colors,
    required this.group,
    required this.trailingFor,
    required this.trailingColor,
    required this.onTapTask,
  });

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < group.tasks.length; i++) ...[
              if (i > 0)
                Padding(
                  padding: const EdgeInsets.only(left: HermesSpace.x4),
                  child: Divider(
                    height: 1,
                    thickness: 1,
                    color: colors.divider.withValues(alpha: 0.5),
                  ),
                ),
              _TaskRowTile(
                colors: colors,
                task: group.tasks[i],
                trailing: trailingFor(group.tasks[i]),
                trailingColor: trailingColor,
                onTap: () => onTapTask(group.tasks[i]),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Tarjeta suelta de "Tablero": mismo contenido que en Lista, pero cada
/// tarea es su propia superficie redondeada (columnas, no secciones).
class _BoardTaskCard extends StatelessWidget {
  final HermesThemeColors colors;
  final KanbanTask task;
  final String trailing;
  final Color trailingColor;
  final VoidCallback onTap;
  final bool elevated;

  const _BoardTaskCard({
    required this.colors,
    required this.task,
    required this.trailing,
    required this.trailingColor,
    required this.onTap,
    this.elevated = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final chrome = HermesChrome.of(colors);
    // Elevada, la tarjeta flota como una pieza del chrome: su línea y su
    // sombra (ninguna en sólido, L3b).
    return DecoratedBox(
      decoration: BoxDecoration(
        color: elevated ? colors.surfaceVariant : colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: elevated ? Border.all(color: chrome.line) : null,
        boxShadow: elevated ? chrome.shadow : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: _TaskRowTile(
          colors: colors,
          task: task,
          trailing: trailing,
          trailingColor: trailingColor,
          onTap: onTap,
        ),
      ),
    );
  }
}

/// Placeholder que deja una tarjeta en su columna de origen mientras se
/// arrastra a otra (mismo hueco discreto del mockup "Tablero · arrastrando").
class _BoardDragPlaceholder extends StatelessWidget {
  const _BoardDragPlaceholder();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 76,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
    );
  }
}

/// Una columna del tablero: cabecera + tarjetas arrastrables + zona de
/// destino. El arrastre reutiliza [onDropTask] (que en la pantalla llama al
/// mismo [_TasksScreenState._move] de siempre); esta clase sólo dibuja.
class _BoardColumn extends StatelessWidget {
  final HermesThemeColors colors;
  final _TaskGroup group;
  final bool canDrop;
  final String Function(KanbanTask) trailingFor;
  final Color trailingColor;
  final ValueChanged<KanbanTask> onTapTask;
  final ValueChanged<KanbanTask> onDropTask;

  const _BoardColumn({
    required this.colors,
    required this.group,
    required this.canDrop,
    required this.trailingFor,
    required this.trailingColor,
    required this.onTapTask,
    required this.onDropTask,
  });

  @override
  Widget build(BuildContext context) {
    // The column's name is its first row, plain, as a section of the Lista:
    // it rests below the floating controls and scrolls away with its cards.
    const top = HermesStickyControls.extent + 6;
    // The last one ends clear of the fade before the dock, or of the system
    // bar when there is no dock.
    final bottom =
        HermesBottomFade.defaultExtent +
        12 +
        MediaQuery.paddingOf(context).bottom +
        (DockScrollClearance.maybeOf(context) ?? 0);
    return SizedBox(
      width: 260,
      child: DragTarget<KanbanTask>(
        onWillAcceptWithDetails: (_) => canDrop,
        onAcceptWithDetails: (details) => onDropTask(details.data),
        builder: (context, candidateData, rejectedData) {
          return Stack(
            fit: StackFit.expand,
            children: [
              if (candidateData.isNotEmpty)
                Positioned.fill(
                  top: top - 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.03),
                      borderRadius: BorderRadius.circular(18),
                    ),
                  ),
                ),
              ListView.separated(
                key: ValueKey('kanban-board-column-${group.key}'),
                clipBehavior: hermesUnderHeader,
                padding: EdgeInsets.only(top: top, bottom: bottom),
                itemCount: group.tasks.length + 1,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      key: ValueKey('kanban-board-header-${group.key}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: HermesSpace.x1,
                      ),
                      child: _GroupHeader(colors: colors, group: group),
                    );
                  }
                  final task = group.tasks[index - 1];
                  final card = _BoardTaskCard(
                    key: ValueKey('kanban-board-task-${task.id}'),
                    colors: colors,
                    task: task,
                    trailing: trailingFor(task),
                    trailingColor: trailingColor,
                    onTap: () => onTapTask(task),
                  );
                  if (!canDrop) return card;
                  return LongPressDraggable<KanbanTask>(
                    data: task,
                    childWhenDragging: const _BoardDragPlaceholder(),
                    feedback: Material(
                      color: Colors.transparent,
                      child: Transform.rotate(
                        angle: -2.5 * math.pi / 180,
                        child: Transform.scale(
                          scale: 1.04,
                          child: SizedBox(
                            width: 260,
                            child: _BoardTaskCard(
                              colors: colors,
                              task: task,
                              trailing: trailingFor(task),
                              trailingColor: trailingColor,
                              onTap: () {},
                              elevated: true,
                            ),
                          ),
                        ),
                      ),
                    ),
                    child: card,
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Una columna del tablero de la piel nueva: cabecera con tono y ayuda,
/// tarjetas arrastrables y hueco si no hay ninguna. Soltar una tarjeta llama
/// a [onDropTask], que en la pantalla es el mismo `_move` con comprobación.
class _SkinBoardColumn extends StatelessWidget {
  final KanbanColumn column;
  final String title;
  final KanbanColumnStyle style;
  final String emptyLabel;
  final bool canDrag;
  final Widget Function(KanbanTask task, {bool elevated}) cardFor;
  final ValueChanged<KanbanTask> onDropTask;

  const _SkinBoardColumn({
    required this.column,
    required this.title,
    required this.style,
    required this.emptyLabel,
    required this.canDrag,
    required this.cardFor,
    required this.onDropTask,
  });

  static const double _width = 272;

  @override
  Widget build(BuildContext context) {
    // The column's name is its first row: it rests below the floating header
    // and scrolls away with its cards.
    const top = HermesStickyControls.extent + HermesSpace.x2;
    final bottom =
        HermesBottomFade.defaultExtent +
        HermesSpace.x3 +
        MediaQuery.paddingOf(context).bottom +
        (DockScrollClearance.maybeOf(context) ?? 0) +
        (canDrag ? 0 : 72);
    final empty = column.tasks.isEmpty;
    return SizedBox(
      width: _width,
      child: DragTarget<KanbanTask>(
        onWillAcceptWithDetails: (details) =>
            canDrag && details.data.status != column.name,
        onAcceptWithDetails: (details) => onDropTask(details.data),
        builder: (context, candidateData, rejectedData) {
          return Stack(
            fit: StackFit.expand,
            children: [
              if (candidateData.isNotEmpty)
                Positioned.fill(
                  top: top - HermesSpace.x1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: style.tone.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(HermesRadius.row),
                    ),
                  ),
                ),
              ListView.separated(
                key: ValueKey('kanban-board-column-${column.name}'),
                clipBehavior: hermesUnderHeader,
                padding: EdgeInsets.only(top: top, bottom: bottom),
                itemCount: column.tasks.length + 1 + (empty ? 1 : 0),
                separatorBuilder: (_, _) =>
                    const SizedBox(height: HermesSpace.x2),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return KanbanColumnHeader(
                      key: ValueKey('kanban-board-header-${column.name}'),
                      title: title,
                      count: column.tasks.length,
                      tone: style.tone,
                      help: style.help,
                    );
                  }
                  if (empty) return KanbanColumnEmpty(message: emptyLabel);
                  final task = column.tasks[index - 1];
                  final card = cardFor(task);
                  if (!canDrag) return card;
                  return LongPressDraggable<KanbanTask>(
                    data: task,
                    childWhenDragging: Opacity(opacity: 0.35, child: card),
                    feedback: SizedBox(
                      width: _width,
                      child: cardFor(task, elevated: true),
                    ),
                    child: card,
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final HermesThemeColors colors;
  final String message;
  final VoidCallback onRetry;

  const _ErrorState({
    required this.colors,
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              HIcons.cloud_off_rounded,
              size: 40,
              color: colors.textSecondary,
            ),
            const SizedBox(height: 14),
            Text(
              Strings.of(context).kanbanLoadError,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: HermesType.textSize,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: HermesType.supportSize,
                color: colors.textSecondary,
              ),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: colors.accent),
              onPressed: onRetry,
              icon: Icon(HIcons.refresh, color: colors.onAccent),
              label: Text(
                Strings.of(context).kanbanRetry,
                style: TextStyle(color: colors.onAccent),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final HermesThemeColors colors;
  final bool readOnly;
  final VoidCallback onCreate;
  final VoidCallback onHelp;

  const _EmptyState({
    required this.colors,
    required this.readOnly,
    required this.onCreate,
    required this.onHelp,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(HermesSpace.x8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              HIcons.dashboard_customize_outlined,
              size: 46,
              color: colors.accent,
            ),
            const SizedBox(height: 16),
            Text(
              s.kanbanEmptyTitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              s.kanbanEmptyBody,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: HermesType.valueSize,
                height: 1.5,
                color: colors.textSecondary,
              ),
            ),
            const SizedBox(height: 20),
            if (!readOnly)
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: colors.accent),
                onPressed: onCreate,
                icon: Icon(HIcons.add, color: colors.onAccent),
                label: Text(
                  s.kanbanEmptyCta,
                  style: TextStyle(color: colors.onAccent),
                ),
              ),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: onHelp,
              icon: Icon(
                HIcons.help_outline_rounded,
                size: 16,
                color: colors.accent,
              ),
              label: Text(
                s.kanbanHelpTooltip,
                style: TextStyle(color: colors.accent),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _KanbanModelChoice {
  final String provider;
  final String model;

  const _KanbanModelChoice({required this.provider, required this.model});
}

/// Localized copy for task operations.
class _Kanban020Copy {
  final Strings _strings;

  const _Kanban020Copy._(this._strings);

  factory _Kanban020Copy.forContext(BuildContext context) =>
      _Kanban020Copy._(Strings.of(context));

  String get bulkPartialTitle => _strings.i18n131TasksBulkPartialTitle;
  String bulkPartial(int ok, int failed) =>
      _strings.i18n131TasksBulkPartial(ok, failed);
  String get actionUnavailable => _strings.i18n131TasksActionUnavailable;
  String get specify => _strings.i18n131TasksSpecify;
  String get specifyTitle => _strings.i18n131TasksSpecifyTitle;
  String get specifyBody => _strings.i18n131TasksSpecifyBody;
  String get specifyStarted => _strings.i18n131TasksSpecifyStarted;
  String get decompose => _strings.i18n131TasksDecompose;
  String get decomposeTitle => _strings.i18n131TasksDecomposeTitle;
  String get decomposeBody => _strings.i18n131TasksDecomposeBody;
  String decomposeResult(int count) =>
      _strings.i18n131TasksDecomposeResult(count);
  String get attachmentTooLarge => _strings.i18n131TasksAttachmentTooLarge;
  String get attachmentUnavailable =>
      _strings.i18n131TasksAttachmentUnavailable;
  String get attachmentUploaded => _strings.i18n131TasksAttachmentUploaded;
  String get deleteAttachment => _strings.i18n131TasksDeleteAttachment;
  String deleteAttachmentBody(String name) =>
      _strings.i18n131TasksDeleteAttachmentBody(name);
  String get delete => _strings.i18n131TasksDelete;
  String get attachmentDeleted => _strings.i18n131TasksAttachmentDeleted;
  String get workerLog => _strings.i18n131TasksWorkerLog;
  String get noLog => _strings.i18n131TasksNoLog;
  String get logTruncated => _strings.i18n131TasksLogTruncated;
  String get runInspection => _strings.i18n131TasksRunInspection;
  String get alive => _strings.i18n131TasksAlive;
  String get yes => _strings.i18n131TasksYes;
  String get no => _strings.i18n131TasksNo;
  String get status => _strings.i18n131TasksStatus;
  String get memory => _strings.i18n131TasksMemory;
  String get threads => _strings.i18n131TasksThreads;
  String get reason => _strings.i18n131TasksReason;
  String get error => _strings.i18n131TasksError;
  String get terminate => _strings.i18n131TasksTerminate;
  String get terminateTitle => _strings.i18n131TasksTerminateTitle;
  String terminateBody(int id) => _strings.i18n131TasksTerminateBody(id);
  String get runTerminated => _strings.i18n131TasksRunTerminated;
  String get reclaim => _strings.i18n131TasksReclaim;
  String get reclaimTitle => _strings.i18n131TasksReclaimTitle;
  String get reclaimBody => _strings.i18n131TasksReclaimBody;
  String get taskReclaimed => _strings.i18n131TasksTaskReclaimed;
  String get chooseProfile => _strings.i18n131TasksChooseProfile;
  String get reassign => _strings.i18n131TasksReassign;
  String get reassignTitle => _strings.i18n131TasksReassignTitle;
  String reassignBody(String profile, bool reclaims) => (reclaims
      ? _strings.i18n131TasksReassignBodyReclaims(profile)
      : _strings.i18n131TasksReassignBody(profile));
  String get taskReassigned => _strings.i18n131TasksTaskReassigned;
  String get modelOptionsUnavailable =>
      _strings.i18n131TasksModelOptionsUnavailable;
  String get chooseModel => _strings.i18n131TasksChooseModel;
  String get inheritModel => _strings.i18n131TasksInheritModel;
  String get reasoningEffort => _strings.i18n131TasksReasoningEffort;
  String get inheritEffort => _strings.i18n131TasksInheritEffort;
  String effortLabel(String value) {
    if (value == 'none') return _strings.i18n131TasksEffortLabelNone;
    if (value == 'minimal') return _strings.i18n131TasksEffortLabelMinimal;
    if (value == 'low') return _strings.i18n131TasksEffortLabelLow;
    if (value == 'medium') return _strings.i18n131TasksEffortLabelMedium;
    if (value == 'high') return _strings.i18n131TasksEffortLabelHigh;
    if (value == 'xhigh') return _strings.i18n131TasksEffortLabelXhigh;
    if (value == 'max') return _strings.i18n131TasksEffortLabelMax;
    return _strings.i18n131TasksEffortLabelUltra;
  }

  String get applyModelTitle => _strings.i18n131TasksApplyModelTitle;
  String applyModelBody(String model, String effort) {
    final effortLabelValue = effort.isEmpty
        ? inheritEffort
        : effortLabel(effort);
    return _strings.i18n131TasksApplyModelBody(model, effortLabelValue);
  }

  String get apply => _strings.i18n131TasksApply;
  String get modelApplied => _strings.i18n131TasksModelApplied;
}
