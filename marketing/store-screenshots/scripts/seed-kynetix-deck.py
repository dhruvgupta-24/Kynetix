"""Seed app-store-screenshots.json with the Kynetix Google Play deck.

Run from marketing/store-screenshots:  python scripts/seed-kynetix-deck.py
Canvas: Android phone 1080x1920 per screen, connected canvas (8 screens).
Headline markup: [word] = ember, {word} = shear (see rich-text.tsx).
"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJECT = ROOT / "app-store-screenshots.json"
SHOT = "/screenshots/android/phone/en/"
CARD = "/cards/"
MEDAL = "/medals/"
BONE_LINE = "rgba(242,241,236,0.16)"


def t(x, y, w, h, rot=0, z=None):
    out = {"x": x, "y": y, "width": w, "height": h, "rotation": rot}
    if z is not None:
        out["zIndex"] = z
    return out


def phone(x, y, w, rot=0, z=3):
    return t(x, y, w, round(w * 19.5 / 9), rot, z)


def card(id_, src, x, y, w, rot, z, border=True, radius=22, shadow=70):
    el = {"id": id_, "src": CARD + src, "fit": "contain", "transform": t(x, y, w, round(w * 16 / 9), rot, z),
          "shadow": shadow}
    if border:
        el["border"] = BONE_LINE
        el["radius"] = radius
    return el


def medal(id_, src, x, y, w, rot, z):
    return {"id": id_, "src": MEDAL + src, "fit": "contain", "transform": t(x, y, w, w, rot, z)}


def txt(id_, text, x, y, w, h, size, weight=800, color=None, align="left", z=6):
    el = {"id": id_, "text": {"en": text}, "transform": t(x, y, w, h, 0, z), "fontSize": size,
          "fontWeight": weight, "align": align}
    if color:
        el["color"] = color
    return el


def slide(id_, layout, label, headline, shot="", **kw):
    s = {"id": id_, "layout": layout, "label": {"en": label}, "headline": {"en": headline}, "screenshot": shot}
    s.update(kw)
    return s


def widget(id_, name, x, y, w, h):
    return {"id": id_, "src": f"/widgets/{name}.png", "fit": "cover", "transform": t(x, y, w, h, 0, 5),
            "radius": 44, "border": BONE_LINE, "shadow": 55}


WM = {"id": "wordmark", "src": "/brand/kynetix-wordmark.svg", "fit": "contain"}

android = [
    # 01 HERO: the promise, dashboard rings mid-day.
    slide("k01-hero", "hero", "", "REAL FOOD.\nREAL {LIFTS.}", SHOT + "home.png",
          typography={"headlineScale": 1.3},
          transforms={"caption": t(40, 250, 1000, 300, 0, 4), "device": phone(175, 600, 730)},
          imageElements=[{**WM, "transform": t(400, 120, 280, 52, 0, 6)}]),
    # 02 MEAL: type it in your own words, loupe on the input.
    slide("k02-meal", "device-bottom", "DAL, ROTI, KATORI. SORTED.", "TYPE IT LIKE\nYOU [SAY] IT.", SHOT + "meal.png",
          typography={"headlineScale": 1.12},
          callout={"focusX": 0.43, "focusY": 0.198, "zoom": 1.5, "shape": "rounded"},
          transforms={"caption": t(40, 150, 1000, 360, 0, 4), "device": phone(215, 560, 650),
                      "callout": t(50, 740, 780, 220, -3, 5)}),
    # 03 PORTIONS: the same dal, sized to what it is eaten with.
    slide("k03-dal", "two-devices", "SIZED TO YOUR PLATE", "DAL THAT KNOWS\nYOUR [ROTI].", SHOT + "dal_2.png",
          screenshotSecondary=SHOT + "dal_1.png",
          typography={"headlineScale": 1.12},
          callout={"focusX": 0.31, "focusY": 0.657, "zoom": 1.6, "shape": "rounded"},
          transforms={"caption": t(40, 150, 1000, 330, 0, 4),
                      "deviceSecondary": phone(70, 760, 520, -6, 2),
                      "device": phone(420, 680, 600, 4, 3),
                      "callout": t(330, 1455, 700, 250, -2, 6)},
          textElements=[
              txt("dal-a", "2 roti  \u2192  70 g dal", 60, 470, 960, 60, 40, 600, "#B9B8B2", "center"),
              txt("dal-b", "+ 1 ladle rice  \u2192  130 g dal", 60, 540, 960, 60, 40, 700, "#FF6A3D", "center"),
          ]),
    # 04 SNAP: point at the plate.
    slide("k04-snap", "device-bottom", "THALI, KATORI, ROTI. SIZED.", "POINT. SNAP.\n[LOGGED.]", SHOT + "snap.png",
          typography={"headlineScale": 1.12},
          transforms={"caption": t(40, 150, 1000, 360, 0, 4), "device": phone(215, 560, 650)}),
    # 05 KYNO: the coach, on bone for contrast.
    slide("k05-kyno", "two-devices", "MEET KYNO", "A COACH THAT\nREADS [BOTH].", SHOT + "kyno_answer.png",
          screenshotSecondary=SHOT + "kyno_empty.png", inverted=True,
          typography={"headlineScale": 1.12},
          transforms={"caption": t(40, 150, 1000, 360, 0, 4),
                      "deviceSecondary": phone(80, 700, 560, -7, 2),
                      "device": phone(380, 590, 640, 4, 3)},
          textElements=[txt("sub", "Meals and lifts, read together.", 140, 430, 800, 70, 40, 500, "#55544F", "center")]),
    # 06 TRAINING: the body that says what is ready in front, the set logger behind
    # (the back phone is drawn dimmed).
    slide("k06-sets", "two-devices", "KNOW WHAT'S READY", "EVERY SET.\nEVERY [MUSCLE].", SHOT + "body.png",
          screenshotSecondary=SHOT + "workout.png",
          typography={"headlineScale": 1.12},
          transforms={"caption": t(40, 150, 1000, 360, 0, 4),
                      "deviceSecondary": phone(70, 760, 540, -6, 2),
                      "device": phone(385, 600, 640, 4, 3)}),
    # 07 PRS: bone contrast slide, the finish screen and the medals it earns.
    slide("k07-prs", "hero", "SPLITS, PRS, STREAKS", "EVERY PR,\n[COUNTED].", SHOT + "done.png", inverted=True,
          typography={"headlineScale": 1.3},
          transforms={"caption": t(40, 150, 1000, 380, 0, 4), "device": phone(175, 600, 730)},
          imageElements=[
              medal("m-coin", "logged-30.png", -45, 1040, 360, -6, 6),
              medal("m-hex", "workouts-30.png", 815, 1400, 310, 8, 6),
              medal("m-petal", "protein-7.png", 760, 545, 340, 10, 2),
          ]),
    # 08 CARDS + the rest: share cards fanned, the promises in one line.
    slide("k08-cards", "no-device", "SHARE CARDS", "MADE TO BE\n[POSTED].",
          typography={"headlineScale": 1.3},
          transforms={"caption": t(40, 150, 1000, 360, 0, 4)},
          imageElements=[
              card("eq", "card-equivalent-graphite.png", 72, 600, 330, -11, 4),
              card("sticker", "card-sticker-on-tile.png", 230, 545, 330, -4, 5),
              card("poster", "card-poster-paper.png", 420, 520, 330, 3, 6),
              card("receipt", "card-receipt-graphite.png", 640, 565, 330, 10, 7),
              {"id": "skyline", "src": "/brand/skyline-panorama.png", "fit": "cover",
               "transform": t(0, 1640, 1080, 280, 0, 1)},
              {"id": "baseline", "src": "/brand/ember-line.svg", "fit": "cover",
               "transform": t(0, 1912, 1080, 8, 0, 2)},
          ],
          textElements=[
              txt("rest", "NO ADS / BARCODE SCAN\nHEALTH CONNECT / DELETE ANYTIME", 40, 1300, 1000, 170, 50, 800,
                  None, "center"),
              txt("rest-sub", "Steps, weight, sleep and HRV. Packaged food in one look.", 60, 1480, 960, 60, 32, 500,
                  "#8A8984", "center"),
          ]),
]

feature = [
    slide("k-fg", "feature-graphic", "{KYNETIX}", "Real food.\nReal [lifts].", inverted=False,
          typography={"appNameScale": 1.25, "headlineScale": 1.45},
          imageElements=[
              card("fg-eq", "card-equivalent-graphite.png", 600, 70, 210, -10, 5, radius=12, shadow=60),
              card("fg-poster", "card-poster-paper.png", 720, 40, 210, 0, 6, radius=12, shadow=60),
              card("fg-receipt", "card-receipt-graphite.png", 840, 80, 210, 9, 7, border=False, shadow=50),
          ]),
]

data = json.loads(PROJECT.read_text(encoding="utf8"))
data.pop("crossScreenMockupsByDevice", None)
data.update({
    "schemaVersion": 3,
    "appName": "Kynetix",
    "themeId": "kynetix-graphite",
    "fontId": "kynetix",
    "connectedCanvas": True,
    "locales": ["en"],
    "locale": "en",
    "device": "android",
    "orientation": "portrait",
    "appIcon": "/app-icon.png",
    "scene": {
        "backdrop": "solid", "span": False, "decoration": "none", "shadow": 55, "glow": 0, "tilt": 0,
        "headlineWeight": 800, "headlineScale": 1, "headlineCase": "upper", "captionAlign": "auto",
    },
})
data.setdefault("slidesByDevice", {}).update({"android": android, "feature-graphic": feature})
PROJECT.write_text(json.dumps(data, indent=2) + "\n", encoding="utf8")
print("seeded", len(android), "android screens + feature graphic")
