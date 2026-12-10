import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:uuid/uuid.dart';
import 'package:webview_flutter/webview_flutter.dart';

typedef PreviewSubmit =
    Future<bool> Function(String text, bool Function() live);
typedef CapturePreviewSubmit = PreviewSubmit? Function();

/// Installed before the page's markup. Capture the browser event getter and
/// the native post function before page code can replace them. The mount
/// token enters the closure separately, never in the HTML / document URL.
const htmlPreviewIntentScript = r'''
((token, receiptKey) => {
  'use strict';
  const post = HermesPreview.postMessage.bind(HermesPreview);
  const trim = Function.call.bind(String.prototype.trim);
  const current = Object.getOwnPropertyDescriptor(window, 'event')?.get
    || Object.getOwnPropertyDescriptor(Window.prototype, 'event')?.get;
  const currentEvent = current && current.bind(window);
  const phase = Function.call.bind(Object.getOwnPropertyDescriptor(Event.prototype, 'eventPhase').get);
  const overLimit = ' '.repeat(501);
  const PromiseType = Promise;
  const after = setTimeout.bind(window), cancel = clearTimeout.bind(window);
  const waiting = Object.create(null);
  let click, used, seq = 0;
  function expose(key, value) {
    Object.defineProperty(window, key, {value, configurable:false, writable:false});
  }
  expose('__hermesPreviewAck', (key, id, ack) => { if (key === receiptKey && waiting[id]) waiting[id](ack); });
  function send(value) {
    const prompt = typeof value === 'string' ? trim(value) : '';
    // In particular, a timer cannot spend the gesture a click left behind,
    // not even by dispatching that same event again: a re-dispatched event
    // is no longer trusted, and isTrusted is unforgeable on the instance.
    if (!token || !click || !click.isTrusted || !currentEvent || currentEvent() !== click || !phase(click))
      return PromiseType.resolve({ok:false,error:'undelivered'});
    if (used) return PromiseType.resolve({ok:false,error:'undelivered'});
    used = true;
    const id = ++seq;
    return new PromiseType(resolve => {
      // Only a safety net if the receipt never comes: the app answers first.
      const timer = after(() => {
        delete waiting[id];
        resolve({ok:false,error:'undelivered'});
      }, 25000);
      waiting[id] = ack => { cancel(timer); delete waiting[id]; resolve(ack); };
      // Limit the native packet too. A 501-unit value always gets too_long.
      post(token + ':' + id + ':' + (prompt.length > 500 ? overLimit : prompt));
    });
  }
  expose('hermes', Object.freeze({send, maxLength:500}));
  addEventListener('click', event => {
    if (!event.isTrusted) return;
    click = event;
    used = false;
    const el = event.target.closest?.('[data-hermes-send]');
    if (el) send(el.getAttribute('data-hermes-send') || '');
  }, true);
})
''';

class HtmlPreviewIntent {
  HtmlPreviewIntent({
    required this.capture,
    required this.live,
    required this.failed,
  });

  final CapturePreviewSubmit capture;
  final bool Function() live;
  final void Function() failed;
  final _token = const Uuid().v4();
  final _receiptKey = const Uuid().v4();
  final _clock = Stopwatch()..start();

  /// How long the page's answer waits for the chat's own. The send itself is
  /// admitted for 5 s only ([receive]'s `current`); this covers an ACK that
  /// arrives later over a slow link (SSH, a weak mobile network).
  static const ackWait = Duration(seconds: 20);

  /// The card's send still in progress. Until it settles, another tap gets
  /// `throttled` instead of a second hidden turn.
  Future<bool>? _inFlight;
  static final _callId = RegExp(r'([1-9][0-9]{0,15}):');
  int? _tapAt, _acceptedAt, _pointer;
  Offset? _down;
  Duration? _downTime;
  PreviewSubmit? _owner;
  bool _disposed = false;

  void down(PointerDownEvent event) {
    final single = _pointer == null;
    clear();
    if (!single || event.buttons != kPrimaryButton || !live()) return;
    _pointer = event.pointer;
    _down = event.position;
    _downTime = event.timeStamp;
    _owner = capture();
  }

  void move(PointerEvent event) {
    if (_pointer == event.pointer &&
        (event.position - _down!).distance >= kTouchSlop) {
      clear();
    }
  }

  void up(PointerUpEvent event) {
    move(event);
    if (event.pointer != _pointer) return;
    final downTime = _downTime;
    // A long press selects or copies; it is not a tap, and it often ends
    // without the WebView's click.
    if (downTime == null || event.timeStamp - downTime > kLongPressTimeout) {
      clear();
      return;
    }
    _pointer = null;
    _down = null;
    _downTime = null;
    _tapAt = _clock.elapsedMilliseconds;
  }

  void clear() {
    _tapAt = null;
    _pointer = null;
    _down = null;
    _downTime = null;
    _owner = null;
  }

  /// Called once on the *empty*, app-owned document. The token is never in
  /// the data URL, page markup, or an argument to a page-provided function.
  /// document.open clears listeners, so install the click guard after it.
  Future<void> install(WebViewController controller, String guardedPage) async {
    if (_disposed) return;
    await controller.runJavaScript('''
(() => {
  'use strict';
  document.open();
  const finish = document.close.bind(document);
  $htmlPreviewIntentScript("$_token","$_receiptKey");
  document.write(${jsonEncode(guardedPage)});
  finish();
})()
''');
  }

  Future<void> receive(WebViewController controller, String packet) async {
    if (_disposed || !packet.startsWith('$_token:')) return;
    final match = _callId.matchAsPrefix(packet, _token.length + 1);
    if (match == null) return;
    final id = int.parse(match[1]!);
    if (id > 9007199254740991) return;
    final textStart = match.end;
    final now = _clock.elapsedMilliseconds;
    final tap = _tapAt;
    final owner = _owner;
    clear(); // One attempt per native tap, including rejected attempts.
    final touched = tap != null && now - tap <= 750 && live();
    final accepted = _acceptedAt;
    Map<String, Object> ack;
    // The frame is judged once, here: a fresh native tap on this live page
    // ([touched]). From then on the send answers to the chat ([PreviewSubmit]
    // re-checks route, lock, chat and profile) and to this 5 s window, not
    // to this intent's life. The hidden turn it starts changes the
    // transcript, which can rebuild the card and dispose this intent while
    // the send is still being admitted (D1, Pixel QA fda0a53). A stopwatch
    // of its own: [dispose] stops [_clock].
    final window = Stopwatch()..start();
    bool current() => window.elapsedMilliseconds < 5000;
    if (!touched) {
      ack = {'ok': false, 'error': 'undelivered'};
    } else if (packet.length - textStart > 500) {
      ack = {'ok': false, 'error': 'too_long', 'maxLength': 500};
    } else if (packet.substring(textStart).trim().isEmpty) {
      ack = {'ok': false, 'error': 'invalid'};
    } else if (accepted != null && now - accepted < 1000) {
      ack = {
        'ok': false,
        'error': 'throttled',
        'retryAfterMs': 1000 - (now - accepted),
      };
    } else if (_inFlight != null) {
      ack = {'ok': false, 'error': 'throttled', 'retryAfterMs': 1000};
    } else if (owner == null) {
      ack = {'ok': false, 'error': 'undelivered'};
      if (live()) failed();
    } else {
      _acceptedAt = now;
      final text = packet.substring(textStart).trim();
      final outcome = Future<bool>.sync(
        () => owner(text, current),
      ).catchError((Object _) => false);
      _inFlight = outcome;
      unawaited(
        outcome.then((sent) {
          if (identical(_inFlight, outcome)) _inFlight = null;
          // Told on the real outcome, however late: a slow ACK is not a
          // failure, and an unknown result is not shown as one.
          if (!sent && !_disposed && live()) failed();
        }),
      );
      final sent = await outcome.timeout(ackWait, onTimeout: () => false);
      ack = sent ? {'ok': true} : {'ok': false, 'error': 'undelivered'};
    }
    if (_disposed) return;
    try {
      await controller.runJavaScript(
        'window.__hermesPreviewAck("$_receiptKey",$id,${jsonEncode(ack)})',
      );
    } catch (_) {
      // The WebView may have gone away before it read its receipt.
    }
  }

  void dispose() {
    _disposed = true;
    _inFlight = null;
    clear();
    _clock.stop();
  }
}
