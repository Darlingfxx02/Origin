"""dmgbuild settings. See artwork.swift for the corresponding Retina artwork."""
from pathlib import Path

root = Path.cwd()
files = [str(root / "desktop/dist/Origin.app")]
symlinks = {"Applications": "/Applications"}
icon = str(root / "macOS/Origin.icns")
background = str(root / "desktop/installer/Finder.png")
icon_locations = {"Origin.app": (143, 165), "Applications": (425, 165)}
icon_size = 120
text_size = 14
window_rect = ((180, 160), (568, 316))
default_view = "icon-view"
format = "UDZO"
filesystem = "HFS+"
