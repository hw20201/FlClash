import 'dart:async';
import 'dart:io';

import 'package:fl_clash/core/core.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'mrs_match.dart';
import 'target.dart';

const mrsTimeout = Duration(seconds: 8);
const _maxCompressed = 2 * 1024 * 1024;
const _maxInflated = 8 * 1024 * 1024;
const _maxBlock = 128 * 1024;

Future<T> runMrsWork<T>(
  CoreCancellationToken token,
  Future<T> Function() work,
) async {
  const cancelled = CoreMethodException(code: 'cancelled', message: '');
  if (token.isCancelled) throw cancelled;
  final interrupted = Completer<T>();
  void cancel() {
    if (!interrupted.isCompleted) interrupted.completeError(cancelled);
  }

  final deadline = Timer(mrsTimeout, () {
    if (interrupted.isCompleted) return;
    interrupted.completeError(TimeoutException(null, mrsTimeout));
    token.cancel();
  });
  token.addListener(cancel);
  try {
    return await Future.any([interrupted.future, Future<T>.sync(work)]);
  } finally {
    deadline.cancel();
    token.removeListener(cancel);
  }
}

bool isMrsCandidate(ProviderInfo provider) =>
    provider.type == ProviderKindDto.rule &&
    path.isAbsolute(provider.path) &&
    provider.count > 0;

Future<MrsLookupResult> lookupMrsCache({
  required CoreApi core,
  required ProviderInfo provider,
  required String homePath,
  required RuleToolTarget target,
  required CoreCancellationToken token,
}) async {
  const unsupported = (status: MrsLookupStatus.unsupported, pattern: null);
  const tooLarge = (status: MrsLookupStatus.tooLarge, pattern: null);
  if (!isMrsCandidate(provider)) return unsupported;
  if (provider.count > maxMrsEntries) return tooLarge;
  try {
    final home = await Directory(homePath).resolveSymbolicLinks();
    final canonical = await File(provider.path).resolveSymbolicLinks();
    if (!path.isWithin(home, canonical) || token.isCancelled) {
      return unsupported;
    }
    final file = File(canonical);
    final before = await file.stat();
    if (before.type != FileSystemEntityType.file) return unsupported;
    if (before.size > _maxCompressed) return tooLarge;
    final handle = await file.open();
    final Uint8List bytes;
    try {
      bytes = await handle.read(_maxCompressed + 1);
    } finally {
      await handle.close();
    }
    if (token.isCancelled) return unsupported;
    if (bytes.length > _maxCompressed) return tooLarge;
    if (bytes.length != before.size) return unsupported;
    final issue = await compute(checkMrsEnvelope, bytes);
    if (issue != null) return (status: issue, pattern: null);
    if (token.isCancelled || !await _sameFile(file, before)) return unsupported;
    if (token.isCancelled) return unsupported;

    final output = await core.dumpRuleSet(
      canonical,
      timeout: mrsTimeout,
      cancellation: token,
    );
    if (token.isCancelled) return unsupported;
    final text = output.text;
    if (text == null || !await _sameFile(file, before)) return unsupported;
    if (text.length > maxMrsDumpLength) return tooLarge;
    if (token.isCancelled) return unsupported;
    return await compute(_match, (dump: text, host: target.host));
  } on FileSystemException {
    return unsupported;
  } on CoreMethodException catch (error) {
    if (error.isCoreUnavailable || error.code == 'cancelled') rethrow;
    return unsupported;
  }
}

Future<bool> _sameFile(File file, FileStat before) async {
  final after = await file.stat();
  return after.type == before.type &&
      after.size == before.size &&
      after.modified == before.modified &&
      after.changed == before.changed;
}

MrsLookupResult _match(({String dump, String host}) request) =>
    matchMrsDump(request.dump, RuleToolTarget.parse(request.host)!);

MrsLookupStatus? checkMrsEnvelope(Uint8List bytes) {
  if (bytes.length > _maxCompressed) return MrsLookupStatus.tooLarge;
  const invalid = MrsLookupStatus.unsupported;
  const oversized = MrsLookupStatus.tooLarge;
  if (bytes.length < 8 ||
      bytes[0] != 0x28 ||
      bytes[1] != 0xb5 ||
      bytes[2] != 0x2f ||
      bytes[3] != 0xfd) {
    return invalid;
  }
  final flags = bytes[4];
  if (flags & 0x1b != 0) return invalid;
  final singleSegment = flags & 0x20 != 0;
  var offset = 5;
  var window = 0;
  if (!singleSegment) {
    final descriptor = bytes[offset++];
    final log = (descriptor >> 3) + 10;
    if (log > 23) return oversized;
    final base = 1 << log;
    window = base + (base >> 3) * (descriptor & 7);
  }
  final sizeBytes = switch (flags >> 6) {
    0 => singleSegment ? 1 : 0,
    1 => 2,
    2 => 4,
    _ => 8,
  };
  if (offset + sizeBytes > bytes.length) return invalid;
  var contentSize = sizeBytes == 2 ? 256 : 0;
  for (var i = 0; i < sizeBytes; i++) {
    final byte = bytes[offset++];
    if (byte == 0) continue;
    if (i >= 3) return oversized;
    contentSize += byte << (i * 8);
  }
  if (singleSegment) window = contentSize;
  if (window > _maxInflated || contentSize > _maxInflated) return oversized;

  // A frame without a content size still has a bounded output per block.
  final blockLimit = window < _maxBlock ? window : _maxBlock;
  var outputBound = 0;
  var last = false;
  while (!last) {
    if (offset + 3 > bytes.length) return invalid;
    final header =
        bytes[offset] | (bytes[offset + 1] << 8) | (bytes[offset + 2] << 16);
    offset += 3;
    last = header & 1 != 0;
    final type = (header >> 1) & 3;
    final size = header >> 3;
    if (type == 3 || size > blockLimit) return invalid;
    outputBound += type == 2 ? blockLimit : size;
    if (outputBound > _maxInflated) return oversized;
    offset += type == 1 ? 1 : size;
    if (offset > bytes.length) return invalid;
  }
  final checksum = flags & 4 != 0 ? 4 : 0;
  return offset + checksum == bytes.length ? null : invalid;
}
