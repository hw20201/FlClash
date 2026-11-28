import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'probe_run.dart';

const pingPackets = 4;
final _dnsLabel = RegExp(
  r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$',
  caseSensitive: false,
);

String? normalizePingHost(String input) {
  final value = input.trim();
  if (value.isEmpty || value.length > 254 || value.contains('%')) return null;
  final bare = value.startsWith('[') && value.endsWith(']')
      ? value.substring(1, value.length - 1)
      : value;
  final ip = InternetAddress.tryParse(bare);
  if (ip != null) return ip.address;
  final domain = value.endsWith('.')
      ? value.substring(0, value.length - 1)
      : value;
  return domain.split('.').every(_dnsLabel.hasMatch) ? value : null;
}

final class PingResult {
  const PingResult({
    required this.sent,
    required this.received,
    required this.averageMs,
  });
  final int sent;
  final int received;
  final double? averageMs;
  double get loss => 1 - received / sent;
}

/// iputils / Android and BSD's C-locale packet count and RTT statistics.
PingResult? parsePingResult(String output) {
  final count = RegExp(
    r'(\d+) packets? transmitted,\s*(\d+) (?:packets? )?received',
  ).firstMatch(output);
  if (count == null) return null;
  final sent = int.parse(count[1]!);
  final received = int.parse(count[2]!);
  if (sent != pingPackets || received > sent) return null;
  final average = received == 0
      ? null
      : double.tryParse(
          RegExp(
                r'(?:round-trip|rtt)[^\r\n=]*=\s*[\d.]+/([\d.]+)/',
              ).firstMatch(output)?[1] ??
              '',
        );
  return PingResult(sent: sent, received: received, averageMs: average);
}

Future<PingResult> runLocalPing(String target, ProbeRun run) async {
  final host = normalizePingHost(target);
  if (host == null) throw ArgumentError.value(target, 'target');
  if (!Platform.isAndroid && !Platform.isLinux && !Platform.isMacOS) {
    throw const ProbeException(ProbeFailure.unavailable);
  }
  run.check();
  final v6 = InternetAddress.tryParse(host)?.type == InternetAddressType.IPv6;
  final binary = Platform.isAndroid
      ? '/system/bin/ping'
      : Platform.isMacOS
      ? (v6 ? '/sbin/ping6' : '/sbin/ping')
      : 'ping';
  final Future<Process> opening =
      Process.start(
        binary,
        [
          if (v6 && !Platform.isMacOS) '-6',
          '-n',
          '-c',
          '$pingPackets',
          if (!Platform.isMacOS) ...['-W', '2'],
          host,
        ],
        environment: const {'LC_ALL': 'C', 'LANG': 'C'},
      ).then((process) {
        if (run.cancelled) process.kill();
        return process;
      });
  Process? process;
  try {
    final child = await run.wait(opening);
    process = child;
    final remove = run.onCancel(child.kill);
    try {
      // Drain both pipes while waiting so the subprocess cannot block on I/O.
      final results = await run
          .wait(
            Future.wait<Object>([
              child.stdout
                  .transform(const Utf8Decoder(allowMalformed: true))
                  .join(),
              child.stderr.drain<void>().then<Object>((_) => ''),
              child.exitCode,
            ]),
          )
          .timeout(const Duration(seconds: 12));
      run.check();
      final result = parsePingResult(results.first as String);
      if (result != null) return result;
      throw const ProbeException(ProbeFailure.network);
    } finally {
      remove();
    }
  } on ProcessException {
    throw const ProbeException(ProbeFailure.unavailable);
  } on TimeoutException {
    process?.kill();
    throw const ProbeException(ProbeFailure.timeout);
  }
}
