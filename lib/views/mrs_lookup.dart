import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form_row.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/mrs_cache.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/mrs_match.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/page.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/target.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/toolbox_tool_summary.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class MrsLookupView extends ConsumerStatefulWidget {
  const MrsLookupView({super.key});

  @override
  ConsumerState<MrsLookupView> createState() => _MrsLookupViewState();
}

enum _MrsIssue { invalid, noSources, unavailable, timeout }

class _MrsLookupViewState extends ConsumerState<MrsLookupView> {
  final _target = TextEditingController();
  List<ProviderInfo> _sources = const [];
  ProviderInfo? _source;
  MrsLookupResult? _result;
  _MrsIssue? _issue;
  CoreCancellationToken? _request;
  bool _pageActive = true;

  @override
  void initState() {
    super.initState();
    ref.listenManual(appVisibleProvider, (_, visible) {
      if (!visible) _request?.cancel();
    });
    ref.listenManual(coreStatusProvider, (_, status) {
      if (status != CoreStatus.connected) _request?.cancel();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pageActive =
        PageActivityScope.isActiveOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!_pageActive) _request?.cancel();
  }

  @override
  void dispose() {
    _request?.cancel();
    _target.dispose();
    super.dispose();
  }

  bool get _available =>
      _pageActive &&
      ref.read(appVisibleProvider) &&
      ref.read(coreStatusProvider) == CoreStatus.connected &&
      !ref.read(coreStateSyncProvider).applying;

  void _publish(String? value) => ref
      .read(toolboxToolSummaryProvider.notifier)
      .setResult(ToolboxModuleId.mrsLookup, value);

  Future<void> _work<T>(
    Future<T> Function(CoreApi core, CoreCancellationToken token) action,
    void Function(T result) onResult,
  ) async {
    if (_request != null || !_available) return;
    final token = CoreCancellationToken();
    final core = ref.read(coreHandlerProvider).api;
    setState(() {
      _request = token;
      _result = null;
      _issue = null;
    });
    try {
      final result = await runMrsWork(token, () => action(core, token));
      if (mounted && !token.isCancelled && _available) onResult(result);
    } on TimeoutException {
      if (mounted) setState(() => _issue = _MrsIssue.timeout);
    } on CoreMethodException catch (error) {
      if (mounted && !token.isCancelled && error.code != 'cancelled') {
        setState(() => _issue = _MrsIssue.unavailable);
      }
    } catch (_) {
      if (mounted && !token.isCancelled) {
        setState(() => _issue = _MrsIssue.unavailable);
      }
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  Future<void> _loadSources() => _work(
    (core, token) => core.providers(timeout: mrsTimeout, cancellation: token),
    (providers) {
      final sources = providers.where(isMrsCandidate).toList()
        ..sort((first, second) => first.name.compareTo(second.name));
      final oldName = _source?.name;
      setState(() {
        _sources = sources;
        _source = sources.isEmpty
            ? null
            : sources.firstWhere(
                (source) => source.name == oldName,
                orElse: () => sources.first,
              );
        if (sources.isEmpty) _issue = _MrsIssue.noSources;
      });
    },
  );

  Future<void> _lookup() async {
    final source = _source;
    if (source == null || _request != null || !_available) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final target = RuleToolTarget.parse(_target.text);
    if (target == null) {
      setState(() {
        _result = null;
        _issue = _MrsIssue.invalid;
      });
      return;
    }
    _publish(null);
    await _work(
      (core, token) async => lookupMrsCache(
        core: core,
        provider: source,
        homePath: await appPath.homeDirPath,
        target: target,
        token: token,
      ),
      (result) {
        setState(() => _result = result);
        final l10n = context.appLocalizations;
        _publish(switch (result.status) {
          MrsLookupStatus.matched => l10n.toolboxMrsMatched,
          MrsLookupStatus.notMatched => l10n.toolboxMrsNotMatched,
          _ => null,
        });
      },
    );
  }

  void _resetInput(String _) {
    _request?.cancel();
    if (_result == null && _issue != _MrsIssue.invalid) return;
    setState(() {
      _result = null;
      _issue = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    ref.watch(appVisibleProvider);
    ref.watch(coreStatusProvider);
    final request = _request;
    final source = _source;
    final result = _result;
    final headline = switch ((request, _issue, result?.status)) {
      (final _?, _, _) => l10n.loading,
      (_, _MrsIssue.invalid, _) => l10n.toolboxMrsInvalidTarget,
      (_, _MrsIssue.noSources, _) => l10n.toolboxMrsNoSources,
      (_, _MrsIssue.unavailable, _) => l10n.diagnosticsUnavailable,
      (_, _MrsIssue.timeout, _) => l10n.timeout,
      (_, _, MrsLookupStatus.matched) => l10n.toolboxMrsMatched,
      (_, _, MrsLookupStatus.notMatched) => l10n.toolboxMrsNotMatched,
      (_, _, MrsLookupStatus.typeMismatch) => l10n.toolboxMrsTargetTypeMismatch,
      (_, _, MrsLookupStatus.unsupported) => l10n.toolboxMrsUnsupported,
      (_, _, MrsLookupStatus.tooLarge) => l10n.toolboxMrsTooLarge,
      _ => _available ? null : l10n.diagnosticsUnavailable,
    };
    return RuleToolPage(
      title: l10n.toolboxMrsLookup,
      sections: [
        generateSection(
          title: l10n.target,
          footer: l10n.toolboxMrsScope,
          items: [
            FormRow(
              title: '${l10n.domain} / ${l10n.ipAddress}',
              invalid: _issue == _MrsIssue.invalid,
              trailing: FormRowTextField(
                key: const ValueKey('mrs-lookup-target'),
                controller: _target,
                hintText: 'example.com',
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.search,
                autocorrect: false,
                onChanged: _resetInput,
                onFieldSubmitted: (_) => unawaited(_lookup()),
              ),
            ),
            if (source != null)
              if (request != null)
                ListItem<ProviderInfo>(
                  title: Text(l10n.ruleProviders),
                  subtitle: Text(source.name),
                )
              else
                ListItem<ProviderInfo>.options(
                  key: const ValueKey('mrs-lookup-source'),
                  title: Text(l10n.ruleProviders),
                  options: _sources,
                  value: source,
                  textBuilder: (source) => source.name,
                  onChanged: (source) {
                    if (!mounted || _request != null) return;
                    setState(() {
                      _source = source;
                      _result = null;
                      _issue = null;
                    });
                  },
                ),
          ],
        ),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            if (request != null)
              TonalButton(
                key: const ValueKey('mrs-lookup-cancel'),
                glyph: AppGlyphs.close,
                label: l10n.cancel,
                onPressed: request.cancel,
              )
            else ...[
              TonalButton(
                key: const ValueKey('mrs-lookup-load'),
                glyph: AppGlyphs.refresh,
                label: l10n.toolboxMrsLoadSources,
                onPressed: _available ? () => unawaited(_loadSources()) : null,
              ),
              if (source != null)
                TonalButton(
                  key: const ValueKey('mrs-lookup-run'),
                  glyph: AppGlyphs.search,
                  label: l10n.search,
                  onPressed: _available ? () => unawaited(_lookup()) : null,
                ),
            ],
          ],
        ),
      ],
      result: headline == null
          ? null
          : RuleToolResultCard(
              key: const ValueKey('mrs-lookup-result'),
              headline: headline,
              busy: request != null,
              positive: result?.status == MrsLookupStatus.matched,
              error: _issue == _MrsIssue.invalid,
              fields: [
                if (result != null && source != null)
                  (label: l10n.source, value: source.name),
                if (result?.pattern case final pattern?)
                  (label: l10n.rule, value: pattern),
              ],
            ),
    );
  }
}
