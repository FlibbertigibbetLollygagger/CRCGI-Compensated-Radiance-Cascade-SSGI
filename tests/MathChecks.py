"""Properties of three formulas of the shader, on Python mirrors of the HLSL: the cascade transfer (MergeInterval in
24_cascade_rays.fxh), the display response (DisplayResponse in 46_composite.fxh) and the Burley cell term (BurleyDiffuse in
36_gather.fxh). Change a formula there and here together."""
import math, random
random.seed(1)
import numpy as np
# Color transfer (ColorCarry): von Kries toward the colourful parts' white
LUMA=np.array([0.2126,0.7152,0.0722])
M=np.array([[0.31399,0.63951,0.04650],[0.15537,0.75789,0.08670],[0.01775,0.10945,0.87257]]); Mi=np.linalg.inv(M)
sat=lambda c:(c.max()-c.min())/max(c.max(),1e-6)
def carry(own,far,gain):
    L=own+far; lum=L@LUMA
    if lum<=1e-7 or gain==1: return L
    if gain<1: return lum+(L-lum)*gain
    lo,lf=own@LUMA,far@LUMA; w1,w2=lo*sat(own),lf*sat(far)
    if w1+w2<=1e-9: return L
    white=(own*w1+far*w2)/(w1+w2); share=np.clip((lo*w1+lf*w2)/((w1+w2)*lum),0,1)
    k=np.clip(2*(gain-1),0,1)*share
    lw=np.maximum(M@white,1e-6)/max(white@LUMA,1e-6); lL=np.maximum(M@L,1e-6)/lum
    out=np.maximum(Mi@((M@L)*(lw/lL)**k),0); return out*(lum/max(out@LUMA,1e-7))
grey=np.array([.4,.4,.4]); red=np.array([.5,.08,.05]); blue=np.array([.3,.45,.9])
_r=np.random.default_rng(0)
for _ in range(3000):
    o=_r.random(3)**2; f=_r.random(3)**2; L=carry(o,f,1.6)
    assert np.allclose(carry(o,f,1.0),o+f) and abs(L@LUMA-(o+f)@LUMA)<1e-9 and sat(L)<=max(sat(o),sat(f))+0.01
print('color transfer: luminance kept, saturation bounded by its parts')

# display response
def resp(b,a,s,floor=.05):
    u=max(1-b,floor); 
    if s==0: return b+a
    e=1-s
    left=u*math.exp(-a) if abs(e)<1e-3 else max(u**e-e*a,0)**(1/e)
    add=a*min((u-left)/a,1); room=max(1-b,floor); f=(add/room)**4
    return b+add/(1+f)**.25
for s in (.25,.5,1,1.5,2):
    for b in (0,.05,.2,.5,.8,.95,1):
        prev=b
        for i in range(1,400):
            o=resp(b,i*.02,s); assert o>=prev-1e-9 and o<=max(1,b)+.0501, (s,b,o); assert o<=b+i*.02+1e-9; prev=o
print('response at light 0.3 on dark .05/.5/.9: plain', [round(resp(b,.3,0),2) for b in (.05,.5,.9)], 's=1', [round(resp(b,.3,1),2) for b in (.05,.5,.9)])
# Burley: cell mean of (1-NoL)^5 under the cosine: integral 2 mu (1-mu)^5 = 1/21
n=200000; m=sum(2*((i+.5)/n)*(1-(i+.5)/n)**5 for i in range(n))/n; assert abs(m-1/21)<1e-6
def bur(NoV,LoH,r): 
    g=2*LoH*LoH*r-.5; return (1+g/21)*(1+g*(1-NoV)**5)/(.9762+.07937*r)
for r in (0,.5,1): 
    print('burley r=%.1f head-on %.3f, grazing (NoV .1) back-lit cell %.2f, camera-side %.2f'%(r,bur(1,math.sqrt(5/6),r),bur(.1,.45,r),bur(.1,.95,r)))
    assert abs(bur(1,math.sqrt(5/6),r)-1)<.002
print('ok')

# Pickup cap near clipping: knee(boost * L, boost * k) == boost * knee(L, k); unchanged where not near clipping
import math
knee=lambda L,k: k*(1+math.log(L/k)) if L>k else L
for L in (0.01,0.05,0.3,0.8,2.0):
    for g in (1.0,2.1,3.2): assert abs(knee(g*L,g*0.05)-g*knee(L,0.05))<1e-12

# Roughness grain: second differences, the smaller of the two axes
import numpy as np
def old(c,l,r,u,d): return np.mean([abs(x-c)/(x+c+0.04) for x in (l,r,u,d)],axis=0)
def new(c,l,r,u,d): return np.minimum(abs(l+r-2*c)/(l+r+2*c+0.08), abs(u+d-2*c)/(u+d+2*c+0.08))*2
assert new(.6,.6,.1,.6,.6)==0 and new(.4,.3,.5,.3,.5)<1e-12 and new(.4,.5,.5,.5,.5)>0.1
print('cap and grain: ok')

# Burley receiver response: hue and texture survive, bounded by 1.25, Lambert untouched
import numpy as np
R=0.75
def _cur(det,ch): return 1+R*(np.minimum(det*ch,1)-1)
def new(det,ch):
    f=np.maximum(det*ch,1e-6)**R; k=f.max()
    return f*((1+0.25*(1-np.exp(-(k-1)/0.25)))/k if k>1 else 1)
_b=np.array([1.0,0.45,0.3]); _v=[new(d,_b) for d in (0.4,1.0,1.3,1.7)]
assert all(a[0]<b[0] or a[0]==b[0]==1 for a,b in zip(_v,_v[1:])) and max(v.max() for v in _v)<=1.25
assert np.ptp([(v.max()-v.min())/v.max() for v in _v])<1e-6
print('receiver response: ok')
