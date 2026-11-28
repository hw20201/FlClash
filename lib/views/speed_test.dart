import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/network_toolbox/probe_page.dart';
import 'package:fl_clash/features/network_toolbox/speed_options.dart';
import 'package:fl_clash/features/network_toolbox/speed_panel.dart';
import 'package:fl_clash/features/network_toolbox/speed_probe.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/providers/toolbox_tool_summary.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class SpeedTestView extends ConsumerStatefulWidget {
  const SpeedTestView({super.key, this.probe = runSpeedTest});

  final SpeedProbe probe;

  @override
  ConsumerState<SpeedTestView> createState() => _SpeedTestViewState();
}

class _SpeedTestViewState
    extends ToolboxProbeState<SpeedTestView, SpeedResult> {
  final _progress = ValueNotifier<SpeedProgress?>(null);
  final _liveSamples = ValueNotifier<List<double>>(const []);

  String _rate(SpeedSample value) =>
      '${probeNumber(context, value.megabitsPerSecond)} Mbps';

  void _select(SpeedOptions next) {
    final current = ref.read(toolboxSpeedOptionsProvider).asData?.value;
    if (busy ||
        current == null ||
        (current.source == next.source &&
            current.duration == next.duration &&
            current.downloadOnly == next.downloadOnly)) {
      return;
    }
    setState(() {
      result = null;
      message = null;
    });
    _progress.value = null;
    _liveSamples.value = const [];
    ref
        .read(toolboxToolSummaryProvider.notifier)
        .setResult(ToolboxModuleId.speedTest, null);
    ref.read(toolboxSpeedOptionsProvider.notifier).select(next);
  }

  void _start() {
    final options = ref.read(toolboxSpeedOptionsProvider).asData?.value;
    if (options == null) return;
    unawaited(
      perform(
        ToolboxModuleId.speedTest,
        (run) {
          _progress.value = null;
          _liveSamples.value = const [];
          return widget.probe(
            run,
            options: options,
            onProgress: (progress) {
              if (!mounted || run.cancelled) return;
              _progress.value = progress;
              final rate = progress.rate;
              if (progress.phase == SpeedPhase.download && rate != null) {
                final current = _liveSamples.value;
                _liveSamples.value = [
                  ...current.skip(current.length >= 32 ? 1 : 0),
                  rate,
                ];
              }
            },
          );
        },
        (value) =>
            '↓ ${_rate(value.download)}${value.upload == null ? '' : ' · ↑ ${_rate(value.upload!)}'}',
      ),
    );
  }

  @override
  void dispose() {
    _progress.dispose();
    _liveSamples.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final selected = ref.watch(toolboxSpeedOptionsProvider).asData?.value;
    final options = selected ?? const SpeedOptions();
    return toolPage(
      id: 'toolbox-speed',
      title: l10n.toolboxSpeedTest,
      scope: '',
      maxWidth: 670,
      form: ToolboxSpeedContext(
        options: selected,
        busy: busy,
        onChange: _select,
      ),
      canStart: selected != null,
      start: _start,
      startLabel: result == null
          ? l10n.toolboxSpeedStart
          : l10n.toolboxSpeedRetest,
      hero: (action) => ValueListenableBuilder(
        valueListenable: _progress,
        builder: (_, value, _) => ToolboxSpeedHero(
          action: action,
          options: options,
          busy: busy,
          progress: value,
          result: result,
          failed: message != null,
        ),
      ),
      report: ValueListenableBuilder(
        valueListenable: _liveSamples,
        builder: (_, samples, _) => ToolboxSpeedResults(
          key: const ValueKey('toolbox-speed-result'),
          result: result,
          includesUpload: options.includesUpload,
          liveSamples: busy ? samples : const [],
        ),
      ),
    );
  }
}
