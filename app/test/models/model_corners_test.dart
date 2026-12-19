import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/data/growth_repository.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/models/community_models.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/growth.dart';
import 'package:solo_tube/models/premium.dart';
import 'package:solo_tube/theme/colors.dart';
import 'package:solo_tube/theme/seasonal.dart';

import '../clips/fakes.dart';

/// Messages, copies and labels the screens rely on.
void main() {
  test('exceptions read as their message (logs and error views)', () {
    expect('${const NotFoundException()}', 'not found');
    expect('${const NotFoundException('no such video')}', 'no such video');
    expect('${const AccountDeletionException(AccountDeletionFailure.appleCodeInvalid)}', 'AccountDeletionException(appleCodeInvalid)');
    expect('${const ChannelVoteException('closed', 'This week’s vote is closed.')}', 'This week’s vote is closed.');
    expect('${const RedeemException('own_code')}', "That's your own code. Share it with a friend instead.");
    expect('${const ExplainException(ExplainFailure.network)}', 'ExplainException(ExplainFailure.network)');
    expect('${const GrowthUnavailableException()}', 'Invites work in the Solo Tube app.');
  });

  test('the API growth repository is online', () {
    expect(ApiGrowthRepository(Dio()).online, isTrue);
  });

  test('a suggestion is open only while it waits for votes', () {
    expect(const ChannelSuggestion(id: 1, title: 'A').isOpen, isTrue);
    expect(const ChannelSuggestion(id: 1, title: 'A', status: 'pending_review').isOpen, isFalse);
  });

  test('copies keep what they are not told to change', () {
    final board = ChannelVoteBoard(
      weekStart: DateTime(2026, 12, 14),
      endsAt: DateTime(2026, 12, 21),
      candidates: const [ChannelSuggestion(id: 1, title: 'A')],
      mySuggestions: const [ChannelSuggestion(id: 2, title: 'B')],
    );
    final b2 = board.copyWith(votesLeft: 1);
    expect(b2.votesLeft, 1);
    expect(b2.candidates.single.id, 1);
    expect(b2.mySuggestions.single.id, 2);

    const ch = ChannelSummary(id: 'c', title: 'C', thumbnailUrl: '', following: true);
    final muted = ch.copyWith(muted: true);
    expect((muted.following, muted.muted), (true, true));

    final clip = makeClip('a', saved: true);
    final followed = clip.copyWith(following: true);
    expect((followed.following, followed.saved), (true, true));

    final tet = SeasonalCatalog.builtIn('tet')!;
    final pack = SeasonalPack(id: tet.id, name: tet.name, startsAt: DateTime(2026), endsAt: DateTime(2027), effect: tet.effect, dark: tet.dark, light: tet.light);
    final forced = pack.copyWith(forced: true);
    expect((forced.startsAt, forced.endsAt, forced.forced), (DateTime(2026), DateTime(2027), true));

    expect(StPalette.dark.copyWith(), same(StPalette.dark));
  });

  test('a share of a video at a time asks the server for that video and time', () {
    expect(const VideoShare('abc', at: 42).toJson(), {'kind': 'video', 'video_id': 'abc', 't': 42});
  });

  test('a device with no name is named for its platform', () {
    PremiumDevice d(String platform) => PremiumDevice(id: '1', platform: platform, name: '', lastSeen: DateTime(2026));
    expect(d('ios').displayName, 'iPhone or iPad');
    expect(d('android').displayName, 'Android device');
    expect(d('web').displayName, 'Web browser');
    expect(d('').displayName, 'Unknown device');
  });
}
