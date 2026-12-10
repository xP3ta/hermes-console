import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/companion/data/companion_preferences.dart';
import 'package:hermes_android/core/companion/data/companion_repository.dart';
import 'package:hermes_android/core/companion/models/companion.dart';
import 'package:hermes_android/core/companion/models/companion_animation_state.dart';
import 'package:hermes_android/core/companion/state/companion_controller.dart';
import 'package:hermes_android/core/models/profile_identity.dart';
import 'package:hermes_android/core/models/profile_pet.dart';
import 'package:hermes_android/core/services/profile_pet_service.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

// C145-07: A→B→A with distinct pet states, through the same wiring main.dart
// uses (profile-identity controller + ProfileIdentities loader).

Companion _pet(String slug) => Companion(
  slug: slug,
  name: slug,
  author: 'team',
  license: 'CC0-1.0',
  spritesheetAsset: 'assets/companions/$slug/spritesheet.webp',
  frameWidth: 192,
  frameHeight: 208,
  cols: 8,
  rows: 9,
  fps: 8,
  states: const {
    CompanionAnimationState.idle: RowSpec(row: 0, frameCount: 8, loop: true),
  },
  origin: CompanionOrigin.base,
);

class _Repo extends CompanionRepository {
  _Repo(this._all);
  final List<Companion> _all;

  @override
  Future<List<Companion>> loadAll() async => _all;
}

class _Gateway implements HermesDesktopPetGateway {
  final _events = StreamController<TuiGatewayEvent>.broadcast();
  final Map<String, ProfilePetInfo> byProfile = {};
  final Map<String, Completer<ProfilePetInfo>> held = {};
  final List<String> infoProfiles = [];

  @override
  Stream<TuiGatewayEvent> get events => _events.stream;

  @override
  Future<ProfilePetInfo> profilePetInfo({
    String profile = '',
    String? knownRevision,
  }) {
    infoProfiles.add(profile);
    final hold = held[profile];
    if (hold != null) return hold.future;
    return Future.value(
      byProfile[profile] ?? const ProfilePetInfo(enabled: false),
    );
  }

  @override
  Future<ProfilePetGallery> profilePetGallery({
    String profile = '',
    bool localOnly = false,
  }) async => const ProfilePetGallery(enabled: false, active: '', pets: []);

  @override
  Future<String?> profilePetThumb({
    String profile = '',
    required String slug,
    String url = '',
  }) async => null;

  @override
  Future<ProfilePetSelection> profilePetSelect({
    String profile = '',
    required String slug,
  }) async {
    byProfile[profile] = ProfilePetInfo(enabled: true, slug: slug);
    return ProfilePetSelection(slug: slug);
  }

  @override
  Future<bool> profilePetDisable({String profile = ''}) async {
    byProfile[profile] = const ProfilePetInfo(enabled: false);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ValueNotifier<String> profile;
  late _Gateway gateway;
  late CompanionController controller;
  final ids = ProfileIdentities.instance;

  Future<void> settle(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
  }

  Future<void> boot(
    WidgetTester tester, {
    bool homeAsksFirst = false,
    Future<ProfileIdentityRead> Function(String, String)? cacheReader,
  }) async {
    SharedPreferences.setMockInitialValues({
      CompanionPreferences.enabledKey: true,
    });
    profile = ValueNotifier('alpha');
    gateway = _Gateway();
    final service = ProfilePetService(gateway);
    final prefs = await CompanionPreferences.load();
    controller = CompanionController(
      _Repo([_pet('nimbus'), _pet('comet'), _pet('ember')]),
      prefs,
      publishProfileIdentity: true,
    );
    ids.connectionId = () => 'conn-1';
    ids.cacheReader = cacheReader ?? (_, _) async => (known: false, pet: null);
    ids.loader = controller.loadIdentityFor;
    controller.bindProfileScope(
      resolveScope: () => CompanionScope('conn-1', profile.value),
      resolvePetService: (_) => service,
      changes: profile,
    );
    // Home draws before the profile controller has resolved its scope.
    if (homeAsksFirst) ids.requestAfterPaint('conn-1', 'alpha');
    await tester.runAsync(controller.init);
    await settle(tester);
    await settle(tester);
    expect(ids.isKnown('conn-1', 'alpha'), isTrue, reason: 'first read done');
    addTearDown(() {
      controller.dispose();
      ids.reset();
    });
  }

  testWidgets('A→B→A: B without a pet draws none, A keeps its own', (
    tester,
  ) async {
    await tester.runAsync(() async {});
    ids.reset();
    gateway = _Gateway()
      ..byProfile['alpha'] = const ProfilePetInfo(
        enabled: true,
        slug: 'nimbus',
      );
    await boot(tester);
    gateway.byProfile['alpha'] = const ProfilePetInfo(
      enabled: true,
      slug: 'nimbus',
    );
    // Re-ask now that the server holds the state (first boot ran before it).
    ids.refresh('conn-1');
    await settle(tester);
    expect(controller.activeCompanion?.slug, 'nimbus');

    profile.value = 'beta';
    await settle(tester);
    expect(controller.activeCompanion, isNull, reason: 'B has no pet');

    profile.value = 'alpha';
    await settle(tester);
    expect(controller.activeCompanion?.slug, 'nimbus');
  });

  testWidgets('a late A answer never paints B', (tester) async {
    ids.reset();
    await boot(tester);
    final late = Completer<ProfilePetInfo>();
    gateway.held['alpha'] = late;
    ids.refresh('conn-1');
    await settle(tester);

    profile.value = 'beta';
    await settle(tester);
    late.complete(const ProfilePetInfo(enabled: true, slug: 'comet'));
    await settle(tester);

    expect(controller.activeCompanion, isNull, reason: 'B has no pet');
    expect(ids.pet('conn-1', 'beta'), isNull);
  });

  testWidgets(
    'A changed on the server while B was active: coming back shows it',
    (tester) async {
      ids.reset();
      await boot(tester);
      gateway.byProfile['alpha'] = const ProfilePetInfo(
        enabled: true,
        slug: 'nimbus',
      );
      ids.refresh('conn-1');
      await settle(tester);
      expect(controller.activeCompanion?.slug, 'nimbus');

      profile.value = 'beta';
      await settle(tester);
      // Another client changes A (pet.changed only reports the launch
      // profile's config, so nothing tells this app).
      gateway.byProfile['alpha'] = const ProfilePetInfo(
        enabled: true,
        slug: 'ember',
      );
      profile.value = 'alpha';
      await settle(tester);

      expect(controller.activeCompanion?.slug, 'ember');
    },
  );

  testWidgets('A pet removed on the server while B was active: coming back '
      'shows none', (tester) async {
    ids.reset();
    await boot(tester);
    gateway.byProfile['alpha'] = const ProfilePetInfo(
      enabled: true,
      slug: 'nimbus',
    );
    ids.refresh('conn-1');
    await settle(tester);
    expect(controller.activeCompanion?.slug, 'nimbus');

    profile.value = 'beta';
    await settle(tester);
    gateway.byProfile['alpha'] = const ProfilePetInfo(enabled: false);
    profile.value = 'alpha';
    await settle(tester);

    expect(controller.activeCompanion, isNull);
  });

  testWidgets('first start: a profile Home already asked for is read once', (
    tester,
  ) async {
    ids.reset();
    SharedPreferences.setMockInitialValues({
      CompanionPreferences.enabledKey: true,
    });
    await boot(tester, homeAsksFirst: true);
    await settle(tester);
    expect(
      gateway.infoProfiles.where((p) => p == 'alpha'),
      hasLength(1),
      reason: 'Home and the controller share one pet.info',
    );
    // Moving to B and back reads A again, once.
    profile.value = 'beta';
    await settle(tester);
    profile.value = 'alpha';
    await settle(tester);
    expect(gateway.infoProfiles.where((p) => p == 'alpha'), hasLength(2));
  });

  testWidgets('A→B→A: an old A answer arriving late never replaces the new '
      'one', (tester) async {
    ids.reset();
    await boot(tester);
    final old = Completer<ProfilePetInfo>();
    gateway.held['alpha'] = old;
    ids.refresh('conn-1');
    await settle(tester);

    profile.value = 'beta';
    await settle(tester);
    gateway.held.remove('alpha');
    gateway.byProfile['alpha'] = const ProfilePetInfo(
      enabled: true,
      slug: 'ember',
    );
    profile.value = 'alpha';
    await settle(tester);
    expect(controller.activeCompanion?.slug, 'ember');

    old.complete(const ProfilePetInfo(enabled: true, slug: 'comet'));
    await settle(tester);
    expect(controller.activeCompanion?.slug, 'ember');
  });

  testWidgets('first start: the device copy paints first, the server answer '
      'then replaces it', (tester) async {
    ids.reset();
    await boot(
      tester,
      homeAsksFirst: true,
      cacheReader: (_, name) async => name == 'alpha'
          ? (known: true, pet: _pet('nimbus'))
          : (known: false, pet: null),
    );
    gateway.byProfile['alpha'] = const ProfilePetInfo(
      enabled: true,
      slug: 'ember',
    );
    ids.refresh('conn-1');
    await settle(tester);
    expect(controller.activeCompanion?.slug, 'ember');
  });
}
