import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/update.dart';

void main() {
  group('compareSemVer', () {
    test('短版本号不越界且与补零版本同版', () {
      expect(compareSemVer('5.2', '5.2.0'), isFalse);
      expect(compareSemVer('5.2.0', '5.2'), isFalse);
      expect(compareSemVer('5.2', '5.2'), isFalse);
      expect(compareSemVer('5.2', '5.2.1'), isFalse);
      expect(compareSemVer('5.2.1', '5.2'), isTrue);
      expect(compareSemVer('5.2', '5.1.9'), isTrue);
      expect(compareSemVer('5.1.9', '5.2'), isFalse);
    });

    test('v 前缀同版不误提示更新', () {
      expect(compareSemVer('v5.2.0', '5.2.0'), isFalse);
      expect(compareSemVer('5.2.0', 'v5.2.0'), isFalse);
      expect(compareSemVer('V5.2.0', 'v5.2.0'), isFalse);
      expect(compareSemVer('v5.2.1', '5.2.0'), isTrue);
      expect(compareSemVer('v5.2.0', '5.2'), isFalse);
    });

    test('build 元数据不触发同版更新', () {
      expect(compareSemVer('5.2.0+50000', '5.2.0'), isFalse);
      expect(compareSemVer('5.2.0', '5.2.0+50000'), isFalse);
      expect(compareSemVer('5.2.0+50001', '5.2.0+50000'), isFalse);
      expect(compareSemVer('5.2.1+1', '5.2.0+50000'), isTrue);
    });

    test('test 预发布版不高于同版正式版，但低于较新正式版', () {
      expect(compareSemVer('5.2.0-test.26121706', '5.2.0'), isFalse);
      expect(compareSemVer('5.2.0', '5.2.0-test.26121706'), isFalse);
      expect(compareSemVer('5.2.0-test.1', '5.2.0-test.2'), isFalse);
      expect(compareSemVer('5.2.1', '5.2.0-test.26121706'), isTrue);
      expect(compareSemVer('5.1.9', '5.2.0-test.26121706'), isFalse);
    });

    test('hotfix 保持高于同版正式版的原语义', () {
      expect(compareSemVer('5.2.0-hotfix', '5.2.0'), isTrue);
      expect(compareSemVer('5.2.0', '5.2.0-hotfix'), isFalse);
      expect(compareSemVer('5.2.0-hotfix', '5.2.0-hotfix'), isFalse);
      expect(compareSemVer('5.2.0-hotfix', '5.2.0-test'), isFalse);
      expect(compareSemVer('5.2.0-hotfix', '5.2.1'), isFalse);
      expect(compareSemVer('5.2.1', '5.2.0-hotfix'), isTrue);
    });

    test('较新正式版正确提示更新', () {
      expect(compareSemVer('5.2.1', '5.2.0'), isTrue);
      expect(compareSemVer('5.3.0', '5.2.0'), isTrue);
      expect(compareSemVer('6.0.0', '5.2.0'), isTrue);
      expect(compareSemVer('5.2.0', '5.2.1'), isFalse);
      expect(compareSemVer('5.2.1', '5.2'), isTrue);
    });
  });
}
