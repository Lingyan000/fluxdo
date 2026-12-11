import 'dart:io';

import '../core/net_core_bindings.dart';

enum IpPreference {
  auto('auto'),
  preferIpv4('prefer_ipv4'),
  preferIpv6('prefer_ipv6');

  const IpPreference(this.storageValue);

  final String storageValue;

  static IpPreference decode(String value) =>
      values.where((item) => item.storageValue == value).firstOrNull ?? auto;

  /// Dart 直连与核心共用路由探测及当前网络的不可达记录。
  bool get suppressIpv6 =>
      this != preferIpv6 && NetCoreBindings.instance.ipv6Available == false;

  List<InternetAddress> order(
    Iterable<InternetAddress> addresses, {
    bool? ipv6Available,
  }) {
    final v4 = <InternetAddress>[];
    final v6 = <InternetAddress>[];
    for (final address in addresses) {
      (address.type == InternetAddressType.IPv6 ? v6 : v4).add(address);
    }
    if (v6.isEmpty) return v4;
    if (v4.isEmpty && !v6.any((address) => address.isLoopback)) return v6;
    final suppress = ipv6Available == null
        ? suppressIpv6
        : this != preferIpv6 && !ipv6Available;
    if (suppress) v6.removeWhere((address) => !address.isLoopback);
    if (this == preferIpv4) return [...v4, ...v6];
    return [
      for (var i = 0; i < v4.length || i < v6.length; i++) ...[
        if (i < v6.length) v6[i],
        if (i < v4.length) v4[i],
      ],
    ];
  }
}
