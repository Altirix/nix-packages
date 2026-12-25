# pixel-theme

The pixel look of the lab's web pages: a random moving background, a random crab, and the styles of Kanidm's sign-in
page and of [Homepage](https://gethomepage.dev). It has no values of the lab.

The pictures are drawn at build time by `draw.py`, so the repository holds no image files.

| File | Use |
|---|---|
| `theme.json` | Every background and crab, with its weight in the draw. `rare` marks the ones worth seeing. For a background, `bend` and `glow` set how it reacts to the pointer, and `frameMs` how long a frame stays, if not 125 ms. `page` is a CSS filter for the whole page. |
| `draw.py` | Draws them, and writes the nginx configuration that picks one. |
| `background.js` | A page's background that reacts to the pointer and touch. |
| `kanidm.css` | Kanidm's sign-in page, in place of its empty `/pkg/override.css`. |
| `kanidm.conf` | nginx configuration that adds the switch for a plain background to Kanidm's pages. |
| `homepage.css`, `homepage.js` | Homepage's cards, and its switch for a plain background. The script loads `background.js`. |

## Serve it

The package has two nginx files. The theme is then at `/look/` on the site.

```nix
services.nginx = {
  commonHttpConfig = "include ${pixel-theme}/nginx/http.conf;";
  virtualHosts."home.example.org".extraConfig = "include ${pixel-theme}/nginx/server.conf;";
};
```

| Address | What it gives |
|---|---|
| `/look/random/background.css`, `/look/random/crab.png` | A random one, by weight. The stylesheet sets `--look-background`, `--look-still` (for `prefers-reduced-motion`) and maybe `--look-filter` for the page. The browser keeps it for 5 minutes, so it stays the same through the steps of a sign-in. |
| `/look/random/still/crab.png` | The same, without movement, for `prefers-reduced-motion`. |
| `/look/set/<choice>/ui/...` | Sets the cookie `look` to `pixel`, `dark` or `light` for all sites of the parent domain (without the first label), and goes to `/ui/...`. No cookie means `pixel`. |
| `/look/background/<name>.png`, `/look/crab/<name>.png` | One of them. |
| `/look/background.js` | The script below. |

## The script

```html
<script src="/look/background.js" defer></script>
```

It adds one canvas behind the page and puts `data-background="<name>"` on `<html>`. While the canvas has the attribute
`hidden`, for a plain background, it does neither. It picks the background itself, draws 15 times a second and
stops when the tab is hidden. `?bg=<name>` in the page's address picks one, to test. Under `prefers-reduced-motion` it is
a still picture. The page's own background must be transparent.

The sign-in page does not load it. That page takes passwords, so it gets only pictures and CSS: the crab hops when you
type, looks up at the button and shakes its head at a wrong password.

## The switch

Kanidm's page has no place for a switch between the pixel backgrounds and a plain dark or light one, so nginx adds it:

```nix
services.nginx.virtualHosts."auth.example.org" = {
  extraConfig = "include ${pixel-theme}/nginx/kanidm.conf;"; # beside server.conf
  locations."/".extraConfig = ''proxy_set_header Accept-Encoding "";'';
};
```

It is three links. `/look/set/<choice>/ui/...` sets the cookie and goes back to `/ui/...`, the same address with its
query, so a sign-in to an app that has begun goes on. The later steps have no switch: they are answers to a form, which a
link can't come back to.

## Add a picture

1. Write a function in `draw.py` that returns its frames, and add it to `BACKGROUNDS` or `CRABS`.
2. Add it to `theme.json`. The build fails when the two differ.
3. Look at it: `nix build .#pixel-theme`, then open `result/share/pixel-theme/background/<name>.png`.

A sign-in card covers about 90x95 pixels in the middle of a background, and a phone shows about 98x211 around it.

The font is Pragmasevka, from Switchboard, under the [SIL Open Font License](https://openfontlicense.org).
