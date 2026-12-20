# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Render the GDS to a PNG with the PDK's KLayout layer properties.
#   python3 asic/scripts/render.py <gds> <lyp> <png> [width]
import sys
import klayout.lay as lay

gds, lyp, png = sys.argv[1:4]
width = int(sys.argv[4]) if len(sys.argv) > 4 else 1600
view = lay.LayoutView()
view.load_layout(gds)
view.load_layer_props(lyp)
view.max_hier()
# show the routing layers only (wells and implants hide everything else)
keep = ("Metal1", "Metal2", "Metal3", "Metal4", "Metal5", "Via1", "Via2",
        "Via3", "Via4", "MetalTop", "PR_bndry")
it = view.begin_layers()
while not it.at_end():
    lp = it.current()
    label = (lp.name or "") + " " + (lp.source or "")
    lp.visible = any(k.lower() in label.lower() for k in keep)
    view.set_layer_properties(it, lp)
    it.next()
view.zoom_fit()
view.set_config("background-color", "#000000")
view.set_config("grid-visible", "false")
view.set_config("text-visible", "false")
view.save_image(png, width, width)
print("ZUFALL: rendered", png)
