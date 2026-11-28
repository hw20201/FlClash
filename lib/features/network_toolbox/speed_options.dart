import 'dart:async';

import 'package:fl_clash/common/preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'speed_probe.dart';

final toolboxSpeedOptionsProvider =
    AsyncNotifierProvider<ToolboxSpeedOptions, SpeedOptions>(
      ToolboxSpeedOptions.new,
    );

class ToolboxSpeedOptions extends AsyncNotifier<SpeedOptions> {
  @override
  Future<SpeedOptions> build() async =>
      decodeSpeedOptions(await preferences.getToolboxSpeedOptions());

  void select(SpeedOptions options) {
    state = AsyncData(options);
    unawaited(_save(options));
  }

  Future<void> _save(SpeedOptions options) async {
    try {
      await preferences.saveToolboxSpeedOptions(encodeSpeedOptions(options));
    } catch (_) {
      // A failed disk write shouldn't make the current session's choice unusable.
    }
  }
}

String encodeSpeedOptions(SpeedOptions options) =>
    '1:${options.source.name}:${options.duration.seconds}:${options.downloadOnly ? 1 : 0}';

SpeedOptions decodeSpeedOptions(String? raw) {
  final fields = raw?.split(':');
  if (fields == null || fields.length != 4 || fields.first != '1') {
    return const SpeedOptions();
  }
  return SpeedOptions(
    source: SpeedSource.values.firstWhere(
      (source) => source.name == fields[1],
      orElse: () => SpeedSource.cloudflare,
    ),
    duration: SpeedDuration.values.firstWhere(
      (duration) => '${duration.seconds}' == fields[2],
      orElse: () => SpeedDuration.standard,
    ),
    downloadOnly: fields[3] == '1',
  );
}
