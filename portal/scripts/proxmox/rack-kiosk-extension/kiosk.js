// Add the rack dock to pages outside the portal so the kiosk can always go home.
(function () {
  if (window.top !== window || !document.documentElement) return;
  if (!(document instanceof HTMLDocument)) return;

  const portal = "https://portal.vpstruelord.com";
  const links = [
    ["Home", "/rack"],
    ["Machines", "/rack?view=machines"],
    ["Viewer", "/rack?view=viewer"],
    ["Tablet", "/rack?view=tablet"],
    ["Proxmox", "/rack?view=proxmox"],
    ["Manager", "/"],
  ];

  const host = document.createElement("rack-kiosk-dock");
  const root = host.attachShadow({ mode: "open" });
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(`
    :host { all: initial; }
    a, button {
      flex: 1; max-width: 150px; display: flex; align-items: center; justify-content: center;
      margin: 0; padding: 0; border: 0; border-radius: 14px; background: transparent;
      text-decoration: none; font: 600 16px system-ui, sans-serif; color: #c4d6ce; cursor: pointer;
      -webkit-tap-highlight-color: transparent;
    }
    a:active, button:active { background: rgba(196, 214, 206, .14); }
  `);
  root.adoptedStyleSheets = [sheet];

  const dock = document.createElement("nav");
  dock.setAttribute("aria-label", "Rack navigation");
  const back = document.createElement("button");
  back.type = "button";
  back.textContent = "‹ Back";
  back.addEventListener("click", () => {
    if (history.length > 1) history.back();
    else location.href = portal + "/rack?view=tablet";
  });
  dock.appendChild(back);
  for (const [label, path] of links) {
    const link = document.createElement("a");
    link.href = portal + path;
    link.textContent = label;
    link.addEventListener("click", (e) => {
      e.preventDefault();
      e.stopPropagation();
      location.href = portal + path;
      setTimeout(() => dock.classList.remove("open"), 150);
    });
    dock.appendChild(link);
  }
  root.appendChild(dock);

  function attach() {
    if (!host.isConnected) document.documentElement.appendChild(host);
  }
  attach();
  setInterval(attach, 2000);
  window.rackDock(dock);

  // Keep links that ask for a new window inside the kiosk window.
  document.addEventListener("click", (e) => {
    const link = e.composedPath().find((n) => n instanceof HTMLAnchorElement);
    if (link && link.target && link.target !== "_self") link.target = "_self";
  }, true);
})();
