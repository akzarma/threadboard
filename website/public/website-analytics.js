(() => {
  const pages = new Map([['/', '/'], ['/guide', '/guide'], ['/guide.html', '/guide']]);
  const site = new URL(document.querySelector('link[rel="canonical"]').href).origin;
  const key = 'threadboard-website-analytics';
  const enabled = () => {
    try {
      return localStorage.getItem(key) === 'allow' && navigator.globalPrivacyControl !== true;
    } catch {
      return false;
    }
  };
  const control = document.querySelector('[data-website-analytics]');
  if (control) {
    control.disabled = navigator.globalPrivacyControl === true;
    control.checked = enabled();
    control.addEventListener('change', () => {
      try {
        localStorage.setItem(key, control.checked ? 'allow' : 'deny');
      } catch {
        control.checked = false;
      }
    });
  }
  if (location.origin !== site || !pages.has(location.pathname) || !enabled()) return;
  window.va = function () {
    (window.vaq = window.vaq || []).push(arguments);
  };
  window.va('beforeSend', (event) => {
    if (!enabled() || event.type !== 'pageview') return null;
    return { ...event, url: site + pages.get(location.pathname) };
  });
  const script = document.createElement('script');
  script.src = '/_vercel/insights/script.js';
  script.defer = true;
  document.head.append(script);
})();
