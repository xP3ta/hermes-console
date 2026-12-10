import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../browser/webview_render_guard.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/motion.dart' show HermesMotion;
import '../../artifact_viewer/artifact_html_policy.dart';
import '../../hermes_notice.dart';
import 'html_preview_intent.dart';

/// `::preview{file="….html"}`: the agent's HTML file drawn LIVE inside the
/// reply, as Desktop's `inline-preview-directive.tsx` does with a sandboxed
/// `<iframe sandbox="allow-scripts" srcdoc>` (`preview-document-frame.tsx`).
///
/// Directive cards and small HTML attachments auto-show by default. Turning
/// this off restores the per-file Run preview action. Manual consent is
/// remembered in the current route's PageStorage.
///
/// The page is untrusted (an agent wrote it). It runs in its own WebView:
///
/// * loaded with `loadHtmlString` and no base URL, so its origin is opaque
///   (`null`): no cookies, no storage, nothing of the app's;
/// * configured by [configureArtifactWebView]: no file or content access, no
///   geolocation, no mixed content, file chooser refused, every navigation
///   (meta refresh, `location`, `window.open`, `target=_blank`, forms)
///   prevented by the navigation delegate. Unlike the full screen viewer it
///   never opens a link outside, not even after a tap: a widget button could
///   otherwise send what was typed into it to a web address;
/// * camera, microphone and MIDI requests denied; alert/confirm/prompt
///   swallowed (Desktop's sandbox has no `allow-modals`);
/// * wrapped in the guard Content-Security-Policy (nothing may be fetched),
///   with the network side doors the CSP does not cover closed from inside
///   the page ([kHtmlPreviewHardeningScript]) and in its markup
///   ([neutralizeHtmlPreviewMarkup]);
/// * a directive card in a chat can submit text after a native tap.
///   The chat checks its original owner before delivery.
///   Height is still read by the host. Renderer failure offers Retry.

/// Height band of the frame, in logical pixels (Desktop's MIN/MAX/DEFAULT).
const double kHtmlPreviewMinHeight = 120;
const double kHtmlPreviewMaxHeight = 1200;
const double kHtmlPreviewDefaultHeight = 280;

/// The frame fills the column up to this width (Desktop's MAX_FRAME_WIDTH).
const double kHtmlPreviewMaxWidth = 960;

/// Changes smaller than this are ignored so a page sized in `vh`, which
/// measures whatever it is given, cannot make the frame oscillate.
const double kHtmlPreviewResizeTolerance = 4;

/// At most this many previews hold a live WebView at once.
const int kHtmlPreviewMaxLive = 2;

/// The `height="…"` attribute of the directive: only the starting height,
/// an integer clamped to the band; null when absent or not an integer.
double? htmlPreviewDirectiveHeight(String? raw) {
  if (raw == null) return null;
  final parsed = int.tryParse(raw.trim());
  if (parsed == null) return null;
  return parsed
      .toDouble()
      .clamp(kHtmlPreviewMinHeight, kHtmlPreviewMaxHeight)
      .toDouble();
}

/// What the page answered to [kHtmlPreviewMeasureScript], as a height inside
/// the band; null for anything that is not a finite positive number. The
/// page controls the answer, so it only ever moves the frame within the band.
double? htmlPreviewMeasuredHeight(Object? result) {
  final value = result is num
      ? result.toDouble()
      : double.tryParse(result?.toString().replaceAll('"', '') ?? '');
  if (value == null || !value.isFinite || value <= 0) return null;
  return value
      .roundToDouble()
      .clamp(kHtmlPreviewMinHeight, kHtmlPreviewMaxHeight)
      .toDouble();
}

/// The page's own height. Desktop reads only the document's scroll height,
/// which is never less than the viewport: a frame started taller than its
/// page (the directive's `height`) stayed so, with empty room below. So, while
/// nothing overflows, the height is where the content ends: the root and body
/// boxes (standards mode; in quirks mode they stretch to the viewport) and
/// every element and text box, not looking inside one that clips or scrolls
/// its own. A page sized to the viewport (`100vh`, `height:100%`, a fixed
/// bottom bar) still ends at the viewport and keeps its height. Overflow, or a
/// page of very many elements, is read as the scroll height, as before.
const String kHtmlPreviewMeasureScript =
    '(function(){var d=document.documentElement,b=document.body;'
    'var s=Math.max(d?d.scrollHeight:0,b?b.scrollHeight:0);'
    'if(!d||!b||s>window.innerHeight+1'
    '||b.getElementsByTagName("*").length>4000)return s;'
    'var q=document.compatMode==="BackCompat",y=window.scrollY||0,m=0;'
    'function px(v){return parseFloat(v)||0}'
    'function end(r,e){if(r.width||r.height)m=Math.max(m,r.bottom+y+(e||0))}'
    'var bs=getComputedStyle(b),'
    'tail=q?px(bs.paddingBottom)+px(bs.marginBottom):0;'
    'if(!q){end(d.getBoundingClientRect());end(b.getBoundingClientRect())}'
    'var g=document.createRange();'
    'function walk(n,top){for(var c=n.firstChild;c;c=c.nextSibling){'
    'if(c.nodeType===3){if(c.data.trim()){g.selectNodeContents(c);'
    'end(g.getBoundingClientRect(),tail)}}'
    'else if(c.nodeType===1){var cs=getComputedStyle(c);'
    'end(c.getBoundingClientRect(),'
    'q&&top?tail+px(cs.marginBottom):tail);'
    'if(cs.overflowY==="visible")walk(c,false)}}}'
    'walk(b,true);return m>0?Math.ceil(m):s})()';

/// Second policy, enforced together with the guard one: `webrtc 'block'`
/// for engines that know it. Chromium 149 ignores it (measured: STUN/TURN
/// packets left with and without it), hence [kHtmlPreviewHardeningScript].
const String kHtmlPreviewExtraCsp = "webrtc 'block'";

/// Runs first, before any of the page's own script. It removes what the CSP
/// does not govern:
///
/// * WebRTC (`RTCPeerConnection` and family): STUN/TURN reach any server
///   whatever `connect-src` says;
/// * `<link>` elements (preconnect, dns-prefetch, prefetch, preload): a
///   preconnect opens a connection whatever the CSP says, and its host name
///   alone can carry data. They are removed as soon as they are inserted;
/// * other browsing contexts: `<iframe>`, `<frame>`, `<object>`, `<embed>` are
///   removed on insertion and their `contentWindow`/`contentDocument` read as
///   null, so a page cannot fetch a clean `RTCPeerConnection` or `open` from a
///   child `about:blank` window;
/// * shadow roots: each one made by `attachShadow` is watched like the
///   document (a mutation observer on the document does not see inside
///   them), `setHTMLUnsafe` (which builds shadow roots from markup) is gone,
///   and declarative `shadowrootmode` is made inert in the markup.
///
/// Best effort: it is JavaScript inside the page. What is measured and what
/// is not is in the 1.5.0 HTML preview report.
const String kHtmlPreviewHardeningScript =
    '<script>(function(){var w=window,d=document;'
    'function lock(o,k,v){try{Object.defineProperty(o,k,{value:v,'
    'writable:false,enumerable:false,configurable:false})}catch(e){}}'
    '["RTCPeerConnection","webkitRTCPeerConnection","RTCDataChannel",'
    '"RTCSessionDescription","RTCIceCandidate","RTCRtpSender",'
    '"RTCRtpReceiver","RTCRtpTransceiver","RTCDtlsTransport",'
    '"RTCIceTransport","RTCSctpTransport","RTCCertificate",'
    '"RTCEncodedAudioFrame","RTCEncodedVideoFrame","RTCRtpScriptTransform",'
    '"WebTransport"].forEach(function(n){lock(w,n,void 0)});'
    'function nul(){return null}'
    '[w.HTMLIFrameElement,w.HTMLFrameElement,w.HTMLObjectElement,'
    'w.HTMLEmbedElement].forEach(function(C){if(!C)return;var p=C.prototype;'
    '["contentWindow","contentDocument"].forEach(function(k){try{'
    'Object.defineProperty(p,k,{get:nul,enumerable:true,configurable:false})'
    '}catch(e){}});if("getSVGDocument"in p)lock(p,"getSVGDocument",nul)});'
    'var B="link,iframe,frame,frameset,object,embed,portal,fencedframe";'
    'function sweep(n){if(!n||n.nodeType!==1)return;'
    'if(n.matches(B)){n.remove();return}'
    'var l=n.querySelectorAll(B);for(var i=0;i<l.length;i++)l[i].remove()}'
    'var O={childList:true,subtree:true},mo=null;'
    'try{mo=new MutationObserver(function(ms){for(var i=0;i<ms.length;i++){'
    'var a=ms[i].addedNodes;for(var j=0;j<a.length;j++)sweep(a[j])}});'
    'mo.observe(d,O)}catch(e){}'
    'var E=w.Element&&w.Element.prototype,S=w.ShadowRoot&&w.ShadowRoot.prototype;'
    'if(E&&E.attachShadow){var at=E.attachShadow;lock(E,"attachShadow",'
    'function(){var r=at.apply(this,arguments);try{if(mo)mo.observe(r,O)}'
    'catch(e){}return r})}'
    'if(E)lock(E,"setHTMLUnsafe",void 0);if(S)lock(S,"setHTMLUnsafe",void 0);'
    '})();</script>';

final RegExp _linkTag = RegExp(r'<link(?=[\s/>])', caseSensitive: false);
final RegExp _shadowRootAttr = RegExp(
  r'shadowroot(mode|delegatesfocus|clonable|serializable)?(?=\s*=)',
  caseSensitive: false,
);

/// The page's own markup with the parts that act before any script runs made
/// inert: `<link …>` becomes an unknown element (a preconnect in the markup
/// is acted on by the parser itself), `http-equiv="refresh"` loses its
/// meaning (the navigation delegate prevents the navigation anyway) and
/// `<template shadowrootmode>` stays a plain template (a shadow root the
/// parser makes is out of the hardening observer's sight).
String neutralizeHtmlPreviewMarkup(String html) =>
    neutralizeHtmlMetaRefresh(
      html.replaceAll(_linkTag, '<hermes-inert-link'),
    ).replaceAllMapped(
      _shadowRootAttr,
      (m) => 'data-inert-shadowroot${m[1] ?? ''}',
    );

/// The app's look handed to the page under Desktop's friendly names, so an
/// agent's widget can write `color: var(--foreground)` and read as part of
/// the chat. The five Desktop names keep their meaning. Inside a card,
/// like the official app's: a card darker than the chat in dark themes
/// (the background 42 % of the way to black) or the surface in light
/// ones, and a fine border that reads on it (18 % / 14 % towards the text
/// colour). `--hermes-inset` (8 % / 6 % towards the text) keeps code and
/// table heads apart from the card they sit on. Only these variables
/// change: the app's own theme does not.
Map<String, String> htmlPreviewThemeVars(
  HermesThemeColors colors, {
  required bool dark,
}) {
  final card = dark
      ? Color.lerp(colors.background, Colors.black, 0.42)!
      : colors.surface;
  final border = Color.lerp(card, colors.textPrimary, dark ? 0.18 : 0.14)!;
  final inset = Color.lerp(card, colors.textPrimary, dark ? 0.08 : 0.06)!;
  return {
    '--foreground': _css(colors.textPrimary),
    '--muted-foreground': _css(colors.textSecondary),
    '--accent': _css(colors.accent),
    '--border': _css(border),
    '--card': _css(card),
    '--accent-foreground': _css(colors.onAccent),
    '--hermes-inset': _css(inset),
  };
}

/// The app's controls as the theme really draws them ([theme], resolved:
/// a preset's own radius under the minimal profile, a component profile's
/// tokens otherwise), for [kHtmlPreviewDefaultStyles]: the filled button's
/// corner (999 px = a pill), padding and fill, the text field's corner,
/// fill, border and focus ring, the card's corner.
Map<String, String> htmlPreviewControlVars(ThemeData theme) {
  final colors = theme.hermes;
  double radius(ShapeBorder? shape, double fallback) => switch (shape) {
    StadiumBorder() => 999,
    RoundedRectangleBorder(:final borderRadius) =>
      borderRadius.resolve(TextDirection.ltr).topLeft.x,
    OutlineInputBorder(:final borderRadius) => borderRadius.topLeft.x,
    UnderlineInputBorder() => 0,
    _ => fallback,
  };
  String px(double v) => '${_num(v)}px';
  final button = theme.filledButtonTheme.style;
  final buttonPad = button?.padding
      ?.resolve(const <WidgetState>{})
      ?.resolve(TextDirection.ltr);
  final input = theme.inputDecorationTheme;
  final field = input.enabledBorder ?? input.border;
  final fieldSide = field?.borderSide ?? BorderSide.none;
  final focusSide = input.focusedBorder?.borderSide;
  final fieldPad = input.contentPadding?.resolve(TextDirection.ltr);
  final profile = theme.extension<HermesComponentTheme>()?.profile;
  final pad = profile?.density.visualPaddingScale ?? 1;
  return {
    '--hermes-radius-button': px(
      radius(button?.shape?.resolve(const <WidgetState>{}), 12),
    ),
    '--hermes-button-pad-y': px(buttonPad?.top ?? 0),
    '--hermes-button-pad-x': px(buttonPad?.left ?? 24),
    '--hermes-radius-field': px(radius(field, 12)),
    '--hermes-field': _css(input.fillColor ?? colors.surfaceVariant),
    '--hermes-field-border-width': px(
      fieldSide.style == BorderStyle.none ? 0 : fieldSide.width,
    ),
    '--hermes-field-border': _css(fieldSide.color),
    '--hermes-field-focus': _css(focusSide?.color ?? colors.accent),
    // Flutter's filled outline field pads 16 × 12 when the theme says none.
    '--hermes-field-pad-y': px(fieldPad?.top ?? 16),
    '--hermes-field-pad-x': px(fieldPad?.left ?? 12),
    '--hermes-radius-card': px(radius(theme.cardTheme.shape, 12)),
    '--hermes-card-pad': px(16 * pad),
    // A card's fine line: 1 px, or the profile's own border if thicker.
    '--hermes-card-border-width': px(
      (profile?.border.width ?? 0) > 1 ? profile!.border.width : 1,
    ),
  };
}

String _num(double v) {
  final r = (v * 100).roundToDouble() / 100;
  return r == r.roundToDouble() ? r.toInt().toString() : r.toString();
}

String _css(Color color) {
  int channel(double v) => (v * 255).round().clamp(0, 255);
  final alpha = color.a.clamp(0.0, 1.0);
  return 'rgba(${channel(color.r)},${channel(color.g)},${channel(color.b)},'
      '${alpha.toStringAsFixed(3)})';
}

/// Default looks for plain markup, like the app's own controls: the filled
/// button (accent, label 14 px w500, at least 48 px tall), the filled text
/// field (16 px, accent ring on focus), tables, code, rules and a `.card`
/// block, all from [htmlPreviewControlVars]. Every selector sits inside
/// `:where()`, so it weighs nothing: any rule of the page, even a bare
/// `button {}`, wins. Only `<a data-hermes-send>` among non-controls turns
/// into a button. Local only: no fonts, images or any other fetch, so the
/// CSP and the isolation stay as they are.
const String kHtmlPreviewDefaultStyles =
    ':where(button,a[data-hermes-send],input[type=button],'
    'input[type=submit],input[type=reset]){box-sizing:border-box;'
    'display:inline-flex;align-items:center;justify-content:center;gap:8px;'
    'min-height:48px;min-width:48px;'
    'padding:var(--hermes-button-pad-y,0px) var(--hermes-button-pad-x,24px);'
    'border:0;border-radius:var(--hermes-radius-button,12px);'
    'background:var(--accent);color:var(--accent-foreground);'
    'font:inherit;font-size:14px;font-weight:500;line-height:20px;'
    'letter-spacing:.1px;text-decoration:none;cursor:pointer;'
    '-webkit-tap-highlight-color:transparent}'
    // Rows of buttons in plain text flow do not touch. Only under a paragraph,
    // div, list item or cell the page gave no class, id or style: a container
    // it laid out itself (a flex or grid with its own gap, `body` and `form`
    // included, which pages style by tag) gets nothing added.
    ':where(p,div,li,td):where(:not([class],[id],[style]))'
    '>:where(button,a[data-hermes-send],input[type=button],'
    'input[type=submit],input[type=reset]){margin-block:4px}'
    ':where(button,a[data-hermes-send],input[type=button],'
    'input[type=submit],input[type=reset]):where(:active){'
    'filter:brightness(.9)}'
    ':where(button,input[type=button],input[type=submit],input[type=reset])'
    ':where(:disabled){background:var(--hermes-inset,var(--card));'
    'color:var(--muted-foreground);'
    'cursor:default}'
    // Plain links only: a sending link keeps its button's ink (same zero
    // weight, so a later bare `a` rule would paint it accent on accent).
    ':where(a:not([data-hermes-send])){color:var(--accent)}'
    ':where(input:not([type=button],[type=submit],[type=reset],'
    '[type=checkbox],[type=radio],[type=range],[type=color],[type=file]),'
    'select,textarea){box-sizing:border-box;max-width:100%;min-height:48px;'
    'padding:var(--hermes-field-pad-y,16px) var(--hermes-field-pad-x,12px);'
    'border:var(--hermes-field-border-width,1px) solid '
    'var(--hermes-field-border,var(--border));'
    'border-radius:var(--hermes-radius-field,12px);'
    'background:var(--hermes-field,var(--card));color:var(--foreground);'
    'font:inherit;font-size:16px;line-height:24px}'
    ':where(textarea){min-height:96px}'
    ':where(input,select,textarea):where(:focus){outline:none;'
    'box-shadow:0 0 0 1px var(--hermes-field-focus,var(--accent))}'
    ':where(input,select,textarea):where(:disabled){'
    'color:var(--muted-foreground)}'
    ':where(button,a[data-hermes-send]):where(:focus-visible){'
    'outline:2px solid var(--accent);outline-offset:2px}'
    ':where(input[type=checkbox],input[type=radio],input[type=range],'
    'progress){accent-color:var(--accent)}'
    ':where(input[type=checkbox],input[type=radio]){width:20px;height:20px}'
    ':where(table){border-collapse:separate;border-spacing:0;'
    'border:1px solid var(--border);'
    'border-radius:var(--hermes-radius-card,12px);overflow:hidden;'
    'font-size:14px}'
    ':where(th,td){padding:10px 12px;text-align:start;'
    'border-bottom:1px solid var(--border)}'
    ':where(tr:last-child>td,tr:last-child>th){border-bottom:0}'
    ':where(th){font-weight:600;background:var(--hermes-inset,var(--card))}'
    ':where(code,kbd,samp,pre){font-family:ui-monospace,"Roboto Mono",'
    'monospace}'
    ':where(pre){box-sizing:border-box;max-width:100%;overflow:auto;'
    'padding:12px 14px;border-radius:var(--hermes-radius-field,12px);'
    'background:var(--hermes-inset,var(--card));font-size:13px;'
    'line-height:1.45}'
    ':where(:not(pre)>code){padding:.1em .35em;border-radius:6px;'
    'background:var(--hermes-inset,var(--card));font-size:.9em}'
    ':where(hr){border:0;border-top:1px solid var(--border);margin:16px 0}'
    ':where(.card,.hermes-card){box-sizing:border-box;'
    'padding:var(--hermes-card-pad,16px);'
    'border:var(--hermes-card-border-width,1px) solid var(--border);'
    'border-radius:var(--hermes-radius-card,12px);background:var(--card)}'
    ':where(h1,h2,h3,h4){font-weight:600;line-height:1.25}';

/// Desktop's theme prelude: color scheme, theme variables, the system font
/// (the app's own font is not inside the WebView), no margin, a transparent
/// background, then [kHtmlPreviewDefaultStyles]. The page's own styles come
/// later and win.
String htmlPreviewThemePrelude({
  required Map<String, String> vars,
  required bool dark,
}) {
  final tokens = vars.entries.map((e) => '${e.key}:${e.value}').join(';');
  final scheme = dark ? 'dark' : 'light';
  return '<style>:root{color-scheme:$scheme;$tokens}'
      'html,body{margin:0;padding:0;background:transparent;'
      'color:var(--foreground,inherit);'
      'font-family:system-ui,-apple-system,Roboto,"Segoe UI",sans-serif}'
      '$kHtmlPreviewDefaultStyles'
      '</style>';
}

final RegExp _leadingDoctype = RegExp(
  r'^\s*<!doctype[^>]*>',
  caseSensitive: false,
);

/// The document loaded into the WebView, in this order: the page's own
/// `<!doctype>` (standards mode), the guard CSP and `window.open` lock
/// ([buildGuardedArtifactHtml]), the extra policy and referrer/DNS-prefetch
/// switches, [kHtmlPreviewHardeningScript], the theme prelude, then the
/// page's neutralized markup.
String buildHtmlPreviewDocument(String html, {required String prelude}) {
  final page = neutralizeHtmlPreviewMarkup(html);
  final doctype = _leadingDoctype.firstMatch(page);
  final head = doctype?.group(0) ?? '';
  final rest = doctype == null ? page : page.substring(doctype.end);
  return buildGuardedArtifactHtml(
    '$head'
    '<meta http-equiv="Content-Security-Policy" '
    'content="$kHtmlPreviewExtraCsp">'
    '<meta http-equiv="x-dns-prefetch-control" content="off">'
    '<meta name="referrer" content="no-referrer">'
    '$kHtmlPreviewHardeningScript'
    '$prelude'
    '$rest',
    scriptsEnabled: true,
  );
}

/// Measured heights by preview, so a preview built again (scrolled back,
/// chat reopened) takes its last height on its first frame: the rows around
/// it do not move.
final class _MeasuredHeights {
  static const int _max = 64;
  static final Map<String, double> _byKey = {};

  static double? get(String key) => _byKey[key];

  static void put(String key, double height) {
    _byKey.remove(key);
    _byKey[key] = height;
    while (_byKey.length > _max) {
      _byKey.remove(_byKey.keys.first);
    }
  }
}

@visibleForTesting
void debugResetHtmlPreviewFrames() {
  _MeasuredHeights._byKey.clear();
  _LiveFrames._live.clear();
  _LiveFrames._waiting.clear();
}

/// The previews holding a WebView now, oldest first. A preview that comes on
/// screen waits for a free place; one the user touches takes the oldest
/// one's. The page's state is lost when its place goes (Desktop keeps an
/// iframe while it is mounted; a chat list here unmounts rows anyway).
final class _LiveFrames {
  static final List<_HtmlPreviewFrameState> _live = [];
  static final List<_HtmlPreviewFrameState> _waiting = [];

  static bool tryClaim(_HtmlPreviewFrameState state) {
    if (_live.contains(state)) return true;
    if (_live.length >= kHtmlPreviewMaxLive && state._visible) {
      // One on screen takes the place of one kept off it (the oldest such),
      // which waits to come back by itself.
      final away = _live.where((s) => !s._visible).firstOrNull;
      if (away != null) {
        _live.remove(away);
        away._release();
        _waiting.add(away);
      }
    }
    if (_live.length >= kHtmlPreviewMaxLive) {
      _waiting
        ..remove(state)
        ..add(state);
      return false;
    }
    _waiting.remove(state);
    _live.add(state);
    return true;
  }

  static void claim(_HtmlPreviewFrameState state) {
    _waiting.remove(state);
    _live
      ..remove(state)
      ..add(state);
    while (_live.length > kHtmlPreviewMaxLive) {
      // Off screen first: it comes back by itself; one on screen asks for a
      // tap to come back.
      final away = _live.where((s) => !s._visible).firstOrNull;
      if (away == null) {
        _live.removeAt(0)._release(evicted: true);
      } else {
        _live.remove(away);
        away._release();
        _waiting.add(away);
      }
    }
  }

  static void drop(_HtmlPreviewFrameState state) {
    _waiting.remove(state);
    if (_live.remove(state) && _waiting.isNotEmpty) {
      final onScreen = _waiting.indexWhere((s) => s._visible);
      final next = _waiting.removeAt(onScreen < 0 ? 0 : onScreen);
      scheduleMicrotask(next._maybeLoad);
    }
  }

  @visibleForTesting
  static int get liveCount => _live.length;
}

/// How many previews hold a WebView now.
@visibleForTesting
int get debugLiveHtmlPreviewFrames => _LiveFrames.liveCount;

/// The box of a preview whose file is not here yet (downloading, or waiting
/// for the reply to end): the same size and frame as the live preview, so
/// it takes the place over without moving what is below.
class HtmlPreviewPlaceholder extends StatelessWidget {
  const HtmlPreviewPlaceholder({
    super.key,
    required this.height,
    this.message,
    this.footer,
  });

  final double height;
  final String? message;
  final Widget? footer;

  @override
  Widget build(BuildContext context) => _HtmlPreviewBox(
    height: height,
    child: _PlaceholderContent(message: message, footer: footer),
  );
}

/// A preview's box: the column's width up to [kHtmlPreviewMaxWidth], the
/// given height (at least that height when it [grows] to fit its text and
/// action), rounded, with a thin border that sets the agent's page apart
/// from the app's own controls. A [bare] box has neither: a running inline
/// HTML preview sits straight in the chat, as in the official app, and
/// nothing cuts what it draws at its edges.
class _HtmlPreviewBox extends StatelessWidget {
  const _HtmlPreviewBox({
    required this.height,
    required this.child,
    this.grows = false,
    this.bare = false,
  });

  final double height;
  final Widget child;
  final bool grows;
  final bool bare;

  static const BorderRadius _radius = BorderRadius.all(Radius.circular(14));

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth.isFinite
                ? constraints.maxWidth.clamp(0.0, kHtmlPreviewMaxWidth)
                : kHtmlPreviewMaxWidth;
            final decoration = bare
                ? null
                : BoxDecoration(
                    border: Border.all(color: colors.divider),
                    borderRadius: _radius,
                  );
            final content = bare
                ? child
                : ClipRRect(borderRadius: _radius, child: child);
            // Not animated: a fixed height cannot be lerped into a minimum.
            if (grows) {
              return Container(
                key: const ValueKey('html-preview-box'),
                width: width,
                constraints: BoxConstraints(minHeight: height),
                decoration: decoration,
                child: content,
              );
            }
            return AnimatedContainer(
              key: const ValueKey('html-preview-box'),
              duration: reduced ? Duration.zero : HermesMotion.base,
              curve: Curves.easeOut,
              width: width,
              height: height,
              decoration: decoration,
              child: content,
            );
          },
        ),
      ),
    );
  }
}

class _PlaceholderContent extends StatelessWidget {
  const _PlaceholderContent({
    this.message,
    this.footer,
    this.onTap,
    this.grows = false,
    this.rounded = false,
  });

  final bool grows;

  /// Rounds its own fill: under a page in a bare box, which clips nothing.
  final bool rounded;
  final String? message;
  final Widget? footer;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final message = this.message;
    final footer = this.footer;
    final content = SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(HIcons.language_rounded, color: colors.textSecondary),
            const SizedBox(height: 6),
            Text(
              strings.genMediaHtmlPreview,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: colors.textSecondary,
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: 4),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
            ],
            ?footer,
          ],
        ),
      ),
    );
    final body = Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: const ValueKey('html-preview-placeholder'),
        onTap: onTap,
        child: Center(heightFactor: grows ? 1 : null, child: content),
      ),
    );
    if (rounded) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceVariant,
          borderRadius: _HtmlPreviewBox._radius,
        ),
        child: body,
      );
    }
    return ColoredBox(color: colors.surfaceVariant, child: body);
  }
}

/// The live preview of an HTML file already in the app's private storage.
class HtmlPreviewFrame extends StatefulWidget {
  const HtmlPreviewFrame({
    super.key,
    required this.file,
    required this.heightKey,
    this.initialHeight,
    this.autoShow = false,
    this.inline = false,
    this.captureSubmit,
    this.settingsFor = defaultArtifactWebViewSettings,
    this.platformHardening = defaultArtifactPlatformHardening,
    this.rendererWatch,
  });

  final File file;
  final bool autoShow;

  /// When true, once the page is running it has no frame of its own and sits
  /// straight in the chat (used for `::preview` and small `MEDIA:` HTML
  /// attachments). Loading, Run preview and errors still keep the box.
  final bool inline;
  final CapturePreviewSubmit? captureSubmit;

  /// Names this preview's file (its source and size) for the remembered
  /// height.
  final String heightKey;

  /// The directive's `height`, already clamped ([htmlPreviewDirectiveHeight]).
  final double? initialHeight;

  final ArtifactWebViewSettingsFactory settingsFor;
  final ArtifactPlatformHardening platformHardening;

  /// [WebViewRenderGuard.instance] when null.
  final WebViewRendererWatch? rendererWatch;

  /// The height a preview of [heightKey] starts at.
  static double startHeight(String heightKey, double? initialHeight) =>
      _MeasuredHeights.get(heightKey) ??
      initialHeight ??
      kHtmlPreviewDefaultHeight;

  @override
  State<HtmlPreviewFrame> createState() => _HtmlPreviewFrameState();
}

class _HtmlPreviewFrameState extends State<HtmlPreviewFrame> {
  WebViewController? _controller;
  HtmlPreviewIntent? _intent;
  late double _height = HtmlPreviewFrame.startHeight(
    widget.heightKey,
    widget.initialHeight,
  );

  /// Counts the WebViews made: callbacks of an older one are ignored.
  int _generation = 0;
  bool _live = false;

  /// The user tapped «Run preview» on this screen, for this file.
  bool _manualConsent = false;
  bool get _allowed => _manualConsent || widget.autoShow;

  String get _consentId =>
      'html-preview-run\u0000${widget.heightKey}\u0000${widget.file.path}';

  bool _recallConsent() =>
      PageStorage.maybeOf(
        context,
      )?.readState(context, identifier: _consentId) ==
      true;

  /// On screen (a send needs it), and within a screen of it (the page is
  /// kept, and made ahead).
  bool _visible = true;
  bool _near = true;
  bool _covered = false;
  bool _evicted = false;
  bool _failed = false;
  bool _measuring = false;

  /// The page of the current WebView has finished loading (for a chat
  /// directive: the real page is written into it). Until then the WebView,
  /// transparent, has drawn nothing: the marker stays painted under it.
  bool _painted = false;

  /// Since this WebView was asked for, for the timings in the log.
  final Stopwatch _since = Stopwatch();

  /// The last shrink, and a height not to shrink to again: a page whose end
  /// is read short and then overflows would otherwise jump between the two.
  /// A touch clears both (the user may open and close parts of the page).
  ({double from, double to})? _shrunk;
  double? _bounced;
  ScrollPosition? _position;
  final List<Timer> _timers = [];

  /// Navigation policy that never sees a tap: every navigation is prevented
  /// and nothing is ever launched outside.
  final ArtifactHtmlNavigationPolicy _policy = ArtifactHtmlNavigationPolicy(
    launchExternal: (_) async => false,
  );

  WebViewRendererWatch get _watch =>
      widget.rendererWatch ?? WebViewRenderGuard.instance;

  @override
  void initState() {
    super.initState();
    _manualConsent = _recallConsent();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final covered = !TickerMode.valuesOf(context).enabled;
    if (covered != _covered) {
      _covered = covered;
      if (covered) _release();
    }
    final position = Scrollable.maybeOf(context)?.position;
    if (!identical(position, _position)) {
      _position?.removeListener(_scheduleVisibilityCheck);
      _position?.isScrollingNotifier.removeListener(_scrollChanged);
      _position = position?..addListener(_scheduleVisibilityCheck);
      position?.isScrollingNotifier.addListener(_scrollChanged);
    }
    _maybeLoad();
  }

  @override
  void didUpdateWidget(covariant HtmlPreviewFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path ||
        oldWidget.heightKey != widget.heightKey) {
      _release();
      _manualConsent = _recallConsent();
      _failed = false;
      _evicted = false;
      _height = HtmlPreviewFrame.startHeight(
        widget.heightKey,
        widget.initialHeight,
      );
      _maybeLoad();
    } else if (oldWidget.autoShow != widget.autoShow) {
      if (_allowed) {
        _maybeLoad();
      } else {
        _release();
      }
    }
  }

  @override
  void dispose() {
    _position?.removeListener(_scheduleVisibilityCheck);
    _position?.isScrollingNotifier.removeListener(_scrollChanged);
    _dropController();
    _LiveFrames.drop(this);
    super.dispose();
  }

  bool get _scrolling => _position?.isScrollingNotifier.value ?? false;

  void _scrollChanged() {
    if (_scrolling) _intent?.clear();
    if (!_scrolling) _maybeLoad();
  }

  bool get _idle =>
      !mounted ||
      !_allowed ||
      _live ||
      _failed ||
      _evicted ||
      _covered ||
      !_near;

  /// Makes an allowed page again when it is near the screen, the list is
  /// still and a place is free: nothing is created while the list moves.
  void _maybeLoad() {
    // Where the box is is only known after this frame's layout.
    if (!mounted || !_allowed || _live || _failed || _covered || _scrolling) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _scrolling) return;
      _checkVisibility();
      if (_idle || !_LiveFrames.tryClaim(this)) return;
      _start();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// The user asks for the page (Run preview, Retry, a touch on an allowed
  /// one's placeholder): it is made now, taking the place of the oldest live
  /// one if needed.
  void _loadByTouch() {
    if (_live) return;
    PageStorage.maybeOf(
      context,
    )?.writeState(context, true, identifier: _consentId);
    setState(() {
      _manualConsent = true;
      _failed = false;
      _evicted = false;
    });
    _LiveFrames.claim(this);
    _start();
  }

  bool _checkScheduled = false;

  /// A scroll is heard before the frame's layout, with the boxes where they
  /// were: a jump that brings the box on screen in one tick would be missed.
  /// So the box is looked at after the layout.
  void _scheduleVisibilityCheck() {
    if (_checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      _checkVisibility();
    });
  }

  void _checkVisibility() {
    if (!mounted) return;
    final box = context.findRenderObject();
    final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        viewport is! RenderBox ||
        !viewport.attached ||
        !viewport.hasSize) {
      return;
    }
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    final bottom = top + box.size.height;
    final extent = viewport.size.height;
    final visible = bottom > 0 && top < extent;
    // Within a screen of the viewport the page is kept, and made ahead, so
    // coming back to it shows it at once. Rows further than the chat's
    // cache extent (1000 px) are disposed anyway.
    final near = bottom > -extent && top < 2 * extent;
    final cameOn = visible && !_visible;
    final cameNear = near && !_near;
    final wentAway = !near && _near;
    _visible = visible;
    _near = near;
    // Back on screen after being pushed out by another one: made again.
    if (cameOn) _evicted = false;
    if (wentAway) {
      _release();
    } else if (cameOn || cameNear) {
      _maybeLoad();
    }
  }

  void _dropController() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
    _shrunk = null;
    _bounced = null;
    _painted = false;
    final controller = _controller;
    _intent?.dispose();
    _intent = null;
    _controller = null;
    _generation++;
    if (controller != null) _watch.forget(controller);
  }

  /// Back to the placeholder at the same height: scrolled away, covered by
  /// another screen, or its place was taken ([evicted]).
  void _release({bool evicted = false}) {
    _LiveFrames.drop(this);
    final had = _live || _controller != null;
    if (had) {
      debugPrint(
        'HTML preview: released${evicted ? ' (evicted)' : ''}'
        '${_covered ? ' (covered)' : ''}${_visible ? '' : ' (off screen)'}',
      );
    }
    _dropController();
    _live = false;
    if (evicted) _evicted = true;
    if (had && mounted) setState(() {});
  }

  Future<void> _start() async {
    final generation = ++_generation;
    bool current() => mounted && generation == _generation;
    // The look is read now, while the context is current.
    final theme = Theme.of(context);
    final prelude = htmlPreviewThemePrelude(
      vars: {
        ...htmlPreviewThemeVars(
          theme.hermes,
          dark: theme.brightness == Brightness.dark,
        ),
        ...htmlPreviewControlVars(theme),
      },
      dark: theme.brightness == Brightness.dark,
    );
    setState(() => _live = true);
    _since
      ..reset()
      ..start();
    void drawn() {
      if (!current() || _painted) return;
      debugPrint(
        'HTML preview: page drawn ${_since.elapsedMilliseconds} ms '
        'after it was asked for',
      );
      setState(() => _painted = true);
    }

    try {
      final controller = WebViewController(
        onPermissionRequest: denyArtifactPermissionRequest,
      );
      final capture = widget.captureSubmit;
      final intent = capture == null
          ? null
          : HtmlPreviewIntent(
              capture: capture,
              live: () =>
                  current() &&
                  _controller == controller &&
                  _visible &&
                  !_covered &&
                  !_scrolling &&
                  ModalRoute.of(context)?.isCurrent == true,
              failed: () => HermesNotice.of(context).showSnackBar(
                SnackBar(
                  content: Text(Strings.of(context).htmlPreviewSendFailed),
                ),
                kind: HermesNoticeKind.error,
              ),
            );
      _intent = intent;
      String? pageToInstall;
      await configureArtifactWebView(
        controller,
        policy: _policy,
        settingsFor: widget.settingsFor,
        onPageFinished: (_) async {
          if (!current()) return;
          if (intent != null) {
            final page = pageToInstall;
            if (page == null) return;
            pageToInstall = null;
            try {
              await intent.install(controller, page);
            } catch (_) {
              if (current()) _fail();
              return;
            }
          }
          drawn();
        },
      );
      await controller.enableZoom(false);
      await widget.platformHardening(controller);
      await controller.setBackgroundColor(Colors.transparent);
      // After the navigation delegate: the guard wraps that client.
      await _watch.watch(controller, () {
        if (current()) _onRendererGone();
      });
      if (!current()) {
        _watch.forget(controller);
        return;
      }
      if (intent != null) {
        await controller.addJavaScriptChannel(
          'HermesPreview',
          onMessageReceived: (m) =>
              unawaited(intent.receive(controller, m.message)),
        );
      }
      final readFrom = _since.elapsedMilliseconds;
      final bytes = await widget.file.readAsBytes();
      final readMs = _since.elapsedMilliseconds - readFrom;
      final guardedPage = buildHtmlPreviewDocument(
        utf8.decode(bytes, allowMalformed: true),
        prelude: prelude,
      );
      if (!current()) {
        _watch.forget(controller);
        return;
      }
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      if (intent != null) pageToInstall = guardedPage;
      await controller.loadHtmlString(
        intent == null ? guardedPage : '<!doctype html><html></html>',
      );
      if (!current()) {
        _watch.forget(controller);
        return;
      }
      debugPrint(
        'HTML preview: WebView made ${_since.elapsedMilliseconds} ms after '
        'it was asked for (file read $readMs ms)',
      );
      setState(() => _controller = controller);
      for (final ms in const [300, 800, 1500, 3000, 6000]) {
        _timers.add(
          Timer(Duration(milliseconds: ms), () => unawaited(_measure())),
        );
      }
      // Desktop follows the height live (ResizeObserver); here it is read
      // now and then while the page is live, and after each touch.
      _timers.add(
        Timer.periodic(
          const Duration(seconds: 2),
          (_) => unawaited(_measure()),
        ),
      );
    } catch (error) {
      if (!current()) return;
      debugPrint('HTML preview: not made (${error.runtimeType})');
      _fail();
    }
  }

  void _onRendererGone() {
    debugPrint('HTML preview: renderer gone');
    _fail();
  }

  void _fail() {
    _LiveFrames.drop(this);
    _dropController();
    if (!mounted) return;
    setState(() {
      _live = false;
      _failed = true;
    });
  }

  void _afterTouch() {
    _shrunk = null;
    _bounced = null;
    for (final ms in const [250, 900]) {
      _timers.add(
        Timer(Duration(milliseconds: ms), () => unawaited(_measure())),
      );
    }
  }

  /// Reads the page's height. Never two reads at once: a page stuck in a
  /// loop does not answer, and the reads must not pile up behind it.
  Future<void> _measure() async {
    final controller = _controller;
    if (!mounted || controller == null || _measuring) return;
    final generation = _generation;
    _measuring = true;
    try {
      final result = await controller
          .runJavaScriptReturningResult(kHtmlPreviewMeasureScript)
          .timeout(const Duration(seconds: 2));
      final next = htmlPreviewMeasuredHeight(result);
      if (!mounted || generation != _generation || next == null) return;
      if ((next - _height).abs() <= kHtmlPreviewResizeTolerance) return;
      bool near(double a, double b) =>
          (a - b).abs() <= kHtmlPreviewResizeTolerance;
      final shrunk = _shrunk;
      final bounced = _bounced;
      if (next < _height) {
        if (bounced != null && near(next, bounced)) return;
        _shrunk = (from: _height, to: next);
      } else {
        if (shrunk != null && near(next, shrunk.from)) _bounced = shrunk.to;
        _shrunk = null;
      }
      _MeasuredHeights.put(widget.heightKey, next);
      setState(() => _height = next);
    } catch (_) {
      // Not answered: the frame keeps its height.
    } finally {
      _measuring = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final controller = _controller;
    final Widget child;
    // The two states with an action under their text.
    final grows = _failed || !_allowed;
    if (_failed) {
      child = _PlaceholderContent(
        grows: true,
        message: strings.htmlPreviewFailed,
        onTap: _loadByTouch,
        footer: TextButton.icon(
          key: const ValueKey('html-preview-retry'),
          onPressed: _loadByTouch,
          icon: const Icon(HIcons.refresh_rounded),
          label: Text(strings.commonRetry),
        ),
      );
    } else if (!_allowed) {
      // Only the action itself runs the page: a brush against the box while
      // scrolling is not consent.
      child = _PlaceholderContent(
        grows: true,
        message: strings.htmlPreviewRunNotice,
        footer: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: FilledButton.tonal(
            key: const ValueKey('html-preview-run'),
            onPressed: _loadByTouch,
            child: Text(strings.htmlPreviewRun, textAlign: TextAlign.center),
          ),
        ),
      );
    } else if (controller != null) {
      // No IgnorePointer and no tap detector above it: taps, typing and
      // horizontal drags reach the page; vertical drags scroll the chat.
      final page = Listener(
        key: const ValueKey('html-preview-page'),
        behavior: HitTestBehavior.translucent,
        onPointerDown: _intent?.down,
        onPointerMove: _intent?.move,
        onPointerCancel: (_) => _intent?.clear(),
        onPointerUp: (event) {
          _intent?.up(event);
          _afterTouch();
        },
        child: WebViewWidget(
          key: const ValueKey('html-preview-webview'),
          controller: controller,
        ),
      );
      // Under the page until it has drawn: what shows through the
      // transparent WebView is the marker, never the chat behind it. The
      // page keeps its place in the Stack when the marker goes: moved out of
      // it, its WebView got a second platform view right after «page drawn»
      // (Pixel 9 Pro: surfaces abandoned and made again on every load), and
      // one scrolled back stayed unpainted until something redrew it.
      child = Stack(
        fit: StackFit.expand,
        children: [
          if (!_painted) _PlaceholderContent(rounded: widget.inline),
          page,
        ],
      );
    } else {
      child = _PlaceholderContent(
        message: _evicted ? strings.htmlPreviewTapToLoad : null,
        onTap: _loadByTouch,
      );
    }
    return Semantics(
      container: true,
      label: strings.genMediaHtmlPreview,
      child: _HtmlPreviewBox(
        height: _height,
        grows: grows,
        // Only the page itself: loading, Run preview and errors keep the box.
        bare: widget.inline && !grows && controller != null,
        child: child,
      ),
    );
  }
}
