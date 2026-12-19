import type { CSSProperties } from 'react';
import { ICON_PATHS, type IconName } from './icon-paths';

export type { IconName };

export interface IconProps {
  name: IconName;
  size?: number;
  strokeWidth?: number;
  className?: string;
  style?: CSSProperties;
}

/**
 * One icon of the design's 24 px stroke set. Icons are decorative: the button or link
 * that holds one carries the accessible name (aria-label), so the svg is hidden.
 */
export function Icon({ name, size = 20, strokeWidth = 2, className, style }: IconProps) {
  return (
    <svg
      className={className ? `ic ${className}` : 'ic'}
      style={style}
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={strokeWidth}
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
      focusable="false"
      // Paths are compile-time constants from icon-paths.ts, never user data.
      dangerouslySetInnerHTML={{ __html: ICON_PATHS[name] }}
    />
  );
}
