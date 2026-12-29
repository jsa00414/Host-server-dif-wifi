// Add the rack dock to pages outside the portal so the kiosk can always go home.
(function () {
  if (window.top !== window || !document.documentElement) return;
  if (!(document instanceof HTMLDocument)) return;

  const active = location.origin === "https://portal.vpstruelord.com" ? "manager" : "tablet";
  window.rackDockBuild(active, "https://rack.internal");

  // Keep links that ask for a new window inside the kiosk window.
  document.addEventListener("click", (e) => {
    const link = e.composedPath().find((n) => n instanceof HTMLAnchorElement);
    if (link && link.target && link.target !== "_self") link.target = "_self";
  }, true);
})();
