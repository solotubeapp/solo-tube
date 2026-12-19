/** Browser bar colour for each page theme (the page background). */
export const THEME_COLORS = { dark: '#212121', light: '#ffffff' } as const;

/**
 * Inline script for <body>, after the theme init script: keeps <meta name="theme-color">
 * (the mobile browser bar) in step with the page theme, also when the visitor toggles it.
 * The theme is the site's own choice (dark by default), not the OS colour scheme.
 */
export const themeColorScript = `(function(){var d=document.documentElement;function s(){var m=document.querySelector('meta[name="theme-color"]');if(m)m.setAttribute('content',d.classList.contains('t-light')?${JSON.stringify(THEME_COLORS.light)}:${JSON.stringify(THEME_COLORS.dark)})}s();if(window.MutationObserver)new MutationObserver(s).observe(d,{attributes:true,attributeFilter:['class']})})();`;
