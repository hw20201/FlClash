import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'probe_run.dart';

const _cookie = 0x2112a442;
const _headerSize = 20;
const stunServers = <(String, int)>[
  ('stun.cloudflare.com', 3478),
  ('stun.l.google.com', 19302),
];

typedef StunMapping = ({InternetAddress address, int port});
typedef StunSample = ({String server, StunMapping? mapping});

final class NatObservation {
  const NatObservation(this.samples);
  final List<StunSample> samples;

  /// These are two observations of the same local socket, not a NAT type.
  bool? get sameMapping {
    final first = samples.first.mapping;
    final second = samples.last.mapping;
    if (first == null || second == null) return null;
    return first.address == second.address && first.port == second.port;
  }
}

Uint8List stunBindingRequest(Uint8List id) {
  if (id.length != 12) throw ArgumentError.value(id.length, 'id.length');
  final packet = Uint8List(_headerSize);
  ByteData.sublistView(packet)
    ..setUint16(0, 0x0001)
    ..setUint32(4, _cookie);
  packet.setRange(8, _headerSize, id);
  return packet;
}

StunMapping? parseStunBinding(Uint8List packet, Uint8List id) {
  if (packet.length < _headerSize || id.length != 12) return null;
  final data = ByteData.sublistView(packet);
  final length = data.getUint16(2);
  if (data.getUint16(0) != 0x0101 ||
      data.getUint32(4) != _cookie ||
      length % 4 != 0 ||
      length + _headerSize != packet.length) {
    return null;
  }
  for (var i = 0; i < id.length; i++) {
    if (packet[8 + i] != id[i]) return null;
  }
  StunMapping? found;
  for (var offset = _headerSize; offset < packet.length;) {
    if (offset + 4 > packet.length) return null;
    final type = data.getUint16(offset);
    final size = data.getUint16(offset + 2);
    final start = offset + 4;
    final end = start + size;
    offset = start + ((size + 3) & ~3);
    if (offset > packet.length || end > packet.length) return null;
    if (type != 0x0020) continue; // XOR-MAPPED-ADDRESS
    if (found != null ||
        size != 8 ||
        packet[start] != 0 ||
        packet[start + 1] != 1) {
      return null;
    }
    final port = data.getUint16(start + 2) ^ (_cookie >> 16);
    if (port == 0) return null;
    final ip = data.getUint32(start + 4) ^ _cookie;
    final raw = Uint8List(4);
    ByteData.sublistView(raw).setUint32(0, ip);
    found = (address: InternetAddress.fromRawAddress(raw), port: port);
  }
  return found;
}

Future<NatObservation> observeNat(ProbeRun run) async {
  run.check();
  final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  final remove = run.onCancel(socket.close);
  void Function(Datagram)? handle;
  final subscription = socket.listen((event) {
    if (event != RawSocketEvent.read) return;
    for (
      var packet = socket.receive();
      packet != null;
      packet = socket.receive()
    ) {
      handle?.call(packet);
    }
  });
  final results = <StunSample>[];
  final random = Random.secure();
  try {
    for (final (host, port) in stunServers) {
      run.check();
      StunMapping? mapping;
      try {
        final addresses = await run
            .wait(InternetAddress.lookup(host, type: InternetAddressType.IPv4))
            .timeout(const Duration(seconds: 3));
        if (addresses.isEmpty) {
          throw const SocketException('No IPv4 STUN endpoint');
        }
        final ip = addresses.first;
        final id = Uint8List.fromList(
          List.generate(12, (_) => random.nextInt(256)),
        );
        final request = stunBindingRequest(id);
        final result = Completer<StunMapping>();
        handle = (packet) {
          if (packet.address != ip ||
              packet.port != port ||
              result.isCompleted) {
            return;
          }
          final response = parseStunBinding(packet.data, id);
          if (response != null) result.complete(response);
        };
        socket.send(request, ip, port);
        final retry = Timer(const Duration(milliseconds: 650), () {
          if (!result.isCompleted && !run.cancelled) {
            // send may return zero for a locally unreachable endpoint.
            try {
              socket.send(request, ip, port);
            } on SocketException {
              // The per-server deadline handles an unreachable endpoint.
            }
          }
        });
        try {
          mapping = await run
              .wait(result.future)
              .timeout(const Duration(seconds: 2));
        } finally {
          retry.cancel();
          handle = null;
        }
      } on TimeoutException {
        // Keep individual evidence; missing responses are not a NAT type.
      } on SocketException {
        // A second independent server may still be reachable.
      }
      results.add((server: host, mapping: mapping));
    }
    run.check();
    return NatObservation(List.unmodifiable(results));
  } finally {
    remove();
    socket.close();
    await subscription.cancel();
  }
}
