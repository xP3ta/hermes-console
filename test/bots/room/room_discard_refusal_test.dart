// Why Hermes kept a turn the user asked to discard, as Desktop 0.23.4 says
// it (`canonical-group-workspace.tsx` `act`, integration part 1).
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/ui/room/room_task_recovery_card.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show TuiGatewayRpcError;
import 'package:hermes_android/l10n/app_localizations_es.dart';

TuiGatewayRpcError _refused(Map<String, dynamic> data) =>
    TuiGatewayRpcError('groups.discard', 'refused', code: 4127, data: data);

void main() {
  test('session_busy: the member has not confirmed its turn stopped', () {
    expect(
      roomDiscardRefusalOf(_refused({'reason': 'session_busy'})),
      RoomDiscardRefusal.stopPending,
    );
  });

  test('peer_unreachable, and the older member that cannot confirm', () {
    expect(
      roomDiscardRefusalOf(_refused({'reason': 'peer_unreachable'})),
      RoomDiscardRefusal.peerUnreachable,
    );
    expect(
      roomDiscardRefusalOf(
        _refused({
          'reason': 'peer_unreachable',
          'detail':
              'the member gateway is too old to confirm this turn never '
              'started',
        }),
      ),
      RoomDiscardRefusal.peerUpdateRequired,
    );
  });

  test('anything else is the generic failure', () {
    expect(roomDiscardRefusalOf(_refused({'reason': 'other'})), isNull);
    expect(roomDiscardRefusalOf(_refused(const {})), isNull);
    expect(roomDiscardRefusalOf(StateError('offline')), isNull);
  });

  test('each sentence names the member', () {
    final s = StringsEs();
    for (final refusal in RoomDiscardRefusal.values) {
      expect(roomDiscardRefusalText(s, refusal, 'Radar'), contains('Radar'));
    }
  });
}
