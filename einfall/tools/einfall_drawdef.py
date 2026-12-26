#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Draw a placed Einfall DEF (cells by kind, SRAM macros). Needs Pillow.
# usage: einfall_drawdef.py <def> <png>   (PDK_ROOT: default /opt/pdk/share/pdk)
import re, sys
from PIL import Image, ImageDraw, ImageFont
import os
P=os.environ.get('PDK_ROOT','/opt/pdk/share/pdk')+'/gf180mcuD/libs.ref'
size={}
for f in [P+'/gf180mcu_fd_sc_mcu7t5v0/lef/gf180mcu_fd_sc_mcu7t5v0.lef',P+'/gf180mcu_ocd_ip_sram/lef/gf180mcu_fd_ip_sram__sram512x8m8wm1.lef']:
    m=None
    for l in open(f):
        t=l.split()
        if t[:1]==['MACRO']: m=t[1]
        elif t[:1]==['SIZE'] and m: size[m]=(float(t[1]),float(t[3]))
txt=open(sys.argv[1]).read()
dbu=float(re.search(r'UNITS DISTANCE MICRONS (\d+)',txt).group(1))
W,H=[int(v)/dbu for v in re.search(r'DIEAREA \( 0 0 \) \( (\d+) (\d+) \)',txt).groups()]
S=0.6; M=20
img=Image.new('RGB',(int(W*S)+2*M,int(H*S)+2*M+44),'white'); d=ImageDraw.Draw(img)
comp=re.search(r'\nCOMPONENTS \d+ ;(.*?)\nEND COMPONENTS',txt,re.S).group(1)
def box(x,y,w,h,fill,outline=None):
    d.rectangle([M+x*S,M+(H-y-h)*S,M+(x+w)*S,M+(H-y)*S],fill=fill,outline=outline)
for m in re.finditer(r'- (\S+) (\S+) .*?(?:PLACED|FIXED|FIRM) \( (-?\d+) (-?\d+) \) (\w+)',comp):
    n,mst,x,y,o=m.groups(); x=int(x)/dbu; y=int(y)/dbu
    w,h=size.get(mst,(0,0))
    if 'sram' in mst:
        box(x,y,w,h,(70,110,180),(30,50,90)); continue
    if 'fill' in mst or 'endcap' in mst: c=(232,232,232)
    elif n.startswith('u_ro'): c=(220,60,40)
    elif 'clkbuf' in mst: c=(240,170,0)
    elif 'dff' in mst: c=(60,140,90)
    else: c=(120,120,120)
    box(x,y,w,h,c)
d.rectangle([M,M,M+W*S,M+H*S],outline='black')
f=ImageFont.load_default()
d.text((M,int(H*S)+M+8),"Angst Einfall, GF180MCU: wafer.space 0.5x0.5 core, 1052 x 1647 um",fill='black',font=f)
d.text((M,int(H*S)+M+24),"SRAM (blue), flip-flops (green), logic (grey), clock buffers (orange), Zufall ROs (red)",fill='black',font=f)
img.save(sys.argv[2])
