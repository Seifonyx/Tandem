# Draws Tandem's icon with Edge on the PC: python ci/icon/make.py
import pathlib,subprocess,sys
here=pathlib.Path(__file__).resolve().parents[2]/'build'/'icon'   # out of git; copied from there to the places AGENTS.md names
here.mkdir(parents=True,exist_ok=True)
# two screens leaning the same way; the gap round the front one is cut out of the back one
W,H,R=356,584,96
GAP,SOFT=30,26
def screen(cx,cy,grow=0,fill=''):
    w,h,r=W+2*grow,H+2*grow,R+grow
    return f'<rect x="{cx-w/2}" y="{cy-h/2}" width="{w}" height="{h}" rx="{r}" {fill}/>'
B,F=(394,434),(630,590)
import math
def back():
    x0,y0=B[0]-W/2,B[1]-H/2; y1=y0+H; x1=x0+W
    fx,fy,fr=F[0]-W/2-GAP,F[1]-H/2-GAP,R+GAP          # the front one's outline, grown by the gap
    cx,cy=fx+fr,fy+fr                                 # middle of its top left corner
    s=SOFT
    # the soft corner at the top: a small circle that touches the screen's right edge and the gap's arc
    px=x1-s; py=cy-math.sqrt((fr+s)**2-(px-cx)**2); tx,ty=cx+(px-cx)*fr/(fr+s),cy+(py-cy)*fr/(fr+s)
    assert py>y0+R
    return (f'M{x0+R} {y0}H{x1-R}A{R} {R} 0 0 1 {x1} {y0+R}V{py:.2f}A{s} {s} 0 0 1 {tx:.2f} {ty:.2f}'
            f'A{fr} {fr} 0 0 0 {fx} {cy}V{y1-s}A{s} {s} 0 0 1 {fx-s} {y1}H{x0+R}A{R} {R} 0 0 1 {x0} {y1-R}V{y0+R}A{R} {R} 0 0 1 {x0+R} {y0}Z')
def art(bg,rear,front,bar):
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="100%" height="100%">
<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{bg[0]}"/><stop offset="1" stop-color="{bg[1]}"/></linearGradient></defs>
<rect width="1024" height="1024" fill="url(#g)"/>
<g transform="rotate(12 512 512)"><path d="{back()}" fill="{rear}"/>
{screen(*F,0,f'fill="{front}"')}<rect x="{F[0]-66}" y="{F[1]+H/2-74}" width="132" height="24" rx="12" fill="{bar}"/></g></svg>'''
V={'normal':art(('#26324A','#141B2B'),'#8C9BB8','#FFB347','#141B2B'),
   'dark':art(('#1B1E24','#0B0D11'),'#66728A','#F5A638','#0B0D11'),
   'tinted':art(('#000','#000'),'#7A7A7A','#F2F2F2','#000')}
edge=r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
def shot(html,name,w,h):
    p=here/(name+'.html'); p.write_text(html,encoding='utf8')
    subprocess.run([edge,'--headless=new','--disable-gpu','--hide-scrollbars','--force-device-scale-factor=1',f'--user-data-dir={here/"edge"}',f'--window-size={w},{h}',f'--screenshot={here/(name+".png")}',p.as_uri()],capture_output=True,timeout=50); p.unlink()
for n,s in V.items(): (here/f'{n}.svg').write_text(s,encoding='utf8')
def ic(v,s): return f'<div style="width:{s}px;height:{s}px;border-radius:{s*.225}px;overflow:hidden;flex:none">{V[v].replace("id=\"g\"",f"id=\"g{v}{s}\"").replace("url(#g)",f"url(#g{v}{s})").replace("id=\"m\"",f"id=\"m{v}{s}\"").replace("url(#m)",f"url(#m{v}{s})")}</div>'
def home(v,bg,col): return f'<div style="flex:1;background:{bg};border-radius:36px;padding:44px 0;display:flex;flex-direction:column;align-items:center;gap:16px;color:{col};font:500 26px Segoe UI">{ic(v,180)}Tandem</div>'
shot(f'''<body style="margin:0;background:#E9ECF1;padding:60px;box-sizing:border-box;width:1100px;height:1140px">
<div style="display:flex;justify-content:center;align-items:flex-end;gap:56px;margin-bottom:60px">{ic('normal',640)}<div style="display:flex;flex-direction:column;gap:36px;align-items:center">{ic('normal',120)}{ic('normal',80)}{ic('normal',58)}</div></div>
<div style="display:flex;gap:28px">{home('normal','linear-gradient(#A9C4DE,#D9C7C0)','#fff')}{home('dark','#000','#fff')}{home('tinted','#22252B','#fff')}</div></body>''','preview',1100,1140)
for n in ('dark','tinted'): shot(f'<body style="margin:0;width:1024px;height:1024px;overflow:hidden">{V[n]}</body>',n,1024,1024)
