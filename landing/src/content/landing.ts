// Landing page copy (design web v2, approved by Quoc 2026-12-19). English is the
// primary site; /vi is the Vietnamese version for the target audience. Both objects
// have the same shape (Landing), so a missing translation is a type error.
//
// Copy rules from the approved design:
// - Never claim "no ads": videos play in YouTube's player, which may show its own ads.
//   Use "Free to watch", "No card needed", "Solo Tube adds no ads".
// - Until the apps are in the stores every Premium call to action is "Notify me at launch".
// - Desktop says "Click", touch says "Tap" (Pointer copy below: { mouse, touch }).
// - Only honest numbers: library counts come from the data, no testimonials.

export type Locale = 'en' | 'vi';

/** Text that differs between mouse (click) and touch (tap) devices. */
export interface Pointer {
  mouse: string;
  touch: string;
}

export interface Landing {
  locale: Locale;
  meta: { title: string; description: string; ogEyebrow: string };
  nav: {
    links: { features: string; how: string; levels: string; pricing: string; faq: string };
    open: string;
    openShort: string;
    menu: string;
    closeMenu: string;
    skip: string;
    language: string;
    /** Name of the section-links navigation. */
    sections: string;
    toDark: string;
    toLight: string;
  };
  hero: {
    pillTag: string;
    pill: string;
    title: string;
    titleVi: string | null;
    lead: Pointer;
    cta: string;
    notify: string;
    micro: [string, string, string];
    shotAlt: string;
    phoneAlt: string;
  };
  library: { kicker: string; /** {month} is replaced. */ note: string; labels: [string, string, string, string] };
  features: {
    kicker: string;
    title: [string, string];
    subtitles: { title: string; body: string; hint: string; frameAlt: string };
    click: { title: Pointer; body: string; noun: string };
    pace: { title: string; body: string; note: Pointer };
    clips: { title: string; body: string };
    ai: { title: string; body: string; label: string; answer: [string, string, string, string, string] };
    flashcards: { title: string; body: string; due: string };
  };
  how: {
    kicker: string;
    title: Pointer;
    steps: [{ title: string; body: string }, { title: string; body: Pointer }, { title: string; body: string }];
    again: string;
    hard: string;
    gotIt: string;
  };
  levels: {
    kicker: string;
    title: [string, string];
    lead: string;
    you: string;
    items: { code: string; name: string; body: string }[];
  };
  pricing: {
    kicker: string;
    title: [string, string];
    free: { name: string; price: string; period: string; blurb: string; cta: string; items: string[] };
    premium: {
      name: string;
      badge: string;
      plansLabel: string;
      plans: [{ label: string; price: string; perMonth: string; save: string }, { label: string; price: string; perMonth: string }];
      trial: string;
      items: string[];
      opensTitle: string;
      opensBody: string;
    };
    note: string;
  };
  faq: { kicker: string; title: [string, string]; lead: string; contact: string; items: { q: string; a: string }[] };
  download: {
    title: string;
    body: string;
    soon: string;
    appStore: string;
    googlePlay: string;
    /** Small line of a live store badge: "Download on the" (App Store), "Get it on" (Google Play). */
    onAppStore: string;
    onGooglePlay: string;
    once: string;
    phoneAlt: string;
    clipsAlt: string;
  };
  notify: {
    label: string;
    placeholder: string;
    submit: string;
    sending: string;
    done: string;
    invalid: string;
    failed: string;
    preview: string;
  };
  footer: {
    tagline: string;
    product: string;
    support: string;
    legal: string;
    links: {
      features: string;
      pricing: string;
      faq: string;
      open: string;
      help: string;
      contact: string;
      deleteAccount: string;
      privacy: string;
      terms: string;
    };
    rights: string;
    disclaimer: string;
    /** Marks links to pages that only exist in English ('' on the English site). */
    inEnglish: string;
  };
  /** Words in the product shots (the real Watch screen, cue 11 of "Why is Singapore so rich?"). */
  shot: {
    paused: string;
    pausedHint: string;
    prev: string;
    next: string;
    loop: string;
    autoPause: string;
    /** {n} and {total} are replaced. */
    sentence: string;
    saveWord: string;
    aiExplain: string;
    tip: string;
    slow: string;
    alsoAt: string;
    lookupsLeft: string;
    plural: string;
    play: string;
    /** Part of speech of the shot's word. */
    noun: string;
    /** {level} is replaced: "B1 word". */
    levelWord: string;
    challenge: string;
    follow: string;
    channelMeta: string;
    /** Names of the pronunciation buttons; {word} is replaced. */
    listen: { us: string; uk: string; slow: string };
    /** The Clips phone screen (download card on phones). */
    clips: {
      chips: [string, string, string, string];
      words: string;
      saved: string;
      share: string;
      next: string;
      tabs: [string, string, string, string];
    };
  };
}

export const en: Landing = {
  locale: 'en',
  meta: {
    title: 'Solo Tube – Learn English from real videos with English and Vietnamese subtitles',
    description:
      'Watch real YouTube videos with English and Vietnamese subtitles, line by line. Click any word to hear it, see what it means and get a pronunciation tip in Vietnamese. Free to watch, no card needed.',
    ogEyebrow: 'English + Vietnamese subtitles',
  },
  nav: {
    links: { features: 'Features', how: 'How it works', levels: 'Levels', pricing: 'Pricing', faq: 'FAQ' },
    open: 'Open Solo Tube',
    openShort: 'Open',
    menu: 'Menu',
    closeMenu: 'Close menu',
    skip: 'Skip to content',
    language: 'Language',
    sections: 'Sections',
    toDark: 'Switch to dark mode',
    toLight: 'Switch to light mode',
  },
  hero: {
    pillTag: 'NEW',
    pill: 'Learn right in your browser',
    title: 'Learn English from videos you actually want to watch.',
    titleVi: 'Học tiếng Anh từ những video bạn thật sự muốn xem.',
    lead: {
      mouse:
        'Real YouTube videos with English and Vietnamese subtitles, line by line. Click any word to hear it, see what it means and get a pronunciation tip in Vietnamese.',
      touch:
        'Real YouTube videos with English and Vietnamese subtitles, line by line. Tap any word to hear it, see what it means and get a pronunciation tip in Vietnamese.',
    },
    cta: 'Open Solo Tube — it’s free',
    notify: 'Notify me when the app launches',
    micro: ['Free to watch', 'No card needed', 'Solo Tube adds no ads'],
    shotAlt: 'Solo Tube watch screen: English and Vietnamese captions with the word card for “resources” open',
    phoneAlt: 'Solo Tube watch screen on a phone with a word card open',
  },
  library: {
    kicker: 'The library today',
    note: 'Counted from the current Solo Tube library · {month}. It grows every week.',
    labels: ['full videos with a CEFR level', 'short clips cut from them', 'subtitle lines translated into Vietnamese', 'words with meaning, IPA and audio'],
  },
  features: {
    kicker: 'Features',
    title: ['Everything you need to', 'understand real English'],
    subtitles: {
      title: 'Two subtitles, one glance',
      body: 'English on top, Vietnamese right below, in sync with every sentence. Read the meaning without pausing the video.',
      hint: 'Turn either line off when you’re ready',
      frameAlt: 'A video frame with an English caption and its Vietnamese translation below it',
    },
    click: {
      title: { mouse: 'Click any word', touch: 'Tap any word' },
      body: 'Meaning, IPA, US and UK audio, a slow version and a pronunciation tip written for Vietnamese speakers.',
      noun: 'noun',
    },
    pace: {
      title: 'Learn at your own pace',
      body: 'Jump sentence by sentence, slow it down, loop a line or pause after each one.',
      note: {
        mouse: 'Same order everywhere: Prev · Next · Speed · EN · VI · Loop · Auto-pause (computer)',
        touch: 'Same order everywhere: Prev · Next · Speed · EN · VI · Loop',
      },
    },
    clips: { title: 'Clips', body: 'One idea in under a minute, cut from real videos. Perfect for a coffee break.' },
    ai: {
      title: 'AI explains it',
      body: 'Grammar, idioms and tone explained in Vietnamese, with examples.',
      label: 'AI EXPLAIN',
      answer: ['', 'tiny', ' mang sắc thái nhỏ bé hơn ', 'small', ', nhấn mạnh sự tí hon của đất nước này.'],
    },
    flashcards: { title: 'Flashcards from your own words', body: 'Every word you save comes back as a flashcard, with the clip where you heard it.', due: 'Due' },
  },
  how: {
    kicker: 'How it works',
    title: { mouse: 'Watch. Click. Remember.', touch: 'Watch. Tap. Remember.' },
    steps: [
      { title: 'Pick a video at your level', body: 'Every video has a CEFR level, so you always know how much you’ll understand before you press play.' },
      {
        title: 'Watch with two subtitles',
        body: {
          mouse: 'Follow along in English and Vietnamese. Click a word the moment you don’t know it, and save it with one more click.',
          touch: 'Follow along in English and Vietnamese. Tap a word the moment you don’t know it, and save it with one more tap.',
        },
      },
      { title: 'Review in 5 minutes a day', body: 'Flashcards and dictation bring your words back right before you’d forget them.' },
    ],
    again: 'Again',
    hard: 'Hard',
    gotIt: 'Got it',
  },
  levels: {
    kicker: 'Levels',
    title: ['Always just the right', 'amount of challenge'],
    lead: 'Solo Tube rates each video by its words and speaking speed. “At your level” means you already know 90% or more of the words.',
    you: 'You',
    items: [
      { code: 'A2', name: 'Elementary', body: 'Short clips with slow, clear speech' },
      { code: 'B1', name: 'Intermediate', body: 'Animated lessons and simple explainers' },
      { code: 'B2', name: 'Upper intermediate', body: 'Study tips, business and news explainers' },
      { code: 'B2+', name: 'Strong B2', body: 'Science and tech videos at natural speed' },
      { code: 'C1', name: 'Advanced', body: 'Fast talk, debates and podcasts' },
    ],
  },
  pricing: {
    kicker: 'Pricing',
    title: ['Free to watch.', 'Premium to go further.'],
    free: {
      name: 'Free',
      price: '0đ',
      period: 'forever',
      blurb: 'Works today in your browser. No card needed.',
      cta: 'Open Solo Tube',
      items: ['Every video and clip, free to watch', 'English + Vietnamese subtitles', '20 word lookups a day', '5 AI explains to try', 'Save up to 50 words'],
    },
    premium: {
      name: 'Premium',
      badge: 'OPENS WITH THE APP',
      plansLabel: 'Premium plans',
      plans: [
        { label: '12 months', price: '599.000đ', perMonth: '≈ 49.900đ / month', save: 'SAVE 25%' },
        { label: '6 months', price: '399.000đ', perMonth: '≈ 66.500đ / month' },
      ],
      trial: '7 days free, then charged by the App Store / Google Play. Cancel anytime.',
      items: [
        'Unlimited word and sentence lookups',
        'Unlimited AI explain',
        'Unlimited saved words, clip flashcards, PDF export',
        'Unlimited dictation, detailed stats',
        'Up to 3 devices: phone, tablet, web',
      ],
      opensTitle: 'Premium opens together with the app',
      opensBody: 'Leave your email and we’ll write once, on launch day.',
    },
    note: 'Everything in Free works today. Premium will be bought in the iPhone / Android app and unlocks on the web with the same account.',
  },
  faq: {
    kicker: 'FAQ',
    title: ['Questions,', 'answered'],
    lead: 'Can’t find what you need? Write to us and a real person will reply, in English or Vietnamese.',
    contact: 'Contact support',
    items: [
      {
        q: 'Is Solo Tube really free?',
        a: 'Yes. Watching videos and clips with English and Vietnamese subtitles is free, with no card needed. Solo Tube adds no ads of its own; because videos play in YouTube’s player, some may still show YouTube’s ads. Free accounts get 20 word lookups a day; Premium, which opens together with the app, removes the limits.',
      },
      {
        q: 'Do I need an account?',
        a: 'No. You can open Solo Tube and start watching right away; your saved words, streak and progress stay in this browser. Signing in, when it opens with the app, keeps them in sync between your phone, tablet and computer.',
      },
      {
        q: 'Where do the videos come from?',
        a: 'From public YouTube videos, played through YouTube’s official embedded player. Solo Tube never downloads or re-hosts videos, so views and ad revenue stay with the creators. Solo Tube adds the subtitles, translations and learning tools around the player.',
      },
      {
        q: 'How good are the Vietnamese translations?',
        a: 'Each video’s English audio is transcribed, every line is timed to the speech, translated into Vietnamese with AI and checked automatically for missing or mistimed lines. Translations follow the meaning of the whole sentence, not word by word. If you spot a mistake, report it from the player and we fix it.',
      },
      {
        q: 'Which level should I start with?',
        a: 'Start with videos marked “At your level”: you already know about 90% of their words, so you can follow along and still learn something new. If a video feels too easy or too hard, change your level in Settings and the recommendations change with it.',
      },
      {
        q: 'When are the iPhone and Android apps coming?',
        a: 'They are being built now, with offline clips and daily reminders. Leave your email and we’ll write once, on launch day. Everything you do on the web today carries over when you sign in to the app.',
      },
    ],
  },
  download: {
    title: 'Take Solo Tube with you',
    body: 'The iPhone and Android apps are on the way, with offline clips and daily reminders. Your words sync everywhere, and Premium opens on launch day.',
    soon: 'Coming soon',
    appStore: 'App Store',
    googlePlay: 'Google Play',
    onAppStore: 'Download on the',
    onGooglePlay: 'Get it on',
    once: 'One email on launch day. Nothing else.',
    phoneAlt: 'Solo Tube on a phone',
    clipsAlt: 'The Clips screen of Solo Tube on a phone, with English and Vietnamese subtitles',
  },
  notify: {
    label: 'Email address',
    placeholder: 'you@email.com',
    submit: 'Notify me at launch',
    sending: 'Sending…',
    done: 'Thanks! We’ll email you once, on launch day.',
    invalid: 'Please enter a valid email address.',
    failed: 'Couldn’t send right now. Please try again in a moment.',
    preview: 'This is a preview site, so your email was not sent. Sign-ups open on the live site.',
  },
  footer: {
    tagline: 'Learn English from real videos with English and Vietnamese subtitles.',
    product: 'Product',
    support: 'Support',
    legal: 'Legal',
    links: {
      features: 'Features',
      pricing: 'Pricing',
      faq: 'FAQ',
      open: 'Open Solo Tube',
      help: 'Help center',
      contact: 'Contact support',
      deleteAccount: 'Delete account',
      privacy: 'Privacy Policy',
      terms: 'Terms of Service',
    },
    rights: '© 2026 Solo Tube',
    disclaimer: 'YouTube is a trademark of Google LLC. Solo Tube is an independent app and is not affiliated with or endorsed by YouTube or Google.',
    inEnglish: '',
  },
  shot: {
    paused: 'Paused',
    pausedHint: '— close to keep watching',
    prev: 'Prev',
    next: 'Next',
    loop: 'Loop',
    autoPause: 'Auto-pause',
    sentence: 'Sentence {n} / {total}',
    saveWord: 'Save word',
    aiExplain: 'AI explain',
    tip: 'Pronunciation tip',
    slow: 'Slow',
    alsoAt: 'Also at 0:07',
    lookupsLeft: '17 of 20 free lookups left today',
    plural: 'plural of',
    play: 'Play',
    noun: 'noun',
    listen: { us: 'Play the US pronunciation of {word}', uk: 'Play the UK pronunciation of {word}', slow: 'Play {word} slowly' },
    levelWord: '{level} word',
    challenge: 'A little challenge',
    follow: 'Follow',
    channelMeta: '1 video · 4 clips on Solo Tube',
    clips: {
      chips: ['For you', 'At your level', 'Following', 'Science'],
      words: '6 words',
      saved: 'Saved',
      share: 'Share',
      next: 'NEXT · swipe up',
      tabs: ['Home', 'Clips', 'Words', 'Library'],
    },
  },
};

export const vi: Landing = {
  locale: 'vi',
  meta: {
    title: 'Solo Tube – Học tiếng Anh qua video thật với phụ đề Anh – Việt',
    description:
      'Xem video YouTube thật với phụ đề tiếng Anh và tiếng Việt song song từng câu. Bấm vào bất kỳ từ nào để nghe phát âm, xem nghĩa và mẹo đọc dễ nhớ. Xem miễn phí, không cần thẻ thanh toán.',
    ogEyebrow: 'Phụ đề Anh + Việt',
  },
  nav: {
    links: { features: 'Tính năng', how: 'Cách học', levels: 'Trình độ', pricing: 'Bảng giá', faq: 'Hỏi đáp' },
    open: 'Mở Solo Tube',
    openShort: 'Mở',
    menu: 'Menu',
    closeMenu: 'Đóng menu',
    skip: 'Chuyển đến nội dung',
    language: 'Ngôn ngữ',
    sections: 'Các mục',
    toDark: 'Chuyển sang giao diện tối',
    toLight: 'Chuyển sang giao diện sáng',
  },
  hero: {
    pillTag: 'MỚI',
    pill: 'Học ngay trên trình duyệt',
    title: 'Học tiếng Anh từ những video bạn thật sự muốn xem.',
    titleVi: null,
    lead: {
      mouse:
        'Video YouTube thật, phụ đề tiếng Anh và tiếng Việt song song từng câu. Bấm vào bất kỳ từ nào để nghe phát âm, xem nghĩa và mẹo đọc dễ nhớ.',
      touch:
        'Video YouTube thật, phụ đề tiếng Anh và tiếng Việt song song từng câu. Chạm vào bất kỳ từ nào để nghe phát âm, xem nghĩa và mẹo đọc dễ nhớ.',
    },
    cta: 'Mở Solo Tube — miễn phí',
    notify: 'Báo tôi khi có ứng dụng',
    micro: ['Xem miễn phí', 'Không cần thẻ thanh toán', 'Solo Tube không chèn quảng cáo'],
    shotAlt: 'Màn hình xem video: phụ đề Anh – Việt và thẻ từ “resources”',
    phoneAlt: 'Màn hình xem video trên điện thoại, đang mở thẻ từ',
  },
  library: {
    kicker: 'Thư viện hôm nay',
    note: 'Số liệu lấy từ thư viện Solo Tube hiện tại · {month}. Thư viện tăng thêm mỗi tuần.',
    labels: ['video đầy đủ, có trình độ CEFR', 'clip ngắn cắt từ các video đó', 'câu phụ đề đã dịch sang tiếng Việt', 'từ có nghĩa, phiên âm IPA và âm thanh'],
  },
  features: {
    kicker: 'Tính năng',
    title: ['Mọi thứ bạn cần', 'để hiểu tiếng Anh thật'],
    subtitles: {
      title: 'Hai dòng phụ đề, đọc một lần là hiểu',
      body: 'Tiếng Anh ở trên, tiếng Việt ngay bên dưới, khớp với từng câu nói. Hiểu nghĩa mà không cần dừng video.',
      hint: 'Tắt bớt một dòng khi bạn đã sẵn sàng',
      frameAlt: 'Khung hình video với phụ đề tiếng Anh và bản dịch tiếng Việt bên dưới',
    },
    click: {
      title: { mouse: 'Bấm vào từ bất kỳ', touch: 'Chạm vào từ bất kỳ' },
      body: 'Nghĩa, phiên âm IPA, giọng Mỹ và Anh, bản đọc chậm và mẹo phát âm viết riêng cho người Việt.',
      noun: 'danh từ',
    },
    pace: {
      title: 'Học theo nhịp của bạn',
      body: 'Nhảy từng câu, giảm tốc độ, lặp lại một câu hoặc tự dừng sau mỗi câu.',
      note: {
        mouse: 'Cùng một thứ tự ở mọi nơi: Câu trước · Câu sau · Tốc độ · EN · VI · Lặp câu · Tự dừng (máy tính)',
        touch: 'Cùng một thứ tự ở mọi nơi: Câu trước · Câu sau · Tốc độ · EN · VI · Lặp câu',
      },
    },
    clips: { title: 'Clip', body: 'Một ý trong chưa đầy một phút, cắt từ video thật. Vừa đủ cho một lúc nghỉ uống cà phê.' },
    ai: {
      title: 'AI giải thích',
      body: 'Ngữ pháp, thành ngữ và sắc thái câu nói được giải thích bằng tiếng Việt, kèm ví dụ.',
      label: 'AI GIẢI THÍCH',
      answer: ['', 'tiny', ' mang sắc thái nhỏ bé hơn ', 'small', ', nhấn mạnh sự tí hon của đất nước này.'],
    },
    flashcards: { title: 'Flashcard từ những từ bạn đã lưu', body: 'Mỗi từ bạn lưu sẽ quay lại thành flashcard, kèm đoạn clip nơi bạn đã nghe nó.', due: 'Đến hạn' },
  },
  how: {
    kicker: 'Cách học',
    title: { mouse: 'Xem. Bấm. Nhớ.', touch: 'Xem. Chạm. Nhớ.' },
    steps: [
      { title: 'Chọn video vừa trình độ', body: 'Mỗi video đều có trình độ CEFR, nên bạn luôn biết mình sẽ hiểu được bao nhiêu trước khi bấm xem.' },
      {
        title: 'Xem với hai dòng phụ đề',
        body: {
          mouse: 'Theo dõi bằng cả tiếng Anh và tiếng Việt. Bấm vào từ ngay khi chưa biết, bấm thêm một lần để lưu lại.',
          touch: 'Theo dõi bằng cả tiếng Anh và tiếng Việt. Chạm vào từ ngay khi chưa biết, chạm thêm một lần để lưu lại.',
        },
      },
      { title: 'Ôn 5 phút mỗi ngày', body: 'Flashcard và chép chính tả đưa từ của bạn quay lại đúng lúc bạn sắp quên.' },
    ],
    again: 'Học lại',
    hard: 'Khó',
    gotIt: 'Đã nhớ',
  },
  levels: {
    kicker: 'Trình độ',
    title: ['Luôn vừa đủ', 'thử thách'],
    lead: 'Solo Tube chấm trình độ từng video theo từ vựng và tốc độ nói. “Vừa sức bạn” nghĩa là bạn đã biết từ 90% số từ trở lên.',
    you: 'Bạn',
    items: [
      { code: 'A2', name: 'Sơ cấp', body: 'Clip ngắn, nói chậm và rõ' },
      { code: 'B1', name: 'Trung cấp', body: 'Bài học hoạt hình và video giải thích đơn giản' },
      { code: 'B2', name: 'Trung cao cấp', body: 'Mẹo học tập, kinh doanh và tin tức' },
      { code: 'B2+', name: 'B2 vững', body: 'Khoa học và công nghệ ở tốc độ tự nhiên' },
      { code: 'C1', name: 'Cao cấp', body: 'Nói nhanh, tranh luận và podcast' },
    ],
  },
  pricing: {
    kicker: 'Bảng giá',
    title: ['Xem miễn phí.', 'Premium để đi xa hơn.'],
    free: {
      name: 'Miễn phí',
      price: '0đ',
      period: 'mãi mãi',
      blurb: 'Dùng được ngay trên trình duyệt. Không cần thẻ thanh toán.',
      cta: 'Mở Solo Tube',
      items: ['Xem miễn phí mọi video và clip', 'Phụ đề tiếng Anh + tiếng Việt', '20 lượt tra từ mỗi ngày', '5 lượt AI giải thích để dùng thử', 'Lưu tối đa 50 từ'],
    },
    premium: {
      name: 'Premium',
      badge: 'MỞ CÙNG ỨNG DỤNG',
      plansLabel: 'Các gói Premium',
      plans: [
        { label: '12 tháng', price: '599.000đ', perMonth: '≈ 49.900đ / tháng', save: 'TIẾT KIỆM 25%' },
        { label: '6 tháng', price: '399.000đ', perMonth: '≈ 66.500đ / tháng' },
      ],
      trial: 'Miễn phí 7 ngày, sau đó App Store / Google Play mới tính phí. Hủy bất cứ lúc nào.',
      items: [
        'Tra từ và tra câu không giới hạn',
        'AI giải thích không giới hạn',
        'Lưu từ không giới hạn, flashcard theo clip, xuất PDF',
        'Chép chính tả không giới hạn, thống kê chi tiết',
        'Tối đa 3 thiết bị: điện thoại, máy tính bảng, web',
      ],
      opensTitle: 'Premium mở cùng lúc với ứng dụng',
      opensBody: 'Để lại email, chúng tôi sẽ gửi đúng một thư vào ngày ra mắt.',
    },
    note: 'Mọi thứ trong gói Miễn phí đã dùng được ngay hôm nay. Bạn sẽ mua Premium trong ứng dụng iPhone / Android và mở khóa trên web với cùng tài khoản.',
  },
  faq: {
    kicker: 'Hỏi đáp',
    title: ['Câu hỏi', 'thường gặp'],
    lead: 'Không thấy điều bạn cần? Hãy viết cho chúng tôi, một người thật sẽ trả lời bằng tiếng Anh hoặc tiếng Việt.',
    contact: 'Liên hệ hỗ trợ',
    items: [
      {
        q: 'Solo Tube có thật sự miễn phí không?',
        a: 'Có. Xem video và clip với phụ đề tiếng Anh và tiếng Việt là miễn phí, không cần thẻ thanh toán. Solo Tube không chèn quảng cáo của riêng mình; vì video phát trong trình phát của YouTube, một số video vẫn có thể hiện quảng cáo của YouTube. Tài khoản miễn phí có 20 lượt tra từ mỗi ngày; Premium, mở cùng lúc với ứng dụng, sẽ bỏ các giới hạn này.',
      },
      {
        q: 'Tôi có cần tài khoản không?',
        a: 'Không. Bạn có thể mở Solo Tube và xem ngay; từ đã lưu, chuỗi ngày học và tiến độ được giữ trong trình duyệt này. Khi đăng nhập (mở cùng ứng dụng), mọi thứ sẽ đồng bộ giữa điện thoại, máy tính bảng và máy tính.',
      },
      {
        q: 'Video lấy từ đâu?',
        a: 'Từ các video công khai trên YouTube, phát qua trình phát nhúng chính thức của YouTube. Solo Tube không tải xuống hay lưu trữ lại video, nên lượt xem và doanh thu quảng cáo vẫn thuộc về nhà sáng tạo. Solo Tube chỉ thêm phụ đề, bản dịch và công cụ học quanh trình phát.',
      },
      {
        q: 'Bản dịch tiếng Việt có tốt không?',
        a: 'Giọng nói tiếng Anh của mỗi video được chuyển thành văn bản, từng câu được căn khớp thời gian, dịch sang tiếng Việt bằng AI rồi kiểm tra tự động để không sót hay lệch câu. Bản dịch theo nghĩa cả câu chứ không dịch từng chữ. Nếu thấy lỗi, bạn có thể báo ngay trong trình phát để chúng tôi sửa.',
      },
      {
        q: 'Tôi nên bắt đầu ở trình độ nào?',
        a: 'Hãy bắt đầu với video có nhãn “Vừa sức bạn”: bạn đã biết khoảng 90% số từ, nên vừa theo kịp vừa học được điều mới. Nếu thấy quá dễ hoặc quá khó, hãy đổi trình độ trong Cài đặt, video gợi ý sẽ đổi theo.',
      },
      {
        q: 'Khi nào có ứng dụng iPhone và Android?',
        a: 'Ứng dụng đang được hoàn thiện, có clip xem offline và nhắc học mỗi ngày. Để lại email, chúng tôi sẽ gửi đúng một thư vào ngày ra mắt. Mọi thứ bạn học trên web hôm nay sẽ được giữ lại khi đăng nhập vào ứng dụng.',
      },
    ],
  },
  download: {
    title: 'Mang Solo Tube theo bên mình',
    body: 'Ứng dụng iPhone và Android sắp ra mắt, có clip xem offline và nhắc học mỗi ngày. Từ vựng của bạn đồng bộ ở mọi nơi, và Premium mở vào ngày ra mắt.',
    soon: 'Sắp ra mắt',
    appStore: 'App Store',
    googlePlay: 'Google Play',
    onAppStore: 'Tải về trên',
    onGooglePlay: 'Tải về trên',
    once: 'Chỉ một email vào ngày ra mắt. Ngoài ra không gửi gì thêm.',
    phoneAlt: 'Solo Tube trên điện thoại',
    clipsAlt: 'Màn hình Clip của Solo Tube trên điện thoại, có phụ đề tiếng Anh và tiếng Việt',
  },
  notify: {
    label: 'Địa chỉ email',
    placeholder: 'ban@email.com',
    submit: 'Báo cho tôi khi ra mắt',
    sending: 'Đang gửi…',
    done: 'Cảm ơn bạn! Chúng tôi sẽ gửi đúng một email vào ngày ra mắt.',
    invalid: 'Vui lòng nhập địa chỉ email hợp lệ.',
    failed: 'Chưa gửi được. Bạn thử lại sau một chút nhé.',
    preview: 'Đây là trang xem trước nên email của bạn chưa được gửi. Đăng ký sẽ mở trên trang chính thức.',
  },
  footer: {
    tagline: 'Học tiếng Anh từ video thật với phụ đề tiếng Anh và tiếng Việt.',
    product: 'Sản phẩm',
    support: 'Hỗ trợ',
    legal: 'Pháp lý',
    links: {
      features: 'Tính năng',
      pricing: 'Bảng giá',
      faq: 'Hỏi đáp',
      open: 'Mở Solo Tube',
      help: 'Trung tâm trợ giúp',
      contact: 'Liên hệ hỗ trợ',
      deleteAccount: 'Xóa tài khoản',
      privacy: 'Chính sách quyền riêng tư',
      terms: 'Điều khoản sử dụng',
    },
    rights: '© 2026 Solo Tube',
    disclaimer: 'YouTube là nhãn hiệu của Google LLC. Solo Tube là ứng dụng độc lập, không liên kết với và không được YouTube hay Google bảo trợ.',
    inEnglish: '\u00a0(tiếng\u00a0Anh)',
  },
  shot: {
    paused: 'Đã tạm dừng',
    pausedHint: '— đóng thẻ để xem tiếp',
    prev: 'Câu trước',
    next: 'Câu sau',
    loop: 'Lặp câu',
    autoPause: 'Tự dừng',
    sentence: 'Câu {n} / {total}',
    saveWord: 'Lưu từ',
    aiExplain: 'AI giải thích',
    tip: 'Mẹo phát âm',
    slow: 'Chậm',
    alsoAt: 'Cũng xuất hiện ở 0:07',
    lookupsLeft: 'Còn 17/20 lượt tra hôm nay',
    plural: 'số nhiều của',
    play: 'Phát',
    noun: 'danh từ',
    listen: { us: 'Nghe giọng Mỹ đọc {word}', uk: 'Nghe giọng Anh đọc {word}', slow: 'Nghe đọc chậm {word}' },
    levelWord: 'Từ {level}',
    challenge: 'Hơi thử thách',
    follow: 'Theo dõi',
    channelMeta: '1 video · 4 clip trên Solo Tube',
    clips: {
      chips: ['Cho bạn', 'Vừa sức bạn', 'Đang theo dõi', 'Khoa học'],
      words: '6 từ',
      saved: 'Đã lưu',
      share: 'Chia sẻ',
      next: 'TIẾP THEO · vuốt lên',
      tabs: ['Trang chủ', 'Clip', 'Từ vựng', 'Thư viện'],
    },
  },
};

export const copy: Record<Locale, Landing> = { en, vi };

/** Path of the landing page in a language. */
export function homePath(locale: Locale): string {
  return locale === 'vi' ? '/vi' : '/';
}

/**
 * Link to a section of the landing page. Absolute (/#faq, /vi#faq) so it works from every
 * page; on the landing page itself the browser treats it as an in-page jump.
 */
export function sectionHref(locale: Locale, id: string): string {
  return `${locale === 'vi' ? '/vi' : '/'}#${id}`;
}

/** Replaces {name} placeholders in a copy string. */
export function fill(template: string, values: Record<string, string | number>): string {
  return template.replace(/\{(\w+)\}/g, (m, k: string) => (k in values ? String(values[k]) : m));
}
