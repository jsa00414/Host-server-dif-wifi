// Store the Plex sign-in handed over by the rack console before Plex starts.
(function () {
  const match = /^#rackplex=([A-Za-z0-9_-]+)$/.exec(location.hash);
  if (!match) return;
  history.replaceState(null, "", location.pathname + location.search);
  try { localStorage.setItem("myPlexAccessToken", match[1]); } catch (_) {}
})();
