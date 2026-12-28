"""Rebuild the Retail skin atlases from the approved concept sheet (Pillow and NumPy)."""

from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageOps

HERE = Path(__file__).resolve().parent
OUTPUT = HERE.parents[2] / "addon" / "LoremasterLevelingGuides" / "UI" / "Media" / "Skins"
SHEET = Image.open(HERE / "concepts.png").convert("RGBA")
assert SHEET.size == (1536, 1024)
RNG = np.random.default_rng(31)


def field(size, rgb, grain):
    w, h = size
    noise = np.zeros((h, w))
    for scale, strength in [(1, .5), (5, .5), (31, 1), (86, .8)]:
        grid = RNG.normal(size=(max(2, h // scale), max(2, w // scale))).astype("float32")
        noise += np.asarray(Image.fromarray(grid).resize(size, Image.Resampling.BICUBIC)) * strength
    y, x = np.mgrid[:h, :w]
    noise -= ((x / w - .5) ** 2 + (y / h - .5) ** 2) * 5
    data = np.clip(np.array(rgb) + noise[:, :, None] * grain, 0, 255)
    return Image.fromarray(data.astype("uint8")).convert("RGBA")


def patch(dest, src_box, box, fades=(0, 0, 0, 0), opacity=1):
    x, y, r, b = box
    w, h = r - x, b - y
    src = SHEET.crop(src_box).resize((w, h), Image.Resampling.LANCZOS)
    yy, xx = np.mgrid[:h, :w]
    mask = np.ones((h, w))
    for edge, fade in zip((xx, yy, w-1-xx, h-1-yy), fades):
        if fade:
            mask *= np.clip(edge / fade, 0, 1)
    dest.paste(src, (x, y), Image.fromarray(np.uint8(mask * opacity * 255)))


def silhouette(im, points, radius=0):
    mask = Image.new("L", im.size)
    draw = ImageDraw.Draw(mask)
    if points:
        draw.polygon(points, 255)
    else:
        draw.rounded_rectangle((0, 0, im.width-1, im.height-1), radius, 255)
    im.putalpha(mask.filter(ImageFilter.GaussianBlur(.65)))


def edges(im, box, widths, dest, fades):
    """Transplant just the four edges; no labels, counts or control glyphs."""
    x, y, r, b = box
    l, t, u, v = widths
    dl, dt, du, dv = dest
    w, h = im.size
    fx, fy = fades
    patch(im, (x,y,r,y+t), (0,0,w,dt), (0,0,0,fy))
    patch(im, (x,b-v,r,b), (0,h-dv,w,h), (0,fy,0,0))
    patch(im, (x,y,x+l,b), (0,0,dl,h), (0,0,fx,0))
    patch(im, (r-u,y,r,b), (w-du,0,w,h), (fx,0,0,0))


def badge(box, color, outline):
    disk = SHEET.crop(box).resize((80, 80), Image.Resampling.LANCZOS)
    draw = ImageDraw.Draw(disk)
    draw.ellipse((1,1,78,78), outline=color, width=4)
    draw.ellipse((3,3,76,76), outline=outline, width=2)
    silhouette(disk, None, 40)
    return disk


def save(name, panel, focus, track, fill, emblem, trim):
    atlas = Image.new("RGBA", (512, 512))
    atlas.paste(panel, (0,0))
    atlas.paste(focus, (0,340))
    atlas.paste(track, (0,416))
    atlas.paste(fill, (0,444))
    atlas.paste(emblem, (404,416))
    atlas.paste(trim, (0,470))
    atlas.save(OUTPUT / (name + ".tga"))


OUTPUT.mkdir(parents=True, exist_ok=True)
for name, base, noise, edge, accent, face, objective, crest, progress in [
    ("Northstar", (4,25,46), 3, "#927043", "#f9d587", (8,43,71),
     (58,221,494,290), (87,82,168,163), (185,145,304,154)),
    ("Wayfarer", (235,212,177), 7, "#98714c", "#8b2617", (243,222,192),
     (591,211,976,295), (591,77,671,157), (685,137,792,157)),
    ("Ironbound", (26,26,29), 4, "#928a82", "#f9a037", (78,20,10),
     (1049,223,1480,306), (1059,89,1135,165), (1143,148,1265,164)),
    ("Moonwell", (3,39,41), 3, "#91ad9b", "#8efada", (0,63,64),
     (253,718,710,793), (257,576,345,664), (372,645,511,654)),
    ("Ghostlight", (20,17,26), 0, "#7947bd", "#cd9cff", (17,14,22),
     None, None, (903,648,1038,659)),
]:
    body = field((480,332), base, noise)
    focus = field((440,68), face, noise)
    track = Image.new("RGBA",(360,20))
    fill = Image.new("RGBA",(360,16))
    trim = field((360,32), face, noise)
    bar = ImageDraw.Draw(track)
    td = ImageDraw.Draw(trim)
    if name == "Northstar":
        patch(body,(37,75,513,106),(0,0,480,44),(0,0,0,20))
        patch(body,(37,75,171,177),(0,0,112,85),(7,0,6,3))
        patch(body,(37,175,57,490),(0,83,20,332),(0,1,7,0))
        patch(body,(495,76,513,492),(461,0,480,332),(7,0,0,0))
        patch(body,(37,464,513,493),(0,303,480,332),(0,8,0,0))
        patch(body,(168,167,512,178),(102,77,480,87),(6,2,0,2))
        for x, flip in ((0,False),(444,True)):
            ornament = SHEET.crop((38,456,74,492))
            if flip:
                ornament = ImageOps.mirror(ornament)
            body.paste(ornament,(x,296))
        silhouette(body, None, 12)
    if name == "Wayfarer":
        patch(body,(805,295,975,384),(246,155,467,270),(42,17,16,24),.37)
        patch(body,(540,70,997,82),(0,0,480,14),(0,0,0,6))
        patch(body,(540,480,999,505),(0,311,480,332),(0,8,0,0))
        patch(body,(540,70,591,505),(0,0,29,332),(0,0,5,0))
        patch(body,(977,70,1000,505),(459,0,480,332),(6,0,0,0))
        patch(body,(586,76,676,169),(26,3,111,88),(7,3,4,2))
        patch(body,(627,165,976,178),(80,77,464,88),(10,1,8,2))
        silhouette(body, None, 16)
        patch(track,(806,136,924,158),(0,0,360,20))
    if name == "Ironbound":
        patch(body,(1022,71,1505,99),(0,0,480,25),(0,0,0,4))
        patch(body,(1022,71,1137,182),(0,0,108,87),(0,0,7,2))
        patch(body,(1022,178,1049,450),(0,83,25,289),(0,0,9,0))
        patch(body,(1481,103,1505,452),(457,27,480,292),(8,4,0,3))
        patch(body,(1022,478,1505,508),(0,305,480,332),(0,9,0,0))
        patch(body,(1022,448,1053,508),(0,274,30,332),(0,3,3,0))
        patch(body,(1470,448,1505,508),(446,274,480,332),(2,4,0,0))
        patch(body,(1022,468,1088,508),(0,294,63,332),(0,3,3,0))
        patch(body,(1439,468,1505,508),(416,294,480,332),(2,4,0,0))
        patch(body,(1442,70,1504,108),(417,0,480,36),(5,0,0,3))
        patch(body,(1133,94,1357,105),(94,17,450,39),(8,1,14,8))
        patch(body,(1135,130,1356,146),(94,29,452,70),(8,9,15,2))
        patch(body,(1135,169,1496,182),(102,75,470,86),(2,1,6,1))
        silhouette(body, [(0,17),(17,0),(462,0),(479,17),(479,314),(462,331),(16,331),(0,315)])
        silhouette(focus, [(0,15),(15,0),(424,0),(439,15),(439,52),(424,67),(15,67),(0,52)])
    if name == "Moonwell":
        patch(body,(209,546,358,680),(0,0,114,90),(0,0,5,5))
        patch(body,(351,565,759,606),(102,8,480,43),(2,0,0,6))
        patch(body,(352,662,715,677),(107,76,449,87),(1,2,4,1))
        patch(body,(207,661,253,966),(0,76,30,304),(0,7,6,5))
        patch(body,(711,574,759,962),(445,18,480,308),(5,6,0,3))
        patch(body,(214,956,754,1000),(0,299,480,332),(0,5,0,0))
        patch(body,(210,906,258,998),(0,270,36,332),(0,8,6,0))
        patch(body,(699,902,753,994),(441,261,480,332),(6,8,0,0))
        # Remove the charcoal presentation background outside the silver boughs.
        px = np.array(body)
        yy, xx = np.mgrid[:332,:480]
        outer = (xx < 20) | (xx >= 463) | (yy < 32) | (yy >= 313)
        px[(xx >= 110) & (yy < 8),3] = 0
        neutral = np.ptp(px[:,:,:3],axis=2) <= 12
        px[outer & neutral & (px[:,:,0] < 44),3] = 0
        body = Image.fromarray(px)
        silhouette(focus, None, 17)
    if name == "Ghostlight":
        body = Image.new("RGBA",body.size)
        d = ImageDraw.Draw(body)
        d.rounded_rectangle((0,0,479,75), 8, (18,15,25,217))
        d.rounded_rectangle((0,82,479,331), 8, (18,15,25,197))
        d.rounded_rectangle((11,12,15,63), 2, "#ab55ff")
        icon = Image.new("RGBA",(80,80),"#231d30")
        p = ImageDraw.Draw(icon)
        p.polygon([(40,7),(50,30),(73,40),(50,50),(40,73),(30,50),(7,40),(30,30)],accent)
        p.polygon([(40,27),(50,40),(40,53),(30,40)],"#371550")
        silhouette(icon,None,40)
        body.alpha_composite(icon.resize((51,51)),(31,12))
        focus = Image.new("RGBA",focus.size)
        d = ImageDraw.Draw(focus)
        d.rounded_rectangle((0,0,439,67),6,(12,9,21,195), "#59495c")
        d.rounded_rectangle((0,1,5,66),2,"#b84dff")
        bar.rounded_rectangle((0,0,359,19),3,(173,155,195,87))
        td.rounded_rectangle((0,0,359,31),4,"#30293d", "#5d4d73")
        td.rectangle((0,1,3,30),accent)
    else:
        icon = badge(crest, "#160f0b", edge)
        edges(focus, objective, (17,8,15,7), (17,7,15,6), (4,2))
        if name != "Wayfarer":
            bar.polygon([(0,10),(7,0),(352,0),(359,10),(352,19),(7,19)],"#12121a",edge,2)
        td.rounded_rectangle((0,0,359,31),4,outline=edge,width=1)
        td.line((6,1,353,1),accent)
        for x in (4,355):
            td.polygon([(x,11),(x+2,16),(x,21),(x-2,16)],accent)
    patch(fill,progress,(0,0,360,16))
    if name == "Ironbound":
        for x in range(34,360,36):
            ImageDraw.Draw(fill).rectangle((x,0,x+2,15), "#4a0f04")
    if name == "Wayfarer":
        for tile in (track,fill):
            tile.putalpha(tile.convert("L").point(lambda l: min(255,max(0,(212-l)*3))))
    save(name, body, focus, track, fill, icon, trim)
