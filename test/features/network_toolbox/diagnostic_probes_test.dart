import 'dart:async';
import 'dart:typed_data';

import 'package:fl_clash/features/network_toolbox/local_ping_probe.dart';
import 'package:fl_clash/features/network_toolbox/nat_probe.dart';
import 'package:fl_clash/features/network_toolbox/probe_run.dart';
import 'package:fl_clash/features/network_toolbox/speed_probe.dart';
import 'package:flutter_test/flutter_test.dart';

const _stunCookie = 0x2112a442;

Uint8List _bindingResponse(Uint8List id) {
  final packet = Uint8List(32);
  ByteData.sublistView(packet)
    ..setUint16(0, 0x0101)
    ..setUint16(2, 12)
    ..setUint32(4, _stunCookie)
    ..setUint16(20, 0x0020)
    ..setUint16(22, 8)
    ..setUint8(25, 1)
    ..setUint16(26, 41337 ^ (_stunCookie >> 16))
    ..setUint32(28, 0xc000020a ^ _stunCookie);
  packet.setRange(8, 20, id);
  return packet;
}

void main() {
  test('accepts literal and ASCII DNS ping targets, not flags or URLs', () {
    expect(normalizePingHost(' 127.0.0.1 '), '127.0.0.1');
    expect(normalizePingHost('[2001:db8::1]'), '2001:db8::1');
    expect(
      normalizePingHost('xn--bcher-kva.example.'),
      'xn--bcher-kva.example.',
    );
    for (final input in [
      '-c',
      'example.com:443',
      'https://example.com',
      'bad..name',
      'example.com;other',
      'fe80::1%wlan0',
      'bücher.example',
    ]) {
      expect(normalizePingHost(input), isNull, reason: input);
    }
  });

  test('parses genuine ICMP counts and RTT on two ping implementations', () {
    final iputils = parsePingResult(
      '4 packets transmitted, 2 received, 50% packet loss\n'
      'rtt min/avg/max/mdev = 8.0/11.3/15.1/2.8 ms',
    )!;
    expect(iputils.sent, 4);
    expect(iputils.received, 2);
    expect(iputils.loss, .5);
    expect(iputils.averageMs, 11.3);
    final bsd = parsePingResult(
      '4 packets transmitted, 4 packets received, 0.0% packet loss\n'
      'round-trip min/avg/max/stddev = 4.123/5.321/7.0/1.0 ms',
    )!;
    expect(bsd.loss, 0);
    expect(bsd.averageMs, 5.321);
    final lost = parsePingResult('4 packets transmitted, 0 received')!;
    expect(lost.averageMs, isNull);
    expect(lost.loss, 1);
    expect(parsePingResult('Unknown host'), isNull);
    expect(parsePingResult('4 packets transmitted, 5 received'), isNull);
  });

  test('STUN requires the correct envelope and transaction ID', () {
    final id = Uint8List.fromList(List.generate(12, (i) => i + 16));
    final request = stunBindingRequest(id);
    expect(request.length, 20);
    expect(ByteData.sublistView(request).getUint16(0), 0x0001);
    expect(ByteData.sublistView(request).getUint32(4), _stunCookie);
    expect(request.sublist(8), id);
    final response = _bindingResponse(id);
    final mapped = parseStunBinding(response, id);
    expect(mapped?.address.address, '192.0.2.10');
    expect(mapped?.port, 41337);
    expect(parseStunBinding(response, Uint8List(12)), isNull);
    expect(parseStunBinding(response.sublist(0, 31), id), isNull);
    final invalidFamily = Uint8List.fromList(response)..[25] = 2;
    expect(parseStunBinding(invalidFamily, id), isNull);
    final invalidCookie = Uint8List.fromList(response)..[4] = 0;
    expect(parseStunBinding(invalidCookie, id), isNull);
  });

  test('speed source, duration and download-only options', () {
    const defaults = SpeedOptions();
    expect(defaults.source, SpeedSource.cloudflare);
    expect(defaults.duration, SpeedDuration.standard);
    expect(defaults.includesUpload, isTrue);
    expect(const SpeedOptions(downloadOnly: true).includesUpload, isFalse);
    expect(
      const SpeedOptions(source: SpeedSource.cacheFly).includesUpload,
      isFalse,
    );
    expect(SpeedSource.cloudflare.label, 'Cloudflare');
    expect(SpeedSource.cloudflare.host, 'speed.cloudflare.com');
    expect(SpeedSource.cacheFly.label, 'CacheFly');
    expect(SpeedSource.cacheFly.host, 'cachefly.cachefly.net');
    expect(SpeedDuration.values.map((value) => value.seconds), [5, 10, 15]);
    const sample = SpeedSample(1024 * 1024, Duration(milliseconds: 500));
    expect(sample.megabitsPerSecond, closeTo(16.777216, .000001));
  });

  test(
    'cancelling a probe closes owned transports and wins over late data',
    () async {
      final run = ProbeRun();
      final result = Completer<int>();
      var closes = 0;
      run.onCancel(() => closes++);
      run.onCancel(() => fail('unregistered transport closed'))();
      final check = expectLater(
        run.wait(result.future),
        throwsA(
          isA<ProbeException>().having(
            (e) => e.failure,
            'failure',
            ProbeFailure.cancelled,
          ),
        ),
      );
      run.cancel();
      run.cancel();
      await check;
      result.complete(42);
      expect(run.cancelled, isTrue);
      expect(closes, 1);
    },
  );
}
