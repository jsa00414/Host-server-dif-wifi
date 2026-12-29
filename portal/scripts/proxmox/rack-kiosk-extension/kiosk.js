// Add the rack dock to pages outside the portal so the kiosk can always go home.
(function () {
  if (window.top !== window || !document.documentElement) return;
  if (!(document instanceof HTMLDocument)) return;

  window.rackDockBuild("tablet", "https://portal.vpstruelord.com");

  // Keep links that ask for a new window inside the kiosk window.
  document.addEventListener("click", (e) => {
    const link = e.composedPath().find((n) => n instanceof HTMLAnchorElement);
    if (link && link.target && link.target !== "_self") link.target = "_self";
  }, true);
})();
