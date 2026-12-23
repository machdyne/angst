#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Draw a routed Rasterfall DEF: cells by tile + routing layers (needs klayout, cairocffi).
# usage: rf_drawdef.py <def> <png> <title> [px_per_um]
import sys, re, colorsys, cairocffi as cairo, klayout.db as db
d=sys.argv[1]; out=sys.argv[2]; title=sys.argv[3]
P='/home/claude/pdk/eda/share/pdk/gf180mcuC/libs.ref'
# --- cell sizes from LEF
size={}
for f in [P+'/gf180mcu_fd_sc_mcu7t5v0/lef/gf180mcu_fd_sc_mcu7t5v0.lef',P+'/gf180mcu_fd_ip_sram/lef/gf180mcu_fd_ip_sram__sram512x8m8wm1.lef']:
    m=None
    for l in open(f):
        t=l.split()
        if t[:1]==['MACRO']: m=t[1]
        elif t[:1]==['SIZE'] and m: size[m]=(float(t[1]),float(t[3]))
# --- DEF components
txt=open(d).read()
die=[int(v)/2000 for v in re.search(r'DIEAREA \( (\d+) (\d+) \) \( (\d+) (\d+) \)',txt).groups()]
W,H=die[2],die[3]
comp=re.search(r'\nCOMPONENTS \d+ ;(.*?)\nEND COMPONENTS',txt,re.S).group(1)
cells=[]
for m in re.finditer(r'- (\S+) (\S+) .*?(?:PLACED|FIXED|FIRM) \( (-?\d+) (-?\d+) \) (\w+)',comp):
    n,mst,x,y,o=m.groups(); x=int(x)/2000; y=int(y)/2000
    w,h=size.get(mst,(0,0))
    if o in ('E','W','FE','FW'): w,h=h,w
    cells.append((n,mst,x,y,w,h))
S=float(sys.argv[4]) if len(sys.argv)>4 else 0.7   # px per um
pw,ph=int(W*S),int(H*S)
surf=cairo.ImageSurface(cairo.FORMAT_ARGB32,pw*2+60,ph+90)
cr=cairo.Context(surf); cr.set_source_rgb(1,1,1); cr.paint()
def col(n):
    m=re.match(r'core/t(\d+)_(\d+)/',n)
    if not m:
        return (0.55,0.55,0.55) if ('buf' in n or 'repeater' in n or 'clkbuf' in n or 'cts' in n.lower()) else (0.35,0.35,0.35)
    x,y=int(m.group(1)),int(m.group(2))
    h=((x*0.37+y*0.61)%1.0); l=0.55 if (x+y)%2 else 0.42
    return colorsys.hls_to_rgb(h,l,0.65)
def panel(ox):
    cr.save(); cr.translate(ox,40+ph); cr.scale(S,-S)
    cr.set_source_rgb(0.97,0.97,0.97); cr.rectangle(0,0,W,H); cr.fill()
    return
# panel 1: placement by tile
panel(20)
for n,mst,x,y,w,h in cells:
    if 'filltie' in mst or 'endcap' in mst: continue
    if 'sram' in mst: cr.set_source_rgb(0.15,0.15,0.2)
    else: cr.set_source_rgb(*col(n))
    cr.rectangle(x,y,w,h); cr.fill()
cr.restore()
# panel 2: routing from klayout
o=db.LoadLayoutOptions(); c=o.lefdef_config; c.dbu=0.0005
c.lef_files=[P+'/gf180mcu_fd_sc_mcu7t5v0/techlef/gf180mcu_fd_sc_mcu7t5v0__nom.tlef',P+'/gf180mcu_fd_sc_mcu7t5v0/lef/gf180mcu_fd_sc_mcu7t5v0.lef',P+'/gf180mcu_fd_ip_sram/lef/gf180mcu_fd_ip_sram__sram512x8m8wm1.lef']
c.read_lef_with_def=True; c.macro_resolution_mode=1
ly=db.Layout(); ly.read(d,o); top=ly.top_cell()
panel(40+pw)
cols={'Metal2':(0.12,0.47,0.71,0.35),'Metal3':(0.17,0.63,0.17,0.35),'Metal4':(0.84,0.15,0.16,0.45),'Metal5':(0.58,0.40,0.74,0.5)}
for li in ly.layer_indexes():
    nm=ly.get_info(li).name
    if nm not in cols: continue
    cr.set_source_rgba(*cols[nm])
    for sh in top.shapes(li).each():
        b=sh.bbox()
        x1,y1,x2,y2=b.left*0.0005,b.bottom*0.0005,b.right*0.0005,b.top*0.0005
        ww=max(x2-x1,0.6/S); hh=max(y2-y1,0.6/S)
        cr.rectangle(x1,y1,ww,hh)
    cr.fill()
cr.restore()
cr.set_source_rgb(0,0,0); cr.select_font_face('DejaVu Sans',0,1); cr.set_font_size(16)
cr.move_to(20,26); cr.show_text(title)
cr.set_font_size(12); cr.select_font_face('DejaVu Sans',0,0)
cr.move_to(20,ph+62); cr.show_text('Cells coloured by fabric tile (grey = buffers / clock tree, dark = SRAM macros)')
cr.move_to(40+pw,ph+62); cr.show_text('Routing: Metal2 blue, Metal3 green, Metal4 red, Metal5 purple (incl. power straps)')
cr.move_to(20,ph+80); cr.show_text(f'{W:.0f} x {H:.0f} um')
surf.write_to_png(out); print('ok',len(cells))
