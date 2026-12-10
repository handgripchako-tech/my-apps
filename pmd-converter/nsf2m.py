#!/usr/bin/env python3
"""NSF register log -> PMD .M, one tick per NES frame (envelopes and duty kept).
usage: nsf2m.py log intro_frames loop_frames out.M [solo: tri|p1|p2|noise]
       nsf2m.py log auto out.M [solo]        (loop found by loopfind.py)"""
import sys,math,struct
import loopfind
log=sys.argv[1]
rows=[list(map(int,l.split())) for l in open(log)]
if sys.argv[2]=='auto':
    found=loopfind.find(rows); rest=sys.argv[3:]
    if found: intro,loop=found; print('loop: intro %d, length %d frames'%found)
    else:                                  # one-shot song: cut the trailing silence
        silent=(None,)*4; end=len(rows)
        while end and loopfind.state(rows[end-1])==silent: end-=1
        intro,loop=None,0; print('no loop: %d frames'%end)
else:
    intro,loop=int(sys.argv[2]),int(sys.argv[3]); rest=sys.argv[4:]
out=rest[0]
solo=rest[1] if len(rest)>1 else None
END=end if intro is None else intro+loop
rows=rows[:END]
NP=[4,8,16,32,64,96,128,160,202,254,380,508,762,1016,2034,4068]
TRIM={'tri':-9,'p':0,'noise':-2}   # level trim measured against the NES mix
def midi(p,div): return round(69+12*math.log2(1789773/(div*(p+1))/440))
def nib(m): return ((m//12-1)<<4)|(m%12)
def pulse(r,c):
    v,p=r[c*3],r[c*3+1]
    if not v: return None
    duty=r[12+c]
    voice={2:1,1:2,3:2,0:3}[duty]
    vol=max(1,min(127,round(115+20*math.log10(v/15)/0.75)+TRIM['p']))
    vol-=(4 if voice==2 else 0)+(2 if c==1 else 0)-(3 if c==0 else 0)
    return (nib(midi(p,16)),vol,voice,None)
def tri(r):
    return (nib(midi(r[7],32)),max(1,min(127,120+TRIM['tri'])),0,None) if r[6] else None
def noise(r):
    v,p=r[9],r[10]
    if not v: return None
    return (0x40,max(1,min(15,v+2+TRIM['noise'])),None,max(1,min(31,round(124800*NP[p]/1789773))))
def track(states,head=b''):
    runs=[]
    for t,s in enumerate(states):
        if runs and runs[-1][0]==s and t!=intro: runs[-1][2]+=1
        else: runs.append([s,t,1])
    o=bytearray(head); last=[None,None,None]; prev=None
    for i,(s,t,d) in enumerate(runs):
        if t==intro: o.append(0xF6); last=[None,None,None]
        if s is None:
            while d: x=min(255,d); o.extend((0x0F,x)); d-=x
            continue
        note,vol,voice,nf=s
        if voice is not None and voice!=last[1]: o.extend((0xFF,voice)); last[1]=voice
        if vol!=last[0]: o.extend((0xFD,vol)); last[0]=vol
        if nf is not None and nf!=last[2]: o.extend((0xEE,nf)); last[2]=nf
        nxt=runs[i+1][0] if i+1<len(runs) else None
        while d:
            x=min(255,d); o.extend((note,x)); d-=x
            if d or (nxt is not None and nf is None): o.append(0xFB)   # tie: no re-attack
    o.append(0x80); return bytes(o)
def want(n): return solo in (None,n)
empty=b'\x80'
parts=[empty]*11
tempo=bytes((0xFC,198))   # timer B: about one tick per NES frame
parts[0]=tempo+(track([tri(r) for r in rows]) if want('tri') else track([None]*END))
if want('p1'): parts[1]=track([pulse(r,0) for r in rows])
if want('p2'): parts[2]=track([pulse(r,1) for r in rows])
if want('noise'): parts[8]=track([noise(r) for r in rows],bytes((0xED,0x38)))
def voice(num,alg,fb,ml,tl):          # slot order in the file: op1, op3, op2, op4
    return bytes([num]+ml+tl+[31]*4+[0]*4+[0]*4+[10]*4+[fb<<3|alg])
tones=(voice(0,7,0,[1,1,1,1],[20,127,127,127])      # triangle: sine
      +voice(1,4,0,[2,1,1,1],[34,127,20,127])       # 50% pulse: odd harmonics
      +voice(2,4,5,[1,1,1,1],[32,127,20,127])       # 25% pulse: all harmonics
      +voice(3,4,6,[3,1,1,1],[30,127,20,127]))      # 12.5% pulse: thinner
pos=0x1A; off=[]; body=bytearray()
for p in parts: off.append(pos); body+=p; pos+=len(p)
body+=b'\x00\x00'; pos+=2
m=b'\x00'+struct.pack('<11H',*off)+struct.pack('<H',off[10])+struct.pack('<H',pos)+bytes(body)+tones+b'\x00\xff'
assert len(m)<65535
open(out,'wb').write(m); print(out,len(m))
