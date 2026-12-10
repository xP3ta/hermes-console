import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'traffic_counter.dart';

/// Medir en el móvil qué lee cada pantalla al abrirse (el propietario, 8 dic: «seguro
/// hay más cosas en la app que son una basura de lentas porque usan RPC
/// donde no toca»). Generaliza la línea `[extensiones]` de Extensiones
/// (`CapabilitiesSnapshot.readTimingLog`) a todas las lecturas.
///
/// Al abrir una pantalla empieza la carga `#<n>`: desde el menú, una tarjeta
/// de Inicio, el dock, una notificación o una pestaña restaurada (la marca va
/// en el `initState` de cada pantalla auditada; la pestaña Cambios del chat
/// también al elegirla). Cada lectura que se pide en los [window] siguientes
/// deja en logcat cuándo se pidió y cuándo llegó, contado desde que se abrió:
///
/// ```text
/// [lecturas] #<n> <pantalla> abierta t=0ms
/// [lecturas] #<n> <pantalla> <lectura> pedida t=<ms>ms
/// [lecturas] #<n> <pantalla> <lectura> t=<ms>ms ok|fallo
/// ```
///
/// `<lectura>` es `rpc <método>` (gateway), `rpc-agentes <método>` (socket
/// del plugin console-agents) o `<VERBO> <ruta>` (REST, la forma de la ruta
/// de [TrafficCounter.normalizePath]: sin query, un segmento que no es una
/// palabra fija del API sale `:id`). Nunca parámetros ni contenido.
///
/// La atribución es por ventana de tiempo, no causal: una lectura de fondo
/// (sondeo, socket del chat, precalentado) que se pida mientras la ventana
/// está abierta sale también, con el nombre de la pantalla abierta. Abrir
/// otra pantalla cierra la ventana anterior; las lecturas ya pedidas siguen
/// diciendo su llegada con su número de carga.
final class ScreenReadTiming {
  ScreenReadTiming._();

  /// Dónde va cada línea; en el móvil, logcat (como `[extensiones]`).
  static void Function(String line) log = _print;

  static void _print(String line) {
    // Not in `flutter test` output (noise in every widget test); a test
    // that wants the lines sets [log].
    if (!_underTest) debugPrint(line);
  }

  static final bool _underTest =
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  /// How soon a screen's own mark (its `initState`) may claim the mark of
  /// the action that opened it (the menu, the Git tab).
  static const sameOpening = Duration(seconds: 2);

  /// Cuánto después de abrir se atribuyen las lecturas que se piden: el
  /// plazo de una lectura de lista de Desktop
  /// (`DEFAULT_GATEWAY_REQUEST_TIMEOUT_MS`, apps/desktop/src/api/client.ts).
  static Duration window = const Duration(seconds: 30);

  static int _loads = 0;
  static _Load? _open;

  static final _screen = RegExp(r'^[A-Za-z][A-Za-z0-9_-]{0,31}$');
  static final _method = RegExp(r'^[a-z][a-z0-9_.]{0,63}$');
  static const _verbs = {'GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD'};

  /// Se abrió [screen] (una palabra fija, p. ej. `sessions`): empieza otra
  /// carga y cierra la anterior.
  ///
  /// Sin [owner] es la acción que la abre (el menú, la pestaña Git, abrir
  /// un chat): siempre una carga nueva. Con [owner] es la propia pantalla
  /// (su `State`), y la identidad es esa instancia, no el nombre: reclama la
  /// carga de la acción que la abrió si es de su nombre, nadie la ha
  /// reclamado aún y es de hace menos de [sameOpening]; si no, abre la suya.
  /// Así cerrar y reabrir una pantalla, aunque sea en menos de 2 s, son dos
  /// aperturas, y el menú más la pantalla, una.
  static void opened(String screen, {Object? owner}) {
    final name = _screen.hasMatch(screen) ? screen : 'otra';
    final open = _open;
    if (owner != null &&
        open != null &&
        !open.claimed &&
        open.screen == name &&
        open.watch.elapsed < sameOpening) {
      open.claimed = true;
      return;
    }
    final load = _Load(++_loads, name, Stopwatch()..start())
      ..claimed = owner != null;
    _open = load;
    log('[lecturas] #${load.number} ${load.screen} abierta t=0ms');
  }

  /// [screen] se ve otra vez: se cerró la ruta que la tapaba (su
  /// `didPopNext`). Es otra apertura de [owner] solo si sigue siendo la
  /// ruta de arriba al acabar ese paso (una microtarea): el menú, de una
  /// sección a otra, vuelve a Inicio (`popUntil`) y empuja la nueva en el
  /// mismo paso (`hermes_drawer.dart`, `_go`); Inicio solo está de paso y la
  /// carga es de la sección (coordinación, 8 dic: la carga fantasma «home»).
  ///
  /// Se mira `isCurrent`, no `secondaryAnimation` como en el refresco de
  /// Inicio: con la ruta cerrada aún deslizándose, la animación secundaria
  /// de Inicio sigue dando el `reverse` de esa ruta aunque la nueva ya esté
  /// empujada encima (test/home_status_requests_test, «section to section
  /// through the drawer»). Durante el propio `didPopNext` la ruta que se
  /// cierra aún cuenta como presente; al acabar el paso ya no.
  static void revealed(
    String screen, {
    required State owner,
    required ModalRoute<Object?>? route,
  }) {
    scheduleMicrotask(() {
      if (!owner.mounted || route == null || !route.isCurrent) return;
      opened(screen, owner: owner);
    });
  }

  /// Nombre de una llamada JSON-RPC al gateway: solo el método.
  static String rpc(String method) =>
      'rpc ${_method.hasMatch(method) ? method : ':id'}';

  /// Nombre de una llamada al socket del plugin console-agents.
  static String agents(String method) =>
      'rpc-agentes ${_method.hasMatch(method) ? method : ':id'}';

  /// Nombre de una petición REST: verbo y forma de la ruta.
  static String rest(String method, String path) {
    final verb = method.toUpperCase();
    return '${_verbs.contains(verb) ? verb : 'OTRO'} '
        '${TrafficCounter.normalizePath(path)}';
  }

  /// Una lectura [read] empieza ahora. Null si no hay ventana abierta (nada
  /// que medir, y nada se toca).
  static ScreenRead? start(String read) {
    final load = _open;
    if (load == null) return null;
    if (load.watch.elapsed > window) {
      _open = null;
      return null;
    }
    final at = load.watch.elapsedMilliseconds;
    log('[lecturas] #${load.number} ${load.screen} $read pedida t=${at}ms');
    return ScreenRead._(load, read);
  }

  /// Como [start], y dice la llegada cuando [call] termine. Devuelve lo que
  /// el que llama debe esperar: [call] mismo sin ventana abierta; con ella,
  /// un futuro con su mismo valor o su mismo error, de modo que un error que
  /// nadie espera sigue llegando como no manejado (no lo absorbe el log).
  static Future<T> wrap<T>(String read, Future<T> call) {
    final timed = start(read);
    if (timed == null) return call;
    return call.then(
      (value) {
        timed.done(ok: true);
        return value;
      },
      onError: (Object error, StackTrace stackTrace) {
        timed.done(ok: false);
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
  }

  @visibleForTesting
  static void reset() {
    _open = null;
    log = _print;
    window = const Duration(seconds: 30);
  }
}

final class _Load {
  _Load(this.number, this.screen, this.watch);

  final int number;
  final String screen;
  final Stopwatch watch;

  /// A screen instance has taken this load as its own opening.
  bool claimed = false;
}

/// Marks the opening of [screen] when it is first mounted, owned by this
/// instance ([ScreenReadTiming.opened] with `owner`), for a screen built from
/// parts that are also used elsewhere: the chat's «Cambios» sheet wraps its
/// panel in it, so the same changes view in the Git hub or a thread's panel
/// is not counted as «cambios».
class ScreenReadMark extends StatefulWidget {
  const ScreenReadMark({required this.screen, required this.child, super.key});

  final String screen;
  final Widget child;

  @override
  State<ScreenReadMark> createState() => _ScreenReadMarkState();
}

class _ScreenReadMarkState extends State<ScreenReadMark> {
  @override
  void initState() {
    super.initState();
    ScreenReadTiming.opened(widget.screen, owner: this);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Una lectura en curso de una carga: [done] escribe su llegada (una vez).
final class ScreenRead {
  ScreenRead._(this._load, this._read);

  final _Load _load;
  final String _read;
  bool _done = false;

  void done({required bool ok}) {
    if (_done) return;
    _done = true;
    ScreenReadTiming.log(
      '[lecturas] #${_load.number} ${_load.screen} $_read '
      't=${_load.watch.elapsedMilliseconds}ms ${ok ? 'ok' : 'fallo'}',
    );
  }
}
