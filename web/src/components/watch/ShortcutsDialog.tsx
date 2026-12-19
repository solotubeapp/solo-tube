'use client';

import { Icon } from '@solotube/ui';
import { useT } from '@/i18n';
import { Dialog } from '@/components/ui/Dialog';
import w from './Watch.module.css';

/** Keyboard shortcuts sheet ("?" or the keyboard button at the end of the learning controls). */
export function ShortcutsDialog({ onClose }: { onClose: () => void }) {
  const t = useT();
  const k = t.watch.keys;
  const rows: [string[], string][] = [
    [['Space', 'K'], k.play],
    [['←'], k.prev],
    [['→'], k.next],
    [['R'], k.loop],
    [['A'], k.autoPause],
    [['[', ']'], k.speed],
    [['E'], k.en],
    [['V'], k.vi],
    [['C'], k.subs],
    [['S'], k.save],
    [['Esc'], k.close],
    [['F'], k.full],
    [['T'], k.theater],
    [['M'], k.mute],
    [['?'], k.help],
  ];
  return (
    <Dialog label={t.watch.shortcuts} onClose={onClose} className="wideModal">
      <div className="row">
        <h2 className="grow row" style={{ gap: 10, fontSize: 22, fontWeight: 700 }}>
          <Icon name="keyboard" size={24} />
          {t.watch.shortcuts}
        </h2>
        <button
          type="button"
          className="ibtn"
          style={{ color: 'var(--t2)', marginRight: -8 }}
          aria-label={t.common.closeEsc}
          title={t.common.closeEsc}
          onClick={onClose}
        >
          <Icon name="x" size={20} />
        </button>
      </div>
      <p className="cap" style={{ marginTop: 4, fontSize: 13 }}>
        {t.watch.shortcutsNote}
      </p>
      <div className={w.keys}>
        {rows.map(([keys, label]) => (
          <div key={label} className={w.keyRow}>
            <span className="grow">{label}</span>
            {keys.map((x) => (
              <kbd key={x}>{x}</kbd>
            ))}
          </div>
        ))}
      </div>
    </Dialog>
  );
}
