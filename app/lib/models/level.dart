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

/// How a video's difficulty compares with the learner (badge text on cards).
String fitLabel(num videoLevel, num userLevel) {
  final d = videoLevel - userLevel;
  if (d <= -1.5) return 'Easy';
  if (d <= 1.0) return 'Just right';
  if (d <= 2.5) return 'A bit hard';
  return 'Hard';
}
