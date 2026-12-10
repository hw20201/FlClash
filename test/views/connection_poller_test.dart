import 'package:fl_clash/core/api/connection_book.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/views/connection/connection_poller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_profiles.dart';

class _Book extends ConnectionBook {
  var trackers = <TrackerInfo>[];

  @override
  List<TrackerInfo> list() => trackers;
}

TrackerInfo _connection({
  int id = 1,
  String host = 'example.com',
  int download = 0,
}) => TrackerInfo(
  id: id,
  download: download,
  start: DateTime.utc(2026),
  metadata: Metadata(host: host),
  chains: const [],
  rule: 'MATCH',
  rulePayload: '',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Book book;
  late ProviderContainer container;

  setUp(() {
    book = _Book();
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        connectionBookProvider.overrideWithValue(book),
        coreStatusProvider.overrideWithBuild((_, _) => CoreStatus.connected),
      ],
    );
    container.listen(requestsProvider, (_, _) {});
  });

  tearDown(() => container.dispose());

  Future<WidgetRef> pumpRef(WidgetTester tester) async {
    late WidgetRef ref;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (_, widgetRef, _) {
            ref = widgetRef;
            return const SizedBox();
          },
        ),
      ),
    );
    return ref;
  }

  testWidgets('a poll reads the book\'s open connections into the log', (
    tester,
  ) async {
    final ref = await pumpRef(tester);
    book.trackers = [_connection(host: 'example.com')];

    await ConnectionPoller().read(ref, reader: null, mounted: () => true);

    expect(container.read(requestsProvider)[1]?.metadata.host, 'example.com');
  });

  testWidgets('a poll reads the given reader in place of the book', (
    tester,
  ) async {
    final ref = await pumpRef(tester);
    book.trackers = [_connection(host: 'book.test')];

    await ConnectionPoller().read(
      ref,
      reader: () async => [_connection(host: 'reader.test')],
      mounted: () => true,
    );

    expect(container.read(requestsProvider)[1]?.metadata.host, 'reader.test');
  });

  testWidgets('a poll that lands after its view is gone leaves the log alone', (
    tester,
  ) async {
    final ref = await pumpRef(tester);
    book.trackers = [_connection()];

    await ConnectionPoller().read(ref, reader: null, mounted: () => false);

    expect(container.read(requestsProvider)[1], isNull);
  });
}
