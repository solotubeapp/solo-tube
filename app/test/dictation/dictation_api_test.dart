import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/data/api_repository.dart';

import '../support/dictation_fakes.dart';

/// Records requests and answers with a dictation day.
class _Recorder implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    requests.add(o);
    return ResponseBody.fromString(
      jsonEncode({'day': '2026-12-18', 'used': 1, 'limit': 5, 'premium': false}),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('dictation calls carry the device UTC offset (the server decides the day)', () async {
    final rec = _Recorder();
    final repo = ApiRepository(FakeAuth(), dio: Dio()..httpClientAdapter = rec);
    final offset = DateTime.now().timeZoneOffset.inMinutes;
    await repo.dictationToday('2026-12-18');
    await repo.dictationDone('2026-12-18', 'vid00000001:3', 8, 10);
    expect(rec.requests[0].queryParameters, {'day': '2026-12-18', 'tz_offset': '$offset'});
    expect(rec.requests[1].data, {'day': '2026-12-18', 'tz_offset': offset, 'key': 'vid00000001:3', 'correct': 8, 'total': 10});
  });
}
