import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { ImageResponse } from 'next/og';
import { config } from './config';

// Open Graph cards (1200x630) rendered with next/og. Fonts are Inter subsets (Latin +
// Vietnamese) shipped in src/assets/fonts; the logo is the approved SVG, unchanged.

export const OG_SIZE = { width: 1200, height: 630 };

const LOGO_SVG = `<svg viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg"><defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#2A2A2A"/><stop offset="1" stop-color="#0E0E0E"/></linearGradient><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#5CEB93"/><stop offset="1" stop-color="#11963F"/></linearGradient><radialGradient id="r" cx="0.5" cy="0.45" r="0.5"><stop offset="0" stop-color="#21CA59" stop-opacity="0.22"/><stop offset="1" stop-color="#21CA59" stop-opacity="0"/></radialGradient></defs><rect width="100" height="100" rx="22.5" fill="url(#bg)"/><rect width="100" height="100" rx="22.5" fill="url(#r)"/><rect x="0.6" y="0.6" width="98.8" height="98.8" rx="22" fill="none" stroke="#FFFFFF" stroke-opacity="0.10" stroke-width="1.2"/><circle cx="50" cy="50" r="27" fill="none" stroke="url(#g)" stroke-width="7.5"/><rect x="36" y="42.5" width="28" height="6.5" rx="3.25" fill="#FAFAFA"/><rect x="36" y="52.5" width="18" height="6.5" rx="3.25" fill="#F2D06B"/><path d="M30 33 A27 27 0 0 1 44 24" fill="none" stroke="#FFFFFF" stroke-opacity="0.55" stroke-width="2.2" stroke-linecap="round"/></svg>`;
const LOGO_SRC = `data:image/svg+xml;base64,${Buffer.from(LOGO_SVG).toString('base64')}`;

const fontDir = path.join(process.cwd(), 'src/assets/fonts');
interface OgFont {
  name: string;
  data: Buffer;
  weight: 500 | 700 | 800;
  style: 'normal';
}
let fonts: Promise<OgFont[]> | null = null;

function loadFonts() {
  return (fonts ??= Promise.all(
    (
      [
        ['Inter-Medium-subset.ttf', 500],
        ['Inter-Bold-subset.ttf', 700],
        ['Inter-ExtraBold-subset.ttf', 800],
      ] as const
    ).map(async ([file, weight]) => ({ name: 'Inter', data: await readFile(path.join(fontDir, file)), weight, style: 'normal' as const })),
  ));
}

function host(): string {
  try {
    return new URL(config.siteBase).host;
  } catch {
    return 'Solo Tube';
  }
}

export interface OgCardProps {
  eyebrow?: string;
  title: string;
  subtitle?: string;
  badge?: string;
  en?: string;
  vi?: string;
}

/** The shared card: graphite background, logo, big title, optional bilingual caption. */
export async function ogCard({ eyebrow, title, subtitle, badge, en, vi }: OgCardProps): Promise<ImageResponse> {
  const titleSize = title.length > 70 ? 54 : title.length > 40 ? 64 : 76;
  return new ImageResponse(
    <div
      style={{
        width: '100%',
        height: '100%',
        display: 'flex',
        flexDirection: 'column',
        justifyContent: 'space-between',
        padding: '64px 72px',
        background: 'radial-gradient(circle at 88% 8%, rgba(33,202,89,0.22), rgba(33,202,89,0) 45%), linear-gradient(150deg, #262626, #141414)',
        color: '#FAFAFA',
        fontFamily: 'Inter',
      }}
    >
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 18 }}>
          <img src={LOGO_SRC} width={64} height={64} alt="" />
          <span style={{ fontSize: 34, fontWeight: 800, letterSpacing: -0.5 }}>Solo Tube</span>
        </div>
        {badge ? (
          <span
            style={{
              display: 'flex',
              padding: '8px 18px',
              borderRadius: 12,
              background: 'rgba(33,202,89,0.16)',
              color: '#5CEB93',
              fontSize: 28,
              fontWeight: 800,
            }}
          >
            {badge}
          </span>
        ) : null}
      </div>

      <div style={{ display: 'flex', flexDirection: 'column', gap: 18 }}>
        {eyebrow ? <span style={{ fontSize: 26, fontWeight: 700, color: '#B0B0B0' }}>{eyebrow}</span> : null}
        <span style={{ fontSize: titleSize, fontWeight: 800, letterSpacing: -2, lineHeight: 1.08, maxWidth: 1050 }}>{title}</span>
        {subtitle ? <span style={{ fontSize: 30, fontWeight: 500, color: '#B0B0B0' }}>{subtitle}</span> : null}
      </div>

      <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'space-between', gap: 32 }}>
        {en ? (
          <div
            style={{
              display: 'flex',
              flexDirection: 'column',
              gap: 6,
              padding: '18px 24px',
              borderRadius: 18,
              background: 'rgba(0,0,0,0.45)',
              borderLeft: '5px solid #21CA59',
              maxWidth: 860,
            }}
          >
            <span style={{ fontSize: 30, fontWeight: 700 }}>{en}</span>
            {vi ? <span style={{ fontSize: 28, fontWeight: 500, color: '#F2D06B' }}>{vi}</span> : null}
          </div>
        ) : (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
            <div style={{ width: 300, height: 16, borderRadius: 8, background: '#FAFAFA' }} />
            <div style={{ width: 190, height: 16, borderRadius: 8, background: '#F2D06B' }} />
          </div>
        )}
        <span style={{ fontSize: 24, fontWeight: 500, color: '#B0B0B0', whiteSpace: 'nowrap', flexShrink: 0 }}>{host()}</span>
      </div>
    </div>,
    { ...OG_SIZE, fonts: await loadFonts() },
  );
}
