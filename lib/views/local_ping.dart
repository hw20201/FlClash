import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form_row.dart';
import 'package:fl_clash/features/network_diagnostics/exit_card.dart';
import 'package:fl_clash/features/network_toolbox/local_ping_probe.dart';
import 'package:fl_clash/features/network_toolbox/probe_page.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

class LocalPingView extends ConsumerStatefulWidget {
  const LocalPingView({super.key});

  @override
  ConsumerState<LocalPingView> createState() => _LocalPingViewState();
}

class _LocalPingViewState extends ToolboxProbeState<LocalPingView, PingResult> {
  final _target = TextEditingController();

  @override
  void dispose() {
    _target.dispose();
    super.dispose();
  }

  String _packetCounts(PingResult value) => '${value.received}/${value.sent}';
  String _rtt(double value) => '${probeNumber(context, value, digits: 2)} ms';

  void _start() {
    if (busy) return;
    final host = normalizePingHost(_target.text);
    if (host == null) {
      setState(() {
        result = null;
        message = context.appLocalizations.toolboxPingInvalid;
      });
      return;
    }
    unawaited(
      perform(
        ToolboxModuleId.localPing,
        (run) => runLocalPing(host, run),
        (value) => value.averageMs == null
            ? '${context.appLocalizations.toolboxPingReplies} ${_packetCounts(value)}'
            : '${_rtt(value.averageMs!)} · ${_packetCounts(value)}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final value = result;
    return toolPage(
      id: 'toolbox-ping',
      title: l10n.toolboxLocalPing,
      scope: l10n.toolboxPingScope,
      start: _start,
      form: generateSection(
        atTop: true,
        items: [
          FormRow(
            title: l10n.host,
            invalid: message == l10n.toolboxPingInvalid,
            trailing: FormRowTextField(
              key: const ValueKey('toolbox-ping-host'),
              controller: _target,
              hintText: l10n.dnsLookupNameHint,
              autocorrect: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              onFieldSubmitted: (_) => _start(),
            ),
          ),
        ],
      ),
      report: value == null
          ? null
          : ToolboxProbeReport(
              key: const ValueKey('toolbox-ping-result'),
              children: [
                DiagnosticFact(
                  label: l10n.toolboxPingReplies,
                  value: _packetCounts(value),
                ),
                DiagnosticFact(
                  label: l10n.toolboxPingLoss,
                  value: NumberFormat.percentPattern(
                    Localizations.localeOf(context).toString(),
                  ).format(value.loss),
                ),
                if (value.averageMs case final ms?)
                  DiagnosticFact(
                    label: l10n.toolboxPingAverage,
                    value: _rtt(ms),
                  ),
              ],
            ),
    );
  }
}
