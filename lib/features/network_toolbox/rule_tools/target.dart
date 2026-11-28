import 'dart:io';

final class RuleToolTarget {
  RuleToolTarget._(this.host, this.ip);

  final String host;
  final InternetAddress? ip;

  static final _label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static final _numeric = RegExp(r'^[0-9.]+$');

  static bool isDomainLabel(String label) =>
      _label.matchAsPrefix(label)?.end == label.length;

  static RuleToolTarget? parse(String text) {
    final value = text.trim();
    if (value.isEmpty ||
        value.length > 254 ||
        value.contains('%') ||
        value.codeUnits.any((unit) => unit < 33 || unit > 126)) {
      return null;
    }
    final literal = value.startsWith('[') && value.endsWith(']')
        ? value.substring(1, value.length - 1)
        : value;
    final ip = InternetAddress.tryParse(literal);
    if (ip != null) {
      if (literal != value && ip.type != InternetAddressType.IPv6) return null;
      return RuleToolTarget._(ip.address, ip);
    }
    final bare = value.endsWith('.')
        ? value.substring(0, value.length - 1)
        : value;
    final domain = bare.toLowerCase();
    if (domain.length > 253 ||
        _numeric.hasMatch(domain) ||
        !domain.split('.').every(isDomainLabel)) {
      return null;
    }
    return RuleToolTarget._(domain, null);
  }

  String authority(int port) =>
      ip?.type == InternetAddressType.IPv6 ? '[$host]:$port' : '$host:$port';

  bool matches(String? recordedHost, String? recordedIp) {
    if (ip case final address?) {
      return sameIp(address, recordedIp) || sameIp(address, recordedHost);
    }
    return recordedHost != null && parse(recordedHost)?.host == host;
  }
}

bool sameIp(InternetAddress expected, String? actual) {
  if (actual == null) return false;
  final parsed = InternetAddress.tryParse(actual);
  if (parsed == null || parsed.type != expected.type) return false;
  final left = expected.rawAddress;
  final right = parsed.rawAddress;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}
