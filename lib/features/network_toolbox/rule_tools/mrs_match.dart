import 'dart:io';

import 'target.dart';

const maxMrsEntries = 100000;
const maxMrsDumpLength = 4 * 1024 * 1024;

enum MrsLookupStatus {
  matched,
  notMatched,
  typeMismatch,
  unsupported,
  tooLarge,
}

typedef MrsLookupResult = ({MrsLookupStatus status, String? pattern});

MrsLookupResult matchMrsDump(String dump, RuleToolTarget target) {
  if (dump.isEmpty) return (status: MrsLookupStatus.unsupported, pattern: null);
  if (dump.length > maxMrsDumpLength) {
    return (status: MrsLookupStatus.tooLarge, pattern: null);
  }
  final hostLabels = target.ip == null ? target.host.split('.') : null;
  bool? isCidr;
  String? hit;
  var count = 0;
  var start = 0;
  while (start < dump.length) {
    final newline = dump.indexOf('\n', start);
    final end = newline < 0 ? dump.length : newline;
    if (++count > maxMrsEntries) {
      return (status: MrsLookupStatus.tooLarge, pattern: null);
    }
    if (end == start || end - start > 255) {
      return (status: MrsLookupStatus.unsupported, pattern: null);
    }
    final rule = dump.substring(start, end);
    start = end + 1;
    final separator = rule.indexOf('/');
    final cidr = separator >= 0;
    isCidr ??= cidr;
    if (cidr != isCidr) {
      return (status: MrsLookupStatus.unsupported, pattern: null);
    }
    final matched = cidr
        ? _matchCidr(rule, separator, target.ip)
        : _matchDomain(rule, hostLabels);
    if (matched == null) {
      return (status: MrsLookupStatus.unsupported, pattern: null);
    }
    if (matched) hit ??= rule;
  }
  if ((target.ip != null) != isCidr) {
    return (status: MrsLookupStatus.typeMismatch, pattern: null);
  }
  return (
    status: hit == null ? MrsLookupStatus.notMatched : MrsLookupStatus.matched,
    pattern: hit,
  );
}

bool? _matchDomain(String pattern, List<String>? target) {
  final suffixOnly = pattern.startsWith('.');
  final suffixOrSelf = pattern.startsWith('+.');
  final bare = switch ((suffixOnly, suffixOrSelf)) {
    (true, _) => pattern.substring(1),
    (_, true) => pattern.substring(2),
    _ => pattern,
  };
  if (bare.trim() != bare || bare.contains('\r') || bare.contains('\u0000')) {
    return null;
  }
  final labels = bare.split('.');
  if (labels.any(
    (label) =>
        label.isEmpty ||
        label.contains('+') ||
        (label != '*' && label.contains('*')),
  )) {
    return null;
  }
  if (target == null) return false;
  final extraLabels = target.length - labels.length;
  if (extraLabels < 0 ||
      (suffixOnly && extraLabels == 0) ||
      (!suffixOnly && !suffixOrSelf && extraLabels != 0)) {
    return false;
  }
  for (var i = 0; i < labels.length; i++) {
    if (labels[i] != '*' && labels[i] != target[extraLabels + i]) return false;
  }
  return true;
}

final _prefixLength = RegExp(r'^[0-9]{1,3}$');

bool? _matchCidr(String pattern, int separator, InternetAddress? target) {
  final text = pattern.substring(0, separator);
  final length = pattern.substring(separator + 1);
  final network = InternetAddress.tryParse(text);
  if (network == null || !_prefixLength.hasMatch(length)) return null;
  final bytes = network.rawAddress;
  var bits = int.parse(length);
  if (bits > bytes.length * 8) return null;
  if (target == null || target.type != network.type) return false;
  final address = target.rawAddress;
  for (var i = 0; bits > 0; i++, bits -= 8) {
    final shift = bits < 8 ? 8 - bits : 0;
    if (bytes[i] >> shift != address[i] >> shift) return false;
  }
  return true;
}
