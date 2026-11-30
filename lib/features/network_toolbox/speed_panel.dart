import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/network_diagnostics/exit_card.dart'
    show DiagnosticFact;
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import 'motion.dart';
import 'probe_page.dart';
import 'probe_run.dart';
import 'speed_probe.dart';

class ToolboxSpeedContext extends StatelessWidget {
  const ToolboxSpeedContext({
    super.key,
    required this.options,
    required this.busy,
    required this.onChange,
  });

  final SpeedOptions? options;
  final bool busy;
  final ValueChanged<SpeedOptions> onChange;

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final selected = options;
    return Card(
      inert: true,
      radius: AppCorner.xl,
      padding: const EdgeInsets.all(14),
      child: ToolboxResultTransition(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 4,
          children: [
            Row(
              spacing: 10,
              children: [
                DecoratedBox(
                  decoration: ShapeDecoration(
                    color: context.colorScheme.primary.withValues(alpha: 0.12),
                    shape: AppShape.full,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: GlyphIcon(
                      AppGlyphs.link,
                      size: 18,
                      color: context.colorScheme.primary,
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      Text(
                        l10n.toolboxSpeedSettings,
                        style: AppTextStyle.subheadline.of(
                          context,
                          emphasized: true,
                        ),
                      ),
                      if (selected != null)
                        Text(
                          selected.source.host,
                          style: context.listCaptionStyle,
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (selected != null) ...[
              if (busy) ...[
                ListItem(
                  title: Text(l10n.toolboxSpeedSource),
                  trailing: Text(selected.source.label),
                  padding: EdgeInsets.zero,
                ),
                ListItem(
                  title: Text(l10n.toolboxSpeedDuration),
                  trailing: Text(
                    l10n.toolboxSpeedSeconds(selected.duration.seconds),
                  ),
                  padding: EdgeInsets.zero,
                ),
              ] else ...[
                const SizedBox(height: 4),
                Text(l10n.toolboxSpeedSource, style: context.listCaptionStyle),
                SegmentedControl<SpeedSource>(
                  key: const ValueKey('toolbox-speed-source'),
                  segments: [
                    for (final source in SpeedSource.values)
                      (source, source.label),
                  ],
                  value: selected.source,
                  onChanged: (source) => onChange(
                    SpeedOptions(
                      source: source,
                      duration: selected.duration,
                      downloadOnly: selected.downloadOnly,
                    ),
                  ),
                  size: TonalButtonSize.compact,
                  stretches: true,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.toolboxSpeedDuration,
                  style: context.listCaptionStyle,
                ),
                SegmentedControl<SpeedDuration>(
                  key: const ValueKey('toolbox-speed-duration'),
                  segments: [
                    for (final duration in SpeedDuration.values)
                      (duration, l10n.toolboxSpeedSeconds(duration.seconds)),
                  ],
                  value: selected.duration,
                  onChanged: (duration) => onChange(
                    SpeedOptions(
                      source: selected.source,
                      duration: duration,
                      downloadOnly: selected.downloadOnly,
                    ),
                  ),
                  size: TonalButtonSize.compact,
                  stretches: true,
                ),
              ],
              if (selected.source.supportsUpload)
                ListItem<bool>.toggle(
                  key: const ValueKey('toolbox-speed-download-only'),
                  title: Text(l10n.toolboxSpeedDownloadOnly),
                  value: selected.downloadOnly,
                  onChanged: busy
                      ? null
                      : (value) => onChange(
                          SpeedOptions(
                            source: selected.source,
                            duration: selected.duration,
                            downloadOnly: value,
                          ),
                        ),
                  padding: EdgeInsets.zero,
                )
              else
                Text(
                  l10n.toolboxSpeedSourceDownloadOnly,
                  style: context.listCaptionStyle,
                ),
            ] else
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(l10n.loading, style: context.listCaptionStyle),
              ),
            Text(l10n.toolboxSpeedScope, style: context.listCaptionStyle),
          ],
        ),
      ),
    );
  }
}

class ToolboxSpeedHero extends StatelessWidget {
  const ToolboxSpeedHero({
    super.key,
    required this.action,
    required this.options,
    required this.busy,
    required this.progress,
    required this.result,
    required this.failed,
  });

  final Widget action;
  final SpeedOptions options;
  final bool busy;
  final SpeedProgress? progress;
  final SpeedResult? result;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = context.colorScheme;
    final moving = busy ? progress : null;
    final finished = !busy && result != null;
    final phase = moving?.phase ?? SpeedPhase.response;
    final labels = [
      l10n.toolboxSpeedResponse,
      l10n.download,
      if (options.includesUpload) l10n.upload,
    ];
    final failedUpload = result?.uploadFailure != null;
    final isUpload = phase == SpeedPhase.upload;
    final color = isUpload ? colors.tertiary : colors.primary;
    final rate = finished ? result?.download.megabitsPerSecond : moving?.rate;
    final status = busy
        ? labels[phase.index]
        : finished
        ? (failedUpload ? l10n.diagnosticsPartial : l10n.result)
        : failed
        ? l10n.error
        : l10n.toolboxSpeedReady;
    final detail = moving == null
        ? (finished ? l10n.download : options.source.host)
        : phase == SpeedPhase.response
        ? '${moving.done} / ${moving.total}'
        : [
            l10n.toolboxSpeedRemaining(
              (math.max(0, moving.total - moving.done) + 999) ~/ 1000,
            ),
            if (moving.bytes case final bytes?) '${_mib(context, bytes)} MiB',
          ].join(' · ');
    final ratio = finished
        ? (failedUpload ? 2 / labels.length : 1.0)
        : (phase.index + (moving?.fraction ?? 0)) / labels.length;
    final icon = phase == SpeedPhase.response && busy
        ? AppGlyphs.clock
        : isUpload
        ? AppGlyphs.arrowUp
        : AppGlyphs.speed;
    final rateFormat =
        NumberFormat.decimalPattern(Localizations.localeOf(context).toString())
          ..minimumFractionDigits = 1
          ..maximumFractionDigits = 1;
    final rateStyle = AppTextStyle.largeTitle
        .of(context, emphasized: true)
        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return Card(
      inert: true,
      shape: AppShape.all(AppCorner.xxl),
      child: Padding(
        padding: Card.paddingOf(context, const EdgeInsets.all(20)),
        child: Column(
          spacing: 10,
          children: [
            DecoratedBox(
              decoration: ShapeDecoration(
                shape: AppShape.full,
                color: color.withValues(alpha: 0.12),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    status,
                    textAlign: TextAlign.center,
                    style: AppTextStyle.footnote
                        .of(context, emphasized: true)
                        .copyWith(color: color),
                  ),
                ),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: AspectRatio(
                aspectRatio: 1.36,
                child: Stack(
                  alignment: Alignment.center,
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(
                      child: _SpeedGaugeTween(
                        value: ratio.clamp(0.0, 1.0).toDouble(),
                        builder: (_, value, _) => CustomPaint(
                          painter: _TransferArc(
                            value,
                            color,
                            colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 47),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (rate == null)
                                GlyphIcon(icon, size: 34, color: color)
                              else
                                _SpeedGaugeTween(
                                  value: rate,
                                  resetKey: (busy, phase),
                                  builder: (_, value, _) => Text(
                                    rateFormat.format(value),
                                    key: const ValueKey(
                                      'toolbox-speed-gauge-value',
                                    ),
                                    style: rateStyle,
                                  ),
                                ),
                              if (rate != null)
                                Text('Mbps', style: context.listCaptionStyle),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: context.listCaptionStyle,
            ),
            action,
            _SpeedStages(
              labels: labels,
              phase: busy
                  ? phase.index
                  : finished
                  ? (failedUpload ? 2 : labels.length)
                  : -1,
              running: busy,
            ),
          ],
        ),
      ),
    );
  }
}

class _SpeedGaugeTween extends StatefulWidget {
  const _SpeedGaugeTween({
    required this.value,
    required this.builder,
    this.resetKey,
  });

  final double value;
  final ValueWidgetBuilder<double> builder;
  final Object? resetKey;

  @override
  State<_SpeedGaugeTween> createState() => _SpeedGaugeTweenState();
}

class _SpeedGaugeTweenState extends State<_SpeedGaugeTween> {
  var _generation = 0;
  var _animate = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animate =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (_animate != animate) {
      _animate = animate;
      _generation++;
    }
  }

  @override
  void didUpdateWidget(covariant _SpeedGaugeTween oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetKey != widget.resetKey) _generation++;
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      key: ValueKey(_generation),
      tween: Tween(
        begin: _generation == 0 ? 0 : widget.value,
        end: widget.value,
      ),
      duration: _animate ? const Duration(milliseconds: 210) : Duration.zero,
      curve: Curves.easeOutCubic,
      builder: widget.builder,
    );
  }
}

class _SpeedStages extends StatelessWidget {
  const _SpeedStages({
    required this.labels,
    required this.phase,
    required this.running,
  });

  final List<String> labels;
  final int phase;
  final bool running;

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final animate =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    final duration = animate
        ? const Duration(milliseconds: 170)
        : Duration.zero;
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: [
        for (var i = 0; i < labels.length; i++)
          Semantics(
            selected: running && i == phase,
            child: AnimatedContainer(
              key: ValueKey(animate),
              duration: duration,
              decoration: ShapeDecoration(
                color: colors.primary.withValues(
                  alpha: running && i == phase ? 0.15 : 0.0,
                ),
                shape: AppShape.full,
              ),
              padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 5,
                children: [
                  if (i < phase)
                    GlyphIcon(AppGlyphs.check, size: 12, color: colors.primary)
                  else
                    Text(
                      '0${i + 1}',
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(
                            color: running && i == phase
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                    ),
                  Flexible(
                    child: Text(
                      labels[i],
                      style: AppTextStyle.caption1
                          .of(context, emphasized: running && i == phase)
                          .copyWith(
                            color: i <= phase
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

String _mib(BuildContext context, int bytes) =>
    probeNumber(context, bytes / (1024 * 1024));

class ToolboxSpeedResults extends StatelessWidget {
  const ToolboxSpeedResults({
    super.key,
    required this.result,
    this.includesUpload = true,
    this.liveSamples = const [],
  });

  final SpeedResult? result;
  final bool includesUpload;
  final List<double> liveSamples;

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = context.colorScheme;
    final tiles = [
      _RateTile(
        key: const ValueKey('toolbox-speed-download'),
        title: l10n.download,
        icon: AppGlyphs.arrowDown,
        color: colors.primary,
        sample: result?.download,
      ),
      if (includesUpload)
        _RateTile(
          key: const ValueKey('toolbox-speed-upload'),
          title: l10n.upload,
          icon: AppGlyphs.arrowUp,
          color: colors.tertiary,
          sample: result?.upload,
          failure: result?.uploadFailure,
        ),
    ];
    final samples = result?.download.windows ?? liveSamples;
    final timing = result?.timing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        LayoutBuilder(
          builder: (context, bounds) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            if (tiles.length == 1) return tiles.single;
            if (bounds.maxWidth < 285 * scale) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: tiles,
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [for (final tile in tiles) Expanded(child: tile)],
            );
          },
        ),
        if (timing != null)
          ToolboxProbeReport(
            children: [
              DiagnosticFact(
                label: l10n.toolboxSpeedResponse,
                value: '${probeNumber(context, timing.medianMs)} ms',
              ),
              DiagnosticFact(
                label: l10n.toolboxSpeedVariation,
                value: '${probeNumber(context, timing.variationMs)} ms',
              ),
            ],
          ),
        if (samples.length > 1)
          Card(
            inert: true,
            radius: AppCorner.xl,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Text(
                  l10n.toolboxSpeedSamples,
                  style: AppTextStyle.footnote.of(context, emphasized: true),
                ),
                RepaintBoundary(
                  child: SizedBox(
                    height: 58,
                    child: CustomPaint(
                      painter: _SpeedCurve(samples, colors.primary),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _RateTile extends StatelessWidget {
  const _RateTile({
    super.key,
    required this.title,
    required this.icon,
    required this.color,
    required this.sample,
    this.failure,
  });

  final String title;
  final Glyph icon;
  final Color color;
  final SpeedSample? sample;
  final ProbeFailure? failure;

  @override
  Widget build(BuildContext context) {
    final value = sample;
    return Card(
      inert: true,
      radius: AppCorner.xl,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Row(
            spacing: 6,
            children: [
              GlyphIcon(icon, size: 16, color: color),
              Expanded(
                child: Text(
                  title,
                  style: AppTextStyle.footnote.of(context, emphasized: true),
                ),
              ),
            ],
          ),
          Text(
            value == null ? '—' : probeNumber(context, value.megabitsPerSecond),
            style: AppTextStyle.title1
                .of(context, emphasized: true)
                .copyWith(
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
          ),
          Text(
            failure != null ? probeFailureLabel(context, failure!) : 'Mbps',
            style: context.listCaptionStyle.copyWith(
              color: failure == null ? null : context.colorScheme.error,
            ),
          ),
          if (value != null)
            Text(
              '${_mib(context, value.bytes)} MiB · '
              '${probeNumber(context, value.elapsed.inMilliseconds / 1000, digits: 2)} s',
              style: context.listCaptionStyle,
            ),
        ],
      ),
    );
  }
}

class _TransferArc extends CustomPainter {
  const _TransferArc(this.progress, this.color, this.neutral);

  final double progress;
  final Color color;
  final Color neutral;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height * 0.59);
    final radius = math.min(size.width * 0.36, size.height * 0.48);
    const start = math.pi * 0.78;
    const sweep = math.pi * 1.44;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final ink = Paint()..isAntiAlias = true;
    canvas.drawCircle(
      center,
      radius * 1.25,
      ink
        ..shader = RadialGradient(
          colors: [color.withValues(alpha: 0.12), color.withValues(alpha: 0)],
        ).createShader(rect.inflate(radius * 0.25)),
    );
    ink
      ..shader = null
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 10
      ..color = neutral.withValues(alpha: 0.14);
    canvas.drawArc(rect, start, sweep, false, ink);
    if (progress > 0) {
      canvas.drawArc(
        rect,
        start,
        sweep * progress,
        false,
        ink..color = color.withValues(alpha: 0.9),
      );
    }
    ink
      ..strokeWidth = 1.5
      ..color = neutral.withValues(alpha: 0.37);
    for (var tick = 0; tick <= 14; tick++) {
      final angle = start + sweep * tick / 14;
      final unit = Offset(math.cos(angle), math.sin(angle));
      canvas.drawLine(
        center + unit * (radius - 13),
        center + unit * (radius - 17),
        ink,
      );
    }
    if (progress > 0) {
      final angle = start + sweep * progress;
      canvas.drawCircle(
        center + Offset(math.cos(angle), math.sin(angle)) * radius,
        2.4,
        ink
          ..style = PaintingStyle.fill
          ..color = const Color(0xfff8f9ff),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TransferArc oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.neutral != neutral;
}

class _SpeedCurve extends CustomPainter {
  const _SpeedCurve(this.samples, this.color);

  final List<double> samples;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final peak = samples.fold<double>(1, math.max);
    final line = Path();
    for (var i = 0; i < samples.length; i++) {
      final x = size.width * i / (samples.length - 1);
      final y = size.height - 2 - (size.height - 4) * samples[i] / peak;
      if (i == 0) {
        line.moveTo(x, y);
      } else {
        line.lineTo(x, y);
      }
    }
    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: 0.25),
            color.withValues(alpha: 0.02),
          ],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SpeedCurve oldDelegate) =>
      oldDelegate.samples != samples || oldDelegate.color != color;
}
