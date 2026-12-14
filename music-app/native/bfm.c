/* ブレイブフェンサー武蔵伝 (PS1) の曲(.bfm)を WAV にする。
   .bfm = ディスク内の曲の塊(.sqv: MIDI風の楽譜 + 0x7000 から VAB)を波形の終わりまで切り出したもの。 */
#include "wavsink.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>

#define NV 48
#define SR_OUT 44100
#define MAXFILE (2*1024*1024)
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32;
static u8 *data, *wv; static long wvlen, size;
typedef struct {
  int on; u32 addr, loop; int h1,h2; int16_t buf[28]; int idx; int s[4]; u32 frac;
  int pitch, rev; int env, phase, cnt; int ar,dr,sr,rr,sl,am,sm,rm; long born;
  int ch, key, vel; const u8 *tone, *prog;
} Voice;
static Voice vc[NV];
typedef struct { int prog, vol, pan, bend; } Chan;
static Chan ch[16];
static u16 r16(const u8*p){return p[0]|p[1]<<8;}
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

static u8 *vab; static int nps; static u32 vagoff[257];

static void apply_pan(float *l,float *r,int p){ if(p<64) *r*=p/64.f; else *l*=(127-p)/63.f; }
static void volume(Voice *v,float *l,float *r){
  Chan *c=&ch[v->ch];
  float x=v->vel/127.f*c->vol/127.f*vab[24]/127.f*v->prog[1]/127.f*v->tone[2]/127.f;
  *l=*r=x; apply_pan(l,r,v->tone[3]); apply_pan(l,r,v->prog[4]); apply_pan(l,r,c->pan); apply_pan(l,r,vab[25]);
}
static void set_pitch(Voice *v){
  const u8 *t=v->tone; int b=ch[v->ch].bend-64;
  double semi=v->key-t[4]+t[5]/128.0+(b>0? b/63.0*t[13] : b/64.0*t[12]);
  double p=4096.0*pow(2.0,semi/12.0); v->pitch=p>0x3fff?0x3fff:(int)p;
}
static void note_off(int c,int key){
  for(int i=0;i<NV;i++) if(vc[i].on && vc[i].ch==c && vc[i].key==key && vc[i].phase<3){ vc[i].phase=3; vc[i].cnt=0; }
}
static void note_on(int c,int key,int vel,long now){
  for(int b=0;b<nps;b++) for(int k=0;k<16;k++){
    const u8 *t=vab+2080+512*b+32*k; int vag=r16(t+22);
    if(r16(t+20)!=ch[c].prog || !vag || vag>256 || key<t[6] || key>t[7]) continue;
    int n=-1; for(int i=0;i<NV;i++) if(!vc[i].on){n=i;break;}
    if(n<0){ n=0; for(int i=1;i<NV;i++) if((vc[i].phase==3)>(vc[n].phase==3) ||
        ((vc[i].phase==3)==(vc[n].phase==3) && vc[i].born<vc[n].born)) n=i; }
    Voice *v=&vc[n]; memset(v,0,sizeof *v);
    u16 a=r16(t+16), s=r16(t+18);
    v->on=1; v->addr=v->loop=vagoff[vag-1]; v->idx=28; v->born=now; v->ch=c; v->key=key; v->vel=vel;
    v->tone=t; v->prog=vab+32+16*(ch[c].prog&127); v->rev=(t[1]&4)!=0;
    v->am=(a>>15)?5:1; v->ar=a>>8&127; v->dr=a>>4&15; v->sl=a&15;
    int ex_=s>>15, dn=s>>14&1; v->sm=dn?(ex_?7:3):(ex_?5:1); v->sr=s>>6&127;
    v->rm=(s>>5&1)?7:3; v->rr=s&31; set_pitch(v);
  }
}

static const u8 *mp;
static u32 vlq(void){ u32 v=0; int c,n=0; do{ c=*mp++; v=v<<7|(c&127); }while((c&128) && ++n<4); return v; }

static void unload(void){ free(data); data=NULL; }
/* 0=読めた, 1=形式が違う */
static int load(const char *path){
  memset(vc,0,sizeof vc); memset(cb,0,sizeof cb); memset(ap,0,sizeof ap); memset(app,0,sizeof app);
  FILE *f=fopen(path,"rb"); if(!f) return 1;
  fseek(f,0,SEEK_END); size=ftell(f); rewind(f);
  if(size<0x7000+2080+1024 || size>MAXFILE){ fclose(f); return 1; }
  data=calloc(1,size+4096); size_t got=data?fread(data,1,size,f):0; fclose(f);
  if(got!=(size_t)size){ unload(); return 1; }
  vab=data+0x7000;
  if(memcmp(data,".sqv",4) || memcmp(data+16,"MThd",4) || memcmp(vab,"pBAV",4)){ unload(); return 1; }
  nps=r16(vab+18); int nvs=r16(vab+22);
  if(nps<1 || nps>128 || nvs>255 || 0x7000+2080+512*nps+512>0xA800 || size<0xA800){ unload(); return 1; }
  u8 *tab=vab+2080+512*nps; wv=data+0xA800; /* 波形本体は塊の先頭から固定の位置 */
  u32 sum=0; memset(vagoff,0,sizeof vagoff);
  for(int i=0;i<=nvs;i++){ sum+=r16(tab+2*i)*8u; vagoff[i]=sum; }
  wvlen=sum;
  if(wv+wvlen>data+size){ unload(); return 1; }
  return 0;
}

#define EXPORT __attribute__((visibility("default")))

EXPORT int bfm_probe(const char *path, const char *libdir, char *title, char *compo){
  if(title) title[0]=0; if(compo) compo[0]=0;
  if(load(path)) return -1;
  unload(); return 1;
}

/* 音を作らずに楽譜を進めて、ループする曲の長さ(フレーム)を出す。ループしない曲は 0 */
static long dry_frames(int want){
  for(int i=0;i<16;i++){ ch[i].prog=0; ch[i].vol=127; ch[i].pan=64; ch[i].bend=64; }
  int div=data[16+12]<<8|data[16+13];
  mp=data+16+22;
  const u8 *lp=NULL; int lst=0, st=0, nrm=0, nrl=0, ended=0, loops=0;
  double tempo=500000, wait=0; float wet=0.3f;
  long max=SR_OUT*60*8L, now;
  wait=vlq()*tempo/div*SR_OUT/1e6;
  for(now=0; now<max; now++){
    int guard=0;
    while(!ended && wait<=0 && guard++<10000){
      if(mp>=data+0x7000){ ended=1; break; }
      int c=*mp;
      if(c==0xff){
        int type=mp[1]; mp+=2; u32 len=vlq();
        if(type==0x51) tempo=mp[0]<<16|mp[1]<<8|mp[2];
        mp+=len; if(type==0x2f){ ended=1; break; }
      } else {
        if(c&0x80){ st=c; mp++; }
        int k=st&0xf0, n=st&15;
        if(k==0x80) note_off(n,*mp++);
        else if(k==0x90){ int key=*mp++, vel=*mp++; if(vel){ note_on(n,key,vel,now); } else note_off(n,key); }
        else if(k==0xc0) ch[n].prog=*mp++;
        else if(k==0xd0) mp++;
        else if(k==0xe0){ ch[n].bend=*mp++; for(int i=0;i<NV;i++) if(vc[i].on && vc[i].ch==n) set_pitch(&vc[i]); }
        else { int cc=*mp++, val=*mp++;
          if(cc==7) ch[n].vol=val; else if(cc==10) ch[n].pan=val; else if(cc==98) nrl=val;
          else if(cc==6 && nrm==16 && nrl==16) wet=val/127.f;
          else if(cc==99){ nrm=val;
            if(val==20){ /* ループ先頭: 次の時間待ちから */ lp=mp; lst=st; }
            if(val==30 && lp){ mp=lp; st=lst; loops++; } } }
      }
      wait+=vlq()*tempo/div*SR_OUT/1e6;
    }
    wait-=1;
    if(loops>=want){ long t=now+(long)(SR_OUT*8); return t<max?t:max; }
    if(ended) return 0;
  }
  (void)wet; return max;
}

/* 0=成功, 1=読めない, 2=書き出し失敗。fade_sec は使わない（8秒） */
EXPORT int bfm_to_wav(const char *path, const char *libdir, const char *wav_path,
                      int rate, int want, int fade_sec, char *title, char *compo){
  if(title) title[0]=0; if(compo) compo[0]=0;
  if(load(path)) return 1;
  if(want<1) want=2;
  long total=dry_frames(want);
  unload(); if(load(path)) return 1; /* 数えるのに進めた状態を戻す */
  for(int i=0;i<16;i++){ ch[i].prog=0; ch[i].vol=127; ch[i].pan=64; ch[i].bend=64; }
  int div=data[16+12]<<8|data[16+13];
  mp=data+16+22;
  const u8 *lp=NULL; int lst=0, st=0, nrm=0, nrl=0, ended=0, loops=0;
  double tempo=500000, wait=0; float wet=0.3f;
  long max=SR_OUT*60*8L, now, fade=-1, endat=-1; float *out=calloc(max*2,sizeof(float));
  if(!out){ unload(); return 2; }
  WavSink ws; if(ws_open(&ws,path,wav_path,SR_OUT,total,0)){ free(out); unload(); return 2; }
  int aborted=0;
  wait=vlq()*tempo/div*SR_OUT/1e6;
  for(now=0; now<max; now++){
    if(now && !(now&8191)){ if(render_abort_flag){ aborted=1; break; } ws_pump(&ws,out,now,0); }
    int guard=0;
    while(!ended && wait<=0 && guard++<10000){
      if(mp>=data+0x7000){ ended=1; break; }
      int c=*mp;
      if(c==0xff){
        int type=mp[1]; mp+=2; u32 len=vlq();
        if(type==0x51) tempo=mp[0]<<16|mp[1]<<8|mp[2];
        mp+=len; if(type==0x2f){ ended=1; break; }
      } else {
        if(c&0x80){ st=c; mp++; }
        int k=st&0xf0, n=st&15;
        if(k==0x80) note_off(n,*mp++);
        else if(k==0x90){ int key=*mp++, vel=*mp++; if(vel){ note_on(n,key,vel,now); } else note_off(n,key); }
        else if(k==0xc0) ch[n].prog=*mp++;
        else if(k==0xd0) mp++;
        else if(k==0xe0){ ch[n].bend=*mp++; for(int i=0;i<NV;i++) if(vc[i].on && vc[i].ch==n) set_pitch(&vc[i]); }
        else { int cc=*mp++, val=*mp++;
          if(cc==7) ch[n].vol=val; else if(cc==10) ch[n].pan=val; else if(cc==98) nrl=val;
          else if(cc==6 && nrm==16 && nrl==16) wet=val/127.f;
          else if(cc==99){ nrm=val;
            if(val==20){ /* ループ先頭: 次の時間待ちから */ lp=mp; lst=st; }
            if(val==30 && lp){ mp=lp; st=lst; loops++; } } }
      }
      wait+=vlq()*tempo/div*SR_OUT/1e6;
    }
    wait-=1;
    float l=0,r=0,wl=0,wr=0; int sounding=0;
    for(int i=0;i<NV;i++){ Voice *v=&vc[i]; if(!v->on) continue; sounding++;
      float a,b; volume(v,&a,&b); float s=voice_sample(v)*0.5f; a*=s; b*=s;
      l+=a; r+=b; if(v->rev){ wl+=a; wr+=b; } }
    l+=reverb(0,wl)*wet; r+=reverb(1,wr)*wet;
    if(fade<0 && loops>=want) fade=now;
    if(fade>=0){ float g=1-(now-fade)/(SR_OUT*8.f); if(g<=0) break; l*=g; r*=g; }
    out[2*now]=l; out[2*now+1]=r;
    if(ended){ if(endat<0) endat=now; if(now-endat>SR_OUT && (!sounding || now-endat>SR_OUT*5)) break; }
  }
  if(!aborted) ws_pump(&ws,out,now,1);
  int bad=ws_close(&ws,!aborted); free(out); unload();
  return aborted?RENDER_ABORTED:bad;
}
