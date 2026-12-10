// Los datos de «Novedades de esta versión» y los créditos a la comunidad.
//
// `shippedPrs` es la única lista de lo que de verdad entró en el árbol
// integrado: la rellena quien integra. Un crédito solo se ve si su PR (o su
// issue, si no hay PR) está en ella, y entonces todo número que nombre tiene
// que estar también, y figurar en el CHANGELOG de su versión.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/whats_new/whats_new_entries.dart';
import 'package:hermes_android/core/whats_new/whats_new_sheet.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

/// The CHANGELOG section of [version], up to the next `## ` heading.
String _changelogSection(String version) {
  final lines = File('CHANGELOG.md').readAsLinesSync();
  final start = lines.indexWhere((l) => l.startsWith('## $version '));
  expect(start, isNot(-1), reason: 'CHANGELOG sin sección $version');
  final rest = lines.skip(start + 1);
  return rest.takeWhile((l) => !l.startsWith('## ')).join('\n');
}

void main() {
  test('hay una entrada por versión, la más nueva primero', () {
    expect(whatsNewReleases, isNotEmpty);
    final versions = whatsNewReleases.map((r) => r.version).toList();
    expect(versions.toSet(), hasLength(versions.length));
    expect(whatsNewReleases.first.version, '1.5.0');
    expect(whatsNewLatest, same(whatsNewReleases.first));
  });

  test('1.5.0: 6-10 destacados por temas, arreglos cortos', () {
    final release = whatsNewForVersion('1.5.0')!;
    expect(release.highlights.length, inInclusiveRange(6, 10));
    expect(release.fixes.length, inInclusiveRange(1, 5));
    final texts = [
      ...release.highlights.map((h) => h.text),
      ...release.highlights.map((h) => h.title),
      ...release.fixes,
    ];
    expect(texts.toSet(), hasLength(texts.length), reason: 'sin repetir');
  });

  test('cada destacado: un título corto propio y una frase aparte', () {
    for (final release in whatsNewReleases) {
      final titles = release.highlights.map((h) => h.title).toList();
      expect(titles.toSet(), hasLength(titles.length), reason: 'sin repetir');
      for (final code in ['es', 'en', 'pt', 'de', 'fr', 'it', 'ja', 'ko', 'zh']) {
        final s = lookupStrings(Locale(code));
        for (final h in release.highlights) {
          final title = whatsNewCopy(s, h.title);
          expect(title.trim(), isNotEmpty, reason: '$code ${h.title}');
          expect(title.length, lessThanOrEqualTo(40),
              reason: '$code ${h.title}: un título, no una frase');
          expect(title, isNot(anyOf(endsWith('.'), endsWith('。'))),
              reason: '$code ${h.title}');
          // La frase dice lo que hace, sin repetir el título encima.
          expect(
            whatsNewCopy(s, h.text).toLowerCase(),
            isNot(contains(title.toLowerCase())),
            reason: '$code ${h.text} repite su título',
          );
        }
      }
    }
  });

  test('«Hilos y agentes» abre con los agentes y luego salas y proyectos', () {
    final release = whatsNewForVersion('1.5.0')!;
    expect(
      [
        for (final h in release.highlights)
          if (h.topic == WhatsNewTopic.threadsAgents) h.text,
      ],
      [
        WhatsNewText.threadsAgents,
        WhatsNewText.threadsRooms,
        WhatsNewText.threadsProjects,
      ],
    );
  });

  test('la introducción y «Cómo se usa» existen en los 9 idiomas', () {
    for (final code in ['es', 'en', 'pt', 'de', 'fr', 'it', 'ja', 'ko', 'zh']) {
      final s = lookupStrings(Locale(code));
      expect(s.whatsNewIntro.trim(), isNotEmpty, reason: code);
      expect(s.whatsNewHowToTitle.trim(), isNotEmpty, reason: code);
      expect(s.whatsNewHowToBody.trim(), isNotEmpty, reason: code);
      // Nombra el plugin del que depende y que no va por Gateway SSH.
      expect(s.whatsNewHowToBody, contains('console-agents'), reason: code);
      expect(s.whatsNewHowToBody, contains('Gateway SSH'), reason: code);
    }
  });

  test('los créditos visibles solo nombran números de shippedPrs', () {
    for (final release in whatsNewReleases) {
      for (final credit in release.shippedCredits) {
        for (final number in credit.numbers) {
          expect(
            shippedPrs,
            contains(number),
            reason:
                '${credit.author} nombra #$number, que no está en '
                'shippedPrs: añádelo si entró en el árbol o quita el número',
          );
        }
      }
    }
  });

  test('todo número de shippedPrs tiene su crédito y figura en el CHANGELOG '
      'de esa versión', () {
    final release = whatsNewForVersion('1.5.0')!;
    final named = <int>{for (final c in release.credits) ...c.numbers};
    final changelog = _changelogSection(release.version);
    for (final number in shippedPrs) {
      expect(named, contains(number), reason: '#$number sin crédito');
      expect(
        RegExp('#$number\\b').hasMatch(changelog),
        isTrue,
        reason: '#$number marcado como entregado pero el CHANGELOG de '
            '${release.version} no lo nombra',
      );
    }
  });

  test('un crédito sin su PR entregado no se ve', () {
    const release = WhatsNewRelease(
      version: '9.9.9',
      highlights: [],
      fixes: [],
      credits: [
        WhatsNewCredit(
          author: 'alguien',
          pr: 99999,
          issue: 99998,
          text: WhatsNewText.creditLinksOutside,
        ),
      ],
    );
    expect(release.shippedCredits, isEmpty);
  });

  test('los créditos están completos y sin números repetidos', () {
    for (final release in whatsNewReleases) {
      final seen = <int>{};
      for (final credit in release.credits) {
        expect(credit.author.trim(), isNotEmpty);
        expect(credit.numbers, isNotEmpty);
        for (final n in credit.numbers) {
          expect(seen.add(n), isTrue, reason: '#$n repetido');
        }
        expect(credit.url.toString(), startsWith(kWhatsNewRepoUrl));
      }
    }
  });

  test('cada texto existe en los 9 idiomas', () {
    for (final code in ['es', 'en', 'pt', 'de', 'fr', 'it', 'ja', 'ko', 'zh']) {
      final s = lookupStrings(Locale(code));
      for (final text in WhatsNewText.values) {
        expect(whatsNewCopy(s, text).trim(), isNotEmpty, reason: '$code $text');
      }
      for (final topic in WhatsNewTopic.values) {
        expect(whatsNewTopicLabel(s, topic).trim(), isNotEmpty);
      }
      expect(s.whatsNewTitle.trim(), isNotEmpty);
      expect(s.whatsNewDone.trim(), isNotEmpty);
      expect(s.whatsNewFullLog.trim(), isNotEmpty);
    }
  });
}
