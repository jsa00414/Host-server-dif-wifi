// Keep the framed router page usable on the rack touchscreen.
// The old keyboard helper shifted the whole page upward, which clipped the
// router header and made the page look like it would not scroll.
(function () {
  if (window.__rackRouterFrame) return;
  window.__rackRouterFrame = true;

  var style = document.createElement("style");
  style.textContent = [
    "html,body{height:100%;overflow:hidden;}",
    ".main-container,.menu-container,.dialog-main,.el-dialog__body{",
    "touch-action:pan-y;-webkit-overflow-scrolling:touch;}",
  ].join("");
  document.documentElement.appendChild(style);

  function scroller(node) {
    while (node && node !== document.body && node !== document.documentElement) {
      var overflow = getComputedStyle(node).overflowY;
      if ((overflow === "auto" || overflow === "scroll" || overflow === "overlay") && node.scrollHeight > node.clientHeight + 1) {
        return node;
      }
      node = node.parentElement;
    }
    return null;
  }

  function reveal(field) {
    if (!field || !field.getBoundingClientRect) return;
    var box = scroller(field);
    if (!box) return;
    var rect = field.getBoundingClientRect();
    // The on-screen keyboard covers the bottom of the display. Keep the
    // focused field in the part of the frame that stays visible.
    var limit = window.innerHeight - 250;
    if (rect.bottom > limit) box.scrollTop += rect.bottom - limit + 18;
    else if (rect.top < 16) box.scrollTop -= 16 - rect.top;
  }

  document.addEventListener("focusin", function (event) {
    var field = event.target;
    if (!field || (field.tagName !== "INPUT" && field.tagName !== "TEXTAREA" && field.tagName !== "SELECT")) return;
    document.body.style.transform = "";
    setTimeout(function () { reveal(field); }, 350);
  });
})();
