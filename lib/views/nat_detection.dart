import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/network_diagnostics/exit_card.dart';
import 'package:fl_clash/features/network_toolbox/nat_probe.dart';
import 'package:fl_clash/features/network_toolbox/probe_page.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class NatDetectionView extends ConsumerStatefulWidget {
  const NatDetectionView({super.key});

  @override
  ConsumerState<NatDetectionView> createState() => _NatDetectionViewState();
}

class _NatDetectionViewState
    extends ToolboxProbeState<NatDetectionView, NatObservation> {
  String _interpret(NatObservation observation) {
    final l10n = context.appLocalizations;
    return switch (observation.sameMapping) {
      true => l10n.toolboxNatSame,
      false => l10n.toolboxNatDifferent,
      null => l10n.toolboxNatInsufficient,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final hideIp = ref.watch(
      appSettingProvider.select((state) => state.hideIp),
    );
    final value = result;
    return toolPage(
      id: 'toolbox-nat',
      title: l10n.toolboxNatDetection,
      scope: l10n.toolboxNatScope,
      start: () => unawaited(
        perform(ToolboxModuleId.natDetection, observeNat, _interpret),
      ),
      report: value == null
          ? null
          : ToolboxProbeReport(
              key: const ValueKey('toolbox-nat-result'),
              children: [
                DiagnosticFact(label: l10n.status, value: _interpret(value)),
                for (final sample in value.samples)
                  DiagnosticFact(
                    label: sample.server,
                    value: switch (sample.mapping) {
                      null => l10n.toolboxNatNoResponse,
                      _ when hideIp => '••••••',
                      final mapping =>
                        '${mapping.address.address}:${mapping.port}',
                    },
                    selectable: !hideIp && sample.mapping != null,
                  ),
              ],
            ),
    );
  }
}
