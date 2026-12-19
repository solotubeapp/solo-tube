'use client';

import { Icon } from '@solotube/ui';
import { useT } from '@/i18n';
import { PICKABLE } from '@/lib/level';
import { setSettings } from '@/lib/store/learner';
import { learnerStore, useLearner } from '@/lib/store/store';
import { Dialog } from '@/components/ui/Dialog';

/** "What's your English level?": A2 / B1 / B2 / C1; saved in this browser. */
export function LevelDialog({ onClose }: { onClose: () => void }) {
  const t = useT();
  const level = useLearner((s) => s.settings.level);
  const pick = (l: (typeof PICKABLE)[number]) => {
    learnerStore().update((s) => setSettings(s, { level: l, levelPicked: true }));
    onClose();
  };
  return (
    <Dialog label={t.level.title} onClose={onClose} sheetOnPhone>
      <div className="row" style={{ alignItems: 'flex-start' }}>
        <h2 className="h2 grow">{t.level.title}</h2>
        <button type="button" className="ibtn s" style={{ margin: '-8px -12px 0 0', color: 'var(--t2)' }} aria-label={t.common.close} onClick={onClose}>
          <Icon name="x" size={20} />
        </button>
      </div>
      <p className="muted" style={{ marginTop: 6, fontSize: 14, lineHeight: '20px' }}>
        {t.level.body}
      </p>
      <div role="radiogroup" aria-label={t.level.title} className="col" style={{ gap: 8, marginTop: 20 }}>
        {PICKABLE.map((l) => (
          <button
            key={l}
            type="button"
            role="radio"
            aria-checked={l === level}
            className="row"
            onClick={() => pick(l)}
            style={{
              gap: 14,
              padding: '12px 14px',
              borderRadius: 14,
              background: 'var(--s2)',
              boxShadow: l === level ? 'inset 0 0 0 2px var(--green)' : 'none',
              textAlign: 'left',
            }}
          >
            <span className="lvl" style={{ height: 28, fontSize: 14, padding: '0 10px' }}>
              {l}
            </span>
            <span className="grow">
              <span style={{ display: 'block', fontWeight: 700 }}>{t.level.names[l]}</span>
              <span className="cap" style={{ fontSize: 13 }}>
                {t.level.hints[l]}
              </span>
            </span>
            {l === level && <Icon name="check" size={18} strokeWidth={2.6} style={{ color: 'var(--gt)' }} />}
          </button>
        ))}
      </div>
    </Dialog>
  );
}
