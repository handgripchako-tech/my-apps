#!/usr/bin/env python3
"""Standard MIDI File -> NSF (2 pulse + triangle + noise).
usage: mid2nsf.py in.mid out.nsf [--p1 CH] [--p2 CH] [--tri CH]     (CH = 1..16)
Without options: triangle = lowest part, pulse1 = highest, pulse2 = next."""
import sys,math,struct
FPS=60.0988
def parse(path):
    """-> notes [(start,end,channel,key,loudness)], loop (start,end) or None; times in frames."""
    d=open(path,'rb').read()
    if d[:4]!=b'MThd': sys.exit('not a MIDI file')
    ntrk,div=struct.unpack('>HH',d[10:14]); p=8+struct.unpack('>I',d[4:8])[0]
    if div&0x8000: sys.exit('SMPTE time division is not supported')
    ev=[]
    for k in range(ntrk):
        while d[p:p+4]!=b'MTrk': p+=8+struct.unpack('>I',d[p+4:p+8])[0]
        q=p+8; p=q+struct.unpack('>I',d[p+4:p+8])[0]; t=0; st=0
        def var():
            nonlocal q
            x=0
            while True:
                b=d[q]; q+=1; x=x<<7|b&127
                if b<128: return x
        while q<p:
            t+=var()
            if d[q]&128: s=d[q]; q+=1
            else: s=st
            if s==0xff:
                kind=d[q]; q+=1; n=var(); ev.append((t,len(ev),0xff,kind,d[q:q+n])); q+=n
            elif s in (0xf0,0xf7): n=var(); q+=n
            else:
                st=s; n=1 if s>>4 in (12,13) else 2
                ev.append((t,len(ev),s,d[q],d[q+1] if n==2 else 0)); q+=n
    ev.sort(key=lambda e:e[:2])
    tempo=500000; last=0; sec=0.0; vol=[100]*16; expr=[127]*16; on={}; notes=[]; mark={}; fr=0
    for t,_,s,a,b in ev:
        sec+=(t-last)*tempo/div/1e6; last=t; fr=round(sec*FPS); ch=s&15
        if s==0xff:
            if a==0x51: tempo=int.from_bytes(b,'big')
            if a==6: mark[bytes(b).lower()]=fr
        elif s>>4==11:
            if a==7: vol[ch]=b
            if a==11: expr[ch]=b
        elif s>>4 in (8,9):
            if (ch,a) in on:
                start,loud=on.pop((ch,a)); notes.append((start,max(start+1,fr),ch,a,loud))
            if s>>4==9 and b: on[ch,a]=(fr,(b/127*vol[ch]/127*expr[ch]/127)**2)
    notes+=[(start,max(start+1,fr),ch,a,loud) for (ch,a),(start,loud) in on.items()]
    loop=(mark[b'loopstart'],mark[b'loopend']) if {b'loopstart',b'loopend'}<=mark.keys() else None
    return notes,loop
def assign(notes,want):
    """Pick a MIDI channel for tri, p1, p2."""
    mean={c:sum(n[3] for n in notes if n[2]==c)/sum(n[2]==c for n in notes)
          for c in {n[2] for n in notes} if c!=9}
    busy={c:sum(n[1]-n[0] for n in notes if n[2]==c) for c in mean}
    main=[c for c in mean if busy[c]>=max(busy.values())*0.15]     # skip tiny parts
    out=dict(want)
    free=lambda: [c for c in main if c not in out.values()]
    if 'tri' not in out and free(): out['tri']=min(free(),key=mean.get)
    for v in ('p1','p2'):
        if v not in out and free(): out[v]=max(free(),key=mean.get)
    return out
def voice_frames(notes,ch,n,low):
    """Per frame (key, loudness) of one channel; chords keep the top (or bottom) note."""
    out=[None]*n
    mine=sorted((x for x in notes if x[2]==ch),key=lambda x:x[0])
    for s,e,_,key,loud in mine:
        for t in range(s,min(e,n)):
            cur=out[t]
            if cur is None or (key<cur[0] if low else key>cur[0]): out[t]=(key,loud,s)
    for t in range(n-1):          # same key struck again: one silent frame before it
        a,b=out[t],out[t+1]
        # (a louder restart is audible by itself; the triangle has no volume)
        if a and b and a[0]==b[0] and a[2]!=b[2] and (low or b[1]<=a[1]): out[t]=None
    return out
def period(key,div,low):
    while key<low: key+=12
    return max(8,min(0x7ff,round(1789773/(div*440*2**((key-69)/12))-1)))
def registers(notes,want,n):
    """Per frame: dict register -> value."""
    part=assign(notes,want)
    print('channels: '+', '.join('%s=ch%d'%(k,v+1) for k,v in sorted(part.items())))
    top=max(x[4] for x in notes) or 1
    v15=lambda loud: max(1,min(15,round(15*loud/top)))
    p1=voice_frames(notes,part.get('p1'),n,False); p2=voice_frames(notes,part.get('p2'),n,False)
    tri=voice_frames(notes,part.get('tri'),n,True)
    drum=[None]*n
    for s,e,ch,key,loud in sorted(notes):
        if ch!=9: continue
        idx,length=(12,6) if key in (35,36) else (3,3) if key in (42,44) else (4,10) if key in (46,49,51) else (7,7)
        for i in range(length):
            if s+i<n: drum[s+i]=(idx,max(1,v15(loud)*(length-i)//length))
    frames=[]
    for t in range(n):
        r={}
        for base,data in ((0,p1),(4,p2)):
            x=data[t]
            if x:
                per=period(x[0],16,33)
                r[base]=0xB0|v15(x[1]); r[base+2]=per&255; r[base+3]=per>>8   # duty 50%
            else: r[base]=0xB0
        if tri[t]:
            per=period(tri[t][0],32,21); r[8]=0xFF; r[10]=per&255; r[11]=per>>8
        else: r[8]=0x80
        if drum[t]: r[12]=0x30|drum[t][1]; r[14]=drum[t][0]; r[15]=0
        else: r[12]=0x30
        frames.append(r)
    return frames
def stream(frames,start):
    """Delta-compressed command stream. -> bytes, offset of the loop point."""
    out=bytearray(); cache={}; wait=0; loop=0
    def flush():
        nonlocal wait
        while wait: x=min(126,wait); out.append(0x80|x); wait-=x
    for t,r in enumerate(frames):
        writes=[(k,v) for k,v in r.items() if cache.get(k)!=v]
        if t==start:
            flush(); loop=len(out); writes=list(r.items()); cache={}
        elif writes: flush()
        for k,v in writes: out+=bytes((k,v)); cache[k]=v
        wait+=1
    flush(); out.append(0xFF)
    return bytes(out),loop
def player(data,loop):
    """6502 code + data, loaded at $8000. -> rom, play address"""
    def asm(prog):
        lab={}; 
        for final in (False,True):
            code=bytearray()
            for item in prog:
                if isinstance(item,str): lab[item]=0x8000+len(code); continue
                op=item[0]
                if len(item)==1: code.append(op)
                elif op in (0xF0,0xD0,0xB0):                       # relative branch
                    rel=lab[item[1]]-(0x8000+len(code)+2) if final else 0
                    code+=bytes((op,rel&255))
                elif isinstance(item[1],str):                      # JMP / JSR label
                    code+=bytes((op,))+struct.pack('<H',lab.get(item[1],0))
                elif op in (0x8D,0x9D): code+=bytes((op,))+struct.pack('<H',item[1])
                else: code+=bytes((op,item[1]&255))
        return bytes(code),lab
    def prog(base,again):
        return [(0xA9,base),(0x85,0),(0xA9,base>>8),(0x85,1),(0xA9,0),(0x85,2),
            (0xA9,0x0F),(0x8D,0x4015),(0xA9,0x08),(0x8D,0x4001),(0x8D,0x4005),(0x60,),
            'play',(0xA5,2),(0xF0,'read'),(0xC6,2),(0x60,),
            'read',(0xA0,0),(0xB1,0),(0x20,'adv'),(0xC9,0x80),(0xB0,'ctrl'),
            (0xAA,),(0xB1,0),(0x20,'adv'),(0x9D,0x4000),(0x4C,'read'),
            'ctrl',(0xC9,0xFF),(0xF0,'again'),(0x29,0x7F),(0x38,),(0xE9,1),(0x85,2),(0x60,),
            'again',(0xA9,again),(0x85,0),(0xA9,again>>8),(0x85,1),(0x4C,'read'),
            'adv',(0xE6,0),(0xD0,'done'),(0xE6,1),'done',(0x60,)]
    code,lab=asm(prog(0,0)); base=0x8000+len(code)
    code,lab=asm(prog(base,base+loop))
    return code+data,lab['play']
def convert(src,dst,want={}):
    notes,loop=parse(src)
    if not notes: sys.exit('no notes')
    if loop and loop[1]>loop[0]: start,n=loop; frames=registers(notes,want,n)
    else:                      # play once, then stay silent
        n=max(x[1] for x in notes); frames=registers(notes,want,n)+[{0:0xB0,4:0xB0,8:0x80,12:0x30}]; start=n
    data,off=stream(frames,start)
    rom,play=player(data,off)
    if len(rom)>0x8000: sys.exit('song too long: %d bytes (max 32768)'%len(rom))
    h=bytearray(128); h[:8]=b'NESM\x1a\x01\x01\x01'
    h[8:14]=struct.pack('<3H',0x8000,0x8000,play)
    h[14:14+31]=dst.rsplit('/',1)[-1].encode('ascii','replace')[:31].ljust(31,b'\0')
    h[0x6e:0x70]=struct.pack('<H',16639); h[0x78:0x7a]=struct.pack('<H',19997)
    open(dst,'wb').write(bytes(h)+rom)
    print(dst,128+len(rom),'bytes,',len(frames),'frames')
if __name__=='__main__':
    a=sys.argv[1:]; want={}
    for k in ('p1','p2','tri'):
        if '--'+k in a:
            i=a.index('--'+k); want[k]=int(a[i+1])-1; del a[i:i+2]
    convert(a[0],a[1],want)
