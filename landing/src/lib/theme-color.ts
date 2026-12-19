/** Browser bar colour for each page theme (the page background). */
export const THEME_COLORS = { dark: '#212121', light: '#ffffff' } as const;

/**
 * Inline script for <body>, after the theme init script: keeps <meta name="theme-color">
 * (the mobile browser bar) in step with the page theme, also when the visitor toggles it.
 * Every such tag is updated, also one React adds to <head> while it hydrates.
 * The theme is the site's own choice (dark by default), not the OS colour scheme.
 */
export const themeColorScript = `(function(){var d=document.documentElement;function s(){var c=d.classList.contains('t-light')?${JSON.stringify(THEME_COLORS.light)}:${JSON.stringify(THEME_COLORS.dark)};document.querySelectorAll('meta[name="theme-color"]').forEach(function(m){if(m.getAttribute('content')!==c)m.setAttribute('content',c)})}s();if(window.MutationObserver){var o=new MutationObserver(s);o.observe(d,{attributes:true,attributeFilter:['class']});o.observe(document.head,{childList:true})}})();`;
