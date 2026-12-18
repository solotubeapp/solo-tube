// Landing page copy. English is the primary site; /vi is the Vietnamese version for the
// target audience. Both objects have the same shape (Landing).

export type Locale = 'en' | 'vi';

export type FeatureKey = 'tap' | 'flashcards' | 'dictation' | 'clips' | 'explain' | 'streak';

export interface Landing {
  locale: Locale;
  meta: { title: string; description: string };
  nav: { features: string; how: string; levels: string; pricing: string; faq: string; openApp: string; menu: string; skip: string };
  langSwitch: { label: string; other: string; otherHref: string };
  theme: { toDark: string; toLight: string };
  hero: {
    eyebrow: string;
    title: string;
    titleAccent: string;
    subtitle: string;
    primary: string;
    secondary: string;
    note: string;
  };
  demo: {
    label: string;
    nowPlaying: string;
    tapHint: string;
    listen: string;
    saved: string;
    save: string;
    level: string;
  };
  channels: { label: string };
  features: { eyebrow: string; title: string; subtitle: string; items: Record<FeatureKey, { title: string; body: string }> };
  how: { eyebrow: string; title: string; steps: { title: string; body: string }[] };
  levels: { eyebrow: string; title: string; subtitle: string; items: { code: string; name: string; body: string }[] };
  videos: { eyebrow: string; title: string; subtitle: string; all: string };
  pricing: {
    eyebrow: string;
    title: string;
    subtitle: string;
    free: { name: string; price: string; period: string; blurb: string; cta: string };
    premium: { name: string; blurb: string; trial: string; badge: string };
    plans: { label: string; price: string; perMonth: string; save?: string }[];
    tableTitle: string;
    columns: { feature: string; free: string; premium: string };
    rows: { feature: string; free: string; premium: string }[];
    note: string;
  };
  faq: { eyebrow: string; title: string; items: { q: string; a: string }[] };
  cta: { title: string; subtitle: string; primary: string };
  stores: { appStore: string; playStore: string; soon: string; getOn: string; downloadOn: string };
  footer: {
    tagline: string;
    product: string;
    legal: string;
    explore: string;
    links: { privacy: string; terms: string; support: string; deleteAccount: string; webApp: string };
    disclaimer: string;
    rights: string;
  };
}

export const en: Landing = {
  locale: 'en',
  meta: {
    title: 'Solo Tube – Learn English with YouTube videos and bilingual subtitles',
    description:
      'Watch real YouTube videos with English and Vietnamese subtitles. Tap any word for its meaning and pronunciation, then review with flashcards, dictation and AI explanations. Free on iOS, Android and the web.',
  },
  nav: {
    features: 'Features',
    how: 'How it works',
    levels: 'Levels',
    pricing: 'Pricing',
    faq: 'FAQ',
    openApp: 'Open web app',
    menu: 'Menu',
    skip: 'Skip to content',
  },
  langSwitch: { label: 'Language', other: 'Tiếng Việt', otherHref: '/vi' },
  theme: { toDark: 'Switch to dark mode', toLight: 'Switch to light mode' },
  hero: {
    eyebrow: 'English + Vietnamese subtitles',
    title: 'Learn English from the videos',
    titleAccent: 'you actually want to watch.',
    subtitle:
      'Solo Tube turns real YouTube videos into lessons. Read every line in English and Vietnamese, tap any word to hear it and see what it means, then make it stick with flashcards and dictation.',
    primary: 'Start learning free',
    secondary: 'See how it works',
    note: 'Free plan, no card needed · iPhone, Android and web',
  },
  demo: {
    label: 'Solo Tube player preview',
    nowPlaying: 'Now playing',
    tapHint: 'Tap a highlighted word',
    listen: 'Play pronunciation',
    saved: 'Saved',
    save: 'Save word',
    level: 'Level',
  },
  channels: { label: 'Learn with real videos from creators like' },
  features: {
    eyebrow: 'Features',
    title: 'Everything you need to understand real English',
    subtitle: 'Not a textbook. Real people, real accents and real topics, with the help you need at every line.',
    items: {
      tap: {
        title: 'Tap any word',
        body: 'Instant Vietnamese meaning, IPA, a short tip and native audio in US or UK English. No pausing, no copy-paste.',
      },
      flashcards: {
        title: 'Swipe flashcards',
        body: 'Every word you save becomes a card. Tap to flip it, swipe right when you got it and left to study it again.',
      },
      dictation: {
        title: 'Dictation',
        body: 'Listen to a line, type what you hear and see every mistake. The fastest way to train your ear.',
      },
      clips: {
        title: 'Clips',
        body: 'Short 16:9 moments cut from long videos, with big English and Vietnamese subtitles. Perfect for five spare minutes.',
      },
      explain: {
        title: 'AI explain',
        body: 'Ask why a sentence is said that way. Grammar, idioms and slang explained in Vietnamese, in context.',
      },
      streak: {
        title: 'Daily streak',
        body: 'Watch a video or review your words each day to keep your streak going, and see every day you learned on the calendar.',
      },
    },
  },
  how: {
    eyebrow: 'How it works',
    title: 'Three steps, every day',
    steps: [
      { title: 'Pick a video at your level', body: 'Choose a topic you love. Every video is rated from A1 to C2, so it is never too easy or too hard.' },
      { title: 'Watch with two subtitles', body: 'English and Vietnamese line by line. Tap words, replay a line, slow down or ask the AI.' },
      { title: 'Review what you saved', body: 'Flashcards and dictation turn what you watched into English you can use.' },
    ],
  },
  levels: {
    eyebrow: 'Levels',
    title: 'From A1 to C2',
    subtitle: 'Every video gets a difficulty score from 1 to 10 and a CEFR level, so Solo Tube can suggest videos that fit you today and grow with you.',
    items: [
      { code: 'A1', name: 'Beginner', body: 'Short, slow videos with everyday words.' },
      { code: 'A2', name: 'Elementary', body: 'Simple talk about daily life, clearly spoken.' },
      { code: 'B1', name: 'Intermediate', body: 'Vlogs and explainers at a steady, natural pace.' },
      { code: 'B2', name: 'Upper intermediate', body: 'Most of YouTube: tech, science and business.' },
      { code: 'C1', name: 'Advanced', body: 'Fast, idiomatic speech, debates and comedy.' },
      { code: 'C2', name: 'Proficient', body: 'Anything: films, podcasts, rapid conversation.' },
    ],
  },
  videos: {
    eyebrow: 'Library',
    title: 'Start with one of these',
    subtitle: 'New videos are added every day from channels learners vote for.',
    all: 'Open the full library',
  },
  pricing: {
    eyebrow: 'Pricing',
    title: 'Free to start. Premium when you are ready.',
    subtitle: 'Watch as much as you like for free. Premium removes the daily limits.',
    free: { name: 'Free', price: '0đ', period: 'forever', blurb: 'Everything you need to start, with daily limits.', cta: 'Start free' },
    premium: { name: 'Premium', blurb: 'No limits on learning.', trial: '7-day free trial', badge: 'Best value' },
    plans: [
      { label: '6 months', price: '399.000đ', perMonth: '≈ 66.500đ / month' },
      { label: '12 months', price: '599.000đ', perMonth: '≈ 49.900đ / month', save: 'Save 25%' },
    ],
    tableTitle: 'Compare plans',
    columns: { feature: 'Feature', free: 'Free', premium: 'Premium' },
    rows: [
      { feature: 'Videos and Clips', free: 'Unlimited', premium: 'Unlimited' },
      { feature: 'Word translations', free: '20 a day', premium: 'Unlimited' },
      { feature: 'Saved words and flashcards', free: '50 words', premium: 'Unlimited, plus clip flashcards' },
      { feature: 'Dictation', free: '5 a day', premium: 'Unlimited' },
      { feature: 'AI explain', free: '5 questions to try', premium: 'Unlimited (fair use)' },
      { feature: 'Learning stats', free: 'Basic', premium: 'Detailed' },
      { feature: 'Export saved words to PDF', free: '—', premium: 'Included' },
      { feature: 'Ads', free: 'None', premium: 'None' },
    ],
    note: 'Premium is bought in the Solo Tube app for iPhone or Android, through the App Store or Google Play. Both plans start with a 7-day free trial and can be cancelled anytime in your store account. One Premium account works on up to 3 devices.',
  },
  faq: {
    eyebrow: 'FAQ',
    title: 'Questions, answered',
    items: [
      {
        q: 'Is Solo Tube really free?',
        a: 'Yes. Videos and Clips are unlimited on the free plan, forever, with no ads. Free includes 20 word translations and 5 dictation exercises a day, 50 saved words and 5 AI explain questions to try. Premium removes those limits.',
      },
      {
        q: 'Where do the videos come from?',
        a: 'Public YouTube videos, played through YouTube’s official embedded player. Solo Tube never downloads or re-hosts videos, so creators keep their views.',
      },
      {
        q: 'How are the subtitles made?',
        a: 'We transcribe each video’s English audio, align every line to the exact timing and translate it into Vietnamese with AI, then run automatic quality checks. If you spot a mistake, report it from the player and we will fix it.',
      },
      {
        q: 'What level do I need?',
        a: 'Any level from A1 to C2. Tell us your level when you start and Solo Tube suggests videos that fit. You can change it anytime.',
      },
      {
        q: 'Can I use it on my computer?',
        a: 'Yes. Open the web app in any modern browser and sign in with the same account to keep your words, streak and progress in sync with your phone.',
      },
      {
        q: 'How does the 7-day free trial work?',
        a: 'Start the trial in the app. If you do not cancel at least 24 hours before it ends, the App Store or Google Play charges you for the plan you chose. You can cancel anytime in your store subscriptions.',
      },
      {
        q: 'Can I buy Premium on this website?',
        a: 'No. Premium is only sold inside the iPhone and Android apps through the App Store and Google Play. Once bought, it also unlocks the web app when you sign in with the same account.',
      },
      {
        q: 'How do I delete my account?',
        a: 'In the app go to Profile → Settings → Delete account and data, or follow the steps on our account deletion page. Deleting an account does not cancel a store subscription; cancel it in the App Store or Google Play first.',
      },
    ],
  },
  cta: {
    title: 'Your next favourite video is also your next English lesson.',
    subtitle: 'Start free today. No credit card, no ads.',
    primary: 'Start learning free',
  },
  stores: { appStore: 'App Store', playStore: 'Google Play', soon: 'Coming soon', getOn: 'Get it on', downloadOn: 'Download on the' },
  footer: {
    tagline: 'Learn English with real videos and bilingual subtitles.',
    product: 'Product',
    legal: 'Legal',
    explore: 'Explore',
    links: { privacy: 'Privacy Policy', terms: 'Terms of Service', support: 'Support', deleteAccount: 'Delete account', webApp: 'Web app' },
    disclaimer: 'YouTube is a trademark of Google LLC. Solo Tube is an independent app and is not affiliated with or endorsed by YouTube or Google.',
    rights: 'All rights reserved.',
  },
};

export const vi: Landing = {
  locale: 'vi',
  meta: {
    title: 'Solo Tube – Học tiếng Anh qua video YouTube với phụ đề song ngữ',
    description:
      'Xem video YouTube thật với phụ đề tiếng Anh và tiếng Việt. Chạm vào từ bất kỳ để xem nghĩa và nghe phát âm, ôn lại bằng flashcard, chép chính tả và giải thích bằng AI. Miễn phí trên iOS, Android và web.',
  },
  nav: {
    features: 'Tính năng',
    how: 'Cách học',
    levels: 'Trình độ',
    pricing: 'Bảng giá',
    faq: 'Hỏi đáp',
    openApp: 'Mở web app',
    menu: 'Menu',
    skip: 'Chuyển đến nội dung',
  },
  langSwitch: { label: 'Ngôn ngữ', other: 'English', otherHref: '/' },
  theme: { toDark: 'Chuyển sang giao diện tối', toLight: 'Chuyển sang giao diện sáng' },
  hero: {
    eyebrow: 'Phụ đề Anh + Việt',
    title: 'Học tiếng Anh qua chính',
    titleAccent: 'những video bạn thích xem.',
    subtitle:
      'Solo Tube biến video YouTube thật thành bài học. Đọc từng câu bằng tiếng Anh và tiếng Việt, chạm vào từ bất kỳ để nghe phát âm và xem nghĩa, rồi ghi nhớ lâu bằng flashcard và chép chính tả.',
    primary: 'Học miễn phí ngay',
    secondary: 'Xem cách học',
    note: 'Gói miễn phí, không cần thẻ · iPhone, Android và web',
  },
  demo: {
    label: 'Xem trước trình phát Solo Tube',
    nowPlaying: 'Đang phát',
    tapHint: 'Chạm vào từ được tô sáng',
    listen: 'Nghe phát âm',
    saved: 'Đã lưu',
    save: 'Lưu từ',
    level: 'Độ khó',
  },
  channels: { label: 'Học với video thật từ các kênh như' },
  features: {
    eyebrow: 'Tính năng',
    title: 'Mọi thứ bạn cần để hiểu tiếng Anh thật',
    subtitle: 'Không phải sách giáo khoa. Người thật, giọng thật, chủ đề thật, và luôn có trợ giúp ở từng câu.',
    items: {
      tap: {
        title: 'Chạm là hiểu',
        body: 'Nghĩa tiếng Việt, phiên âm IPA, mẹo phát âm và giọng đọc chuẩn Anh – Mỹ ngay lập tức. Không cần dừng video, không cần tra từ điển.',
      },
      flashcards: {
        title: 'Flashcard vuốt thẻ',
        body: 'Mỗi từ bạn lưu thành một thẻ. Chạm để lật, vuốt phải khi đã thuộc, vuốt trái để học lại.',
      },
      dictation: {
        title: 'Chép chính tả',
        body: 'Nghe một câu, gõ lại những gì bạn nghe và thấy ngay chỗ sai. Cách nhanh nhất để luyện tai.',
      },
      clips: {
        title: 'Clips',
        body: 'Những đoạn ngắn khung 16:9 cắt từ video dài, với phụ đề Anh – Việt cỡ lớn. Vừa đủ cho năm phút rảnh rỗi.',
      },
      explain: {
        title: 'Giải thích bằng AI',
        body: 'Hỏi vì sao câu này nói như vậy. Ngữ pháp, thành ngữ và tiếng lóng được giải thích bằng tiếng Việt, theo đúng ngữ cảnh.',
      },
      streak: {
        title: 'Chuỗi ngày học',
        body: 'Xem một video hoặc ôn từ mỗi ngày để giữ chuỗi, và thấy mọi ngày bạn đã học trên lịch.',
      },
    },
  },
  how: {
    eyebrow: 'Cách học',
    title: 'Ba bước mỗi ngày',
    steps: [
      { title: 'Chọn video hợp trình độ', body: 'Chọn chủ đề bạn thích. Mỗi video đều được xếp từ A1 đến C2, không quá dễ cũng không quá khó.' },
      { title: 'Xem với hai phụ đề', body: 'Tiếng Anh và tiếng Việt từng câu. Chạm vào từ, nghe lại một câu, xem chậm hoặc hỏi AI.' },
      { title: 'Ôn lại những gì đã lưu', body: 'Flashcard và chép chính tả biến những gì bạn đã xem thành tiếng Anh bạn dùng được.' },
    ],
  },
  levels: {
    eyebrow: 'Trình độ',
    title: 'Từ A1 đến C2',
    subtitle: 'Mỗi video có điểm độ khó từ 1 đến 10 và cấp độ CEFR, để Solo Tube gợi ý video vừa sức bạn hôm nay và cùng bạn tiến bộ.',
    items: [
      { code: 'A1', name: 'Mới bắt đầu', body: 'Video ngắn, nói chậm, từ vựng hằng ngày.' },
      { code: 'A2', name: 'Sơ cấp', body: 'Chuyện đời thường đơn giản, phát âm rõ ràng.' },
      { code: 'B1', name: 'Trung cấp', body: 'Vlog và video giải thích với tốc độ tự nhiên, đều đặn.' },
      { code: 'B2', name: 'Trung cao cấp', body: 'Phần lớn YouTube: công nghệ, khoa học, kinh doanh.' },
      { code: 'C1', name: 'Cao cấp', body: 'Nói nhanh, nhiều thành ngữ, tranh luận và hài.' },
      { code: 'C2', name: 'Thành thạo', body: 'Mọi thứ: phim, podcast, hội thoại tốc độ cao.' },
    ],
  },
  videos: {
    eyebrow: 'Thư viện',
    title: 'Bắt đầu với một video',
    subtitle: 'Video mới được thêm mỗi ngày từ những kênh do người học bình chọn.',
    all: 'Mở toàn bộ thư viện',
  },
  pricing: {
    eyebrow: 'Bảng giá',
    title: 'Bắt đầu miễn phí. Nâng cấp khi bạn sẵn sàng.',
    subtitle: 'Xem bao nhiêu tùy thích, miễn phí. Premium bỏ mọi giới hạn mỗi ngày.',
    free: { name: 'Miễn phí', price: '0đ', period: 'mãi mãi', blurb: 'Đủ mọi thứ để bắt đầu, có giới hạn mỗi ngày.', cta: 'Bắt đầu miễn phí' },
    premium: { name: 'Premium', blurb: 'Học không giới hạn.', trial: 'Dùng thử miễn phí 7 ngày', badge: 'Tiết kiệm nhất' },
    plans: [
      { label: '6 tháng', price: '399.000đ', perMonth: '≈ 66.500đ / tháng' },
      { label: '12 tháng', price: '599.000đ', perMonth: '≈ 49.900đ / tháng', save: 'Tiết kiệm 25%' },
    ],
    tableTitle: 'So sánh các gói',
    columns: { feature: 'Tính năng', free: 'Miễn phí', premium: 'Premium' },
    rows: [
      { feature: 'Video và Clips', free: 'Không giới hạn', premium: 'Không giới hạn' },
      { feature: 'Dịch từ', free: '20 lượt / ngày', premium: 'Không giới hạn' },
      { feature: 'Từ đã lưu và flashcard', free: '50 từ', premium: 'Không giới hạn, thêm flashcard clip' },
      { feature: 'Chép chính tả', free: '5 bài / ngày', premium: 'Không giới hạn' },
      { feature: 'Giải thích bằng AI', free: '5 câu hỏi dùng thử', premium: 'Không giới hạn (sử dụng hợp lý)' },
      { feature: 'Thống kê học tập', free: 'Cơ bản', premium: 'Chi tiết' },
      { feature: 'Xuất từ đã lưu ra PDF', free: '—', premium: 'Có' },
      { feature: 'Quảng cáo', free: 'Không có', premium: 'Không có' },
    ],
    note: 'Premium được mua trong ứng dụng Solo Tube trên iPhone hoặc Android, qua App Store hoặc Google Play. Cả hai gói đều có 7 ngày dùng thử miễn phí và có thể hủy bất cứ lúc nào trong tài khoản cửa hàng của bạn. Một tài khoản Premium dùng được trên tối đa 3 thiết bị.',
  },
  faq: {
    eyebrow: 'Hỏi đáp',
    title: 'Câu hỏi thường gặp',
    items: [
      {
        q: 'Solo Tube có thật sự miễn phí không?',
        a: 'Có. Video và Clips không giới hạn trong gói miễn phí, mãi mãi và không có quảng cáo. Gói miễn phí gồm 20 lượt dịch từ và 5 bài chép chính tả mỗi ngày, lưu 50 từ và 5 câu hỏi AI để dùng thử. Premium bỏ các giới hạn này.',
      },
      {
        q: 'Video lấy từ đâu?',
        a: 'Từ các video công khai trên YouTube, phát qua trình phát nhúng chính thức của YouTube. Solo Tube không tải xuống hay lưu trữ lại video, nên lượt xem vẫn thuộc về nhà sáng tạo.',
      },
      {
        q: 'Phụ đề được làm như thế nào?',
        a: 'Chúng tôi chuyển giọng nói tiếng Anh của video thành văn bản, căn từng câu khớp thời gian, dịch sang tiếng Việt bằng AI rồi kiểm tra chất lượng tự động. Nếu thấy lỗi, bạn có thể báo ngay trong trình phát để chúng tôi sửa.',
      },
      {
        q: 'Tôi cần trình độ nào?',
        a: 'Trình độ nào cũng được, từ A1 đến C2. Cho chúng tôi biết trình độ khi bắt đầu, Solo Tube sẽ gợi ý video phù hợp. Bạn có thể đổi bất cứ lúc nào.',
      },
      {
        q: 'Tôi có dùng được trên máy tính không?',
        a: 'Có. Mở web app trên trình duyệt hiện đại bất kỳ và đăng nhập cùng tài khoản để đồng bộ từ vựng, chuỗi ngày học và tiến độ với điện thoại.',
      },
      {
        q: 'Dùng thử miễn phí 7 ngày hoạt động thế nào?',
        a: 'Bắt đầu dùng thử trong ứng dụng. Nếu bạn không hủy ít nhất 24 giờ trước khi hết hạn, App Store hoặc Google Play sẽ tính phí gói bạn đã chọn. Bạn có thể hủy bất cứ lúc nào trong mục gói đăng ký của cửa hàng.',
      },
      {
        q: 'Tôi có mua Premium trên website được không?',
        a: 'Không. Premium chỉ được bán trong ứng dụng iPhone và Android qua App Store và Google Play. Sau khi mua, Premium cũng mở khóa web app khi bạn đăng nhập cùng tài khoản.',
      },
      {
        q: 'Làm sao để xóa tài khoản?',
        a: 'Trong ứng dụng, vào Profile → Settings → Delete account and data, hoặc làm theo hướng dẫn trên trang xóa tài khoản. Xóa tài khoản không tự hủy gói đăng ký; hãy hủy gói trong App Store hoặc Google Play trước.',
      },
    ],
  },
  cta: {
    title: 'Video yêu thích tiếp theo của bạn cũng là bài học tiếng Anh tiếp theo.',
    subtitle: 'Bắt đầu miễn phí hôm nay. Không cần thẻ, không quảng cáo.',
    primary: 'Học miễn phí ngay',
  },
  stores: { appStore: 'App Store', playStore: 'Google Play', soon: 'Sắp ra mắt', getOn: 'Tải trên', downloadOn: 'Tải về trên' },
  footer: {
    tagline: 'Học tiếng Anh qua video thật với phụ đề song ngữ.',
    product: 'Sản phẩm',
    legal: 'Pháp lý',
    explore: 'Khám phá',
    links: { privacy: 'Chính sách quyền riêng tư', terms: 'Điều khoản dịch vụ', support: 'Hỗ trợ', deleteAccount: 'Xóa tài khoản', webApp: 'Web app' },
    disclaimer: 'YouTube là nhãn hiệu của Google LLC. Solo Tube là ứng dụng độc lập, không liên kết hay được YouTube hoặc Google bảo trợ.',
    rights: 'Bảo lưu mọi quyền.',
  },
};

export const landing: Record<Locale, Landing> = { en, vi };
