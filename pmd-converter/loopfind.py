#!/usr/bin/env python3
"""Find intro/loop length (frames) in a nsf2wav register log.
usage: loopfind.py d.log"""
import sys
def state(r):
    """Only what is audible in one frame."""
    p1=(r[0],r[1],r[12]) if r[0] else None
    p2=(r[3],r[4],r[13]) if r[3] else None
    tri=r[7] if r[6] else None
    noise=(r[9],r[10]) if r[9] else None
    return (p1,p2,tri,noise)
def find(rows,min_loop=120,rate=0.025):
    """(intro, loop) or None if the song does not loop.
    Real drivers use fractional tempo, so a pass can be a frame longer or shorter:
    each channel may match one frame early or late."""
    s=[state(r) for r in rows]; n=len(s); silent=(None,)*4
    if n<2*min_loop or all(x==silent for x in s[-min_loop:]): return None
    def miss(t,L):
        a=s[t]; x,y,z=s[t+L-1],s[t+L],s[t+L+1]
        return a!=y and any(a[c]!=y[c] and a[c]!=x[c] and a[c]!=z[c] for c in range(4))
    for L in range(min_loop,n//2):
        flags=[]; bad=0; start=n-L-1; limit=(n-L)*rate
        for t in range(n-L-2,-1,-1):
            flags.append(miss(t,L)); bad+=flags[-1]
            if sum(flags[-16:])>=8 or bad>limit: break     # dense misses = intro reached
            start=t
        if bad>limit+8: continue
        while start<n-L-1 and miss(start,L): start+=1
        length=n-L-1-start
        if length>=L and sum(miss(t,L) for t in range(start,n-L-1))<=length*rate:
            # L-1 passes too thanks to the tolerance: take the length with most exact hits
            L=min(range(L,L+3),key=lambda k:sum(s[t]!=s[t+k] for t in range(start,n-L-3)))
            while start<n-L and s[start]!=s[start+L] and miss(start,min(L,n-start-2)): start+=1
            return start,L
    return None
if __name__=='__main__':
    print(find([list(map(int,l.split())) for l in open(sys.argv[1])]))
