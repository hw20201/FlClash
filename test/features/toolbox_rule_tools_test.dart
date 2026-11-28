import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/mrs_cache.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/mrs_match.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/route_probe.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/target.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as path;

import '../helpers/core_mocks.dart';

RuleToolTarget _target(String text) => RuleToolTarget.parse(text)!;

ConnectionInfo _flow({
  String? host = 'EXAMPLE.COM',
  String? destinationIp = '203.0.113.10',
  String sourceIp = '127.0.0.1',
  int sourcePort = 51234,
  int destinationPort = 443,
  String network = 'tcp',
  String inboundType = 'HTTPS',
  int inboundPort = 7890,
  int accepted = 1001,
}) => ConnectionInfo(
  id: 1,
  start: 1010,
  network: network,
  sourceIp: sourceIp,
  sourcePort: sourcePort,
  destinationIp: destinationIp,
  destinationPort: destinationPort,
  host: host,
  inboundType: inboundType,
  inboundPort: inboundPort,
  chains: const ['node', 'policy'],
  rule: 'Domain',
  upload: 0,
  download: 0,
  timing: ConnectionTimingDto(accepted: accepted),
);

Uint8List _ipv4Mrs() {
  final raw = <int>[
    0x4d,
    0x52,
    0x53,
    1,
    1,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    1,
    for (final last in [0, 255]) ...[
      ...List.filled(10, 0),
      255,
      255,
      203,
      0,
      113,
      last,
    ],
  ];
  final rawBlock = (raw.length << 3) | 1;
  return Uint8List.fromList([
    0x28,
    0xb5,
    0x2f,
    0xfd,
    0x20,
    raw.length,
    rawBlock & 255,
    rawBlock >> 8,
    0,
    ...raw,
  ]);
}

void main() {
  test('accepts one normalized TCP or MRS target and rejects URL syntax', () {
    expect(_target(' XN--BCHER-KVA.Example. ').host, 'xn--bcher-kva.example');
    expect(_target('[2001:db8::1]').authority(443), '[2001:db8::1]:443');
    expect(_target('192.0.2.1').authority(80), '192.0.2.1:80');
    for (final input in [
      'https://example.com',
      'example.com:443',
      'example.com,example.org',
      'example\n.com',
      'foo..example',
      '[192.0.2.1]',
      '[fe80::1%1]',
      '203.0.113.0/24',
      'bücher.example',
    ]) {
      expect(RuleToolTarget.parse(input), isNull, reason: input);
    }
    expect(parseRoutePort('65535'), 65535);
    for (final input in ['0', '65536', '1,2', '+443', '0x50']) {
      expect(parseRoutePort(input), isNull, reason: input);
    }
  });

  test('route correlation rejects other local traffic and old accepts', () {
    final key = RouteProbeKey(
      target: _target('example.com'),
      targetPort: 443,
      mixedPort: 7890,
      sourcePort: 51234,
      sentAt: 1000,
    );
    expect(key.matches(_flow()), isTrue);
    for (final unrelated in [
      _flow(host: 'example.org'),
      _flow(host: null),
      _flow(sourceIp: '192.0.2.1'),
      _flow(sourcePort: 51235),
      _flow(destinationPort: 80),
      _flow(inboundType: 'HTTP'),
      _flow(inboundPort: 7891),
      _flow(network: 'udp'),
      _flow(accepted: 999),
    ]) {
      expect(key.matches(unrelated), isFalse);
    }
    final ip = RouteProbeKey(
      target: _target('[2001:db8::1]'),
      targetPort: 443,
      mixedPort: 7890,
      sourcePort: 51234,
      sentAt: 1000,
    );
    expect(
      ip.matches(_flow(host: null, destinationIp: '2001:0db8:0:0:0:0:0:1')),
      isTrue,
    );
  });

  test(
    'route cancellation detaches the feed without a first snapshot',
    () async {
      final core = MockCoreApi();
      final updates = StreamController<ConnectionUpdate>();
      addTearDown(updates.close);
      when(
        () => core.watchConnections(maxBatchMs: 0, counters: false),
      ).thenAnswer((_) => updates.stream);
      final token = CoreCancellationToken();
      final pending = observeToolboxRoute(
        core: core,
        target: _target('example.com'),
        targetPort: 443,
        mixedPort: 7890,
        credential: '',
        cancellation: token,
        isCurrent: () => true,
      );
      expect(updates.hasListener, isTrue);
      token.cancel();
      expect((await pending).status, RouteProbeStatus.cancelled);
      expect(updates.hasListener, isFalse);
    },
  );

  test('MRS text preserves exact, apex, suffix and single-label wildcard', () {
    const dump =
        'exact.example\n+.apex.example\n.suffix.example\n*.wild.example\n';
    for (final entry in {
      'exact.example': 'exact.example',
      'apex.example': '+.apex.example',
      'a.b.apex.example': '+.apex.example',
      'a.b.suffix.example': '.suffix.example',
      'a.wild.example': '*.wild.example',
    }.entries) {
      expect(matchMrsDump(dump, _target(entry.key)), (
        status: MrsLookupStatus.matched,
        pattern: entry.value,
      ));
    }
    for (final missing in [
      'a.exact.example',
      'notapex.example',
      'suffix.example',
      'a.b.wild.example',
    ]) {
      expect(
        matchMrsDump(dump, _target(missing)).status,
        MrsLookupStatus.notMatched,
      );
    }
  });

  test(
    'MRS checks IP family and validates the dump before claiming a match',
    () {
      const dump = '203.0.113.192/26\n2001:db8:8000::/33\n';
      expect(
        matchMrsDump(dump, _target('203.0.113.255')).pattern,
        '203.0.113.192/26',
      );
      expect(
        matchMrsDump(dump, _target('203.0.113.191')).status,
        MrsLookupStatus.notMatched,
      );
      expect(
        matchMrsDump(dump, _target('2001:db8:ffff::1')).pattern,
        '2001:db8:8000::/33',
      );
      expect(
        matchMrsDump(dump, _target('2001:db8:7fff::1')).status,
        MrsLookupStatus.notMatched,
      );
      expect(
        matchMrsDump(dump, _target('example.com')).status,
        MrsLookupStatus.typeMismatch,
      );
      expect(
        matchMrsDump(
          '${dump}203.0.113.1/128\n',
          _target('203.0.113.255'),
        ).status,
        MrsLookupStatus.unsupported,
      );
      expect(
        matchMrsDump('$dump+.example.com\n', _target('example.com')).status,
        MrsLookupStatus.unsupported,
      );
    },
  );

  test('MRS envelope rejects truncated, concatenated and oversized frames', () {
    final fixture = _ipv4Mrs();
    expect(checkMrsEnvelope(fixture), isNull);
    expect(
      checkMrsEnvelope(fixture.sublist(0, fixture.length - 1)),
      MrsLookupStatus.unsupported,
    );
    expect(
      checkMrsEnvelope(Uint8List.fromList([...fixture, ...fixture])),
      MrsLookupStatus.unsupported,
    );
    final hugeWindow = Uint8List.fromList([
      0x28,
      0xb5,
      0x2f,
      0xfd,
      0,
      0x70,
      1,
      0,
      0,
    ]);
    expect(checkMrsEnvelope(hugeWindow), MrsLookupStatus.tooLarge);
  });

  test(
    'MRS only asks Core to decode a bounded cache within app home',
    () async {
      final root = await Directory.systemTemp.createTemp('flowcat-rule-tools-');
      addTearDown(() => root.delete(recursive: true));
      final home = await Directory(path.join(root.path, 'home')).create();
      final file = await File(
        path.join(home.path, 'cached.mrs'),
      ).writeAsBytes(_ipv4Mrs());
      final outside = await File(
        path.join(root.path, 'outside.mrs'),
      ).writeAsBytes(_ipv4Mrs());
      final canonical = await file.resolveSymbolicLinks();
      final outsidePath = await outside.resolveSymbolicLinks();
      final token = CoreCancellationToken();
      final core = MockCoreApi();
      when(
        () => core.dumpRuleSet(
          canonical,
          timeout: mrsTimeout,
          cancellation: token,
        ),
      ).thenAnswer((_) async => const TextOutput(text: '203.0.113.0/24\n'));

      Future<MrsLookupResult> lookup(String source) => lookupMrsCache(
        core: core,
        provider: ProviderInfo(
          name: 'test-provider',
          type: ProviderKindDto.rule,
          vehicleType: 'File',
          count: 1,
          path: source,
        ),
        homePath: home.path,
        target: _target('203.0.113.31'),
        token: token,
      );

      expect((await lookup(outsidePath)).status, MrsLookupStatus.unsupported);
      verifyZeroInteractions(core);
      expect(await lookup(file.path), (
        status: MrsLookupStatus.matched,
        pattern: '203.0.113.0/24',
      ));
      verify(
        () => core.dumpRuleSet(
          canonical,
          timeout: mrsTimeout,
          cancellation: token,
        ),
      ).called(1);
    },
  );

  test('MRS cancel finishes without waiting for stale work', () async {
    final token = CoreCancellationToken();
    final work = Completer<String>();
    final result = runMrsWork(token, () => work.future);
    final assertion = expectLater(
      result,
      throwsA(
        isA<CoreMethodException>().having((e) => e.code, 'code', 'cancelled'),
      ),
    );
    token.cancel();
    await assertion;
    expect(work.isCompleted, isFalse);
    work.complete('unused');
  });
}
