// Site Map in Groyp Surfer: stands in for the Chrome WebUI plumbing SiteMapApp.js was written for, so
// that file runs as it does in the Chromium build.
//   chrome.send(name, args)  posts {name, args} to SiteMapController (the "siteMap" message handler)
//   navigator.clipboard      Copy goes through Groyp Surfer: a groyp-sitemap: page isn't a secure
//                            context, so WebKit gives it no clipboard API of its own
//   pxSiteMapTheme(vars, fontFaces, scheme)
//                            sets the --px-* theme variables SiteMap.css reads, from the window's theme
(function () {
  'use strict';

  function post(name, args) {
    try {
      window.webkit.messageHandlers.siteMap.postMessage({name: String(name), args: Array.isArray(args) ? args : []});
    } catch (e) {
      // Not inside Groyp Surfer.
    }
  }

  window.chrome = window.chrome || {};
  window.chrome.send = post;

  try {
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: {
        writeText(text) {
          post('copy', [String(text)]);
          return Promise.resolve();
        },
      },
    });
  } catch (e) {}

  window.pxSiteMapTheme = function (vars, fontFaces, scheme) {
    const style = document.documentElement.style;
    for (const [key, value] of Object.entries(vars || {})) style.setProperty('--px-' + key, String(value));
    if (scheme) style.colorScheme = scheme;
    let faces = document.getElementById('px-fonts');
    if (!faces) {
      faces = document.createElement('style');
      faces.id = 'px-fonts';
      document.head.appendChild(faces);
    }
    faces.textContent = fontFaces || '';
  };
})();
