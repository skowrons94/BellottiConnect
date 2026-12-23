import RFB from './core/rfb.js';

const status = document.getElementById('status');
let desktop;

window.startDesktop = (password) => {
  if (desktop) return;
  const url = new URL('rfb', location.href);
  url.protocol = 'ws:';
  desktop = new RFB(document.getElementById('display'), url.href, { credentials: { password } });
  desktop.scaleViewport = true;
  desktop.viewOnly = false;
  desktop.addEventListener('connect', () => {
    status.textContent = 'Desktop connected';
    document.body.dataset.rfbStatus = 'connected';
    desktop.focus();
  });
  desktop.addEventListener('disconnect', () => {
    status.textContent = 'Desktop disconnected.';
    document.body.dataset.rfbStatus = 'disconnected';
  });
  desktop.addEventListener('securityfailure', () => {
    status.textContent = 'Desktop authentication failed.';
  });
};

window.chrome.webview.postMessage('bellotti-viewer-ready');
