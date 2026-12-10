// Whether a host names this phone (console-agents review of ccode r2, N1;
// ccode `agents_link.rs` `names_this_computer`, fd3a091).
//
// A Dashboard opened at one of the phone's own addresses (its own tailnet
// IP, or a `*.ts.net` name that resolves to it) is a Hermes on this phone,
// as much as on loopback: port 9131 beside it is whatever local app took
// it, so the derived port is never tried there and the Bearer never goes
// to it. The check fails closed: an interface list that cannot be read, a
// name that does not resolve in time or resolves to nothing all count as
// «this phone».
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

/// Answers whether [host] (an IP literal or a name) is this phone's.
typedef OwnAddressProbe = Future<bool> Function(String host);

abstract final class OwnAddress {
  /// What [isThisDevice] asks (`ConsoleAgentsEndpoint.mayCarryCredentials`,
  /// for a derived endpoint). Tests set it: real interface lists and DNS do
  /// not belong in a widget test.
  @visibleForTesting
  static OwnAddressProbe probe = namesThisDevice;

  /// [probe] for the rest of the package.
  static Future<bool> isThisDevice(String host) => probe(host);

  static const Duration _resolveTimeout = Duration(seconds: 3);

  /// The real check: [host] as a literal, or every address it resolves to,
  /// against loopback, the unspecified address and every address an
  /// interface of this phone holds (both families, link-local included).
  static Future<bool> namesThisDevice(
    String host, {
    @visibleForTesting Future<List<InternetAddress>> Function()? interfaces,
    @visibleForTesting
    Future<List<InternetAddress>> Function(String host)? resolve,
  }) async {
    final bare = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    try {
      final literal = InternetAddress.tryParse(bare);
      final targets = literal != null
          ? [literal]
          : await (resolve ?? InternetAddress.lookup)(
              bare,
            ).timeout(_resolveTimeout);
      if (targets.isEmpty) return true;
      if (targets.any((a) => a.isLoopback || _unspecified(a))) return true;
      final own = await (interfaces ?? _interfaceAddresses)();
      return targets.any((t) => own.any((o) => _same(o, t)));
    } on Object {
      return true;
    }
  }

  static bool _unspecified(InternetAddress a) =>
      a.rawAddress.every((b) => b == 0);

  static bool _same(InternetAddress a, InternetAddress b) =>
      listEquals(a.rawAddress, b.rawAddress);

  static Future<List<InternetAddress>> _interfaceAddresses() async => [
    for (final i in await NetworkInterface.list(
      includeLoopback: true,
      includeLinkLocal: true,
    ))
      ...i.addresses,
  ];
}
