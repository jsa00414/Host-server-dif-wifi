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
      .rack-dock > a, .rack-dock > button {
        flex: 1; max-width: 170px; min-width: 0; min-height: 0; margin: 0; padding: 0; border: 0; border-radius: 16px;
        box-sizing: border-box; background: transparent; color: #93a69d; text-decoration: none; cursor: pointer;
        font: 400 13.6px/normal "Segoe UI", system-ui, sans-serif; touch-action: manipulation;
        -webkit-tap-highlight-color: transparent; user-select: none;
        display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 4px;
      }
      .rack-dock > a:active, .rack-dock > button:active { filter: brightness(1.25); }
      .rack-dock svg { width: 26px; height: 26px; flex: none; stroke: currentColor; fill: none; stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round; }
      .rack-dock > .on { background: rgba(61,222,160,.14); color: #3ddea0; }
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
      if (e.composedPath().includes(edge) || Date.now() < swallowUntil) {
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

  const rect = (x, y, w, h) => ["rect", { x, y, width: w, height: h, rx: 1.5 }];
  const path = (d) => ["path", { d }];
  const items = [
    ["tablet", "Home", "/rack", [path("M3 11l9-8 9 8v9a1 1 0 0 1-1 1h-5v-6H9v6H4a1 1 0 0 1-1-1z")]],
    ["machines", "Machines", "/rack?view=machines", [rect(3, 4, 18, 6), rect(3, 14, 18, 6)]],
    ["viewer", "Viewer", "/rack?view=viewer", [rect(3, 4, 18, 12), path("M8 20h8M12 16v4")]],
    ["proxmox", "Proxmox", "/rack?view=proxmox", [path("M12 3l9 5-9 5-9-5 9-5zM3 13l9 5 9-5")]],
    ["manager", "Manager", "/rack?view=manager", [rect(3, 3, 7, 7), rect(14, 3, 7, 7), rect(3, 14, 7, 7), rect(14, 14, 7, 7)]],
  ];

  // Build the same dock on pages outside the rack console.
  function build(active, base) {
    if (document.querySelector("rack-kiosk-dock")) return;
    const host = document.createElement("rack-kiosk-dock");
    const root = host.attachShadow({ mode: "open" });
    const reset = new CSSStyleSheet();
    reset.replaceSync(":host { all: initial; }");
    root.adoptedStyleSheets = [reset];

    const dock = document.createElement("nav");
    dock.setAttribute("aria-label", "Rack navigation");
    const svgNs = "http://www.w3.org/2000/svg";
    for (const [key, label, href, shapes] of items) {
      const link = document.createElement("a");
      link.href = base + href;
      if (key === active) link.className = "on";
      const svg = document.createElementNS(svgNs, "svg");
      svg.setAttribute("viewBox", "0 0 24 24");
      for (const [tag, attrs] of shapes) {
        const shape = document.createElementNS(svgNs, tag);
        for (const [name, value] of Object.entries(attrs)) shape.setAttribute(name, value);
        svg.appendChild(shape);
      }
      link.append(svg, label);
      link.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        dock.classList.remove("open");
        if (key === "manager" && active === "manager") return;
        location.href = link.href;
      });
      dock.appendChild(link);
    }
    root.appendChild(dock);

    const attach = () => { if (!host.isConnected) document.documentElement.appendChild(host); };
    attach();
    setInterval(attach, 2000);
    mount(dock);
  }

  window.rackDock = mount;
  window.rackDockBuild = build;
  if (window.rackDockManual) return;
  const nav = document.getElementById("nav");
  const placeholder = document.getElementById("rackNav");
  if (placeholder) {
    placeholder.remove();
    build(placeholder.dataset.active || "tablet", placeholder.dataset.base || "");
  } else if (nav) {
    mount(nav);
  }
})();
