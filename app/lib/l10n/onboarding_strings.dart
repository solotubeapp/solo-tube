import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../models/level.dart';
import '../models/models.dart';

/// The words of the first run, in the learner's native language: the language
/// picker, Welcome (the app's introduction), the level and topic steps, and the
/// sign-in screens while onboarding is not finished. The rest of the app is
/// English (owner, round 6: "the tutorial / app introduction at the start follows
/// the native language").
///
/// One class per language implements every string, so a missing translation is a
/// compile error; a language without its own class gets English ([of]).
abstract interface class OnboardingStrings {
  /// The strings for native language [code]: its own, else English.
  static OnboardingStrings of(String? code) => switch (code) {
    'vi' => const ViOnboardingStrings(),
    _ => const EnOnboardingStrings(),
  };

  /// The language these strings are in.
  String get code;

  // Shared -------------------------------------------------------------------
  String get back;
  String get continueLabel;

  /// "1 of 2" beside the progress bar.
  String stepOf(int step, int total);

  // Native language ----------------------------------------------------------
  String get languageTitle;
  String get languageSubtitle;
  String get comingSoon;

  /// The Continue button before a language is picked.
  String get chooseLanguage;

  /// The language chip on Welcome (goes back to the picker).
  String get changeLanguage;

  // Welcome ------------------------------------------------------------------
  String get welcomeHeadline;
  String get welcomeBody;
  String get getStarted;
  String get haveAccount;

  /// The demo player: its level badge, the word card's part of speech, the word's
  /// meaning, "+ Save word", and the subtitle's translated line (the English line
  /// stays English: it is what the learner learns).
  String get demoBadge;
  String get demoPartOfSpeech;
  String get demoMeaning;
  String get demoSave;
  String get demoTranslation;

  // Level --------------------------------------------------------------------
  String get levelTitle;
  String get levelSubtitle;
  String get levelLow;
  String get levelHigh;
  String get levelSuits;

  /// A level button's name for screen readers ("Level 7").
  String levelButton(int n);

  /// "Level 5 · Intermediate".
  String levelHeading(int n);

  /// What a learner at level [n] understands, and the videos that suit it.
  String levelDesc(int n);
  String levelSample(int n);

  // Topics -------------------------------------------------------------------
  String get topicsTitle;
  String get topicsSubtitle;

  /// "4 selected · change anytime in Profile".
  String topicsCount(int n);

  /// The Continue button with too few picked.
  String pickAtLeast(int n);
  String topicName(Topic t);

  /// [topicName] as laid out in a topic tile: words that belong together are joined
  /// by no-break spaces, so a wrapped name never splits them ("Khoa học / dễ hiểu",
  /// not "Khoa học dễ / hiểu"). Screen readers get [topicName].
  String topicTileName(Topic t);

  // Sign-in (from Welcome, before onboarding is finished) ---------------------
  String get signInTitle;
  String get signInSubtitle;
  String get continueWithApple;
  String get continueWithGoogle;
  String get orUseEmail;
  String get emailLabel;
  String get sendCode;
  String get signInUnavailable;
  String get continueAsGuest;
  String get invalidEmail;
  String get somethingWentWrong;
  String get legalPrefix;
  String get legalTerms;
  String get legalAnd;
  String get legalPrivacy;
  String get opensInBrowser;
  String get otpTitle;
  String otpSubtitle(String email);
  String get verify;
  String get resendCode;
  String get codeSent;
}

/// English, the fallback (and the app's own language).
final class EnOnboardingStrings implements OnboardingStrings {
  const EnOnboardingStrings();

  @override
  String get code => 'en';
  @override
  String get back => 'Back';
  @override
  String get continueLabel => 'Continue';
  @override
  String stepOf(int step, int total) => '$step of $total';

  @override
  String get languageTitle => "What's your native language?";
  @override
  String get languageSubtitle =>
      'Subtitles, word meanings and explanations will be shown in this language. Vietnamese is available now; more languages are coming soon.';
  @override
  String get comingSoon => 'Coming soon';
  @override
  String get chooseLanguage => 'Choose your language';
  @override
  String get changeLanguage => 'Change language';

  @override
  String get welcomeHeadline => 'Learn English from videos you actually enjoy';
  @override
  String get welcomeBody => 'Bilingual subtitles on every video, picked for your level. Tap any word to see what it means.';
  @override
  String get getStarted => 'Get started';
  @override
  String get haveAccount => 'I already have an account';
  @override
  String get demoBadge => 'B1 · Just right';
  @override
  String get demoPartOfSpeech => 'noun';
  // English has no translation of its own: the demo shows the language offered today.
  @override
  String get demoMeaning => const ViOnboardingStrings().demoMeaning;
  @override
  String get demoSave => '+ Save word';
  @override
  String get demoTranslation => const ViOnboardingStrings().demoTranslation;

  @override
  String get levelTitle => 'How good is your English?';
  @override
  String get levelSubtitle => "Rate yourself from 1 to 10. No test needed: we'll fine-tune it as you watch.";
  @override
  String get levelLow => 'Beginner';
  @override
  String get levelHigh => 'Fluent';
  @override
  String get levelSuits => 'Videos that suit this level';
  @override
  String levelButton(int n) => 'Level $n';
  @override
  String levelHeading(int n) => 'Level $n · ${LevelInfo.of(n).title}';
  @override
  String levelDesc(int n) => LevelInfo.of(n).desc;
  @override
  String levelSample(int n) => LevelInfo.of(n).sample;

  @override
  String get topicsTitle => 'What do you like to watch?';
  @override
  String get topicsSubtitle => 'Pick at least 3 topics. We’ll start your feed with videos on these at your level.';
  @override
  String topicsCount(int n) => '$n selected · change anytime in Profile';
  @override
  String pickAtLeast(int n) => 'Pick at least $n';
  @override
  String topicName(Topic t) => t.name;
  @override
  String topicTileName(Topic t) => t.name;

  @override
  String get signInTitle => 'Save your progress';
  @override
  String get signInSubtitle => 'Sign in to keep your saved words, streak and history on every device.';
  @override
  String get continueWithApple => 'Continue with Apple';
  @override
  String get continueWithGoogle => 'Continue with Google';
  @override
  String get orUseEmail => 'or use your email';
  @override
  String get emailLabel => 'Email';
  @override
  String get sendCode => 'Send me a 6-digit code';
  @override
  String get signInUnavailable => 'Sign-in is not available in this preview. Continue as a guest: everything works, and it stays on this device.';
  @override
  String get continueAsGuest => 'Continue as guest';
  @override
  String get invalidEmail => 'Please enter a valid email address.';
  @override
  String get somethingWentWrong => 'Something went wrong. Please try again.';
  @override
  String get legalPrefix => 'By continuing you agree to our';
  @override
  String get legalTerms => 'Terms';
  @override
  String get legalAnd => 'and';
  @override
  String get legalPrivacy => 'Privacy Policy';
  @override
  String get opensInBrowser => 'Opens in the browser';
  @override
  String get otpTitle => 'Enter the code';
  @override
  String otpSubtitle(String email) => 'We sent a 6-digit code to $email. It works for 10 minutes.';
  @override
  String get verify => 'Verify';
  @override
  String get resendCode => "Didn't get it? Send again";
  @override
  String get codeSent => 'New code sent';
}

/// Vietnamese.
final class ViOnboardingStrings implements OnboardingStrings {
  const ViOnboardingStrings();

  @override
  String get code => 'vi';
  @override
  String get back => 'Quay lại';
  @override
  String get continueLabel => 'Tiếp tục';
  @override
  String stepOf(int step, int total) => 'Bước $step/$total';

  @override
  String get languageTitle => 'Tiếng mẹ đẻ của bạn là gì?';
  @override
  String get languageSubtitle => 'Phụ đề, nghĩa của từ và phần giải thích sẽ hiển thị bằng ngôn ngữ này. Hiện đã có tiếng Việt, các ngôn ngữ khác sắp ra mắt.';
  @override
  String get comingSoon => 'Sắp ra mắt';
  @override
  String get chooseLanguage => 'Chọn ngôn ngữ của bạn';
  @override
  String get changeLanguage => 'Đổi ngôn ngữ';

  @override
  String get welcomeHeadline => 'Học tiếng Anh qua những video bạn thật sự thích';
  @override
  String get welcomeBody => 'Phụ đề song ngữ cho mọi video, chọn sẵn theo trình độ của bạn. Chạm vào từ bất kỳ để xem nghĩa.';
  @override
  String get getStarted => 'Bắt đầu';
  @override
  String get haveAccount => 'Tôi đã có tài khoản';
  @override
  String get demoBadge => 'B1 · Vừa sức';
  @override
  String get demoPartOfSpeech => 'danh từ';
  @override
  String get demoMeaning => 'quãng đường đi làm hằng ngày';
  @override
  String get demoSave => '+ Lưu từ';
  @override
  String get demoTranslation => 'Tiền đi lại mỗi ngày còn đắt hơn bữa trưa của tôi.';

  @override
  String get levelTitle => 'Tiếng Anh của bạn ở mức nào?';
  @override
  String get levelSubtitle => 'Tự chấm điểm từ 1 đến 10. Không cần làm bài kiểm tra: ứng dụng sẽ tự điều chỉnh khi bạn xem video.';
  @override
  String get levelLow => 'Mới bắt đầu';
  @override
  String get levelHigh => 'Lưu loát';
  @override
  String get levelSuits => 'Video hợp với trình độ này';
  @override
  String levelButton(int n) => 'Cấp độ $n';
  @override
  String levelHeading(int n) => 'Cấp độ $n · ${_levels[_i(n)].$1}';
  @override
  String levelDesc(int n) => _levels[_i(n)].$2;
  @override
  String levelSample(int n) => _levels[_i(n)].$3;

  static int _i(int n) => n.clamp(1, 10) - 1;

  /// Name, what the learner understands, and the videos that suit them, for levels
  /// 1 to 10 (as [LevelInfo.all]).
  static const _levels = <(String, String, String)>[
    ('Mới bắt đầu', 'Bạn biết một vài từ và cụm từ đơn giản.', 'Video chậm, rõ ràng về cuộc sống hằng ngày, câu ngắn.'),
    ('Sơ cấp', 'Bạn hiểu câu đơn giản khi người nói nói chậm.', 'Video chậm, rõ ràng về cuộc sống hằng ngày, câu ngắn.'),
    ('Cơ bản', 'Bạn theo kịp các chủ đề quen thuộc như gia đình, mua sắm và du lịch.', 'Vlog du lịch và video hướng dẫn dễ hiểu.'),
    ('Tiền trung cấp', 'Bạn nắm được ý chính của các video ngắn, nói rõ ràng.', 'Vlog du lịch và video hướng dẫn dễ hiểu.'),
    ('Trung cấp', 'Bạn hiểu ý chính khi người nói nói rõ ràng về chủ đề thường ngày.', 'Kênh vlog, nấu ăn và phong cách sống, nói với tốc độ tự nhiên.'),
    (
      'Trung cấp+',
      'Bạn theo kịp phần lớn các cuộc trò chuyện hằng ngày, dù đôi lúc còn chật vật.',
      'Kênh vlog, nấu ăn và phong cách sống, nói với tốc độ tự nhiên.',
    ),
    ('Trên trung cấp', 'Bạn theo kịp các bài nói và cuộc thảo luận dài về nhiều chủ đề.', 'Video giải thích, phỏng vấn và đánh giá công nghệ.'),
    ('Nâng cao', 'Bạn hiểu phần lớn lời người bản xứ, kể cả khi họ nói nhanh.', 'Video giải thích, phỏng vấn và đánh giá công nghệ.'),
    ('Thành thạo', 'Bạn hiểu lời nói nhanh, tự nhiên và hầu hết các thành ngữ.', 'Podcast, tranh luận và hài độc thoại.'),
    ('Lưu loát', 'Bạn hiểu gần như mọi thứ mình nghe.', 'Podcast, tranh luận và hài độc thoại.'),
  ];

  @override
  String get topicsTitle => 'Bạn thích xem gì?';
  @override
  String get topicsSubtitle => 'Chọn ít nhất 3 chủ đề. Bảng tin của bạn sẽ bắt đầu với video về các chủ đề này, đúng trình độ của bạn.';
  @override
  String topicsCount(int n) => 'Đã chọn $n · đổi lúc nào cũng được trong Profile';
  @override
  String pickAtLeast(int n) => 'Chọn ít nhất $n chủ đề';
  @override
  String topicName(Topic t) => _topics[t.id] ?? t.name;
  @override
  String topicTileName(Topic t) => _tiles[t.id] ?? topicName(t);

  /// Vietnamese words are written as separate syllables; each word's syllables stay
  /// on one line.
  static const _tiles = <int, String>{
    1: 'Kinh\u00A0doanh & Khởi\u00A0nghiệp',
    2: 'Công\u00A0nghệ & AI',
    3: 'Khoa\u00A0học dễ\u00A0hiểu',
    4: 'Đời\u00A0sống & Vlog',
    5: 'Du\u00A0lịch',
    6: 'Ẩm\u00A0thực & Nấu\u00A0ăn',
    8: 'Review\u00A0phim',
    9: 'Lịch\u00A0sử',
    10: 'Giải\u00A0trí',
  };

  static const _topics = <int, String>{
    1: 'Kinh doanh & Khởi nghiệp',
    2: 'Công nghệ & AI',
    3: 'Khoa học dễ hiểu',
    4: 'Đời sống & Vlog',
    5: 'Du lịch',
    6: 'Ẩm thực & Nấu ăn',
    8: 'Review phim',
    9: 'Lịch sử',
    10: 'Giải trí',
  };

  @override
  String get signInTitle => 'Lưu tiến độ học';
  @override
  String get signInSubtitle => 'Đăng nhập để giữ từ đã lưu, chuỗi ngày học và lịch sử xem trên mọi thiết bị.';
  @override
  String get continueWithApple => 'Tiếp tục với Apple';
  @override
  String get continueWithGoogle => 'Tiếp tục với Google';
  @override
  String get orUseEmail => 'hoặc dùng email';
  @override
  String get emailLabel => 'Email';
  @override
  String get sendCode => 'Gửi mã 6 chữ số cho tôi';
  @override
  String get signInUnavailable =>
      'Bản xem trước này chưa hỗ trợ đăng nhập. Hãy tiếp tục với tư cách khách: mọi tính năng vẫn dùng được và dữ liệu được lưu trên thiết bị này.';
  @override
  String get continueAsGuest => 'Tiếp tục với tư cách khách';
  @override
  String get invalidEmail => 'Vui lòng nhập địa chỉ email hợp lệ.';
  @override
  String get somethingWentWrong => 'Đã có lỗi xảy ra. Vui lòng thử lại.';
  @override
  String get legalPrefix => 'Khi tiếp tục, bạn đồng ý với';
  @override
  String get legalTerms => 'Điều khoản';
  @override
  String get legalAnd => 'và';
  @override
  String get legalPrivacy => 'Chính sách quyền riêng tư';
  @override
  String get opensInBrowser => 'Mở trong trình duyệt';
  @override
  String get otpTitle => 'Nhập mã xác minh';
  @override
  String otpSubtitle(String email) => 'Chúng tôi đã gửi mã 6 chữ số đến $email. Mã có hiệu lực trong 10 phút.';
  @override
  String get verify => 'Xác minh';
  @override
  String get resendCode => 'Chưa nhận được mã? Gửi lại';
  @override
  String get codeSent => 'Đã gửi mã mới';
}

/// The first-run strings in the learner's native language; English until they have
/// picked one (a link to the sign-in screen opened before the picker).
final onboardingStringsProvider = Provider<OnboardingStrings>((ref) {
  final (lang, chosen) = ref.watch(profileProvider.select((p) => (p.nativeLang, p.nativeLangChosen)));
  return OnboardingStrings.of(chosen ? lang : null);
});

/// The sign-in screens speak the native language until onboarding is finished
/// (opened from Welcome), and English after (the app's language).
final signInStringsProvider = Provider<OnboardingStrings>(
  (ref) => ref.watch(profileProvider.select((p) => p.onboarded)) ? const EnOnboardingStrings() : ref.watch(onboardingStringsProvider),
);
