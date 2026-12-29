// Auto-hiding tablet dock for the rack display.
// Double-tap the bottom edge to reveal it.
(function () {
  const EDGE = 56;
  const DOUBLE_TAP_MS = 450;
  const HIDE_MS = 4000;

  function mount(dock) {
    if (!dock || dock.dataset.dockReady) return;
    dock.dataset.dockReady = "1";

    const root = dock.getRootNode();
    const css = `
      .rack-dock {
        position: fixed !important; left: 50% !important; right: auto !important; bottom: 12px !important;
        z-index: 2147483001 !important; display: flex !important; justify-content: center; gap: 4px;
        width: min(860px, calc(100vw - 24px)) !important; height: 72px !important; padding: 6px !important;
        box-sizing: border-box; border-radius: 22px !important;
        background: #0e1318 !important; border: 1px solid rgba(196,214,206,.2) !important;
        box-shadow: 0 14px 40px rgba(0,0,0,.55);
        transform: translate(-50%, calc(100% + 24px)); opacity: 0; pointer-events: none;
        transition: transform .22s ease, opacity .22s ease;
      }
      .rack-dock.open { transform: translate(-50%, 0); opacity: 1; pointer-events: auto; }
      .rack-dock-edge {
        position: fixed; left: 0; right: 0; bottom: 0; height: 28px; z-index: 2147483000; cursor: pointer;
        touch-action: none; background: transparent;
      }
      .rack-dock-edge::after {
        content: ""; position: absolute; left: 50%; bottom: 5px; width: 120px; height: 5px;
        margin-left: -60px; border-radius: 99px; background: rgba(200, 215, 208, .45);
      }
      .rack-dock.open + .rack-dock-edge { display: none; }
    `;
    if (root instanceof ShadowRoot) {
      // Constructed sheets still apply on pages with a strict style policy.
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(css);
      root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet];
    } else {
      const style = document.createElement("style");
      style.textContent = css;
      document.head.appendChild(style);
    }
    const inside = (e) => e.composedPath().includes(dock);

    dock.classList.add("rack-dock");
    const edge = document.createElement("div");
    edge.className = "rack-dock-edge";
    edge.setAttribute("aria-hidden", "true");
    dock.after(edge);

    let lastTap = 0;
    let timer = 0;
    let swallowUntil = 0;
    function hide() {
      clearTimeout(timer);
      dock.classList.remove("open");
    }
    function show() {
      dock.classList.add("open");
      clearTimeout(timer);
      timer = setTimeout(hide, HIDE_MS);
    }
    function tap(e) {
      if (dock.classList.contains("open")) {
        if (inside(e)) show();
        else hide();
        return;
      }
      if (e.clientY < window.innerHeight - EDGE) {
        lastTap = 0;
        return;
      }
      const now = Date.now();
      if (now - lastTap < DOUBLE_TAP_MS) {
        lastTap = 0;
        swallowUntil = now + 600;
        show();
      } else {
        lastTap = now;
      }
    }
    document.addEventListener("pointerdown", tap, true);
    // Keep the revealing taps from also pressing whatever is underneath.
    document.addEventListener("click", (e) => {
      if (e.composedPath().includes(edge) || (Date.now() < swallowUntil && !inside(e))) {
        e.preventDefault();
        e.stopPropagation();
      }
    }, true);
    edge.addEventListener("click", (e) => e.preventDefault());
    dock.addEventListener("click", (e) => {
      if (e.target.closest("a, button")) setTimeout(hide, 150);
    });
    window.addEventListener("blur", hide);
  }

  window.rackDock = mount;
  if (window.rackDockManual) return;
  const existing = document.getElementById("nav") || document.getElementById("rackNav");
  if (existing) mount(existing);
})();
