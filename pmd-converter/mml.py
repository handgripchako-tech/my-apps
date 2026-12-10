import math,wave,array,random,re
exec(open('mk.py').read().split('Q=[quant')[0])
LOOP_AT,END=384,1920
def quantc(c):
    m=[]
    for s,e,p,v in notes(c):
        if m and m[-1][1]-m[-1][0]==1 and s-m[-1][1]<=1 and m[-1][2]==p: m[-1]=[m[-1][0],e,p,max(v,m[-1][3])]
        else: m.append([s,e,p,v])
    # per-channel phase so that equal spacing stays equal
    off=min((x/20 for x in range(-30,31)),key=lambda o:sum(((((s-1-o)*6/F16)/G+.5)%1-.5)**2 for s,e,p,v in m[:600]))
    q=lambda f:int(math.floor((f-1-off)*6/F16/G+.5))*G
    out={}
    for s,e,p,v in m:
        a=max(0,q(s)); b=max(q(e),a+G)
        if a<END and (a not in out or v>out[a][2]): out[a]=[b,p,v]
    k=sorted(out); return [(a,min(out[a][0],k[i+1] if i+1<len(k) else END,END),out[a][1],out[a][2]) for i,a in enumerate(k)]
Q=[quantc(0),quantc(1),quantc(2)]
# drums: one command per hit
hits=[];prev=0
for i,f in enumerate(st):
    v,p,t=f[3]
    if v and (not prev or t or v>prev+2): hits.append((i,p))
    prev=v
D={}
for i,p in hits:
    a=max(0,int(math.floor((i-1)*6/F16/G+.5))*G)
    if a<END: D[a]='h' if p<=4 else 's' if p<=8 else 'b'
NM=['c','c+','d','d+','e','f','f+','g','g+','a','a+','b']
def lens(name,d,rest=False):
    out=[]
    while d>0:
        x=min(d,192); out.append(f'{name}%{x}'); d-=x
    return ''.join(out) if rest else '&'.join(out)
def part(ch,head,evs):
    toks=[];t=0;st_={'o':None,'v':None}
    def rest(a,b):
        nonlocal t
        if 'L' not in toks and t<=LOOP_AT<=b: 
            if LOOP_AT>t: toks.append(lens('r',LOOP_AT-t,True))
            toks.append('L'); st_['o']=st_['v']=None; t=LOOP_AT
        if b>t: toks.append(lens('r',b-t,True)); t=b
    for a,b,p,v in evs:
        rest(t,a)
        segs=[(a,b)] if not a<LOOP_AT<b else [(a,LOOP_AT),(LOOP_AT,b)]
        for j,(x,y) in enumerate(segs):
            o=p//12-1
            if o!=st_['o']: toks.append(f'o{o}'); st_['o']=o
            if v!=st_['v']: toks.append(f'v{v}'); st_['v']=v
            n=lens(NM[p%12],y-x)
            if j==0 and len(segs)==2: toks+= [n+'&','L']; st_['o']=st_['v']=None
            else: toks.append(n)
            t=y
    rest(t,END)
    return wrap(ch,head,toks)
def wrap(ch,head,toks):
    lines=[];cur=f'{ch}\t{head}' if head else f'{ch}\t'
    for k in toks:
        if len(cur)+len(k)>76: lines.append(cur); cur=f'{ch}\t'
        cur+=k+' '
    lines.append(cur); return '\r\n'.join(x.rstrip() for x in lines)
tri=[(a,b,p,13) for a,b,p,v in Q[2]]
# drum part
dt=[];t=0;k=sorted(D)
def adv(b):
    global t
    if 'L' not in dt and t<=LOOP_AT<=b:
        if LOOP_AT>t: dt.append(f'r%{LOOP_AT-t}')
        dt.append('L'); t=LOOP_AT
    while b>t:
        x=min(192,b-t); dt.append(f'r%{x}'); t+=x
for i,a in enumerate(k):
    adv(a); dt.append('\\'+D[a]); adv(k[i+1] if i+1<len(k) else END)
adv(END)
voice="""; FM voice for the triangle (bass)
;      alg fbl
@000   007 000
; ar  dr  sr  rr  sl  tl  ks  ml  dt  ams
 031 000 000 010 000 020 000 001 000 000
 031 000 000 010 000 127 000 001 000 000
 031 000 000 010 000 127 000 001 000 000
 031 000 000 010 000 127 000 001 000 000
"""
txt='\r\n'.join(['#Title\t\tTenchi wo Kurau II track 06','#Composer\tCapcom (converted from NSF)','',voice.replace('\n','\r\n'),
 'AGHI\tt78','',part('A','@0 ',tri),'',part('G','',Q[0]),'',part('H','',Q[1]),'',wrap('I','',dt),''])
open('TENCHI06.MML','w',newline='').write(txt)
# --- preview: render by re-reading the MML itself
SR=22050; spc=SR*60/(156*24)
mix=array.array('d',bytes(8*int((END+LOOP+48)*spc)))
body={c:[] for c in 'AGHI'}
for l in txt.split('\r\n'):
    if l[:2] in ('A\t','G\t','H\t','I\t'): body[l[0]]+=l[2:].split()
random.seed(1)
for ch,tk in body.items():
    tk=[x for x in tk if not x.startswith(('t','@'))]
    lp=tk.index('L'); seq=tk[:lp]+tk[lp+1:]+tk[lp+1:]
    t=0;o=4;v=12
    for w in seq:
        if w[0]=='\\':
            kind=w[1]; n=int(SR*{'h':.03,'s':.1,'b':.12}[kind]); s0=int(t*spc); ph=0
            for i in range(min(n,len(mix)-s0)):
                env=(1-i/n)**2
                x=math.sin(2*math.pi*(120-60*i/n)*i/SR) if kind=='b' else random.uniform(-1,1)
                mix[s0+i]+=x*env*(.5 if kind=='b' else .22 if kind=='s' else .12)
            for m in re.findall(r'r%(\d+)',w): t+=int(m)
        elif w[0]=='o': o=int(w[1:])
        elif w[0]=='v': v=int(w[1:])
        elif w[0]=='r':
            t+=sum(map(int,re.findall(r'%(\d+)',w)))
        else:
            name=re.match(r'[a-g]\+?',w).group(); d=sum(map(int,re.findall(r'%(\d+)',w)))
            f=440*2**(((o+1)*12+NM.index(name)-69)/12)
            s0=int(t*spc); n=int(d*spc)
            for i in range(min(n,len(mix)-s0)):
                ph=(i*f/SR)%1
                if ch=='A': x=(4*abs(ph-.5)-1)*.35
                else: x=(1 if ph<.5 else -1)*.16*2**((v-12)/2)
                mix[s0+i]+=x*min(1,(n-i)/60,i/30+.1)
            t+=d
    print(ch,'clocks',t,'expected',END+END-LOOP_AT)
pk=max(map(abs,mix))
w=wave.open('preview.wav','wb');w.setnchannels(1);w.setsampwidth(2);w.setframerate(SR)
w.writeframes(array.array('h',[int(x/pk*28000) for x in mix]).tobytes());w.close()
print({c:len(x) for c,x in zip('AGH',[tri,Q[0],Q[1]])},len(D))
