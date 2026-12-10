#!/usr/bin/env python3
"""NSF register log -> Standard MIDI File, one tick per NES frame.
usage: nsf2mid.py d.log out.mid      (loop found by loopfind.py, played once)"""
import sys,math,struct
import loopfind
TPQ=30; TEMPO=round(1e6/60.0988*TPQ)          # us per quarter note
def midi(p,div): return max(0,min(127,round(69+12*math.log2(1789773/(div*(p+1))/440))))
def level(v): return max(1,min(127,round(127*math.sqrt(v/15))))   # GM CC11 is square law
def vlq(n):
    b=[n&127]
    while n>127: n>>=7; b.insert(0,n&127|128)
    return bytes(b)
def chunk(ev,end):
    out=bytearray(); last=0
    for t,e in sorted(ev,key=lambda x:x[0]):   # stable: keeps order inside a tick
        out+=vlq(t-last)+e; last=t
    out+=vlq(max(0,end-last))+b'\xff\x2f\x00'
    return b'MTrk'+struct.pack('>I',len(out))+bytes(out)
def melody(rows,ch,prog,vc,pc,div,name):
    ev=[(0,b'\xff\x03'+vlq(len(name))+name),(0,bytes((0xC0|ch,prog)))]
    note=None; prev=0; cc=None
    for t,r in enumerate(rows):
        v=r[vc]; n=midi(r[pc],div) if v else None
        attack=n is not None and (n!=note or v>=prev+4)
        if note is not None and (n is None or attack): ev.append((t,bytes((0x80|ch,note,0))))
        if n is not None and level(v)!=cc: cc=level(v); ev.append((t,bytes((0xB0|ch,11,cc))))
        if attack: ev.append((t,bytes((0x90|ch,n,100))))
        note=n; prev=v
    if note is not None: ev.append((len(rows),bytes((0x80|ch,note,0))))
    return chunk(ev,len(rows))
def drums(rows):
    ev=[(0,b'\xff\x03\x05drums')]; prev=0
    for t,r in enumerate(rows):
        v,p=r[9],r[10]
        if v and (not prev or v>=prev+3):
            key=42 if p<=4 else 38 if p<=9 else 36    # hat / snare / kick by noise pitch
            ev+=[(t,bytes((0x99,key,level(v)))),(t+2,bytes((0x89,key,0)))]
        prev=v
    return chunk(ev,len(rows))
def convert(rows):
    found=loopfind.find(rows); silent=(None,)*4
    if found: end=sum(found)
    else:
        end=len(rows)
        while end and loopfind.state(rows[end-1])==silent: end-=1
    rows=rows[:end]
    meta=[(0,b'\xff\x51\x03'+TEMPO.to_bytes(3,'big'))]
    if found: meta+=[(found[0],b'\xff\x06\x09loopStart'),(end,b'\xff\x06\x07loopEnd')]
    tracks=[chunk(meta,end),
            melody(rows,0,80,0,1,16,b'pulse1'),   # GM square lead
            melody(rows,1,80,3,4,16,b'pulse2'),
            melody(rows,2,38,6,7,32,b'triangle'), # synth bass
            drums(rows)]
    return b'MThd'+struct.pack('>IHHH',6,1,len(tracks),TPQ)+b''.join(tracks),found,end
if __name__=='__main__':
    data,found,end=convert([list(map(int,l.split())) for l in open(sys.argv[1])])
    open(sys.argv[2],'wb').write(data)
    print(sys.argv[2],len(data),'loop %d+%d'%found if found else 'no loop %d'%end)
