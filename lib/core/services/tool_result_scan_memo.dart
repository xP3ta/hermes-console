import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../utils/byte_bounded_lru_cache.dart';

/// Los escaneos de medios de un resultado de herramienta (PERF-150, E1).
enum ToolResultScan {
  /// `GeneratedImageService.imageReferencesFromResult`.
  generatedImage,

  /// `GeneratedMediaService.referencesFromToolText`.
  toolText,

  /// `GeneratedMediaService.referencesFromToolResult('image_generate', …)`.
  imageProducer,

  /// `GeneratedMediaService.referencesFromToolResult('video_generate', …)`.
  videoProducer,
}

/// Punto único por el que pasan los escaneos de medios de un resultado de
/// herramienta, que memoriza su resultado.
///
/// PERF-150: al bajar historial, la asociación de medios del chat activo
/// vuelve a escanear todos los resultados ya cargados en cada página, y lo
/// hace tres veces por página (198.959 escaneos para unos 3,5 mil resultados
/// en el chat grande: 13,8 s de 19,2 s en host). Los escaneos son funciones
/// puras del texto del resultado, y una fila cargada trae el mismo `String`
/// en cada pasada: con esto cada resultado se escanea una vez y después se
/// lee de memoria, como hace Desktop con su `WeakMap` por identidad.
///
/// La clave es el propio texto (`==` de `String` mira antes `identical`, y la
/// VM guarda su hash). Solo se memorizan textos: un resultado ya decodificado
/// (mapa) puede mutar y se escanea cada vez, como antes. Lo devuelto es
/// inmutable en todas las funciones de escaneo, así que compartirlo es
/// seguro.
///
/// Tope por caracteres y por entradas, con desalojo del menos usado. Holgado
/// a propósito: cada pasada recorre los resultados en el mismo orden, y una
/// memoria menor que el historial cargado desalojaría justo el siguiente que
/// se va a pedir (acierto 0 %). Lo retenido son textos que el transcript ya
/// tiene en memoria mientras el chat está abierto.
///
/// Esas claves son texto privado (salidas de terminal, rutas): la memoria se
/// vacía con las demás cachés de render privadas (App Lock, desconexión) y
/// cuando cambia la autoridad de cualquier conexión (no sabe de cuál es cada
/// resultado; volver a escanear es barato).
abstract final class ToolResultScanMemo {
  /// Caracteres de clave retenidos como mucho (el chat grande medido tenía
  /// 16,8 M de contenido en total).
  static const int maxChars = 24 * 1024 * 1024;

  /// Resultados retenidos como mucho (el chat grande tenía ≈3,5 mil).
  static const int maxEntries = 16384;

  static final LinkedHashMap<String, List<Object?>> _entries =
      LinkedHashMap<String, List<Object?>>();
  static int _chars = 0;
  static bool _registered = false;

  /// Apagado, cada llamada escanea (tests de equivalencia).
  @visibleForTesting
  static bool enabled = true;

  /// Escaneos reales de texto hechos (no los servidos de memoria): los que
  /// decodifican JSON o recorren el texto del resultado.
  @visibleForTesting
  static int debugScans = 0;

  /// Escaneos de un resultado ya decodificado (mapa), que no se memorizan.
  /// Casi todos son revalidaciones de una sola ruta de imagen ya asociada
  /// (`{'success': true, 'image': …}`): baratas, sin JSON que decodificar.
  @visibleForTesting
  static int debugMapScans = 0;

  static T scan<T>(ToolResultScan kind, Object? raw, T Function() compute) {
    if (raw is! String) {
      debugMapScans++;
      return compute();
    }
    if (!enabled || raw.length > maxChars) {
      debugScans++;
      return compute();
    }
    if (!_registered) {
      _registered = true;
      PrivateRenderCaches.register(clear);
      PrivateRenderCaches.registerConnection((_) => clear());
    }
    var slots = _entries.remove(raw);
    if (slots == null) {
      slots = List<Object?>.filled(ToolResultScan.values.length, null);
      _chars += raw.length;
    }
    // Reinsertado al final: el menos usado queda al principio.
    _entries[raw] = slots;
    final cached = slots[kind.index];
    if (cached != null) {
      _evict();
      return cached as T;
    }
    debugScans++;
    final result = compute();
    slots[kind.index] = result;
    _evict();
    return result;
  }

  static void _evict() {
    while (_entries.length > 1 &&
        (_chars > maxChars || _entries.length > maxEntries)) {
      final oldest = _entries.keys.first;
      _entries.remove(oldest);
      _chars -= oldest.length;
    }
  }

  /// Olvida todo lo memorizado.
  static void clear() {
    _entries.clear();
    _chars = 0;
  }

  @visibleForTesting
  static int get debugRetainedEntries => _entries.length;

  @visibleForTesting
  static int get debugRetainedChars => _chars;

  @visibleForTesting
  static void debugReset() {
    debugScans = 0;
    debugMapScans = 0;
    clear();
    enabled = true;
  }
}
