"""Writes the plugin's line icons. Black for normal use, white (-on) for active tiles."""

import os

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "simplehome.koplugin", "icons")
P = '<path d="{}"/>'.format
ICONS = {
    "library": P("M4 4.5h4v15H4zM8 4.5h4v15H8zM13 5.6l3.8-1 3.7 14-3.8 1z"),
    "globe": '<circle cx="12" cy="12" r="8.5"/>' + P("M3.5 12h17M12 3.5c3 2.6 3 14.4 0 17M12 3.5c-3 2.6-3 14.4 0 17"),
    "transfer": P("M4 8.5h15M15 4.5l4 4-4 4M20 15.5H5M9 11.5l-4 4 4 4"),
    "wifi": P("M2.8 9.2C8 4.4 16 4.4 21.2 9.2M6 12.8c3.4-3 8.600-3 12 0M9.200 16.300c1.700-1.400 3.900-1.400 5.600 0")
            + '<circle cx="12" cy="19.3" r="0.7" fill="COLOR"/>',
    "light": '<circle cx="12" cy="12" r="4"/>'
             + P("M12 2.500v2.500M12 19v2.500M2.500 12H5M19 12h2.500M5.300 5.300l1.800 1.800M16.900 16.900l1.800 1.800M5.300 18.700l1.800-1.800M16.900 7.100l1.800-1.800"),
    "settings": P("M4 7h9M17 7h3M4 17h3M11 17h9") + '<circle cx="15" cy="7" r="2"/><circle cx="9" cy="17" r="2"/>',
    "next": P("M9 5l7 7-7 7"),
    "prev": P("M15 5l-7 7 7 7"),
    "search": '<circle cx="10.5" cy="10.5" r="6"/>' + P("M15 15l5.500 5.500"),
    "close": P("M5.500 5.500l13 13M18.500 5.500l-13 13"),
    "code": P("M8.500 7L3.500 12l5 5M15.500 7l5 5-5 5"),
    "book": P("M12 6.500C9.500 4.700 6.500 4.500 3.500 5v13.500c3-.500 6-.300 8.500 1.500 2.500-1.800 5.500-2 8.500-1.500V5c-3-.500-6-.300-8.500 1.500zM12 6.500V20"),
    "paper": P("M6 3.500h8l4.500 4.500v12.500H6zM14 3.500V8h4.500M9 12.500h6.500M9 16h6.500"),
    "bookmark": P("M7 3.500h10v17l-5-4-5 4z"),
    "computer": P("M5 5.500h14v10H5zM2.500 18.500h19"),
    "power": P("M12 3.500v8M7.500 6.500a7.500 7.500 0 1 0 9 0"),
    "menu": P("M4 7h16M4 12h16M4 17h16"),
    "exit": P("M10 4H5v16h5M9.500 12H20M16 8l4 4-4 4"),
    "check": P("M5 12.500l4.500 4.500L19 7.500"),
}

os.makedirs(OUT, exist_ok=True)
for name, body in ICONS.items():
    for suffix, color in (("", "#000000"), ("-on", "#ffffff")):
        svg = ('<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" '
               f'fill="none" stroke="{color}" stroke-width="1.6" stroke-linecap="round" '
               f'stroke-linejoin="round">{body.replace("COLOR", color)}</svg>\n')
        with open(os.path.join(OUT, name + suffix + ".svg"), "w") as f:
            f.write(svg)
