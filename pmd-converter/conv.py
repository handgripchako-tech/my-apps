import math,sys,collections
rows=[list(map(int,l.split())) for l in open('t6.log')]
N=len(rows)
def midi(p,c): return round(69+12*math.log2(1789773/((32 if c==2 else 16)*(p+1))/440))
st=[]
for r in rows:
    f=[]
    for c in range(4):
        v,p,t=r[c*3:c*3+3]
        f.append((v, (p if c==3 else midi(p,c)) if v else 0, t))
    st.append(tuple(f))
print('frames',N,'dmc',rows[-1][-1])
# loop: smallest period matching the whole tail
key=[tuple((x[0],x[1]) for x in f) for f in st]
loop=None
for P in range(300,N//2+1):
    i=N-P-1
    while i>=0 and key[i]==key[i+P]: i-=1
    s=i+1
    if N-P-s>=P: loop=(s,P);break
print('loop',loop)
# notes per channel: [start,end,pitch,vol]
def notes(c):
    out=[];cur=None;pv=0
    for i,f in enumerate(st):
        v,p,t=f[c]
        if not v:
            cur=None
        elif cur is None or (c!=3 and p!=cur[2]) or v>=pv+3 or (c==3 and t):
            cur=[i,i+1,p,v];out.append(cur)
        else:
            cur[1]=i+1;cur[3]=max(cur[3],v)
        pv=v
    return out
ns=[notes(c) for c in range(4)]
for c,n in enumerate(ns):
    print(c,len(n),n[:6])
on=sorted({n[0] for l in ns for n in l})
d=collections.Counter(b-a for a,b in zip(on,on[1:]))
print('ioi',d.most_common(10))
