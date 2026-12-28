"""Render the existing mockup's vector landscapes to in-game TGAs."""

from io import BytesIO
from pathlib import Path
import re
import xml.etree.ElementTree as ET

from PIL import Image
from resvg_py import svg_to_bytes

SVG = "http://www.w3.org/2000/svg"
ET.register_namespace("", SVG)


def tag(name):
    return f"{{{SVG}}}{name}"


def main():
    root = Path(__file__).resolve().parents[3]
    source = root / "docs" / "retail" / "guide-picker.html"
    logo_sheet = re.search(
        r'<svg xmlns="http://www.w3.org/2000/svg" width="0".*?</svg>',
        source.read_text(encoding="utf-8"),
        re.DOTALL,
    )
    if not logo_sheet:
        raise ValueError(f"No landscape definitions in {source}")
    defs = ET.fromstring(logo_sheet[0]).find(tag("defs"))
    if defs is None:
        raise ValueError(f"No SVG defs in {source}")
    media = root / "addon" / "LoremasterLevelingGuides" / "UI" / "Media" / "Browser"
    media.mkdir(parents=True, exist_ok=True)
    banners = {"forest": "old-world", "volcano": "cataclysm"}
    for scene in defs.findall(f"{tag('symbol')}[@data-preview='true']"):
        name = scene.attrib["id"]
        if not re.fullmatch(r"[a-z]+(?:-[a-z]+)*", name) or name in banners.values():
            raise ValueError(f"Invalid or duplicate banner name: {name}")
        banners[name] = name
    for symbol, name in banners.items():
        if defs.find(f"*[@id='{symbol}']") is None:
            raise ValueError(f"Missing landscape symbol: {symbol}")
        svg = ET.Element(tag("svg"), width="512", height="156", viewBox="0 8.828125 500 152.34375")
        svg.append(defs)
        ET.SubElement(svg, tag("use"), href=f"#{symbol}", width="500", height="170")
        pixels = svg_to_bytes(svg_string=ET.tostring(svg, encoding="unicode"), skip_system_fonts=True)
        with Image.open(BytesIO(bytes(pixels))) as rendered:
            banner = rendered.convert("RGBA")
            if banner.size != (512, 156) or banner.getchannel("A").getextrema() != (255, 255):
                raise ValueError(f"Landscape did not render as an opaque 512 x 156 banner: {symbol}")
            texture = Image.new("RGBA", (512, 256))
            texture.paste(banner, (0, 0))
            texture.paste(banner.crop((0, 155, 512, 156)).resize((512, 100)), (0, 156))
            texture.save(media / f"{name}.tga")


if __name__ == "__main__":
    main()
