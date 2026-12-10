// SPDX-License-Identifier: GPL-3.0-only
// The Dashboard tunnel when the app changes its mind mid-way: a listener
// that finishes binding after the tunnel was suspended, and a hold released
// after its tunnel was closed and opened again.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/ssh_dashboard_tunnel.dart';

import 'tunnel_fakes.dart';

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late TunnelRig rig;

  setUp(() => rig = TunnelRig());

  test('a listener bound after a suspend is closed, not kept', () async {
    Completer<void>? gate;
    final tunnels = SshDashboardTunnels(
      clientFactory: rig.client,
      serverFactory: (want) async {
        final wait = gate;
        if (wait != null) await wait.future;
        return rig.server(want);
      },
      limits: const TunnelLimits(
        forwardTimeout: Duration(milliseconds: 80),
        halfCloseGrace: Duration(milliseconds: 80),
      ),
      backgroundGrace: Duration.zero,
    );
    await tunnels.open(fakeSpec(), onHostKey: trustAll);
    tunnels.backgrounded();
    await _settle();
    expect(tunnels.stateOf('c1')!.value, TunnelState.suspended);
    final dialsBefore = rig.clients.length;

    // Back in front: the listener is being bound when the app leaves again.
    gate = Completer<void>();
    tunnels.foregrounded();
    await _settle();
    tunnels.backgrounded();
    await _settle();
    gate.complete();
    await _settle();

    expect(rig.servers.last.closed, isTrue, reason: 'listener left open');
    expect(tunnels.stateOf('c1')!.value, TunnelState.suspended);
    expect(rig.clients.length, dialsBefore, reason: 'SSH dialled anyway');
    await tunnels.closeAll();
  });

  test('a hold of a closed tunnel does not release its successor', () async {
    final tunnels = rig.tunnels();
    await tunnels.open(fakeSpec(), onHostKey: trustAll);
    final stale = tunnels.hold('c1');
    await tunnels.close('c1');

    await tunnels.open(fakeSpec(), onHostKey: trustAll);
    final current = tunnels.hold('c1');
    tunnels.backgrounded();
    await _settle();
    expect(tunnels.stateOf('c1')!.value, TunnelState.up);

    stale();
    await _settle();
    expect(
      tunnels.stateOf('c1')!.value,
      TunnelState.up,
      reason: 'the old hold let go of the new tunnel',
    );

    current();
    await _settle();
    expect(tunnels.stateOf('c1')!.value, TunnelState.suspended);
    await tunnels.closeAll();
  });
}
