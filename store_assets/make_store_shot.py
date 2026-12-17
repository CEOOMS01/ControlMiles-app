"""Play Store phone screenshot in the listing's style (2026-12-07).

Cream background, a Georgia Bold title, a blue Roboto subtitle and a dark phone frame
whose screen runs off the bottom edge. Same layout as the October 2026 set
(Desktop/ControlMiles-PlayStore-Screenshots), 1080x1920.

    python make_store_shot.py RAW.png OUT.png "Title" "Subtitle" [--top 150] [--erase x0,y0,x1,y1 ...]

RAW is a phone screen capture (adb exec-out screencap -p). --top is the first raw row
kept (drops the status bar). --erase paints a raw-pixel box with the color found just
above it, e.g. to hide the driver's name in the greeting; --blur blurs a raw-pixel box
(addresses, the driver ID).
"""
import argparse
import os

from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H = 1080, 1920
BG = (250, 246, 238)
INK = (46, 40, 31)
BLUE = (44, 108, 153)
FRAME_X0, FRAME_X1, FRAME_Y0 = 134, 946, 324
BEZEL = 16
RADIUS = 80
SCREEN_X0, SCREEN_Y0 = FRAME_X0 + BEZEL, FRAME_Y0 + BEZEL
SCREEN_W = FRAME_X1 - FRAME_X0 - 2 * BEZEL  # 780

HERE = os.path.dirname(os.path.abspath(__file__))
# Georgia Bold (Windows) and Roboto (from the phone: adb pull /system/fonts/...). Not
# kept in the repo (their licenses); point CM_FONTS at the folder that has them.
FONTS = os.environ.get("CM_FONTS", os.path.join(HERE, "fonts"))


def font(name, size):
    return ImageFont.truetype(os.path.join(FONTS, name), size)


def centered(draw, text, f, top, fill):
    b = f.getbbox(text)
    draw.text(((W - (b[2] - b[0])) // 2 - b[0], top - b[1]), text, font=f, fill=fill)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("raw")
    ap.add_argument("out")
    ap.add_argument("title")
    ap.add_argument("subtitle")
    ap.add_argument("--top", type=int, default=150)
    ap.add_argument("--erase", action="append", default=[])
    ap.add_argument("--blur", action="append", default=[])
    a = ap.parse_args()

    raw = Image.open(a.raw).convert("RGB")
    for box in a.erase:
        x0, y0, x1, y1 = (int(v) for v in box.split(","))
        color = raw.getpixel((x0, max(0, y0 - 12)))
        ImageDraw.Draw(raw).rectangle((x0, y0, x1, y1), fill=color)
    for box in a.blur:
        x0, y0, x1, y1 = (int(v) for v in box.split(","))
        part = raw.crop((x0, y0, x1, y1)).filter(ImageFilter.GaussianBlur(18))
        raw.paste(part, (x0, y0))

    scale = SCREEN_W / raw.width
    keep = int((H - SCREEN_Y0) / scale) + 1
    screen = raw.crop((0, a.top, raw.width, min(raw.height, a.top + keep)))
    screen = screen.resize((SCREEN_W, round(screen.height * scale)), Image.LANCZOS)

    im = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(im)
    # Title sized like the October set (Georgia Bold 70), shrunk only if it would not fit.
    size = 70
    while font("georgiab.ttf", size).getlength(a.title) > W - 80:
        size -= 1
    centered(d, a.title, font("georgiab.ttf", size), 132, INK)
    centered(d, a.subtitle, font("Roboto-Regular.ttf", 37), 238, BLUE)

    d.rounded_rectangle((FRAME_X0, FRAME_Y0, FRAME_X1, H + RADIUS * 2), RADIUS, fill=INK)
    mask = Image.new("L", screen.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, screen.width, screen.height + RADIUS * 2), RADIUS - BEZEL, fill=255
    )
    im.paste(screen, (SCREEN_X0, SCREEN_Y0), mask)
    im.save(a.out)
    print(a.out, im.size)


if __name__ == "__main__":
    main()
