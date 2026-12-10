import struct
exec(open('mml.py').read().split('voice="""')[0])
# collect drums
D={a:v for a,v in D.items()}
def emit(evs):
    """evs: list of (start,end,bytes_before, note_byte or None for rest, retrig-prefix)"""
    out=bytearray(); t=0; looped=False; vol=None
    def mark():
        nonlocal looped,vol
        out.append(0xF6); looped=True; vol=None
    def span(note,a,b,tie_after=False):
        nonlocal t
        while a<b:
            x=min(255,b-a); out.extend((note,x)); a+=x
            if note!=0x0F and (a<b or tie_after): out.append(0xFB)
        t=b
    for a,b,pre,note,v in evs+[(END,END,b'',None,None)]:
        if not looped and t<=LOOP_AT<=a:
            span(0x0F,t,LOOP_AT); mark()
        span(0x0F,t,a)
        if a==END: break
        segs=[(a,b)] if not (not looped and a<LOOP_AT<b) else [(a,LOOP_AT),(LOOP_AT,b)]
        for j,(x,y) in enumerate(segs):
            if j==1: mark()
            if v is not None and v!=vol: out.extend((0xFD,v)); vol=v
            if j==0: out.extend(pre)
            if note is None: span(0x0F,x,y)
            else: span(note,x,y,tie_after=(j==0 and len(segs)==2))
    out.append(0x80); return out
nib=lambda p,off:((p//12-off)<<4)|(p%12)
A=bytes((0xFC,201,0xFF,0))+emit([(a,b,b'',nib(p,1),118) for a,b,p,v in Q[2]])
G=emit([(a,b,b'',nib(p,2),v) for a,b,p,v in Q[0]])
H=emit([(a,b,b'',nib(p,2),v) for a,b,p,v in Q[1]])
def drums():
    # NES noise -> SSG noise, tick by tick (needs no rhythm ROM)
    seq=[]
    for t in range(END):
        f=min(N-1,int(round(t*F16/6))+1); v,p,_=st[f][3]
        cur=(min(15,v+2),max(1,min(31,round(124800*NP[p]/1789773)))) if v else None
        if seq and seq[-1][0]==cur and t!=LOOP_AT: seq[-1][2]+=1
        else: seq.append([cur,t,1])
    out=bytearray((0xED,0x38)); vol=nf=None
    for cur,t,d in seq:
        if t==LOOP_AT: out.append(0xF6); vol=nf=None
        if cur:
            if cur[0]!=vol: vol=cur[0]; out.extend((0xFD,vol))
            if cur[1]!=nf: nf=cur[1]; out.extend((0xEE,nf))
        while d:
            x=min(255,d); out.extend((0x40 if cur else 0x0F,x)); d-=x
    out.append(0x80); return out
NP=[4,8,16,32,64,96,128,160,202,254,380,508,762,1016,2034,4068]
I=drums()
parts=[A,b'\x80',b'\x80',b'\x80',b'\x80',b'\x80',G,H,I,b'\x80',b'\x80']
pos=0x1A; off=[]; body=bytearray()
for p in parts: off.append(pos); body+=p; pos+=len(p)
r=off[10]
body+=b'\x00\x00'; pos+=2          # no memo
tone=bytes((0, 1,1,1,1, 20,127,127,127, 31,31,31,31, 0,0,0,0, 0,0,0,0, 10,10,10,10, 7))
m=b'\x00'+struct.pack('<11H',*off)+struct.pack('<H',r)+struct.pack('<H',pos)+bytes(body)+tone+b'\x00\xff'
open('TENCHI06.M','wb').write(m); print('size',len(m))
# expected pitch per tick for verification
import json
exp={}
for n,q in (('A',Q[2]),('G',Q[0]),('H',Q[1])):
    arr=[0]*(END+END-LOOP_AT)
    for a,b,p,v in q:
        for t in range(a,b):
            arr[t]=p
            if t>=LOOP_AT: arr[t+LOOP]=p
    exp[n]=arr
json.dump(exp,open('exp.json','w'))
