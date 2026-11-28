import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:test/test.dart';

void main() {
  group('ToolboxModuleId and ToolboxCardSize', () {
    test('expose stable IDs and track dimensions', () {
      expect(ToolboxModuleId.values.map((module) => module.id), [
        'exitIp',
        'dnsLookup',
        'trafficStatistics',
        'routeTrace',
        'localPing',
        'mrsLookup',
        'iperf3',
        'natDetection',
        'speedTest',
      ]);
      expect(
        ToolboxCardSize.values.map(
          (size) => (size.id, size.columns, size.rows),
        ),
        [('1x2', 2, 1), ('2x2', 2, 2), ('1x4', 4, 1)],
      );
    });

    test('limits large and extra-wide layouts to supported modules', () {
      for (final module in ToolboxModuleId.values) {
        expect(module.allows(ToolboxCardSize.wide), isTrue, reason: module.id);
      }
      expect(
        ToolboxModuleId.values.where((m) => m.allows(ToolboxCardSize.large)),
        [
          ToolboxModuleId.exitIp,
          ToolboxModuleId.trafficStatistics,
          ToolboxModuleId.routeTrace,
          ToolboxModuleId.mrsLookup,
          ToolboxModuleId.iperf3,
          ToolboxModuleId.speedTest,
        ],
      );
      expect(
        ToolboxModuleId.values.where(
          (m) => m.allows(ToolboxCardSize.extraWide),
        ),
        [
          ToolboxModuleId.dnsLookup,
          ToolboxModuleId.trafficStatistics,
          ToolboxModuleId.iperf3,
          ToolboxModuleId.speedTest,
        ],
      );
    });
  });

  group('ToolboxLayout JSON', () {
    test('defaults only speed test to 1x4', () {
      final layout = ToolboxLayout.defaults();
      for (final module in ToolboxModuleId.values) {
        expect(
          layout.sizeOf(module),
          module == ToolboxModuleId.speedTest
              ? ToolboxCardSize.extraWide
              : ToolboxCardSize.wide,
        );
      }
    });

    test('recovers from malformed and unsupported schema payloads', () {
      for (final source in [
        '{',
        '[]',
        '{"schemaVersion":0,"modules":{"trafficStatistics":"2x2"}}',
        '{"schemaVersion":3,"modules":{"exitIp":"2x2"}}',
        '{"modules":{"trafficStatistics":"2x2"}}',
        '{"schemaVersion":1,"modules":[]}',
        '{"schemaVersion":2,"modules":null}',
      ]) {
        expect(ToolboxLayout.decode(source), ToolboxLayout.defaults());
      }
    });

    test('v1 migrates only a 2x2 traffic card, never new module sizes', () {
      final layout = ToolboxLayout.decode(
        '{"schemaVersion":1,"modules":{'
        '"exitIp":"2x2","dnsLookup":"1x2","trafficStatistics":"2x2",'
        '"routeTrace":"2x2","iperf3":"1x4","speedTest":"2x2",'
        '"retiredModule":"2x2"}}',
      );
      expect(layout.moduleOrder, ToolboxModuleId.values);
      for (final module in ToolboxModuleId.values) {
        expect(
          layout.sizeOf(module),
          module == ToolboxModuleId.trafficStatistics
              ? ToolboxCardSize.large
              : ToolboxCardSize.wide,
        );
      }
      expect(layout.encode(), startsWith('{"schemaVersion":2,'));
      expect(ToolboxLayout.decode(layout.encode()), layout);

      for (final legacy in ['1x1', '2x1', '1x2', '1x4', 'invalid']) {
        final migrated = ToolboxLayout.decode(
          '{"schemaVersion":1,"modules":{"trafficStatistics":"$legacy"}}',
        );
        expect(migrated.moduleOrder, ToolboxModuleId.values);
        expect(migrated.sizes.values, everyElement(ToolboxCardSize.wide));
      }
    });

    test(
      'v2 preserves valid choices and ignores missing or invalid entries',
      () {
        final layout = ToolboxLayout.decode(
          '{"schemaVersion":2,"modules":{'
          '"exitIp":"2x2","dnsLookup":"2x2","trafficStatistics":"1x4",'
          '"routeTrace":"1x4","localPing":"2x1","mrsLookup":2,'
          '"iperf3":null,"speedTest":"1x2","retiredModule":"1x4"}}',
        );
        expect(layout.moduleOrder, ToolboxModuleId.values);
        for (final module in ToolboxModuleId.values) {
          expect(layout.sizeOf(module), switch (module) {
            ToolboxModuleId.exitIp => ToolboxCardSize.large,
            ToolboxModuleId.trafficStatistics => ToolboxCardSize.extraWide,
            _ => ToolboxCardSize.wide,
          });
        }
        final resized = layout.withSize(
          ToolboxModuleId.speedTest,
          ToolboxCardSize.extraWide,
        );
        final restored = ToolboxLayout.decode(resized.encode());
        expect(restored, resized);
        expect(restored.moduleOrder, ToolboxModuleId.values);
      },
    );

    test('encodes a canonical v2 record and round-trips all card IDs', () {
      final layout = ToolboxLayout.defaults()
          .withSize(ToolboxModuleId.exitIp, ToolboxCardSize.large)
          .withSize(
            ToolboxModuleId.trafficStatistics,
            ToolboxCardSize.extraWide,
          );
      final encoded = layout.encode();

      expect(
        encoded,
        '{"schemaVersion":2,"speedFirst":true,"modules":{'
        '"exitIp":"2x2","dnsLookup":"1x2","trafficStatistics":"1x4",'
        '"routeTrace":"1x2","localPing":"1x2","mrsLookup":"1x2",'
        '"iperf3":"1x2","natDetection":"1x2","speedTest":"1x4"}}',
      );
      expect(ToolboxLayout.decode(encoded), layout);
    });
  });

  group('ToolboxLayout packing', () {
    test('default grid places speed test alone on top of the other cards', () {
      final placements = ToolboxLayout.defaults().pack(columnCount: 4);
      expect(
        placements.first,
        const ToolboxCardPlacement(
          moduleId: ToolboxModuleId.speedTest,
          size: ToolboxCardSize.extraWide,
          row: 0,
          column: 0,
          columnSpan: 4,
          rowSpan: 1,
        ),
      );
      expect(placements.skip(1).map((item) => item.moduleId), [
        ...ToolboxModuleId.values.where(
          (module) => module != ToolboxModuleId.speedTest,
        ),
      ]);
      for (final (index, item) in placements.skip(1).indexed) {
        expect((item.row, item.column), (1 + index ~/ 2, index.isEven ? 0 : 2));
        expect((item.columnSpan, item.rowSpan), (2, 1));
      }
      _expectPlacementsFit(placements, 4);
    });

    test(
      'mixed sizes pack deterministically in product order without overlap',
      () {
        final layout = ToolboxLayout.defaults()
            .withSize(ToolboxModuleId.exitIp, ToolboxCardSize.large)
            .withSize(
              ToolboxModuleId.trafficStatistics,
              ToolboxCardSize.extraWide,
            )
            .withSize(ToolboxModuleId.iperf3, ToolboxCardSize.large);

        final wide = layout.pack(columnCount: 4);
        final traffic = wide.singleWhere(
          (item) => item.moduleId == ToolboxModuleId.trafficStatistics,
        );
        expect((traffic.row, traffic.column, traffic.columnSpan), (3, 0, 4));
        for (final columnCount in [2, 4]) {
          final placements = layout.pack(columnCount: columnCount);
          expect(placements.map((item) => item.moduleId), layout.moduleOrder);
          expect(layout.pack(columnCount: columnCount), placements);
          _expectPlacementsFit(placements, columnCount);
        }
      },
    );

    test('narrow packing clamps span without changing the saved choice', () {
      final layout = ToolboxLayout.defaults().withSize(
        ToolboxModuleId.trafficStatistics,
        ToolboxCardSize.extraWide,
      );
      final encodedBeforePacking = layout.encode();
      final placements = layout.pack(columnCount: 2);
      for (final (index, item) in placements.indexed) {
        expect((item.row, item.column, item.columnSpan), (index, 0, 2));
      }
      expect(placements.first.moduleId, ToolboxModuleId.speedTest);
      expect(placements.first.size, ToolboxCardSize.extraWide);
      expect(
        placements
            .singleWhere(
              (item) => item.moduleId == ToolboxModuleId.trafficStatistics,
            )
            .size,
        ToolboxCardSize.extraWide,
      );
      expect(layout.encode(), encodedBeforePacking);
      _expectPlacementsFit(placements, 2);
    });

    test('requires a positive column count', () {
      expect(
        () => ToolboxLayout.defaults().pack(columnCount: 0),
        throwsArgumentError,
      );
    });
  });

  test('rejects an illegal size change without altering the layout', () {
    final layout = ToolboxLayout.defaults();
    expect(
      () => layout.withSize(ToolboxModuleId.dnsLookup, ToolboxCardSize.large),
      throwsArgumentError,
    );
    expect(layout.sizeOf(ToolboxModuleId.dnsLookup), ToolboxCardSize.wide);
    expect(
      ToolboxLayout.fromSizes({
        ToolboxModuleId.dnsLookup: ToolboxCardSize.large,
      }).sizeOf(ToolboxModuleId.dnsLookup),
      ToolboxCardSize.wide,
    );
  });
}

void _expectPlacementsFit(
  List<ToolboxCardPlacement> placements,
  int columnCount,
) {
  final occupied = <(int, int)>{};
  for (final placement in placements) {
    expect(placement.row, greaterThanOrEqualTo(0));
    expect(placement.column, greaterThanOrEqualTo(0));
    expect(
      placement.column + placement.columnSpan,
      lessThanOrEqualTo(columnCount),
    );
    expect(placement.columnSpan, lessThanOrEqualTo(placement.size.columns));
    expect(placement.rowSpan, placement.size.rows);
    for (var rowOffset = 0; rowOffset < placement.rowSpan; rowOffset++) {
      for (
        var columnOffset = 0;
        columnOffset < placement.columnSpan;
        columnOffset++
      ) {
        expect(
          occupied.add((
            placement.row + rowOffset,
            placement.column + columnOffset,
          )),
          isTrue,
        );
      }
    }
  }
}
