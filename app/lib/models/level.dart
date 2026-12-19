/// The 1–10 self-rated level and how it maps to CEFR (design: Level screen).
class LevelInfo {
  const LevelInfo(this.n, this.cefr, this.title, this.desc, this.sample);
  final int n;
  final String cefr, title, desc, sample;

  static const all = <LevelInfo>[
    LevelInfo(1, 'A1', 'Starter', 'You know a few words and simple phrases.', 'Slow, clear videos about daily life, with short sentences.'),
    LevelInfo(2, 'A1', 'Beginner', 'You understand simple sentences when people speak slowly.', 'Slow, clear videos about daily life, with short sentences.'),
    LevelInfo(3, 'A2', 'Elementary', 'You follow familiar topics like family, shopping and travel.', 'Travel vlogs and easy how-to videos.'),
    LevelInfo(4, 'A2', 'Pre-intermediate', 'You get the main idea of short, clear videos.', 'Travel vlogs and easy how-to videos.'),
    LevelInfo(
      5,
      'B1',
      'Intermediate',
      'You understand the main points of clear speech on everyday topics.',
      'Vlogs, cooking and lifestyle channels at natural pace.',
    ),
    LevelInfo(6, 'B1', 'Intermediate+', 'You follow most everyday conversations with some effort.', 'Vlogs, cooking and lifestyle channels at natural pace.'),
    LevelInfo(7, 'B2', 'Upper-intermediate', 'You follow longer talks and discussions on many topics.', 'Explainers, interviews and tech reviews.'),
    LevelInfo(8, 'B2', 'Advanced', 'You understand most native speech, even when it is fast.', 'Explainers, interviews and tech reviews.'),
    LevelInfo(9, 'C1', 'Proficient', 'You understand fast, natural speech and most idioms.', 'Podcasts, debates and stand-up comedy.'),
    LevelInfo(10, 'C2', 'Fluent', 'You understand nearly everything you hear.', 'Podcasts, debates and stand-up comedy.'),
  ];

  static LevelInfo of(num level) => all[(level.round().clamp(1, 10)) - 1];
}

/// CEFR label shown on content (design: CEFR only, no "+" grades).
String cefrOf(num level) => LevelInfo.of(level).cefr;

const _bands = ['A1', 'A2', 'B1', 'B2', 'C1', 'C2'];

/// How many CEFR bands a video is above (positive) or below (negative) the learner.
int bandGap(num videoLevel, num userLevel) => _bands.indexOf(cefrOf(videoLevel)) - _bands.indexOf(cefrOf(userLevel));

/// How a video's difficulty compares with the learner (badge text on cards).
/// Compared by CEFR band, the only level shown on content, so two videos with the
/// same CEFR badge always get the same label.
String fitLabel(num videoLevel, num userLevel) {
  final d = bandGap(videoLevel, userLevel);
  if (d < 0) return 'Easy';
  if (d == 0) return 'Just right';
  if (d == 1) return 'A bit hard';
  return 'Hard';
}

/// Review #8: whether none of [videoLevels] is at the learner's level (their CEFR
/// band), so the feed should say so instead of implying a fit it doesn't have.
bool nothingAtLevel(Iterable<num> videoLevels, num userLevel) =>
    videoLevels.isNotEmpty && videoLevels.every((l) => bandGap(l, userLevel) != 0);
