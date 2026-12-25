// One of theme.json's backgrounds behind a page, which bends and lights up around the pointer (README.md).
//
//   <script src="/look/background.js" defer></script>
//
// Adds one fixed canvas behind the page, and data-background="<name>" on <html> for the page's own style. Setting `hidden`
// on the canvas stops both, taking it off starts them again. It touches nothing else. Its files are next to it. ?bg=<name> in the page's
// address picks a background. Under prefers-reduced-motion it is a still picture.
(() => {
  "use strict";
  const base = new URL(".", document.currentScript.src);
  const TICK = 1000 / 15;
  const REACH = 34; // how far around the pointer it reacts, in art pixels
  const RIPPLE_MS = 1100;
  // The same ordered dither as the pictures (draw.py), so the light has no smooth edge.
  const BAYER = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map((v) => (v + 0.5) / 16);

  const canvas = document.createElement("canvas");
  canvas.setAttribute("aria-hidden", "true");
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  const pointer = { x: 0, y: 0, tx: 0, ty: 0, power: 0, seen: -Infinity, inside: false };
  let ripples = [];
  let theme, scene, context, output, target, view;
  let frames = [];
  const numbers = new Map(), colours = new Uint32Array(256);
  let timer = 0;

  function pick(backgrounds) {
    const wanted = new URLSearchParams(location.search).get("bg");
    if (Object.hasOwn(backgrounds, wanted ?? "")) return wanted;
    const names = Object.keys(backgrounds);
    let left = Math.random() * names.reduce((sum, name) => sum + backgrounds[name].weight, 0);
    return names.find((name) => (left -= backgrounds[name].weight) < 0) ?? names[0];
  }

  async function picture(path) {
    const image = new Image();
    image.src = new URL(path, base);
    await image.decode();
    return image;
  }

  // One frame, a number in `colours` for each pixel: a picture has at most 128, so a long one stays small in memory.
  function read(image, index) {
    const copy = document.createElement("canvas");
    copy.width = theme.width;
    copy.height = theme.height;
    const c = copy.getContext("2d", { willReadFrequently: true });
    c.drawImage(image, 0, -index * theme.height);
    const pixels = new Uint32Array(c.getImageData(0, 0, theme.width, theme.height).data.buffer);
    return Uint8Array.from(pixels, (pixel) => {
      let number = numbers.get(pixel);
      if (number === undefined) {
        number = numbers.size;
        numbers.set(pixel, number);
        colours[number] = pixel;
      }
      return number;
    });
  }

  // Whole CSS pixels for each art pixel, 4 or as many as cover the window, and the part of the picture it shows.
  function resize() {
    const { width, height } = theme;
    const scale = Math.max(4, Math.ceil(innerWidth / width), Math.ceil(innerHeight / height));
    const left = Math.round((innerWidth - width * scale) / 2);
    const top = Math.round((innerHeight - height * scale) / 2);
    Object.assign(canvas.style, { left: `${left}px`, top: `${top}px`, width: `${width * scale}px`, height: `${height * scale}px` });
    view = {
      scale, left, top,
      x0: Math.max(0, Math.floor(-left / scale)), x1: Math.min(width, Math.ceil((innerWidth - left) / scale)),
      y0: Math.max(0, Math.floor(-top / scale)), y1: Math.min(height, Math.ceil((innerHeight - top) / scale)),
    };
    draw(performance.now());
  }

  function lit(pixel, gain) {
    const r = Math.min(255, (pixel & 255) * gain);
    const g = Math.min(255, ((pixel >> 8) & 255) * gain);
    const b = Math.min(255, ((pixel >> 16) & 255) * gain);
    return (255 << 24) | (b << 16) | (g << 8) | r;
  }

  // Redraws the pixels around (cx, cy) up to `reach`: change(distance) is how far a pixel is taken from, and its light.
  function disturb(source, cx, cy, reach, change) {
    const { width, height } = theme;
    const x1 = Math.min(view.x1, Math.ceil(cx + reach)), y1 = Math.min(view.y1, Math.ceil(cy + reach));
    for (let y = Math.max(view.y0, Math.floor(cy - reach)); y < y1; y++) {
      for (let x = Math.max(view.x0, Math.floor(cx - reach)); x < x1; x++) {
        const dx = x - cx, dy = y - cy, distance = Math.hypot(dx, dy);
        if (distance >= reach) continue;
        const [shift, light] = change(distance);
        if (!shift && !light) continue;
        const far = distance ? shift / distance : 0;
        const sx = Math.min(width - 1, Math.max(0, Math.round(x + dx * far)));
        const sy = Math.min(height - 1, Math.max(0, Math.round(y + dy * far)));
        // Light in three steps, dithered between them.
        const step = Math.floor(light * 3 + BAYER[(y & 3) * 4 + (x & 3)]) / 3;
        const pixel = colours[source[sy * width + sx]];
        target[y * width + x] = step > 0 ? lit(pixel, 1 + step) : pixel;
      }
    }
  }

  function draw(now) {
    if (!frames.length) return;
    const moving = !still.matches;
    const index = moving ? Math.floor(now / (scene.frameMs ?? theme.frameMs)) % frames.length : 0;
    const source = frames[index];
    for (let i = 0; i < source.length; i++) target[i] = colours[source[i]];
    if (moving) {
      pointer.x += (pointer.tx - pointer.x) * 0.45;
      pointer.y += (pointer.ty - pointer.y) * 0.45;
      // It fades when the pointer rests or leaves.
      const awake = pointer.inside && now - pointer.seen < 2500 ? 1 : 0;
      pointer.power += (awake - pointer.power) * (awake ? 0.3 : 0.08);
      if (pointer.power > 0.02) {
        disturb(source, pointer.x, pointer.y, REACH, (distance) => {
          const near = (1 - distance / REACH) ** 2 * pointer.power;
          return [near * 16 * scene.bend, near * 1.6 * scene.glow];
        });
      }
      ripples = ripples.filter((ripple) => now - ripple.at < RIPPLE_MS);
      for (const ripple of ripples) {
        const age = Math.max(0, (now - ripple.at) / RIPPLE_MS);
        const radius = age * 85;
        disturb(source, ripple.x, ripple.y, radius + 9, (distance) => {
          const ring = Math.max(0, 1 - Math.abs(distance - radius) / 9) * (1 - age);
          return [ring * -6, ring * 0.9];
        });
      }
    }
    context.putImageData(output, 0, 0, view.x0, view.y0, view.x1 - view.x0, view.y1 - view.y0);
  }

  function schedule() {
    clearInterval(timer);
    timer = 0;
    if (!frames.length) return;
    document.documentElement.toggleAttribute("data-background", !canvas.hidden);
    if (canvas.hidden) return;
    document.documentElement.dataset.background = canvas.dataset.background;
    draw(performance.now());
    if (!still.matches && !document.hidden) timer = setInterval(() => draw(performance.now()), TICK);
  }

  function follow(event) {
    if (!view) return;
    pointer.tx = (event.clientX - view.left) / view.scale;
    pointer.ty = (event.clientY - view.top) / view.scale;
    if (pointer.power < 0.05) [pointer.x, pointer.y] = [pointer.tx, pointer.ty];
    pointer.seen = performance.now();
    pointer.inside = true;
  }

  async function start() {
    theme = await (await fetch(new URL("theme.json", base))).json();
    const name = pick(theme.background);
    scene = theme.background[name];
    canvas.dataset.background = name;
    canvas.width = theme.width;
    canvas.height = theme.height;
    Object.assign(canvas.style, { position: "fixed", zIndex: "-1", pointerEvents: "none", imageRendering: "pixelated", maxWidth: "none" });
    context = canvas.getContext("2d");
    output = context.createImageData(theme.width, theme.height);
    target = new Uint32Array(output.data.buffer);
    // The still picture is small, so it is there at once.
    frames = [read(await picture(`still/background/${name}.png`), 0)];
    resize();
    document.body.prepend(canvas);
    new MutationObserver(schedule).observe(canvas, { attributeFilter: ["hidden"] });
    schedule();
    addEventListener("resize", resize);
    addEventListener("pointermove", follow, { passive: true });
    addEventListener("pointerdown", (event) => {
      follow(event);
      ripples = [...ripples.slice(-3), { x: pointer.tx, y: pointer.ty, at: performance.now() }];
    }, { passive: true });
    document.documentElement.addEventListener("pointerleave", () => (pointer.inside = false));
    document.addEventListener("visibilitychange", schedule);
    still.addEventListener("change", () => (animate(name), schedule()));
    await animate(name);
  }

  async function animate(name) {
    if (still.matches || frames.length > 1) return;
    let strip;
    // One at a time, so the page stays quick.
    const all = [];
    for (let i = 0; i < scene.frames; i++) {
      if (i % theme.strip === 0) strip = await picture(`strip/${name}-${i / theme.strip}.webp`);
      all.push(read(strip, i % theme.strip));
      await new Promise((done) => setTimeout(done));
    }
    frames = all;
    schedule();
  }

  start().catch((error) => console.warn("background:", error));
})();
