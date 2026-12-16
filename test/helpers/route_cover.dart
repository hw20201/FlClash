import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

/// How often a [T] rebuilds while a page covers [target] and leaves again.
///
/// With [coveredOnly] the count starts once the page is fully covered and
/// stops before it is popped: the covered page is what must stay still, while
/// the cover itself may legitimately rebuild it once by turning its tickers
/// off (and on again as it leaves).
Future<int> rebuildsWhileCovered<T extends Widget>(
  WidgetTester tester,
  Finder target, {
  bool Function(Element element)? where,
  bool coveredOnly = false,
}) async {
  var rebuilds = 0;
  void count(Element element, bool _) {
    if (element.widget is T && (where?.call(element) ?? true)) {
      rebuilds++;
    }
  }

  if (!coveredOnly) {
    debugOnRebuildDirtyWidget = count;
  }
  addTearDown(() => debugOnRebuildDirtyWidget = null);
  final navigator = Navigator.of(tester.element(target));
  final route = CardPageRoute<void>(builder: (_) => const SizedBox());
  unawaited(navigator.push(route));
  await _pumpUntil(tester, () => route.animation?.isCompleted ?? false);
  await tester.pump();
  if (coveredOnly) {
    debugOnRebuildDirtyWidget = count;
    await tester.pump();
    debugOnRebuildDirtyWidget = null;
  }
  navigator.pop();
  await _pumpUntil(tester, () => route.navigator == null);
  await tester.pump();
  debugOnRebuildDirtyWidget = null;
  return rebuilds;
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var frame = 0; frame < 100 && !done(); frame++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue);
}
