import json,math
exp=json.load(open('exp.json'))
got=[list(map(float,l.split())) for l in open('ticks.txt')]
m=lambda f:round(69+12*math.log2(f/440)) if f>0 else 0
for i,n in enumerate('AGH'):
    best=None
    for o in range(-2,3):
        N=min(len(exp[n]),len(got)-3)
        pairs=[(exp[n][t],m(got[t+o][i])) for t in range(2,N)]
        r=sum(a==b for a,b in pairs)/len(pairs)
        snd=[(a,b) for a,b in pairs if a and b]
        p=sum(a==b for a,b in snd)/max(1,len(snd))
        if best is None or r>best[0]: best=(r,p,o,len(snd))
    print(n,'tick match %.4f  pitch match while sounding %.4f offset %d n=%d'%best)
