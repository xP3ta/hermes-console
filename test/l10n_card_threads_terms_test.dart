// v30 (review, 1 dic): the words of a conversation card's threads reuse
// each catalog's own terms for the same states, and its tone (fr «vous»).
// Reads the ARB catalogs, like the other l10n guards.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _arb(String lang) =>
    jsonDecode(File('lib/l10n/app_$lang.arb').readAsStringSync())
        as Map<String, dynamic>;

void main() {
  test('«failed» is each catalog\'s own word for a failed thread', () {
    for (final lang in ['de', 'it', 'ja', 'ko', 'zh']) {
      final arb = _arb(lang);
      final failed = (arb['hilStatusFailed'] as String).toLowerCase();
      expect(
        (arb['wctFailed'] as String).toLowerCase(),
        contains(failed),
        reason: lang,
      );
    }
  });

  test('«needs you» speaks as the catalog does', () {
    // French addresses the owner as «vous» (hilNeedYou «Vous attendent»).
    expect(_arb('fr')['wctNeedsYou'], contains('vous'));
    expect(_arb('fr')['wctNeedsYou'], isNot(contains('toi')));
    // Korean: not a bare «확인 필요» («needs confirmation»).
    expect(_arb('ko')['wctNeedsYou'], isNot('확인 필요'));
    expect(_arb('ja')['wctNeedsYou'], _arb('ja')['hilNeedYou']);
    expect(_arb('zh')['wctNeedsYou'], _arb('zh')['hilNeedYou']);
  });

  test('stopped and finished use the catalog\'s state words (de)', () {
    final de = _arb('de');
    expect(de['wctStopped'], contains('gestoppt'));
    expect(de['wctDone'], contains('fertig'));
  });
}
