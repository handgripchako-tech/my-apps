/* DewPrism (PS1) の曲(.dew)を WAV にする。ゲーム本体の再生処理を読み解いて再現したもの。
   .dew = "DEW1", pklen, wvlen, 表の先頭アドレス, 表の長さ (各u32), 曲データ, 波形, 表 */
#include "wavsink.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>

#define NV 64
#define SR_OUT 44100
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32;

static u8 *pk, *wv, *ex, *seq, *bank; static long pklen, wvlen, exlen; static u32 exbase;
static u32 r32(const u8*p){return p[0]|p[1]<<8|p[2]<<16|(u32)p[3]<<24;}
static u16 r16(const u8*p){return p[0]|p[1]<<8;}
static u8 zero[16];
static u8 *exep(u32 a){ long o=(long)a-(long)exbase; if(o<0||o+8>exlen) return zero; return ex+o; }

typedef struct { int on; u32 ptr; int delay, dcnt, period, cnt, wave, depth, val; } Vib;
typedef struct { int state, reload, cnt, val, step; } Pan;
typedef struct {
  u8 *p; int flags, wait, def, gdef, last, key, vel, vdirty, pdirty;
  int vol, pan, expr, detune, prog, voice; u8 *inst; int ov[5];
  Vib vib; Pan pl; int po_on, po_time, po_cur, po_step, bend;
} Track;
typedef struct { int on, track, key, vel, gate, voice; u8 *reg; } Note;
typedef struct {
  int on; u32 addr, loop; int h1,h2; int16_t buf[28]; int idx; int s[4]; u32 frac;
  int pitch, voll, volr, rev; int env, phase, cnt; int ar,dr,sr,rr,sl,am,sm,rm; long born;
} Voice;

static Track tr[24], trs[24]; static int ntr; static Note nt[NV]; static Voice vc[NV];
static int tempo=114, loops=0, has_snap=0, master_l, master_r; static long now=0;

static int varlen(Track *t){ int a=*t->p++; if(a&0x80){ int b=*t->p++; a=(a&0x7f)<<7|(b&0x7f);} return a; }
static int dtab(int i){ return r16(seq+16+2*(i&31)); }
static int gatecode(Track *t,int c){ return (c&31)==31 ? varlen(t) : dtab(c); }

static void keyoff(int v){ if(v>=0 && v<NV && vc[v].on && vc[v].phase<3){ vc[v].phase=3; vc[v].cnt=0; } }

static void track_reset(Track *t,int flags){ u8 *p=t->p; memset(t,0,sizeof *t); t->p=p; t->flags=flags;
  t->gdef=255; t->key=255; t->vol=127; t->pan=64; t->expr=127; t->voice=-1; }
static void set_prog(Track *t,int n){ int cnt=(r32(bank+12)-12)/4; if(n>=cnt)n=0; t->prog=n; t->inst=bank+r32(bank+12+4*n); }

static u8 *region(Track *t,int key){ u8 *in=t->inst; for(int i=0;i<in[0];i++) if(key<=in[4+16*i+5]) return in+4+16*i; return in+4; }

static void set_vol(Note *n){
  Track *t=&tr[n->track]; Voice *v=&vc[n->voice]; u8 *r=n->reg;
  int lfo=(int16_t)t->pl.val>>8, pan=t->pan+lfo;
  if(r[11]&0x80) pan=(r[11]&0x7f)+lfo;
  if(pan<0)pan=0; if(pan>127)pan=127;
  int x=r[4]*t->vol/127; x=x*t->expr/127; x=x*n->vel/127;
  v->voll=x*(127-pan)/127*master_l/127; v->volr=x*pan/127*master_r/127;
}
static void set_pitch(Note *n){
  static const int ratio[12]={65536,69432,73561,77935,82570,87480,92681,98193,104031,110217,116771,123715};
  Track *t=&tr[n->track]; u8 *r=n->reg;
  int32_t s=(int32_t)(((u32)n->key<<16)+((u32)t->detune<<8)-(60u<<16)+((u32)r[6]<<16)+((u32)r[7]<<8)
      +(u32)t->vib.val+(u32)t->po_cur+(u32)t->bend);
  int k=(s>>16)&0x7f, f=(s>>8)&255;
  int64_t x=((int64_t)(128<<(k/12))*ratio[k%12])>>16;
  x=(x*(int64_t)floor(65536.0*pow(2.0,f/3072.0)))>>16;
  if(x>0x3fff)x=0x3fff; vc[n->voice].pitch=x;
}

static void vib_step(Track *t){
  Vib *v=&t->vib; if(!v->on) return;
  if(v->dcnt){ v->dcnt=(v->dcnt-1)&0xffff; if(v->dcnt) return; }
  v->cnt=(v->cnt-1)&0xffff; if(v->cnt) return; v->cnt=v->period;
  u8 *w=exep(v->ptr);
  if(!(int16_t)r16(w) && !(int16_t)r16(w+2)){ v->ptr+=2*(int16_t)r16(w+4); w=exep(v->ptr); }
  int s=(int16_t)r16(w); v->ptr+=2; int d=v->depth&255;
  int val=(d&0x80)? ((d&0x7f)*s*12)>>6 : (d*s)>>6;
  if(val!=v->val){ v->val=val; t->pdirty=1; }
}
static void porta_step(Track *t){
  if(!t->po_on) return; t->po_cur+=t->po_step; t->pdirty=1;
  if(t->po_step>0 ? t->po_cur<0 : t->po_cur>0) return;
  t->po_cur=0; t->po_on=0;
}
static void pan_step(Track *t){
  Pan *l=&t->pl; if(!l->state) return;
  if(l->state==1||l->state==4) l->val=(int16_t)(l->val+l->step); else l->val=(int16_t)(l->val-l->step);
  l->cnt=(l->cnt-1)&255; if(!l->cnt){ l->state++; l->cnt=l->reload; if(l->state==5)l->state=1; }
  t->vdirty=1;
}

static void keyon(Note *n){
  Track *t=&tr[n->track]; Voice *v=&vc[n->voice]; u8 *r=n->reg;
  u32 off=r32(r); v->addr=v->loop=off; v->h1=v->h2=0; v->idx=28; v->frac=0; memset(v->s,0,sizeof v->s);
  v->on=1; v->env=0; v->phase=0; v->cnt=0; v->born=now;
  int w=r16(r+8); v->am=w>>8&15; v->sm=w>>4&15; v->rm=w&15; u32 a=r32(r+12);
  v->ar=a>>20&127; v->dr=a>>16&15; v->sr=a>>9&127; v->rr=a>>4&31; v->sl=a&15; v->rev=r[10]!=0;
  if(t->ov[0]&0x80) v->ar=t->ov[0]&0x7f;
  if(t->ov[1]&0x80) v->dr=t->ov[1]&15;
  if(t->ov[2]&0x80) v->sr=t->ov[2]&0x7f;
  if(t->ov[3]&0x80) v->sl=t->ov[3]&15;
  if(t->ov[4]&0x80) v->rr=t->ov[4]&31;
  Vib *b=&t->vib; b->on=1; b->cnt=1; b->val=0; b->dcnt=b->delay; b->ptr=r32(exep(0x8009F644+4*b->wave));
}
static int alloc_voice(void){
  int best=-1; for(int i=0;i<NV;i++) if(!vc[i].on) return i;
  for(int i=0;i<NV;i++) if(vc[i].phase==3 && (best<0||vc[i].born<vc[best].born)) best=i;
  return best<0?0:best;
}

static void play_note(int ti,int key,int vel,int gate){
  Track *t=&tr[ti]; int ni=-1; for(int i=0;i<NV;i++) if(!nt[i].on){ni=i;break;}
  if(ni<0) return;
  if((t->flags&8) && !(t->flags&0x10)){
    int diff=t->key-key; t->po_on=1; t->po_cur=diff*65536; t->po_step=-t->po_cur/(t->po_time?t->po_time:1);
  }
  t->key=key; Note *n=&nt[ni]; n->on=1; n->track=ti; n->key=key; n->vel=vel; n->gate=gate>0?gate-1:0;
  n->reg=region(t,key);
  int reuse=(t->flags&0x20) && !(t->flags&0x10) && t->voice>=0 && vc[t->voice].on;
  int v=reuse? t->voice : alloc_voice();
  for(int i=0;i<NV;i++) if(i!=ni && nt[i].on && nt[i].voice==v) nt[i].on=0;
  for(int i=0;i<24;i++) if(i!=ti && tr[i].voice==v) tr[i].voice=-1;
  n->voice=v; t->voice=v;
  set_vol(n);
  if(!reuse){ keyon(n); t->flags&=~0x10; }
  set_pitch(n);
}

static int command(int ti,int c){ /* 0x80 以上のコマンド本体 */
  Track *t=&tr[ti]; int a,b;
  switch(c&31){
  case 0: { u8 *p=t->p; track_reset(t,0); t->p=p; } break;
  case 1: tempo=*t->p++; if(!tempo)tempo=114; break;
  case 2: t->p++; break;
  case 3: set_prog(t,*t->p++); break;
  case 4: t->vol=*t->p++; t->vdirty=1; break;
  case 5: t->pan=*t->p++; t->vdirty=1; break;
  case 6: t->expr=*t->p++; t->vdirty=1; break;
  case 7: { a=*t->p++; b=*t->p++; if(!b)b=1; memset(&t->pl,0,sizeof t->pl);
      if(a){ t->pl.state=1; t->pl.reload=t->pl.cnt=b; t->pl.step=((a<<7)/b)&0xffff; } t->vdirty=1; } break;
  case 8: { int d=*t->p++, per=*t->p++, w=*t->p++, dl=*t->p++; Vib *v=&t->vib;
      v->on=d!=0; v->depth=d; v->period=per?per:256; v->wave=w; v->delay=dl; v->dcnt=dl; v->cnt=1;
      v->ptr=r32(exep(0x8009F644+4*w)); if(!d){v->val=0; t->pdirty=1;} } break;
  case 9: t->p++; return 9;
  case 10: { a=*t->p++; b=*t->p++; int x=a+(b<<7)-8192;
      t->bend=(int)(((int64_t)(x*65536)*0x300c0301LL>>32)>>7); t->pdirty=1; } break;
  case 13: t->p++; break;
  case 14: t->flags|=0x38; t->po_time=*t->p++; break;
  case 15: if(t->flags&0x20) keyoff(t->voice); t->flags&=0xd7; t->po_on=0; t->po_cur=0; t->pdirty=1; break;
  case 16: t->ov[0]=*t->p++|0x80; break;
  case 17: t->ov[1]=*t->p++|0x80; break;
  case 18: t->ov[2]=*t->p++|0x80; break;
  case 19: t->ov[3]=*t->p++|0x80; break;
  case 20: t->ov[4]=*t->p++|0x80; break;
  case 21: t->p++; break;
  }
  return 0;
}

static void events(int ti,int *restart){
  Track *t=&tr[ti]; int guard=0;
  while((t->flags&0x80) && t->wait==0 && guard++<2000){
    int c=*t->p++;
    if(c&0x80){
      int type=c&0x60, mark=0;
      if(type!=0x20 && (c&31)==9 && *t->p){
        if(has_snap){ loops++; memcpy(tr,trs,sizeof tr); *restart=1; return; }
        t->p++; continue;
      }
      if(type==0x20){
        int key=(c&0x10)? t->key+(c&15) : t->key-(c&15);
        t->wait=t->def=t->last; play_note(ti,key&127,t->vel,t->gdef);
      } else {
        if(command(ti,c)==9) mark=1;
        if(t->flags&0x80){
          if(type==0x40) t->def=varlen(t);
          else if(type==0x60) t->def=dtab(*t->p++);
          t->wait=t->def;
        }
      }
      if(mark){ memcpy(trs,tr,sizeof tr); has_snap=1; }
    } else {
      int k=*t->p++, mode=c&0x60, gate;
      if(mode==0){ t->wait=t->def; gate=gatecode(t,c); t->last=t->def; }
      else if(mode==0x20){ gate=gatecode(t,c); t->wait=t->def=t->last=gate; }
      else { int d= mode==0x40? varlen(t) : dtab(*t->p++); t->wait=t->def=t->last=d; gate=gatecode(t,c); }
      t->gdef=gate;
      if(k&0x80) t->vel=*t->p++;
      play_note(ti,k&0x7f,t->vel,gate);
    }
  }
}

static void tick(void){
  for(int i=0;i<NV;i++){ Note *n=&nt[i]; if(!n->on) continue;
    if(n->gate){ n->gate--; continue; }
    Track *t=&tr[n->track];
    if(!(t->flags&8)) keyoff(n->voice);
    else if(t->wait){ keyoff(n->voice); t->po_cur=0; t->po_on=0; t->flags|=0x10; }
    n->on=0;
  }
  for(int pass=0;pass<3;pass++){
    int restart=0;
    for(int i=0;i<ntr && !restart;i++){
      Track *t=&tr[i]; if(!(t->flags&0x80)) continue;
      if(t->wait==0) events(i,&restart);
      if(restart) break;
      if(t->wait) t->wait--;
      vib_step(t); porta_step(t); pan_step(t);
      for(int j=0;j<NV;j++) if(nt[j].on && nt[j].track==i){ if(t->vdirty)set_vol(&nt[j]); if(t->pdirty)set_pitch(&nt[j]); }
      t->vdirty=t->pdirty=0;
    }
    if(!restart) break;
  }
}

/* ---- SPU ---- */
static void env_step(Voice *v){
  int rate, dec, ex_;
  switch(v->phase){
    case 0: rate=v->ar; dec=0; ex_=v->am==5; break;
    case 1: rate=v->dr<<2; dec=1; ex_=1; break;
    case 2: rate=v->sr; dec=(v->sm==3||v->sm==7); ex_=(v->sm==5||v->sm==7); break;
    default: rate=v->rr<<2; dec=1; ex_=v->rm==7; break;
  }
  if(v->cnt>0){ v->cnt--; return; }
  if((v->phase==0||v->phase==2) && rate>=127) return;
  if(v->phase==3 && (rate>>2)>=31) return;
  int sh=rate>>2, st=rate&3;
  int cyc=1<<(sh>11?sh-11:0);
  int step=(dec? -8+st : 7-st) << (sh<11?11-sh:0);
  if(ex_ && !dec && v->env>0x6000) cyc*=4;
  if(ex_ && dec) step=(int)(((int64_t)step*v->env)>>15);
  v->cnt=cyc-1; v->env+=step;
  if(v->env>=0x7fff){ v->env=0x7fff; if(v->phase==0) v->phase=1; }
  if(v->phase==1){ int lim=(v->sl+1)*0x800; if(v->env<=lim){ v->phase=2; v->cnt=0; } }
  if(v->env<0) v->env=0;
  if(v->phase==3 && v->env==0) v->on=0;
}
static void decode(Voice *v){
  static const int f0[5]={0,60,115,98,122}, f1[5]={0,0,-52,-55,-60};
  if((long)v->addr+16>wvlen){ v->on=0; memset(v->buf,0,sizeof v->buf); v->idx=0; return; }
  u8 *b=wv+v->addr; int sh=b[0]&15, fi=b[0]>>4; if(fi>4)fi=0; if(sh>12)sh=9;
  if(b[1]&4) v->loop=v->addr;
  for(int i=0;i<28;i++){
    int nib=(b[2+i/2]>>(i&1?4:0))&15; int s=(int16_t)(nib<<12)>>sh;
    s+=(v->h1*f0[fi]+v->h2*f1[fi]+32)>>6;
    if(s>32767)s=32767; if(s<-32768)s=-32768;
    v->buf[i]=s; v->h2=v->h1; v->h1=s;
  }
  if(b[1]&1){ if(b[1]&2) v->addr=v->loop; else { v->addr=0xfffffff0u; } }
  else v->addr+=16;
  v->idx=0;
}
static float voice_sample(Voice *v){
  float t=(v->frac&4095)/4096.f;
  float p0=v->s[0],p1=v->s[1],p2=v->s[2],p3=v->s[3];
  float y=p1+0.5f*t*(p2-p0+t*(2*p0-5*p1+4*p2-p3+t*(3*(p1-p2)+p3-p0)));
  v->frac+=v->pitch;
  while(v->frac>=4096){
    v->frac-=4096;
    if(v->idx>=28){ if(v->addr==0xfffffff0u){ v->on=0; return 0; } decode(v); }
    v->s[0]=v->s[1]; v->s[1]=v->s[2]; v->s[2]=v->s[3]; v->s[3]=v->buf[v->idx++];
  }
  env_step(v);
  return y*v->env/32768.f;
}

/* 残響（本体の設定の強さに合わせた近似） */
typedef struct { float buf[4096]; int len,pos; float lp; } Comb;
static Comb cb[2][6]; static float ap[2][2][1024]; static int app[2][2];
static float reverb(int ch,float in){
  static const int cl[6]={1557,1617,1491,1422,1277,1356}, al[2]={556,441};
  float out=0;
  for(int i=0;i<6;i++){ Comb *c=&cb[ch][i]; int len=cl[i]+ch*23; float y=c->buf[c->pos];
    c->lp=y*0.65f+c->lp*0.35f; c->buf[c->pos]=in+c->lp*0.80f; c->pos=(c->pos+1)%len; out+=y; }
  out*=0.17f;
  for(int i=0;i<2;i++){ int len=al[i]+ch*23; float b=ap[ch][i][app[ch][i]]; float y=b-out*0.5f;
    ap[ch][i][app[ch][i]]=out+b*0.5f; app[ch][i]=(app[ch][i]+1)%len; out=y; }
  return out;
}

/* 前の曲の状態を全部消す（アプリ内では何度も呼ばれる） */
static void reset_all(void){
  memset(tr,0,sizeof tr); memset(trs,0,sizeof trs); memset(nt,0,sizeof nt); memset(vc,0,sizeof vc);
  memset(cb,0,sizeof cb); memset(ap,0,sizeof ap); memset(app,0,sizeof app);
  ntr=0; tempo=114; loops=0; has_snap=0; master_l=master_r=0; now=0;
}
static u8 *file;
static void unload(void){ free(file); free(pk); free(wv); free(ex); file=pk=wv=ex=NULL; }
static u8 *part(const u8 *p,long n){ u8 *d=calloc(1,n+4096); if(d) memcpy(d,p,n); return d; }

/* 0=読めた, 1=形式が違う */
static int load(const char *path){
  reset_all();
  FILE *f=fopen(path,"rb"); if(!f) return 1;
  fseek(f,0,SEEK_END); long n=ftell(f); rewind(f);
  if(n<20 || n>4*1024*1024){ fclose(f); return 1; }
  file=calloc(1,n); size_t got=file?fread(file,1,n,f):0; fclose(f);
  if(got!=(size_t)n || memcmp(file,"DEW1",4)){ unload(); return 1; }
  pklen=r32(file+4); wvlen=r32(file+8); exbase=r32(file+12); exlen=r32(file+16);
  if(pklen<0x60 || pklen>n || wvlen<0 || wvlen>n || exlen<0 || exlen>n || 20+pklen+wvlen+exlen!=n){ unload(); return 1; }
  pk=part(file+20,pklen); wv=part(file+20+pklen,wvlen); ex=part(file+20+pklen+wvlen,exlen);
  if(!pk||!wv||!ex){ unload(); return 1; }
  u32 so=r32(pk+8);
  if((long)so+128>pklen || memcmp(pk+so,"HOSAV",5)){ unload(); return 1; }
  bank=pk+0x10; seq=pk+so;
  return 0;
}

#define EXPORT __attribute__((visibility("default")))

EXPORT int dew_probe(const char *path, const char *libdir, char *title, char *compo){
  if(title) title[0]=0; if(compo) compo[0]=0;
  if(load(path)) return -1;
  unload(); return 1;
}

static void setup_tracks(float *wet){
  ntr=seq[6]; if(ntr>24)ntr=24;
  *wet=(int16_t)r16(seq+8)/32767.f; if(!seq[7])*wet=0; if(*wet<0)*wet=-*wet;
  master_l=r16(seq+12); master_r=r16(seq+14);
  for(int i=0;i<ntr;i++){ tr[i].p=seq+r16(seq+80+2*i); track_reset(&tr[i],0x80); set_prog(&tr[i],0); }
}
/* 音を作らずに、ループする曲の長さ(フレーム)を出す。ループしない曲は 0 */
static long dry_frames(int want){
  float wet; setup_tracks(&wet);
  double acc=0; long max=SR_OUT*60*10L;
  for(now=0; now<max; now++){
    if(acc<=0){ tick(); acc+=SR_OUT/(tempo*0.8); }
    acc-=1;
    if(loops>=want){ long t=now+(long)(SR_OUT*8); return t<max?t:max; }
    int alive=0; for(int i=0;i<ntr;i++) if(tr[i].flags&0x80) alive++;
    if(!alive) return 0;
  }
  return max;
}

/* 0=成功, 1=読めない, 2=書き出し失敗。fade_sec は使わない（元の変換と同じ8秒） */
EXPORT int dew_to_wav(const char *path, const char *libdir, const char *wav_path,
                      int rate, int want, int fade_sec, char *title, char *compo){
  if(title) title[0]=0; if(compo) compo[0]=0;
  if(load(path)) return 1;
  if(want<1) want=2;
  long total=dry_frames(want);
  unload(); if(load(path)) return 1; /* 数えるのに進めた状態を戻す */
  float wet; setup_tracks(&wet);
  long max=SR_OUT*60*10L; float *out=malloc(sizeof(float)*2*max);
  if(!out){ unload(); return 2; }
  WavSink ws; if(ws_open(&ws,path,wav_path,SR_OUT,total,0)){ free(out); unload(); return 2; }
  double acc=0; long fade_at=-1, ended=-1; int aborted=0;
  for(now=0; now<max; now++){
    if(now && !(now&8191)){ if(render_abort_flag){ aborted=1; break; } ws_pump(&ws,out,now,0); }
    if(acc<=0){ tick(); acc+=SR_OUT/(tempo*0.8); }
    acc-=1;
    float l=0,r=0,wl=0,wr=0; int sounding=0;
    for(int i=0;i<NV;i++){ Voice *v=&vc[i]; if(!v->on) continue; sounding++;
      float s=voice_sample(v); float a=s*v->voll/16384.f, b=s*v->volr/16384.f;
      l+=a; r+=b; if(v->rev){ wl+=a; wr+=b; } }
    l+=reverb(0,wl)*wet; r+=reverb(1,wr)*wet;
    if(fade_at<0 && loops>=want) fade_at=now;
    if(fade_at>=0){ float g=1-(now-fade_at)/(SR_OUT*8.f); if(g<=0) break; l*=g; r*=g; }
    out[2*now]=l; out[2*now+1]=r;
    int alive=0; for(int i=0;i<ntr;i++) if(tr[i].flags&0x80) alive++;
    if(!alive){ if(ended<0)ended=now; if(!sounding || now-ended>SR_OUT*5) { now+=SR_OUT; if(now>max)now=max; 
        for(long k=now-SR_OUT;k<now;k++){ out[2*k]=reverb(0,0)*wet; out[2*k+1]=reverb(1,0)*wet; } break; } }
  }
  if(!aborted) ws_pump(&ws,out,now,1);
  int bad=ws_close(&ws,!aborted); free(out); unload();
  return aborted?RENDER_ABORTED:bad;
}
