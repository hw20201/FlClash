import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final toolboxToolSummaryProvider =
    NotifierProvider<ToolboxToolSummary, Map<ToolboxModuleId, String>>(
      ToolboxToolSummary.new,
    );

final class ToolboxToolSummary extends Notifier<Map<ToolboxModuleId, String>> {
  @override
  Map<ToolboxModuleId, String> build() => const {};

  void setResult(ToolboxModuleId module, String? result) {
    if (state[module] == result) return;
    final next = {...state};
    if (result == null) {
      next.remove(module);
    } else {
      next[module] = result;
    }
    state = Map.unmodifiable(next);
  }
}
