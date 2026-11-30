import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> openMenu(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late PopupOpen open;
    await tester.pumpWidget(
      TestApp(
        homeBuilder: (child) => HostScaffold(body: Center(child: child)),
        child: PopupAnchor(
          targetBuilder: (value) {
            open = value;
            return const SizedBox(width: 40, height: 40);
          },
          popupBuilder: (_) => PopupMenu(
            items: [
              for (var index = 0; index < 30; index++)
                PopupMenuItem(label: 'Provider $index', onPressed: () {}),
            ],
          ),
        ),
      ),
    );
    open();
    await tester.pumpAndSettle();
  }

  Finder menuScroll() => find.descendant(
    of: find.byType(PopupMenuCard),
    matching: find.byType(Scrollable),
  );

  testWidgets('menu scroll viewport reaches both vertical card edges', (
    tester,
  ) async {
    await openMenu(tester);
    final card = tester.getRect(find.byType(PopupMenuCard));
    final scroll = menuScroll();
    final viewport = tester.getRect(scroll);
    expect(viewport.top, closeTo(card.top, 0.01));
    expect(viewport.bottom, closeTo(card.bottom, 0.01));
    expect(viewport.left - card.left, closeTo(8, 0.01));
    expect(card.right - viewport.right, closeTo(8, 0.01));

    final first = tester.getRect(find.text('Provider 0'));
    final second = tester.getRect(find.text('Provider 1'));
    final rowExtent = second.top - first.top;
    final position = tester.state<ScrollableState>(scroll).position;
    position.jumpTo(first.top - card.top + 8 * rowExtent + 4);
    await tester.pump();

    final crossing = tester.getRect(find.text('Provider 8'));
    final visible = crossing.intersect(tester.getRect(scroll));
    expect(crossing.top, closeTo(card.top - 4, 0.01));
    expect(visible.top, closeTo(card.top, 0.01));
    expect(visible.height, closeTo(crossing.height - 4, 0.01));
    expect(visible.bottom, greaterThan(card.top + 8));
  });

  testWidgets('menu keeps its endpoint breathing room inside the scroll', (
    tester,
  ) async {
    await openMenu(tester);
    final card = tester.getRect(find.byType(PopupMenuCard));
    final first = tester.getRect(find.text('Provider 0'));
    expect(first.top - card.top, closeTo(20, 0.01));

    final position = tester.state<ScrollableState>(menuScroll()).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    final last = tester.getRect(find.text('Provider 29'));
    expect(card.bottom - last.bottom, closeTo(20, 0.01));
    expect(position.pixels, position.maxScrollExtent);
    expect(last.top, greaterThan(card.top));
  });
}
