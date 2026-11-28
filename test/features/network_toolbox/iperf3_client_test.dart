import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fl_clash/features/network_toolbox/iperf3_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('accepts one explicit hostname or IP and defaults to port 5201', () {
    expect(Iperf3Request(host: 'test.example').port, 5201);
    expect(Iperf3Request.normalizeHost(' test.example. '), 'test.example.');
    expect(Iperf3Request.normalizeHost('[::1]'), '::1');
    expect(Iperf3Request.normalizeHost('127.0.0.1'), '127.0.0.1');
    for (final value in [
      '',
      'https://example.com',
      'example.com:5201',
      'example.com/path',
      'user@example.com',
      'host1 host2',
      '300.0.0.1',
      '[fe80::1%eth0]',
    ]) {
      expect(Iperf3Request.normalizeHost(value), isNull, reason: value);
    }
    expect(() => Iperf3Request(host: 'localhost', port: 0), throwsRangeError);
    expect(
      () => Iperf3Request(host: 'localhost', seconds: 11),
      throwsRangeError,
    );
    expect(
      () => Iperf3Request(
        host: 'localhost',
        byteLimit: Iperf3Request.maxBytes + 1,
      ),
      throwsRangeError,
    );
  });

  for (final direction in Iperf3Direction.values) {
    test(
      'completes the TCP ${direction.name} wire exchange at the byte cap',
      () async {
        const cap = 4096;
        final fixture = await _Loopback.bind();
        final request = fixture.request(direction: direction, byteLimit: cap);
        final reverse = direction == Iperf3Direction.download;
        final peerBytes = reverse ? cap + 1024 : cap - 128;
        final run = const Iperf3Client().start(request);
        final script = () async {
          final (control, data) = await fixture.startTransfer(request);
          await control.send([1, 2]);
          if (reverse) {
            await data.send(Uint8List(peerBytes));
          } else {
            await data.read(cap);
          }
          final local = await _readLocalResult(control);
          final stream =
              (local['streams']! as List<Object?>).single!
                  as Map<String, Object?>;
          expect(local['sender_has_retransmits'], reverse ? -1 : 0);
          expect(stream['id'], 1);
          expect(stream['bytes'], cap);
          expect(stream['end_time'], isPositive);
          final frame = _frame(_resultJson(bytes: peerBytes));
          for (final part in [frame.sublist(0, 2), frame.sublist(2, 11)]) {
            await control.send(part);
          }
          await control.send([...frame.sublist(11), 14]);
          expect(await control.read(1), [16]);
          if (!reverse) expect(await data.endOfStream(), isTrue);
        }();
        final result = await _join(run, script);
        expect(result.direction, direction);
        final local = reverse ? result.receiver : result.sender;
        final peer = reverse ? result.sender : result.receiver;
        expect(local.bytes, cap);
        expect(local.elapsed, result.elapsed);
        expect(peer.bytes, peerBytes);
        expect(peer.elapsed, const Duration(milliseconds: 250));
        expect(
          peer.megabitsPerSecond,
          closeTo(peerBytes * 8 / 250000, 0.000001),
        );
      },
    );
  }

  test('stops a silent reverse data stream at the duration limit', () async {
    final fixture = await _Loopback.bind();
    final request = fixture.request(
      direction: Iperf3Direction.download,
      seconds: 1,
    );
    final run = const Iperf3Client().start(request);
    final script = () async {
      final (control, _) = await fixture.startTransfer(request);
      await control.send([1, 2]);
      final local = await _readLocalResult(control);
      final stream =
          (local['streams']! as List<Object?>).single! as Map<String, Object?>;
      expect(stream['bytes'], 0);
      expect(stream['end_time'], greaterThanOrEqualTo(1));
      await control.send([..._frame('{"streams":[{"id":1,"bytes":0}]}'), 14]);
      expect(await control.read(1), [16]);
    }();
    final result = await _join(run, script);
    expect(
      result.receiver.elapsed.inMicroseconds,
      greaterThanOrEqualTo(Duration.microsecondsPerSecond),
    );
    expect(result.receiver.bytes, 0);
    expect(result.sender.elapsed, result.receiver.elapsed);
  });

  test(
    'rejects an unexpected control state without opening a data stream',
    () async {
      final fixture = await _Loopback.bind();
      final run = const Iperf3Client().start(fixture.request());
      final failure = _expectFailure(run, Iperf3Failure.protocol);
      final control = await fixture.accept();
      await control.read(37);
      await control.send([10]);
      await failure;
      expect(await control.endOfStream(), isTrue);
    },
  );

  test(
    'rejects result exchange before TEST_END and closes both sockets',
    () async {
      final fixture = await _Loopback.bind();
      final request = fixture.request(direction: Iperf3Direction.download);
      final run = const Iperf3Client().start(request);
      final failure = _expectFailure(run, Iperf3Failure.protocol);
      final (control, data) = await fixture.startTransfer(request);
      await control.send([1, 2, 13]);
      await failure;
      expect(await control.endOfStream(), isTrue);
      expect(await data.endOfStream(), isTrue);
    },
  );

  final malformedFrames = <String, List<int>>{
    'zero-length frame': _length(0),
    'oversized frame': _length(0xffffffff),
    'malformed UTF-8': [..._length(1), 0xff],
    'excessive JSON nesting': _frame('${'[' * 17}0${']' * 17}'),
    'wrong stream identity': _frame(_resultJson(bytes: 10, id: 2)),
    'fractional byte count': _frame(_resultJson(bytes: 1.5)),
    'backwards peer clock': _frame(_resultJson(bytes: 10, endTime: -1)),
    'receiver exceeds upload count': _frame(_resultJson(bytes: 4097)),
  };
  for (final entry in malformedFrames.entries) {
    test('rejects ${entry.key} during result exchange', () async {
      final fixture = await _Loopback.bind();
      final request = fixture.request(byteLimit: 4096);
      final run = const Iperf3Client().start(request);
      final failure = _expectFailure(run, Iperf3Failure.protocol);
      final (control, data) = await fixture.startTransfer(request);
      await control.send([1, 2]);
      await data.read(request.byteLimit);
      await _readLocalResult(control);
      await control.send(entry.value);
      await failure;
      expect(await control.endOfStream(), isTrue);
    });
  }

  test('cancels a run before the worker is ready', () async {
    final fixture = await _Loopback.bind();
    final run = const Iperf3Client().start(fixture.request())..cancel();
    await _expectFailure(run, Iperf3Failure.cancelled);
  });

  test('cancels an active transfer and closes control and data', () async {
    final fixture = await _Loopback.bind();
    final request = fixture.request(direction: Iperf3Direction.download);
    final run = const Iperf3Client().start(request);
    final failure = _expectFailure(run, Iperf3Failure.cancelled);
    final (control, data) = await fixture.startTransfer(request);
    await control.send([1, 2]);
    run.cancel();
    run.cancel();
    await failure;
    expect(await control.endOfStream(), isTrue);
    expect(await data.endOfStream(), isTrue);
  });

  test('times out a silent control peer and closes its socket', () async {
    final fixture = await _Loopback.bind();
    final run = const Iperf3Client(
      controlTimeout: Duration(seconds: 2),
    ).start(fixture.request());
    final failure = _expectFailure(run, Iperf3Failure.timeout);
    final control = await fixture.accept();
    await control.read(37);
    await failure;
    expect(await control.endOfStream(), isTrue);
  });
}

Future<Iperf3Result> _join(Iperf3Run run, Future<void> script) async {
  addTearDown(run.cancel);
  final outcomes = await Future.wait<Object?>([
    run.result,
    script.then<Object?>((_) => null),
  ], eagerError: true);
  return outcomes.first! as Iperf3Result;
}

Future<void> _expectFailure(Iperf3Run run, Iperf3Failure failure) {
  addTearDown(run.cancel);
  return expectLater(
    run.result,
    throwsA(
      isA<Iperf3Exception>().having((error) => error.kind, 'kind', failure),
    ),
  );
}

Future<Map<String, Object?>> _readLocalResult(_Wire control) async {
  expect(await control.read(1), [4]);
  await control.send([13]);
  return control.readJson();
}

String _resultJson({required num bytes, int id = 1, num endTime = 0.25}) =>
    jsonEncode({
      'cpu_util_total': 3.5,
      'cpu_util_user': 1,
      'cpu_util_system': 2.5,
      'sender_has_retransmits': 1,
      'streams': [
        {
          'id': id,
          'bytes': bytes,
          'start_time': 0,
          'end_time': endTime,
          'jitter': 0,
          'errors': 0,
          'packets': 0,
          'retransmits': 0,
        },
      ],
    });

Uint8List _length(int size) =>
    (ByteData(4)..setUint32(0, size)).buffer.asUint8List();

List<int> _frame(String json) {
  final bytes = utf8.encode(json);
  return [..._length(bytes.length), ...bytes];
}

final class _Loopback {
  _Loopback(this._server) : _accepts = StreamIterator(_server);

  final ServerSocket _server;
  final StreamIterator<Socket> _accepts;
  final _clients = <_Wire>[];

  static Future<_Loopback> bind() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _Loopback(server);
    addTearDown(fixture.close);
    return fixture;
  }

  Iperf3Request request({
    Iperf3Direction direction = Iperf3Direction.upload,
    int seconds = 5,
    int byteLimit = 4096,
  }) => Iperf3Request(
    host: _server.address.address,
    port: _server.port,
    direction: direction,
    seconds: seconds,
    byteLimit: byteLimit,
  );

  Future<_Wire> accept() async {
    expect(
      await _accepts.moveNext().timeout(const Duration(seconds: 5)),
      isTrue,
    );
    final socket = _Wire(_accepts.current);
    socket.socket.setOption(SocketOption.tcpNoDelay, true);
    _clients.add(socket);
    return socket;
  }

  Future<(_Wire, _Wire)> startTransfer(Iperf3Request request) async {
    final control = await accept();
    final cookie = await control.read(37);
    expect(cookie.last, 0);
    expect(ascii.decode(cookie.sublist(0, 36)), matches(r'^[a-z2-7]{36}$'));
    await control.send([9]);
    final params = await control.readJson();
    expect(params['tcp'], true);
    expect(params['time'], request.seconds);
    expect(params['parallel'], 1);
    expect(params['len'], 128 * 1024);
    expect(
      params['reverse'] == true,
      request.direction == Iperf3Direction.download,
    );
    await control.send([10]);
    final data = await accept();
    expect(await data.read(37), cookie);
    return (control, data);
  }

  Future<void> close() async {
    for (final client in _clients) {
      client.socket.destroy();
      await client.events.cancel();
    }
    await _accepts.cancel();
    await _server.close();
  }
}

final class _Wire {
  _Wire(this.socket) : events = StreamIterator(socket);

  final Socket socket;
  final StreamIterator<List<int>> events;
  List<int> _current = const [];
  int _offset = 0;

  Future<Uint8List> read(int size) async {
    final bytes = Uint8List(size);
    var read = 0;
    while (read < size) {
      if (_offset == _current.length) {
        if (!await events.moveNext().timeout(const Duration(seconds: 5))) {
          throw StateError('Unexpected end of fixture socket');
        }
        _current = events.current;
        _offset = 0;
      }
      final count = min(size - read, _current.length - _offset);
      bytes.setRange(read, read + count, _current, _offset);
      _offset += count;
      read += count;
    }
    return bytes;
  }

  Future<Map<String, Object?>> readJson() async {
    final length = ByteData.sublistView(await read(4)).getUint32(0);
    expect(length, inInclusiveRange(1, 16384));
    return jsonDecode(utf8.decode(await read(length))) as Map<String, Object?>;
  }

  Future<void> send(List<int> bytes) async {
    socket.add(bytes);
    await socket.flush();
  }

  Future<bool> endOfStream() async =>
      _offset == _current.length &&
      !await events.moveNext().timeout(const Duration(seconds: 5));
}
