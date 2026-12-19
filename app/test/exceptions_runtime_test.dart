// Builds the app's plain exceptions at run time. Elsewhere they are only ever
// thrown as `const` values, which Dart creates at compile time, so their
// constructors would otherwise never run.
// ignore_for_file: prefer_const_constructors
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/models/premium.dart';

void main() {
  test('NotFoundException keeps its message, "not found" by default', () {
    expect(NotFoundException().toString(), 'not found');
    expect(NotFoundException('no such video').message, 'no such video');
  });

  test('PremiumRequiredException is an Exception', () {
    expect(PremiumRequiredException(), isA<Exception>());
  });
}
