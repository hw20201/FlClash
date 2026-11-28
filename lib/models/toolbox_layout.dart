import 'dart:convert';

enum ToolboxModuleId {
  exitIp('exitIp'),
  dnsLookup('dnsLookup'),
  trafficStatistics('trafficStatistics'),
  routeTrace('routeTrace'),
  localPing('localPing'),
  mrsLookup('mrsLookup'),
  iperf3('iperf3'),
  natDetection('natDetection'),
  speedTest('speedTest');

  const ToolboxModuleId(this.id);

  final String id;

  bool allows(ToolboxCardSize size) {
    switch (this) {
      case trafficStatistics:
      case iperf3:
      case speedTest:
        // Bandwidth-heavy tools support all sizes
        return true;
      case exitIp:
      case routeTrace:
      case mrsLookup:
        // Info-dense tools: wide (1×2) and large (2×2)
        return size == ToolboxCardSize.wide || size == ToolboxCardSize.large;
      case dnsLookup:
        // Keep the original DNS card resizable without adding an empty row.
        return size == ToolboxCardSize.wide ||
            size == ToolboxCardSize.extraWide;
      case localPing:
      case natDetection:
        return size == ToolboxCardSize.wide;
    }
  }

  static ToolboxModuleId? fromId(Object? id) {
    for (final module in values) {
      if (module.id == id) {
        return module;
      }
    }
    return null;
  }
}

enum ToolboxCardSize {
  wide('1x2', 2, 1),
  large('2x2', 2, 2),
  extraWide('1x4', 4, 1);

  const ToolboxCardSize(this.id, this.columns, this.rows);

  final String id;
  final int columns;
  final int rows;

  static ToolboxCardSize? fromId(Object? id) {
    for (final size in values) {
      if (size.id == id) {
        return size;
      }
    }
    return null;
  }
}

final class ToolboxLayout {
  static const schemaVersion = 2;
  static final _speedFirstOrder = List<ToolboxModuleId>.unmodifiable([
    ToolboxModuleId.speedTest,
    ...ToolboxModuleId.values.where(
      (module) => module != ToolboxModuleId.speedTest,
    ),
  ]);

  final Map<ToolboxModuleId, ToolboxCardSize> sizes;
  final bool _speedFirst;

  ToolboxLayout._(this.sizes, this._speedFirst);

  factory ToolboxLayout.defaults() => ToolboxLayout.fromSizes(const {});

  factory ToolboxLayout.fromSizes(
    Map<ToolboxModuleId, ToolboxCardSize> sizes,
  ) => ToolboxLayout._fromSizes(sizes, speedFirst: true);

  factory ToolboxLayout._fromSizes(
    Map<ToolboxModuleId, ToolboxCardSize> sizes, {
    required bool speedFirst,
  }) {
    final normalized = <ToolboxModuleId, ToolboxCardSize>{};
    for (final module in ToolboxModuleId.values) {
      final size = sizes[module];
      final defaultSize = speedFirst && module == ToolboxModuleId.speedTest
          ? ToolboxCardSize.extraWide
          : ToolboxCardSize.wide;
      normalized[module] = size != null && module.allows(size)
          ? size
          : defaultSize;
    }
    return ToolboxLayout._(Map.unmodifiable(normalized), speedFirst);
  }

  factory ToolboxLayout.decode(String source) {
    final Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException {
      return ToolboxLayout.defaults();
    }
    if (decoded is! Map<String, dynamic>) return ToolboxLayout.defaults();
    final version = decoded['schemaVersion'];
    final modules = decoded['modules'];
    if ((version != 1 && version != schemaVersion) ||
        modules is! Map<String, dynamic>) {
      return ToolboxLayout.defaults();
    }

    final sizes = <ToolboxModuleId, ToolboxCardSize>{};
    for (final module in ToolboxModuleId.values) {
      final id = modules[module.id];
      final size = version == 1
          ? (module == ToolboxModuleId.trafficStatistics && id == '2x2'
                ? ToolboxCardSize.large
                : ToolboxCardSize.wide)
          : ToolboxCardSize.fromId(id);
      if (size != null && module.allows(size)) sizes[module] = size;
    }
    // A saved layout without this flag keeps its original packing order.
    return ToolboxLayout._fromSizes(
      sizes,
      speedFirst: version == schemaVersion && decoded['speedFirst'] == true,
    );
  }

  List<ToolboxModuleId> get moduleOrder =>
      _speedFirst ? _speedFirstOrder : ToolboxModuleId.values;

  ToolboxCardSize sizeOf(ToolboxModuleId module) => sizes[module]!;

  ToolboxLayout withSize(ToolboxModuleId module, ToolboxCardSize size) {
    if (!module.allows(size)) {
      throw ArgumentError.value(
        size,
        'size',
        '${module.id} does not allow ${size.id}',
      );
    }
    return ToolboxLayout._fromSizes({
      ...sizes,
      module: size,
    }, speedFirst: _speedFirst);
  }

  String encode() => jsonEncode({
    'schemaVersion': schemaVersion,
    if (_speedFirst) 'speedFirst': true,
    'modules': {
      for (final module in ToolboxModuleId.values) module.id: sizeOf(module).id,
    },
  });

  List<ToolboxCardPlacement> pack({required int columnCount}) {
    if (columnCount <= 0) {
      throw ArgumentError.value(
        columnCount,
        'columnCount',
        'Must be positive.',
      );
    }

    final occupied = <int, Set<int>>{};
    final placements = <ToolboxCardPlacement>[];
    for (final module in moduleOrder) {
      final size = sizeOf(module);
      final columnSpan = size.columns < columnCount
          ? size.columns
          : columnCount;
      var row = 0;
      var column = 0;
      while (true) {
        var found = false;
        for (
          var candidate = 0;
          candidate <= columnCount - columnSpan;
          candidate++
        ) {
          if (!_fits(occupied, row, candidate, columnSpan, size.rows)) {
            continue;
          }
          column = candidate;
          found = true;
          break;
        }
        if (found) {
          break;
        }
        row++;
      }

      for (var rowOffset = 0; rowOffset < size.rows; rowOffset++) {
        final occupiedColumns = occupied.putIfAbsent(
          row + rowOffset,
          () => <int>{},
        );
        for (var columnOffset = 0; columnOffset < columnSpan; columnOffset++) {
          occupiedColumns.add(column + columnOffset);
        }
      }
      placements.add(
        ToolboxCardPlacement(
          moduleId: module,
          size: size,
          row: row,
          column: column,
          columnSpan: columnSpan,
          rowSpan: size.rows,
        ),
      );
    }
    return List.unmodifiable(placements);
  }

  @override
  bool operator ==(Object other) =>
      other is ToolboxLayout &&
      other._speedFirst == _speedFirst &&
      ToolboxModuleId.values.every(
        (module) => other.sizeOf(module) == sizeOf(module),
      );

  @override
  int get hashCode => Object.hashAll([
    _speedFirst,
    for (final module in ToolboxModuleId.values) sizeOf(module),
  ]);
}

final class ToolboxCardPlacement {
  const ToolboxCardPlacement({
    required this.moduleId,
    required this.size,
    required this.row,
    required this.column,
    required this.columnSpan,
    required this.rowSpan,
  });

  final ToolboxModuleId moduleId;
  final ToolboxCardSize size;
  final int row;
  final int column;
  final int columnSpan;
  final int rowSpan;

  @override
  bool operator ==(Object other) =>
      other is ToolboxCardPlacement &&
      other.moduleId == moduleId &&
      other.size == size &&
      other.row == row &&
      other.column == column &&
      other.columnSpan == columnSpan &&
      other.rowSpan == rowSpan;

  @override
  int get hashCode =>
      Object.hash(moduleId, size, row, column, columnSpan, rowSpan);
}

bool _fits(
  Map<int, Set<int>> occupied,
  int row,
  int column,
  int columnSpan,
  int rowSpan,
) {
  for (var rowOffset = 0; rowOffset < rowSpan; rowOffset++) {
    final occupiedColumns = occupied[row + rowOffset];
    for (var columnOffset = 0; columnOffset < columnSpan; columnOffset++) {
      if (occupiedColumns?.contains(column + columnOffset) ?? false) {
        return false;
      }
    }
  }
  return true;
}
