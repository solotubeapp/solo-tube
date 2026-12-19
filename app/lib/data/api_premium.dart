part of 'api_repository.dart';

/// Premium, In-App Purchase, Free limits and devices against the Go API (wave 3).
mixin _ApiPremium {
  Dio get _dio;
  Future<Map<String, dynamic>> _get(String path, [Map<String, dynamic>? q]);

  static String? _code(DioException e) {
    final body = e.response?.data;
    return body is Map ? ((body['error'] as Map?)?['code'] as String?) : null;
  }

  Future<Entitlement> entitlement() async => Entitlement.fromJson(await _get('/v1/me/entitlement'));

  Future<Entitlement> verifyPurchase(PurchaseProof proof) async {
    try {
      final r = switch (proof) {
        ApplePurchaseProof(:final signedTransaction) => await _dio.post<Map<String, dynamic>>('/v1/iap/apple', data: {'signed_transaction': signedTransaction}),
        GooglePurchaseProof(:final productId, :final purchaseToken) => await _dio.post<Map<String, dynamic>>(
          '/v1/iap/google',
          data: {'product_id': productId, 'purchase_token': purchaseToken},
        ),
      };
      return Entitlement.fromJson(r.data ?? const {});
    } on DioException catch (e) {
      switch ((e.response?.statusCode, _code(e))) {
        case (409, 'purchase_owned'):
          throw const PurchaseRejectedException(PurchaseRejection.ownedElsewhere);
        case (400, 'invalid_purchase'):
          throw const PurchaseRejectedException(PurchaseRejection.invalid);
        // The server is not set up for this purchase yet (store credentials, product
        // ids, sandbox): not a verdict on the purchase.
        case (503, 'iap_unavailable') || (422, 'purchase_not_accepted'):
          throw const PurchaseRejectedException(PurchaseRejection.unavailable);
      }
      rethrow; // network, 5xx, anything else: keep the store transaction and retry later
    }
  }

  Future<DeviceList> devices() async => DeviceList.fromJson(await _get('/v1/me/devices'));

  DeviceList? _limitDevices(DioException e) {
    final body = e.response?.data;
    if (e.response?.statusCode == 409 && _code(e) == 'device_limit' && body is Map && body['devices'] is Map) {
      return DeviceList.fromJson((body['devices'] as Map).cast<String, dynamic>());
    }
    return null;
  }

  Future<Entitlement> claimDevice() async {
    try {
      final r = await _dio.post<Map<String, dynamic>>('/v1/me/devices/claim');
      return Entitlement.fromJson(r.data ?? const {});
    } on DioException catch (e) {
      final d = _limitDevices(e);
      if (d != null) throw DeviceLimitException(d);
      rethrow;
    }
  }

  Future<DeviceList> removeDevice(String deviceId, {bool claim = false}) async {
    try {
      final r = await _dio.delete<Map<String, dynamic>>('/v1/me/devices/${Uri.encodeComponent(deviceId)}', queryParameters: {if (claim) 'claim': '1'});
      return DeviceList.fromJson(r.data ?? const {});
    } on DioException catch (e) {
      if (_code(e) == 'removal_limit') throw const DeviceRemovalLimitException();
      if (e.response?.statusCode == 404) throw const NotFoundException();
      final d = _limitDevices(e);
      if (d != null) throw DeviceLimitException(d);
      rethrow;
    }
  }

  static int get _tz => DateTime.now().timeZoneOffset.inMinutes;

  Future<TranslateResult> translate(String word, String lang) async {
    try {
      final r = await _dio.get<Map<String, dynamic>>(
        '/v1/dictionary/${Uri.encodeComponent(word)}',
        queryParameters: {'lang': lang, 'src': 'tap', 'tz_offset': '$_tz'},
      );
      final h = r.headers;
      final used = int.tryParse(h.value('x-translations-used') ?? '');
      final quota = used == null
          ? null
          : TranslationQuota(
              used: used,
              limit: int.tryParse(h.value('x-translations-limit') ?? '') ?? 20,
              bonus: int.tryParse(h.value('x-translations-bonus') ?? '') ?? 0,
            );
      return TranslateResult(DictEntry.fromJson(r.data ?? const {}), quota);
    } on DioException catch (e) {
      final body = e.response?.data;
      if (e.response?.statusCode == 429 && _code(e) == 'translate_limit' && body is Map) {
        throw TranslateLimitException(TranslationQuota.fromJson(((body['quota'] as Map?) ?? const {}).cast<String, dynamic>()));
      }
      if (e.response?.statusCode == 404) throw const NotFoundException();
      rethrow;
    }
  }

  Future<TranslationQuota> translationQuota() async => TranslationQuota.fromJson(await _get('/v1/translations/quota', {'tz_offset': '$_tz'}));

  Future<LearningStats> stats(int days, int tzOffsetMinutes) async {
    try {
      return LearningStats.fromJson(await _get('/v1/me/stats', {'days': '$days', 'tz_offset': '$tzOffsetMinutes'}));
    } on DioException catch (e) {
      if (e.response?.statusCode == 403) throw const PremiumRequiredException();
      rethrow;
    }
  }
}
