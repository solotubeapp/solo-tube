'use client';

import { Icon, type IconName } from '@solotube/ui';
import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from 'react';

export interface ToastMessage {
  text: string;
  icon?: IconName;
  action?: { label: string; run: () => void };
}

const ToastContext = createContext<(t: ToastMessage) => void>(() => {});

/** One toast at a time, bottom left, for 4 s (announced politely to screen readers). */
export function ToastProvider({ children }: { children: ReactNode }) {
  const [toast, setToast] = useState<(ToastMessage & { id: number }) | null>(null);
  const seq = useRef(0);
  const show = useCallback((t: ToastMessage) => setToast({ ...t, id: ++seq.current }), []);
  useEffect(() => {
    if (!toast) return;
    const timer = setTimeout(() => setToast(null), 4000);
    return () => clearTimeout(timer);
  }, [toast]);
  return (
    <ToastContext.Provider value={show}>
      {children}
      <div aria-live="polite" role="status" className="sr-live">
        {toast && (
          <div className="toast" key={toast.id}>
            {toast.icon && <Icon name={toast.icon} size={20} />}
            <span className="grow" style={{ fontSize: 14, fontWeight: 600 }}>
              {toast.text}
            </span>
            {toast.action && (
              <button
                type="button"
                className="btn sm"
                style={{ background: '#FAFAFA', color: '#212121' }}
                onClick={() => {
                  toast.action!.run();
                  setToast(null);
                }}
              >
                {toast.action.label}
              </button>
            )}
          </div>
        )}
      </div>
    </ToastContext.Provider>
  );
}

export const useToast = () => useContext(ToastContext);
