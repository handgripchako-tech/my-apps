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
def find(rows,min_loop=120,rate=0.01):
    """(intro, loop) or None if the song does not loop. Allows 1-2 frame jitter."""
    s=[state(r) for r in rows]; n=len(s); silent=(None,)*4
    if n<2*min_loop or all(x==silent for x in s[-min_loop:]): return None
    for L in range(min_loop,n//2+1):
        start=n-L; bad=run=0
        for t in range(n-L-1,-1,-1):
            if s[t]==s[t+L]: run=0
            else:
                run+=1; bad+=1
                if run>=3 or bad>max(2,(n-L)*rate): break
            start=t
        while start<n-L and s[start]!=s[start+L]: start+=1
        if n-L-start>=L: return start,L     # one whole loop confirmed twice
    return None
if __name__=='__main__':
    print(find([list(map(int,l.split())) for l in open(sys.argv[1])]))
