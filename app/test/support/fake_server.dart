import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/device_identity.dart';
import 'package:solo_tube/data/api_repository.dart';

import 'fakes.dart';

/// One canned answer: status, JSON body (null: empty body).
typedef Reply = (int, Object?);

/// A Dio adapter that answers by "METHOD /path" (query left out), recording every
/// request. A route missing from [routes] answers 200 with `{}`.
class FakeServer implements HttpClientAdapter {
  FakeServer([Map<String, Object> routes = const {}]) : routes = {...routes};

  /// Values are a [Reply], or a function from [RequestOptions] to one.
  final Map<String, Object> routes;
  final requests = <RequestOptions>[];

  RequestOptions get last => requests.last;
  RequestOptions only(String route) => requests.singleWhere((r) => '${r.method} ${r.path}' == route);

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    requests.add(o);
    final r = routes['${o.method} ${o.path}'];
    final (status, data) = switch (r) {
      final Reply Function(RequestOptions) f => f(o),
      final Reply reply => reply,
      _ => (200, const <String, Object>{}),
    };
    return ResponseBody.fromString(
      data == null ? '' : jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// An [ApiRepository] over a [FakeServer].
(ApiRepository, FakeServer) fakeApi(
  Map<String, Object> routes, {
  AuthService? auth,
  DeviceIdentity? device,
  void Function(double)? onWatched,
}) {
  final server = FakeServer(routes);
  final repo = ApiRepository(auth ?? FakeAuth(), dio: Dio()..httpClientAdapter = server, device: device, onWatched: onWatched);
  return (repo, server);
}

Map<String, Object> apiError(String code, [String? message]) => {
  'error': {'code': code, 'message': ?message},
};
