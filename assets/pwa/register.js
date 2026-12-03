/* Registration does not request notifications or intercept requests. */
(() => {
  if (!window.isSecureContext || !("serviceWorker" in navigator)) return;
  window.hwConnectWorker = navigator.serviceWorker.register("/sw.js", {scope:"/"}).catch(error => {
    console.warn("Homelywood Connect service worker:", error.name);
    return null;
  });
})();
