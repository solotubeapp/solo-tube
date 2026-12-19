'use client';

import { Icon, Logo } from '@solotube/ui';
import Link from 'next/link';
import { useMemo, useState } from 'react';
import { useHref, useT } from '@/i18n';
import type { Library } from '@/lib/data/library';
import { fitOf, type Level } from '@/lib/level';
import { continueWatching, dueCount, FREE, minutesToday, streak, type LearnerState } from '@/lib/store/learner';
import { useLearner } from '@/lib/store/store';
import { useClock } from '@/lib/hooks/use-clock';
import { ClipCard, VideoCard } from '@/components/cards/Cards';
import { watchedShare } from '@/components/library/library-logic';
import { AppShell } from '@/components/shell/AppShell';
import { LevelDialog } from './LevelDialog';
import { chipKey, clipShelf, filterVideos, homeChips, recommended, type HomeChip } from './home-logic';
import h from './Home.module.css';

/** Progress ring for today's goal (minutes watched of 15). */
export function GoalRing({ minutes, goal, size = 48 }: { minutes: number; goal: number; size?: number }) {
  const t = useT();
  const r = 20;
  const c = 2 * Math.PI * r;
  const pct = Math.min(1, minutes / goal);
  return (
    <svg className={h.ring} viewBox="0 0 48 48" width={size} height={size} aria-hidden="true" style={{ width: size, height: size }}>
      <circle cx="24" cy="24" r={r} fill="none" stroke="var(--s3)" strokeWidth="5" />
      <circle
        cx="24"
        cy="24"
        r={r}
        fill="none"
        stroke="#21CA59"
        strokeWidth="5"
        strokeLinecap="round"
        strokeDasharray={`${c * pct} ${c}`}
        transform="rotate(-90 24 24)"
      />
      <text x="24" y="25" textAnchor="middle" fontSize="13" fontWeight="700" fill="currentColor">
        {minutes}
      </text>
      <text x="24" y="33.5" textAnchor="middle" fontSize="8" fontWeight="600" fill="currentColor" opacity="0.7">
        {t.home.ringUnit}
      </text>
    </svg>
  );
}

const selectState = (s: LearnerState) => s;
const suits = (cefr: string, level: Level) => ['easy', 'fit'].includes(fitOf(cefr, level));

function LearnBar({ onPickLevel }: { onPickLevel: () => void }) {
  const t = useT();
  const href = useHref();
  const s = useLearner(selectState);
  const now = useClock();
  const min = minutesToday(s, now);
  const days = streak(s, now);
  const due = dueCount(s, now);
  const saved = s.words.length;
  return (
    <div className={h.learnbar}>
      <GoalRing minutes={min} goal={FREE.dailyGoalMin} />
      <div className={`${h.kpi} ${h.lbGoal}`}>
        <div className={h.n}>{t.home.goal(min, FREE.dailyGoalMin)}</div>
        <div className={h.l}>{t.home.goalLabel(Math.max(0, FREE.dailyGoalMin - min))}</div>
      </div>
      <div className={`${h.vsep} ${h.lbStreak}`} />
      <div className={`row ${h.lbStreak}`} style={{ gap: 12 }}>
        <span className={h.flame}>
          <Icon name="flame" size={24} />
        </span>
        <div className={h.kpi}>
          <div className={h.n}>{days > 0 ? t.home.streakTitle(days) : t.home.streakNone}</div>
          <div className={h.l}>{t.home.streakLabel}</div>
        </div>
      </div>
      <div className={`${h.vsep} ${h.lbLevel}`} />
      <button type="button" className={`row ${h.lbLevel}`} style={{ gap: 12, textAlign: 'left' }} onClick={onPickLevel}>
        <span className="lvl" style={{ height: 28, fontSize: 14, padding: '0 10px' }}>
          {s.settings.level}
        </span>
        <span className={h.kpi}>
          <span className={h.n} style={{ display: 'block' }}>
            {t.home.yourLevel}
          </span>
          <span className={h.l}>{t.home.levelHint}</span>
        </span>
      </button>
      <span className="grow" />
      <div className={`${h.kpi} ${h.lbHideM}`} style={{ textAlign: 'right' }}>
        <div className={h.n}>{due > 0 ? t.home.wordsDue(due) : saved > 0 ? t.home.wordsDone : t.home.wordsNone}</div>
        <div className={h.l}>{due > 0 ? t.home.wordsMinutes(Math.max(1, Math.round(due / 3))) : saved > 0 ? t.home.wordsSaved(saved) : t.home.wordsHint}</div>
      </div>
      {due > 0 && (
        <Link href={href('/words')} className="btn primary">
          <Icon name="cards" size={17} />
          {t.home.review}
        </Link>
      )}
    </div>
  );
}

function chipLabel(c: HomeChip, t: ReturnType<typeof useT>): string {
  if (c.kind === 'topic') return t.home.topicNames[c.slug]!;
  return t.home.chips[c.kind === 'short' ? 'underTen' : c.kind];
}

export function Home({ library }: { library: Library }) {
  const t = useT();
  const href = useHref();
  const level = useLearner((s) => s.settings.level);
  const levelPicked = useLearner((s) => s.settings.levelPicked);
  const follows = useLearner((s) => s.follows);
  const progress = useLearner((s) => s.progress);
  const wordsCount = useLearner((s) => s.words.length);
  const [chip, setChip] = useState<HomeChip>({ kind: 'all' });
  const [pickLevel, setPickLevel] = useState(false);

  const byId = useMemo(() => new Map(library.videos.map((v) => [v.id, v])), [library.videos]);
  const chips = useMemo(() => homeChips(library.videos), [library.videos]);
  const cont = useMemo(
    () =>
      continueWatching({ progress })
        .filter((x) => byId.has(x.id))
        .slice(0, 4),
    [progress, byId],
  );
  const active = cont.length > 0 || wordsCount > 0 || levelPicked;
  const watched = useMemo(() => new Set(Object.keys(progress)), [progress]);
  const recs = useMemo(() => recommended(library.videos, level, watched), [library.videos, level, watched]);
  const clips = clipShelf(library.clips, 4);
  const filtered = chip.kind === 'all' ? null : filterVideos(library.videos, chip, { level, follows });

  const clipsShelf = clips.length > 0 && (
    <>
      <div className={h.sect}>
        <h2 className="h2 row" style={{ gap: 10 }}>
          <Icon name="clips" size={24} />
          {t.home.clips}
          <span className="cap hide-phone" style={{ fontSize: 14, fontWeight: 400 }}>
            · {t.home.clipsNote}
          </span>
        </h2>
        <Link href={href('/clips')} className="btn tonal sm">
          {t.home.openClips}
        </Link>
      </div>
      <div className={`${h.grid} ${h.shelf}`}>
        {clips.map((c) => (
          <ClipCard key={c.id} clip={c} video={byId.get(c.videoId)!} />
        ))}
      </div>
    </>
  );

  return (
    <AppShell active="home" channels={library.channels}>
      <div className={h.page}>
        <div className={h.chips} role="toolbar" aria-label={t.home.topics}>
          {chips.map((c) => (
            <button key={chipKey(c)} type="button" className="chip" aria-pressed={chipKey(c) === chipKey(chip)} onClick={() => setChip(c)}>
              {chipLabel(c, t)}
            </button>
          ))}
        </div>

        {filtered ? (
          filtered.length > 0 ? (
            <div className={h.grid} style={{ marginTop: 16 }}>
              {filtered.map((v) => (
                <VideoCard key={v.id} video={v} phone />
              ))}
            </div>
          ) : (
            <p className={h.empty}>{chip.kind === 'following' ? t.home.emptyFollowing : t.home.empty}</p>
          )
        ) : active ? (
          <>
            <LearnBar onPickLevel={() => setPickLevel(true)} />
            {cont.length > 0 && (
              <>
                <div className={h.sect}>
                  <h2 className="h2">{t.home.continue}</h2>
                  <Link href={href('/history')} className="btn tonal sm">
                    {t.common.viewAll}
                  </Link>
                </div>
                <div className={`${h.grid} ${h.shelf}`}>
                  {cont.map(({ id, p }) => (
                    <VideoCard key={id} video={byId.get(id)!} progress={watchedShare(p, byId.get(id)!)} />
                  ))}
                </div>
              </>
            )}
            <div className={h.sect}>
              {/* "Recommended for B1" only when something suits B1; else the honest title. */}
              <h2 className="h2">{recs.some((v) => suits(v.cefr, level)) ? t.home.recommended(level) : t.home.popular}</h2>
            </div>
            <div className={h.grid}>
              {recs.map((v) => (
                <VideoCard key={v.id} video={v} phone />
              ))}
            </div>
            {clipsShelf}
          </>
        ) : (
          <>
            <div className={h.welcome}>
              <Logo size={52} title={null} />
              <div className={`${h.kpi} grow`}>
                <div className={h.n}>{t.home.welcome}</div>
                <div className={h.l} style={{ fontSize: 13, marginTop: 2 }}>
                  {t.home.welcomeBody}
                </div>
              </div>
              <button type="button" className="btn primary" onClick={() => setPickLevel(true)}>
                {t.home.pickLevel}
              </button>
            </div>
            <div className={h.sect}>
              <h2 className="h2">{t.home.popular}</h2>
            </div>
            <div className={h.grid}>
              {library.videos.map((v) => (
                <VideoCard key={v.id} video={v} phone />
              ))}
            </div>
            {clipsShelf}
          </>
        )}
      </div>
      {pickLevel && <LevelDialog onClose={() => setPickLevel(false)} />}
    </AppShell>
  );
}
