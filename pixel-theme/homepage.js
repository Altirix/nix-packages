// The homepage's look: the moving pixel background, or a plain dark or light one. A switch at the top changes it.
//
// The choice is the cookie `look` on the parent domain, so the sign-in page has the same one. Without it: pixel.
(() => {
  "use strict";
  const LOOKS = { pixel: "Pixel", dark: "Dark", light: "Light" };
  const base = new URL(".", document.currentScript.src);
  const root = document.documentElement;
  const buttons = {};
  let loaded = false;

  function saved() {
    const value = document.cookie.match(/(?:^|; )look=([a-z]+)/)?.[1];
    return Object.hasOwn(LOOKS, value ?? "") ? value : "pixel";
  }

  function save(look) {
    // home.example.com and auth.example.com share example.com's cookies.
    const parent = location.hostname.split(".").slice(1);
    const domain = parent.length > 1 && !/^[0-9.]+$/.test(location.hostname) ? `; Domain=${parent.join(".")}` : "";
    const secure = location.protocol === "https:" ? "; Secure" : "";
    document.cookie = `look=${look}; Path=/; Max-Age=31536000; SameSite=Lax${domain}${secure}`;
  }

  function show(look) {
    root.dataset.look = look;
    for (const name of Object.keys(LOOKS)) buttons[name].setAttribute("aria-pressed", name === look);
    const canvas = document.querySelector("canvas[data-background]");
    if (canvas) canvas.hidden = look !== "pixel";
    if (look === "pixel" && !loaded) {
      loaded = true;
      const script = document.createElement("script");
      script.src = new URL("background.js", base);
      document.head.append(script);
    }
  }

  const control = document.createElement("div");
  control.id = "look-switch";
  control.setAttribute("role", "group");
  control.setAttribute("aria-label", "Background");
  for (const [name, label] of Object.entries(LOOKS)) {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = label;
    button.addEventListener("click", () => {
      save(name);
      show(name);
    });
    buttons[name] = button;
    control.append(button);
  }

  // Homepage draws its page again when its data arrives, and the canvas comes later than this script.
  function place() {
    if (!control.isConnected) document.getElementById("inner_wrapper")?.append(control);
    const canvas = document.querySelector("canvas[data-background]");
    const hide = root.dataset.look !== "pixel";
    if (canvas && canvas.hidden !== hide) canvas.hidden = hide;
  }

  show(saved());
  place();
  new MutationObserver(place).observe(document.body, { childList: true, subtree: true });
})();
