import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/ova_assistant/ova_identity.dart';

/// Joins the single-quoted string pieces of a Dart or TypeScript constant.
String _joinedLiterals(String source) {
  final pieces = RegExp(r"'((?:\\'|[^'])*)'").allMatches(source).map((m) => m.group(1)!.replaceAll(r"\'", "'"));
  return pieces.join();
}

void main() {
  test('Ova names CJ Josh as the founder and builder of Oneova', () {
    expect(kOvaIdentity, contains('CJ Josh (Aboul Tuyizere)'));
    expect(kOvaIdentity, contains('founder of Oneova'));
  });

  test('app and server give Ova the same founder text', () {
    final ts = File('functions/src/ovaIdentity.ts').readAsStringSync();
    final body = ts.substring(ts.indexOf('OVA_IDENTITY ='));
    expect(_joinedLiterals(body), kOvaIdentity);
  });
}
