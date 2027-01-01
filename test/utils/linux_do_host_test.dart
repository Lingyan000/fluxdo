import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/linux_do_host.dart';

void main() {
  test('isLinuxDoHost 覆盖主域名与所有子域名', () {
    for (final host in [
      'linux.do',
      'www.linux.do',
      'meta.linux.do',
      'cdk.linux.do',
      'connect.linux.do',
      'a.b.linux.do',
      'LINUX.DO',
      'www.Linux.Do.',
    ]) {
      expect(isLinuxDoHost(host), isTrue, reason: host);
    }
  });

  test('isLinuxDoHost 拒绝相似但非站点的域名', () {
    for (final host in [
      '',
      '.',
      'notlinux.do',
      'evil-linux.do',
      'linux.do.evil.com',
      'linux.do.cn',
      'linux.do..',
      '..linux.do',
      'linux.do/path',
      'https://linux.do',
    ]) {
      expect(isLinuxDoHost(host), isFalse, reason: host);
    }
  });

  test('isLinuxDoUri 只接受指向 linux.do 系的 HTTP(S) 链接', () {
    expect(isLinuxDoUri(Uri.parse('https://linux.do/t/123')), isTrue);
    expect(isLinuxDoUri(Uri.parse('http://www.linux.do/t/123')), isTrue);
    expect(isLinuxDoUri(Uri.parse('https://meta.linux.do/latest')), isTrue);
    expect(isLinuxDoUri(Uri.parse('https://linux.do.evil.com/t/123')), isFalse);
    expect(isLinuxDoUri(Uri.parse('ftp://linux.do/t/123')), isFalse);
    expect(isLinuxDoUri(Uri.parse('fluxdo://topic/123')), isFalse);
  });
}
