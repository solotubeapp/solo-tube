import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/events.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/repository.dart';

class _Repo extends Fake implements SoloRepository {
  bool offline = false;
  final batches = <(String, List<Map<String, Object?>>)>[];
  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) async {
    batches.add((batchId, [...events]));
    if (offline) throw Exception('offline');
  }
}

void main() {
  late _Repo repo;
  late ProviderContainer c;
  late EventLogger log;
  setUp(() {
    repo = _Repo();
    c = ProviderContainer(overrides: [repositoryProvider.overrideWithValue(repo)]);
    log = c.read(eventsProvider);
  });
  tearDown(() => c.dispose());

  test('an event carries its rank and request id; absent ones are left out', () async {
    log.log('impression', videoId: 'v1', surface: 'home', rank: 3, requestId: 'r-1');
    log.log('play', videoId: 'v2');
    await log.flush();
    final events = repo.batches.single.$2;
    expect(events[0], containsPair('rank', 3));
    expect(events[0], containsPair('request_id', 'r-1'));
    expect(events[1].containsKey('rank'), isFalse);
    expect(events[1].containsKey('request_id'), isFalse);
  });

  test('a failed batch is resent unchanged with its id; the waiting queue keeps only the newest 1000', () async {
    repo.offline = true;
    log.log('first');
    await log.flush(); // the 1-event batch fails and waits to be resent
    // Logging 30+ starts a flush each time; they all fail while offline.
    for (var i = 0; i < 1100; i++) {
      log.log('e$i');
    }
    await log.flush();
    await Future<void>.delayed(Duration.zero);
    final firstId = repo.batches.first.$1;
    expect(repo.batches.every((b) => b.$1 == firstId && b.$2.single['type'] == 'first'), isTrue);

    repo.offline = false;
    repo.batches.clear();
    await log.flush(); // the old batch first
    expect(repo.batches.single.$1, firstId);
    final sent = <String>[];
    while (true) {
      final before = repo.batches.length;
      await log.flush();
      if (repo.batches.length == before) break;
    }
    for (final b in repo.batches.skip(1)) {
      sent.addAll(b.$2.map((e) => e['type'] as String));
    }
    expect(sent.length, 1000);
    expect(sent.first, 'e100');
    expect(sent.last, 'e1099');
  });
}
