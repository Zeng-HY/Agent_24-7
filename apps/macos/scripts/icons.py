"""Generate a macOS AppIcon and a menu template from the shared Teleply mark."""
import json
from pathlib import Path
from PIL import Image

mac = Path(__file__).resolve().parents[1]
brand = mac.parents[1] / "brand/teleply-final/png"
assets = mac / "TeleplyMac/Assets.xcassets"
def catalog(folder, **entries):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "Contents.json").write_text(json.dumps(dict(info=dict(version=1, author="Teleply"), **entries)))
catalog(assets)
icons = assets / "AppIcon.appiconset"
icons.mkdir(exist_ok=True)
source = Image.open(brand / "ios/AppIcon-1024.png")
rows = []
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        name = f"app-{size}@{scale}x.png"
        source.resize((size * scale,) * 2, Image.Resampling.LANCZOS).save(icons / name)
        rows.append(dict(idiom="mac", size=f"{size}x{size}", scale=f"{scale}x", filename=name))
catalog(icons, images=rows)
menu = assets / "MenuTemplate.imageset"
menu.mkdir(exist_ok=True)
alpha = Image.open(brand / "logo/teleply-mark-512.png").convert("RGBA").getchannel("A")
rows = []
for scale in (1, 2):
    mask = alpha.resize((18 * scale,) * 2, Image.Resampling.LANCZOS)
    image = Image.new("RGBA", mask.size)
    image.putalpha(mask)
    name = f"menu@{scale}x.png"
    image.save(menu / name)
    rows.append(dict(idiom="mac", scale=f"{scale}x", filename=name))
catalog(menu, images=rows, properties={"template-rendering-intent": "template"})
