// Review 1 of 1.5.0r, I-2: the receipts of sends from this phone
// (`phone_submission_v1_*`) are bounded by age and by count, and pruning never
// turns a recent send of this phone into a reply «sent elsewhere».
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/notifications/followed_reply.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _today = 20000;

String _key(String id) => PhoneSubmissions.key('conn', 'default', 'sess', id);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(PhoneSubmissions.resetForTest);

  Future<SharedPreferences> prefsWith(Map<String, Object> values) async {
    SharedPreferences.setMockInitialValues(values);
    return SharedPreferences.getInstance();
  }

  test(
    'a new receipt is pending with its day, and seen it keeps working',
    () async {
      final prefs = await prefsWith({});
      final key = _key('sent-here');
      await PhoneSubmissions.remember(key);
      final stored = prefs.getInt(key)!;
      expect(stored, isNegative);
      expect(
        -stored,
        DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay,
      );
      // Another engine (no in-memory receipt) still proves it from the store.
      PhoneSubmissions.resetForTest();
      expect(await PhoneSubmissions.complete(prefs, key), isTrue);
      expect(prefs.getInt(key), -stored);
      expect(await PhoneSubmissions.complete(prefs, _key('not-sent')), isFalse);
    },
  );

  test('pending ones live 7 days, seen ones 30, undated ones go', () async {
    final prefs = await prefsWith({
      _key('pending-fresh'): -(_today - PhoneSubmissions.pendingDays),
      _key('pending-old'): -(_today - PhoneSubmissions.pendingDays - 1),
      _key('seen-fresh'): _today - PhoneSubmissions.completedDays,
      _key('seen-old'): _today - PhoneSubmissions.completedDays - 1,
      _key('undated'): 0,
      'another_pref': 0,
    });
    await PhoneSubmissions.pruneNow(prefs, day: _today);
    expect(prefs.getKeys(), {
      _key('pending-fresh'),
      _key('seen-fresh'),
      'another_pref',
    });
  });

  test('over the cap: seen first, then the oldest pending, never a pending '
      'one younger than a day', () async {
    const cap = PhoneSubmissions.maxReceipts;
    final values = <String, Object>{
      for (var i = 0; i < cap - 10; i++) _key('today-$i'): -_today,
      for (var i = 0; i < 6; i++) _key('yesterday-$i'): -(_today - 1),
      for (var i = 0; i < 8; i++) _key('seen-$i'): _today - 2,
      for (var i = 0; i < 8; i++) _key('old-pending-$i'): -(_today - 3),
    };
    final prefs = await prefsWith(values);
    await PhoneSubmissions.pruneNow(prefs, day: _today);
    final kept = prefs.getKeys();
    expect(kept, hasLength(cap));
    for (var i = 0; i < 8; i++) {
      expect(kept, isNot(contains(_key('seen-$i'))));
    }
    expect(
      [
        for (var i = 0; i < 8; i++) kept.contains(_key('old-pending-$i')),
      ].where((k) => k),
      hasLength(4),
    );
    for (var i = 0; i < cap - 10; i++) {
      expect(kept, contains(_key('today-$i')));
    }
    for (var i = 0; i < 6; i++) {
      expect(kept, contains(_key('yesterday-$i')));
    }
  });

  test('recent pending sends are kept even past the cap', () async {
    const cap = PhoneSubmissions.maxReceipts;
    final prefs = await prefsWith({
      for (var i = 0; i < cap + 20; i++) _key('today-$i'): -_today,
    });
    await PhoneSubmissions.pruneNow(prefs, day: _today);
    expect(prefs.getKeys(), hasLength(cap + 20));
  });
}
