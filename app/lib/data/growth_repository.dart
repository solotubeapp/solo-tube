import 'package:dio/dio.dart';

import '../core/config.dart';
import '../models/growth.dart';
import 'repository.dart';

/// Thrown where invites need the server (the static web preview has none).
class GrowthUnavailableException implements Exception {
  const GrowthUnavailableException();
  @override
  String toString() => 'Invites work in the Solo Tube app.';
}

/// Invites and share links (wave 3). Two implementations, like [SoloRepository]: the
/// Go API, and the static preview, where nothing is faked: there are no invites and
/// share links are the app's own long links.
abstract interface class GrowthRepository {
  /// False without a backend: invites are unavailable and links are long.
  bool get online;

  /// The learner's invite code, what it earned and the invite they claimed. Throws
  /// [RedeemException] ('sign_in_required') for guests.
  Future<ReferralInfo> referral();

  /// Claims invite [code] for the signed-in account; [deviceId] is this install.
  /// Throws [RedeemException].
  Future<RedeemResult> redeem(String code, {required String deviceId});

  /// A short share link for [target].
  Future<ShareUrl> shareUrl(ShareTarget target);

  /// What short link [id] opens. Throws [NotFoundException].
  Future<ResolvedLink> resolve(String id);
}

/// The app's long link for [path] on the share site (no server needed).
ShareUrl longShareUrl(String path, {String base = AppConfig.shareBase}) => ShareUrl('${base.replaceFirst(RegExp(r'/$'), '')}$path');

class ApiGrowthRepository implements GrowthRepository {
  ApiGrowthRepository(this._dio);
  final Dio _dio;

  @override
  bool get online => true;

  static RedeemException _redeemError(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    final code = data is Map && data['error'] is Map ? (data['error'] as Map)['code'] as String? : null;
    if (status == 429) return const RedeemException('rate_limited');
    return RedeemException(code ?? 'offline');
  }

  @override
  Future<ReferralInfo> referral() async {
    try {
      final r = await _dio.get<Map<String, dynamic>>('/v1/referral');
      return ReferralInfo.fromJson(r.data ?? const {});
    } on DioException catch (e) {
      if (e.response?.statusCode == 403) throw const RedeemException('sign_in_required');
      rethrow;
    }
  }

  @override
  Future<RedeemResult> redeem(String code, {required String deviceId}) async {
    try {
      final r = await _dio.post<Map<String, dynamic>>(
        '/v1/referral/redeem',
        data: {'code': code},
        options: Options(headers: {'X-Device-Id': deviceId}),
      );
      return RedeemResult.fromJson(r.data ?? const {});
    } on DioException catch (e) {
      throw _redeemError(e);
    }
  }

  @override
  Future<ShareUrl> shareUrl(ShareTarget target) async {
    final r = await _dio.post<Map<String, dynamic>>('/v1/links', data: target.toJson());
    final url = r.data?['url'] as String?;
    if (url == null || url.isEmpty) return longShareUrl(target.path);
    return ShareUrl(url, short: true);
  }

  @override
  Future<ResolvedLink> resolve(String id) async {
    try {
      final r = await _dio.get<Map<String, dynamic>>('/v1/links/${Uri.encodeComponent(id)}');
      return ResolvedLink.fromJson(r.data ?? const {});
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) throw const NotFoundException();
      rethrow;
    }
  }
}

/// The static web preview: no accounts, so no invites; links are long app links on
/// the preview site, which opens them itself.
class StaticGrowthRepository implements GrowthRepository {
  /// [base] is where the preview is served (its links must open the preview itself).
  const StaticGrowthRepository({this.base = AppConfig.shareBase});
  final String base;

  @override
  bool get online => false;

  @override
  Future<ReferralInfo> referral() async => throw const GrowthUnavailableException();

  @override
  Future<RedeemResult> redeem(String code, {required String deviceId}) async => throw const GrowthUnavailableException();

  /// No short links here: the long link, with a clip's id shortened (the preview's
  /// own lookup knows it).
  @override
  Future<ShareUrl> shareUrl(ShareTarget target) async => longShareUrl(target is ClipShare ? target.shortPath : target.path, base: base);

  @override
  Future<ResolvedLink> resolve(String id) async => throw const NotFoundException();
}
