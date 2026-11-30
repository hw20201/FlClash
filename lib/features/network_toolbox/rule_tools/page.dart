import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import '../motion.dart';

class RuleToolPage extends StatefulWidget {
  const RuleToolPage({
    super.key,
    required this.title,
    required this.sections,
    this.result,
  });

  final String title;
  final List<Widget> sections;
  final RuleToolResultCard? result;

  @override
  State<RuleToolPage> createState() => _RuleToolPageState();
}

class _RuleToolPageState extends State<RuleToolPage> {
  ScrollController? _scroll;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scroll ??= sheetScrollController(context);
  }

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      title: widget.title,
      leadingTitleGap: 8,
      body: Builder(
        builder: (context) => PrismListView(
          controller: _scroll,
          padding: context.listInsets.page(
            top: context.sectionsTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          itemCount: 1,
          itemBuilder: (_, _) => Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 928),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  ...widget.sections,
                  ToolboxResultTransition(
                    stateKey: (widget.result?.busy, widget.result?.headline),
                    animate: widget.result?.error != true,
                    child: widget.result,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RuleToolResultCard extends StatelessWidget {
  const RuleToolResultCard({
    super.key,
    required this.headline,
    this.busy = false,
    this.positive = false,
    this.error = false,
    this.fields = const [],
  });

  final String headline;
  final bool busy;
  final bool positive;
  final bool error;
  final List<({String label, String value})> fields;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Card(
      radius: AppCorner.xxl,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 14,
        children: [
          Row(
            spacing: 10,
            children: [
              if (busy)
                const RepaintBoundary(child: ActivityIndicator(size: 20))
              else
                GlyphIcon(
                  positive ? AppGlyphs.check : AppGlyphs.info,
                  size: 20,
                  color: error ? scheme.error : scheme.primary,
                ),
              Expanded(
                child: Text(headline, style: AppTextStyle.headline.of(context)),
              ),
            ],
          ),
          for (final field in fields)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 3,
              children: [
                Text(
                  field.label,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
                Text(field.value, style: AppTextStyle.body.of(context)),
              ],
            ),
        ],
      ),
    );
  }
}
