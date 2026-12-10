// Words per thread in a room's composer.
//
// ccode `src/state/roomLocal.ts` keeps, per room, the words outside any
// thread and the words of each thread being answered (`RoomDraft.threads`),
// and moves the box between them with `withReply`. Console keeps its single
// encrypted composer slot as it was (the box's words and the thread it
// answers, `replyThreadId`); the words of the places the box is not in are
// parked next to it, under the same encrypted room key plus the thread id.

/// Optional extension of the room's draft store: the words parked for a
/// place the composer is not in. [threadId] null is the room itself (words
/// outside any thread). An empty text clears the slot.
abstract interface class RoomThreadDraftStore {
  Future<String> loadParked(String? threadId);
  Future<void> saveParked(String? threadId, String text);
}

/// What happens to the box when it moves from one place to another (ccode
/// `withReply`): words typed here go along when the place it moves to has
/// none, so pressing Reply, or leaving the thread, never loses what was
/// typed; otherwise each place keeps its own words.
typedef RoomBoxMove = ({
  /// The words the composer shows after the move.
  String box,

  /// The words parked in the place the box left ('' clears it).
  String parkedHere,
});

RoomBoxMove roomBoxMove({required String here, required String there}) {
  if (here.trim().isNotEmpty && there.isEmpty) {
    return (box: here, parkedHere: '');
  }
  return (box: there, parkedHere: here.trim().isEmpty ? '' : here);
}
