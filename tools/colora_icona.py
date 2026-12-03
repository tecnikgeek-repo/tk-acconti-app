"""Icone con lo sfondo del colore dell'app (dal 03/12/2026). Uso: python tools/colora_icona.py — parte dalle icone
con sfondo blu scuro create da genera_icona.py e riscrive assets, Android e iPhone. Da lanciare una volta sola."""
import glob, json, os, re, sys
import numpy as np
from PIL import Image

COLORI = {'tk-acconti': (2, 132, 199), 'tk-clienti': (37, 99, 235), 'tk-ftp': (217, 139, 20), 'tk-iscrizioni': (124, 58, 237),
          'tk-desk': (5, 150, 105), 'tk-foto': (13, 148, 136), 'tk-pdf': (225, 29, 72), 'tk-note': (234, 88, 12)}


def colora(im, app, piatto=False):
    """piatto = primo piano dell'icona adattiva Android: i particolari blu diventano del colore unito di sfondo."""
    im = im.convert("RGBA")
    p = np.array(im).astype(float)
    alfa, p = p[..., 3:], p[..., :3]
    h, w = p.shape[:2]
    pieni = p[(p.max(2) - p.min(2) > 110) & (alfa[..., 0] > 250)]
    B, W = np.median(pieni, axis=0), np.full(3, 255.)
    y, x = np.mgrid[0:h, 0:w]
    t = ((x + y) / (w + h - 2))[..., None]
    ty = (y / (h - 1))[..., None]
    if piatto:
        N = np.broadcast_to(np.array([15., 23., 42.]), p.shape)
    else:
        def campione(i, j):
            return p[j, i]
        # sfondo vero: sfumato in verticale o in diagonale, letto ai bordi
        alto, basso = campione(w // 2, 3), campione(w // 2, h - 4)
        sx, dx = campione(3, h // 2), campione(w - 4, h // 2)
        N = alto * (1 - ty) + basso * ty if abs(sx - dx).sum() < 4 else (2 * alto - (alto + basso) / 2) * (1 - t) + ((alto + basso) / 2 + (basso - alto) / 2) * t
    col = np.array(COLORI[app], float)
    fondo = np.broadcast_to(col * .88, p.shape) if piatto else np.clip(col * 1.06 * (1 - t) + col * .78 * t, 0, 255)
    u, v, d = B - N, W - N, p - N
    uu, vv, uv, du, dv = (u * u).sum(2), (v * v).sum(2), (u * v).sum(2), (d * u).sum(2), (d * v).sum(2)
    det = uu * vv - uv * uv
    b = np.clip((du * vv - dv * uv) / det, 0, 1)[..., None]
    c = np.clip((dv * uu - du * uv) / det, 0, 1)[..., None]
    s = np.maximum(b + c, 1)
    b, c = b / s, c / s
    b[b < .12] = 0
    c[c < .03] = 0
    bollino = W if app == 'tk-desk' else col
    out = (1 - b - c) * fondo + b * bollino + c * W
    return Image.fromarray(np.concatenate([np.clip(out, 0, 255), alfa], 2).astype('uint8'), "RGBA")


def componi(primo, app, forma=None, zoom=1.0):
    """Simbolo su sfondo sfumato a tutto campo (o ritagliato con la forma)."""
    w = primo.width
    y, x = np.mgrid[0:w, 0:w]
    t = ((x + y) / (2 * w - 2))[..., None]
    col = np.array(COLORI[app], float)
    out = Image.fromarray(np.clip(col * 1.06 * (1 - t) + col * .78 * t, 0, 255).astype("uint8")).convert("RGBA")
    n = round(w * zoom)
    q = primo.resize((n, n), Image.LANCZOS)
    o = (n - w) // 2
    out.alpha_composite(q.crop((o, o, o + w, o + w)) if n >= w else q, (0, 0) if n >= w else (-o, -o))
    if forma is not None:
        out.putalpha(forma)
    return out


def fai(radice, app):
    j = lambda *a: os.path.join(radice, *a)
    intera, primo = colora(Image.open(j("assets/icona.png")), app), colora(Image.open(j("assets/icona-adattiva.png")), app, True)
    if app == "tk-pdf":
        intera = componi(primo, app, Image.open(j("assets/icona.png")).convert("RGBA").getchannel("A"), 1.3)
    intera.save(j("assets/icona.png"), optimize=True)
    primo.save(j("assets/icona-adattiva.png"), optimize=True)
    res = j("android/app/src/main/res")
    for f in glob.glob(res + "/mipmap-*/ic_launcher.png"):
        intera.resize(Image.open(f).size, Image.LANCZOS).save(f, optimize=True)
    for f in glob.glob(res + "/drawable-*/ic_launcher_foreground.png"):
        primo.resize(Image.open(f).size, Image.LANCZOS).save(f, optimize=True)
    esa = "#%02X%02X%02X" % tuple(int(k * .88) for k in COLORI[app])
    for f in [res + "/values/colors.xml", j("pubspec.yaml")]:
        s = open(f, encoding="utf-8", newline="").read()
        s2 = re.sub(r'(ic_launcher_background">)#\w+', r'\g<1>' + esa, s) if f.endswith("xml") else \
            re.sub(r'(adaptive_icon_background:\s*["\']?)#\w+', r'\g<1>' + esa, s)
        assert s != s2, f
        open(f, "w", encoding="utf-8", newline="").write(s2)
    ios = j("ios/Runner/Assets.xcassets/AppIcon.appiconset")
    g = colora(Image.open(ios + "/Icon-App-1024x1024@1x.png"), app).convert("RGB")
    if app in ("tk-pdf", "tk-note"):
        g = componi(primo, app, zoom=1.2 if app == "tk-pdf" else 1.0).convert("RGB")
    n = 0
    for i in json.load(open(ios + "/Contents.json"))["images"]:
        if i.get("filename"):
            l = round(float(i["size"].split("x")[0]) * int(i["scale"][0]))
            g.resize((l, l), Image.LANCZOS).save(os.path.join(ios, i["filename"]), optimize=True)
            n += 1
    print(app, "fatta,", n, "icone iPhone")
    return intera, primo, g


if __name__ == "__main__":
    radice = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    fai(radice, re.sub(r"-app$", "", os.path.basename(radice)))
