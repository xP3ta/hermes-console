// SPDX-License-Identifier: GPL-3.0-only
// SPDX-FileCopyrightText: Copyright (c) 2026 XPeta Lab

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../design/tokens.dart';
import 'hermes_app_bar.dart';

class SshGatewayUnavailablePage extends StatelessWidget {
  const SshGatewayUnavailablePage({required this.title, super.key});

  final String title;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: HermesAppBar(title: Text(title)),
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(HermesSpace.x6),
        child: Text(
          Strings.of(context).sshGatewayFeatureUnavailable,
          textAlign: TextAlign.center,
        ),
      ),
    ),
  );
}
