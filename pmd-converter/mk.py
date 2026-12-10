import collections,struct,wave,array,re
exec(open('conv.py').read().split('# loop')[0])
exec("def notes"+open('conv.py').read().split('def notes')[1].split('ns=[')[0])
F16=1472.667/256; G=3
q=lambda f:int(round((f-1)*6/F16/G))*G
LOOP=1536
def quant(c):
    n=notes(c); m=[]
    for s,e,p,v in n:   # 1-frame soft attack -> merge
        if m and m[-1][1]-m[-1][0]==1 and s-m[-1][1]<=1 and m[-1][2]==p: m[-1]=[m[-1][0],e,p,max(v,m[-1][3])]
        else: m.append([s,e,p,v])
    out={}
    for s,e,p,v in m:
        a=q(s); b=max(q(e),a+G)
        if a not in out or v>out[a][2]: out[a]=[b,p,v]
    k=sorted(out); return [(a,min(out[a][0],k[i+1] if i+1<len(k) else 10**9),out[a][1],out[a][2]) for i,a in enumerate(k)]
Q=[quant(c) for c in range(4)]
for c in range(4):
    d={a:p for a,b,p,v in Q[c]}
    for sec in range(0,3):
        keys=[a for a in d if sec*256<=a<(sec+1)*256]
    # match rate by 4-bar block against one loop later
    print(c,[ (lambda ks: round(sum(d.get(a+LOOP)==d[a] for a in ks)/max(1,len(ks)),2))([a for a in d if i*384<=a<(i+1)*384]) for i in range(8)])
print('noise periods',collections.Counter((p,) for a,b,p,v in Q[3]))
print('noise len', collections.Counter((p,b-a) for a,b,p,v in Q[3]).most_common(8))
for c in (1,2):
    for base in (384,384+LOOP):
        print(c,base,[(a-base,b-a,p,v) for a,b,p,v in Q[c] if base<=a<base+96])
