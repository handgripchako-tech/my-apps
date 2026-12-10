#!/usr/bin/env python3
"""One command: NSF -> PMD .M or MIDI (+ reference wav of the NES sound).
usage: convert.py song.nsf track out.M|out.mid      (track counts from 1)"""
import sys,os,subprocess,tempfile
here=os.path.dirname(os.path.abspath(__file__))
nsf,track,out=sys.argv[1],int(sys.argv[2]),sys.argv[3]
h=open(nsf,'rb').read(128)
if h[:5]!=b'NESM\x1a': sys.exit('not an NSF file')
if not 1<=track<=h[6]: sys.exit('track must be 1..%d'%h[6])
if any(h[112:120]): sys.exit('bank-switched NSF is not supported yet')
if h[123]: sys.exit('expansion sound chips are not supported yet')
with tempfile.TemporaryDirectory() as d:
    exe,log=os.path.join(d,'nsf2wav'),os.path.join(d,'d.log')
    subprocess.run(['gcc','-O2','-w','-o',exe,os.path.join(here,'nsf2wav.c'),'-lm'],check=True)
    with open(log,'w') as e:
        subprocess.run([exe,nsf,str(track-1),'190',os.path.splitext(out)[0]+'.wav'],env=dict(os.environ,LOG='1'),stderr=e,check=True)
    args=[os.path.join(here,'nsf2mid.py'),log,out] if out.lower().endswith(('.mid','.midi')) else [os.path.join(here,'nsf2m.py'),log,'auto',out]
    subprocess.run([sys.executable,*args],check=True)
