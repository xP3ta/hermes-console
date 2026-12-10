// What a chat has alive besides its threads (owner, 29 nov: «una sola
// píldora»): the subagents its agent delegated and its background processes.
// Nothing of it is drawn above the input by itself any more: the one pill
// (console_agents/ui/work/work_pill.dart) counts it with the chat's threads
// and its sheet shows it, with what used to be the capsule's («Parar todo»,
// a subagent's stop and its detail, the processes and their actions).
//
// The chat's roster owner (SubagentActivityCard, given [ChatLiveWork])
// publishes the counts after each frame and the section the sheet shows;
// the pill that shows it registers how to open its sheet.
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

/// How much is alive: [active] at work or waiting (a live subagent, a
/// process), [total] counted (with the subagents that ended), whether any
/// of it [working] for sure (an unconfirmed agent never claims to), and
/// whether the chat [locked] it (a message being edited).
@immutable
class ChatLiveWorkState {
  const ChatLiveWorkState({
    this.active = 0,
    this.total = 0,
    this.working = false,
    this.locked = false,
    this.shown = false,
    this.background = 0,
  });

  /// Of [active], what is alive in the background (processes, loops, a
  /// goal at work): the threads' sheet counts it as active too (the owner,
  /// Fold 14060: «Esperando a los agentes · 0 activos» while one ran).
  final int background;

  /// The capsule, by its own rules (a failure to see, a process still
  /// settling, a task list…), would show: the one pill shows too.
  final bool shown;

  static const ChatLiveWorkState none = ChatLiveWorkState();

  final int active;
  final int total;
  final bool working;
  final bool locked;

  @override
  bool operator ==(Object other) =>
      other is ChatLiveWorkState &&
      other.active == active &&
      other.total == total &&
      other.working == working &&
      other.locked == locked &&
      other.shown == shown &&
      other.background == background;

  @override
  int get hashCode =>
      Object.hash(active, total, working, locked, shown, background);

  @override
  String toString() =>
      'ChatLiveWorkState($active/$total, working: $working, locked: $locked)';
}

/// How many of the chat's threads' agents are active, how many there are,
/// how many work now and how many [ended] (told by the threads' band to
/// the one pill).
@immutable
class ChatThreadsCount {
  const ChatThreadsCount({
    this.active = 0,
    this.total = 0,
    this.working = 0,
    this.ended = 0,
    this.agents = const [],
  });

  static const ChatThreadsCount none = ChatThreadsCount();

  final int active;
  final int total;
  final int working;

  /// Agents that ended (done, stopped or failed), less those removed from
  /// «Terminados»: with none active they keep the pill, to reopen them.
  final int ended;

  /// The agents (their ids, once each) of the threads at work: the one
  /// pill shows their marks.
  final List<String> agents;

  @override
  bool operator ==(Object other) =>
      other is ChatThreadsCount &&
      other.active == active &&
      other.total == total &&
      other.working == working &&
      other.ended == ended &&
      listEquals(other.agents, agents);

  @override
  int get hashCode =>
      Object.hash(active, total, working, ended, Object.hashAll(agents));
}

/// Builds the chat's own part of the pill's sheet; [close] closes the sheet
/// (before a detail opens over the chat).
typedef ChatLiveWorkSection =
    Widget Function(BuildContext context, VoidCallback close);

/// The chat's live work, shared by its roster owner and the one pill.
class ChatLiveWork extends ChangeNotifier {
  ChatLiveWorkState _state = ChatLiveWorkState.none;
  ChatLiveWorkSection? _section;
  VoidCallback? _opener;
  VoidCallback? _openOwn;
  ChatThreadsCount _threads = ChatThreadsCount.none;
  bool Function(GlobalKey anchor)? _threadsOpener;

  bool _bandBusy = false;

  /// The threads' band shows something that waits for the owner (a
  /// permission, a computer's key, a failed thread…): it takes the place,
  /// the chat's chip steps aside. Never two.
  bool get bandBusy => _bandBusy;

  void publishBandBusy(bool busy) {
    if (_disposed || busy == _bandBusy) return;
    _bandBusy = busy;
    notifyListeners();
  }

  /// The chat's threads, counted in the one pill when the chat's own chip
  /// draws it.
  ChatThreadsCount get threads => _threads;

  /// Told by the threads' band (never during a build).
  void publishThreads(ChatThreadsCount next) {
    if (_disposed || next == _threads) return;
    _threads = next;
    notifyListeners();
  }

  /// How the band opens its sheet (the threads and this chat's part) from
  /// the chip at [anchor]; false when it has nothing of its own to show.
  void attachThreadsOpener(bool Function(GlobalKey anchor) open) =>
      _threadsOpener = open;

  void detachThreadsOpener(bool Function(GlobalKey anchor) open) {
    if (_threadsOpener == open) _threadsOpener = null;
  }

  bool openThreads(GlobalKey anchor) => _threadsOpener?.call(anchor) ?? false;

  /// Whether a band is attached (it tells bandBusy and the threads).
  bool get hasThreadsOpener => _threadsOpener != null;

  /// Gone with its chat: a band leaving after it tells nothing.
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Opens the chat's own sheet (its tabs: tasks, agents, processes; its
  /// pause and its stops), as the capsule opened it; false without one.
  bool openOwn() {
    final open = _openOwn;
    if (open == null) return false;
    open();
    return true;
  }

  ChatLiveWorkState get state => _state;

  /// The chat's part of the sheet; null while no roster owner serves it.
  ChatLiveWorkSection? get section => _section;

  /// Told by the roster owner (never during a build).
  void publish(
    ChatLiveWorkState next, {
    ChatLiveWorkSection? section,
    VoidCallback? openOwn,
  }) {
    _openOwn = openOwn;
    // A method tear-off is a new object each time, equal to the last.
    final changed = next != _state || section != _section;
    _state = next;
    _section = section;
    if (changed) notifyListeners();
  }

  /// The roster owner went away (the chat is closing): forgotten without
  /// telling anyone, since the tree may be locked.
  void detach(ChatLiveWorkSection section) {
    if (section != _section) return;
    _section = null;
    _openOwn = null;
    _state = ChatLiveWorkState.none;
  }

  /// The pill showing this work, while it does: how to open its sheet.
  void attachOpener(VoidCallback open) => _opener = open;

  void detachOpener(VoidCallback open) {
    if (_opener == open) _opener = null;
  }

  /// Opens the pill's sheet; false when no pill shows this work now.
  bool open() {
    final opener = _opener;
    if (opener == null) return false;
    opener();
    return true;
  }
}
