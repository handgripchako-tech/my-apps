#define GBA_APP
/* GBAのMP2K(Sappy)曲を48kHz/浮動小数で鳴らし直す。
   gba_synth ROM list            … 曲一覧
   gba_synth ROM 番号 out.wav     … 1曲をWAVに */
#include "wavsink.h"
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <math.h>

#define SR 48000
#define FPS 59.7275
#define ROMBASE 0x08000000u
#define MAXV 64
#define TAPS 16
#define PHASES 512

static uint8_t *rom; static long romsize;
static int dry;       /* 音を作らず楽譜だけたどる */
static uint8_t *seen;  /* 詰めるときだけ使う */
static void mark(long o,long n){ if(seen) for(long i=o<0?0:o;i<o+n&&i<romsize;i++) seen[i]=1; }
static int solo=-1; static int used[16][5]; static double rate[16]; static int lo[16], hi[16];

static uint32_t u32(long o){ mark(o,4); return o>=0&&o+4<=romsize ? rom[o]|rom[o+1]<<8|rom[o+2]<<16|(uint32_t)rom[o+3]<<24 : 0; }
static long ptr(long o){ uint32_t v=u32(o); return v>=ROMBASE && v-ROMBASE<(uint32_t)romsize ? (long)(v-ROMBASE) : -1; }
static int u8(long o){ mark(o,1); return o>=0&&o<romsize ? rom[o] : 0; }

/* ---- 曲テーブル ---- */
static int header_ok(long h){
    if(h<0||h+8>romsize) return 0;
    int n=rom[h]; if(n>16) return 0;
    if(n==0) return 1;
    if(ptr(h+4)<0) return 0;
    for(int i=0;i<n;i++) if(ptr(h+8+4*i)<0) return 0;
    return 1;
}
static int entry_ok(long o){
    long h=ptr(o); if(h<0||(h&3)) return 0;
    int ms=rom[o+4]|rom[o+5]<<8, me=rom[o+6]|rom[o+7]<<8;
    return ms<32 && me<32 && header_ok(h);
}
static long find_table(int *count){
    long best=-1; int bestscore=0, bestn=0;
    for(long o=0;o+8<=romsize;){
        if(!entry_ok(o)){ o+=4; continue; }
        int n=0, score=0;
        while(o+8*(long)n+8<=romsize && entry_ok(o+8*(long)n)){ if(rom[ptr(o+8*(long)n)]) score++; n++; }
        if(score>bestscore){ best=o; bestscore=score; bestn=n; }
        o+=8*(long)n;
    }
    *count=bestn; return best;
}

/* ---- 声 ---- */
typedef struct {
    int on, dying, track, key, midikey, vel, gate, tied, rel;
    int type, stage, env, cnt, goal, sus;
    int A,D,S,R, rpan;
    float *data; long wav; int len, loopst, looped; double pos, basefreq;
    int fixed, duty; uint32_t lfsr; double nph;
    double l, r, pl, pr;   /* 目標音量と直前音量 */
} Voice;

typedef struct {
    long pc, ret[3]; int depth, rept, on, loops, wait, status;
    int key, vel, gatelen, prog, vol, pan, bend, bendr, tune, keyshift;
    int lfos, lfodl, lfodlc, lfoc, mod, modt, modm;
    uint8_t voice[12]; int hasvoice;
} Track;

static Voice V[MAXV]; static Track T[16];
static int ntr, tempo=150; static long vg; static double mixrate=13379;

static const int LEN[49]={0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,
    28,30,32,36,40,42,44,48,52,54,56,60,64,66,68,72,76,78,80,84,88,90,92,96};

static void trk_vol(Track *t,int *mr,int *ml){
    int x=t->vol*64>>5; if(t->modt==1) x=x*(t->modm+128)>>7;
    int y=2*t->pan; if(t->modt==2) y+=t->modm;
    if(y<-128) y=-128; if(y>127) y=127;
    *mr=(y+128)*x>>8; *ml=(127-y)*x>>8;
}
static double trk_pitch(Track *t){  /* 半音単位のずれ */
    int x=(t->tune+t->bend*t->bendr)*4 + t->keyshift*256;
    if(t->modt==0) x+=16*t->modm;
    return x/256.0;
}

/* ---- 楽器データの雑音取り(8bit化で乗ったサー音を周波数ごとに抑える) ---- */
#define FN 1024
#define HOP (FN/4)
static double NRK=3.0;  /* 強さ。0で無効 */
static void fft(double *re,double *im,int inv){
    for(int i=1,j=0;i<FN;i++){ int b=FN>>1; for(;j&b;b>>=1) j^=b; j|=b;
        if(i<j){ double t=re[i];re[i]=re[j];re[j]=t; t=im[i];im[i]=im[j];im[j]=t; } }
    for(int len=2;len<=FN;len<<=1){ double a=2*M_PI/len*(inv?1:-1);
        for(int i=0;i<FN;i+=len) for(int k=0;k<len/2;k++){
            double c=cos(a*k), sn=sin(a*k); int u=i+k, v=u+len/2;
            double x=re[v]*c-im[v]*sn, y=re[v]*sn+im[v]*c;
            re[v]=re[u]-x; im[v]=im[u]-y; re[u]+=x; im[u]+=y; } }
}
static struct { long wav; int len,loopst,looped; float *d; } C[256]; static int nc;
static float *clean_sample(long wav,int len,int loopst,int looped){
    for(int i=0;i<nc;i++) if(C[i].wav==wav&&C[i].len==len&&C[i].loopst==loopst&&C[i].looped==looped) return C[i].d;
    int L=looped?len-loopst:0;
    int first=0; if(looped){ first=loopst; while(first<loopst+2*FN) first+=L; }
    int ext=looped?first+L+2*FN:len;
    long total=ext+2L*FN;
    double *in=calloc(total,sizeof *in), *out=calloc(total,sizeof *out);
    for(int i=0;i<ext;i++){ int j=i; if(looped&&i>=len) j=loopst+(i-loopst)%L; in[FN+i]=(int8_t)rom[wav+j]/128.0; }
    double w[FN], w2=0; for(int i=0;i<FN;i++){ w[i]=0.5-0.5*cos(2*M_PI*i/FN); w2+=w[i]*w[i]; }
    double pn=w2/(128.0*128.0*12);  /* 8bitの丸め誤差の大きさ */
    for(long o=0;o+FN<=total;o+=HOP){
        double re[FN], im[FN], P[FN], G[FN];
        for(int i=0;i<FN;i++){ re[i]=in[o+i]*w[i]; im[i]=0; }
        fft(re,im,0);
        for(int i=0;i<FN;i++) P[i]=re[i]*re[i]+im[i]*im[i];
        for(int i=0;i<FN;i++){ double q=(P[(i+FN-1)%FN]+P[i]+P[(i+1)%FN])/3;
            G[i]=1-NRK*pn/(q+1e-12); if(G[i]<0.06) G[i]=0.06; }
        for(int i=0;i<FN;i++){ re[i]*=G[i]; im[i]*=G[i]; }
        fft(re,im,1);
        for(int i=0;i<FN;i++) out[o+i]+=re[i]/FN*w[i]/1.5;
    }
    float *d=malloc(len*sizeof *d);
    for(int i=0;i<len;i++) d[i]=out[FN+((looped&&i>=loopst)?first+(i-loopst):i)];
    free(in); free(out);
    if(nc<256){ C[nc].wav=wav; C[nc].len=len; C[nc].loopst=loopst; C[nc].looped=looped; C[nc].d=d; nc++; }
    return d;
}

static void note_on(int ti,int key,int vel,int gate,int tied){
    Track *t=&T[ti]; if(!t->hasvoice) return;
    uint8_t e[12]; memcpy(e,t->voice,12);
    int playkey=key, rpan=0;
    if(e[0]&0xC0){
        long sub=(long)(e[4]|e[5]<<8|e[6]<<16|(uint32_t)e[7]<<24)-ROMBASE;
        int idx=key;
        if(e[0]&0x40){
            long tab=(long)(e[8]|e[9]<<8|e[10]<<16|(uint32_t)e[11]<<24)-ROMBASE;
            idx=u8(tab+key);
        }
        int drum=e[0]&0x80;
        if(sub<0||sub+12*idx+12>romsize) return;
        mark(sub+12*idx,12); memcpy(e,rom+sub+12*idx,12);
        if(e[0]&0xC0) return;
        if(drum){ playkey=e[1]; if(e[3]&0x80) rpan=((int)e[3]-0xC0)*2; }
    }
    Voice *v=NULL; int psg=e[0]&7;
    if(psg){  /* PSGは種類ごとに1音 */
        for(int i=0;i<MAXV;i++) if(V[i].on && V[i].type==psg && !V[i].dying){ V[i].dying=1; V[i].l=V[i].r=0; }
    }
    if(!v) for(int i=0;i<MAXV;i++) if(!V[i].on){ v=&V[i]; break; }
    if(!v) v=&V[0];
    memset(v,0,sizeof *v);
    v->track=ti; v->key=playkey; v->midikey=key; v->vel=vel; v->gate=gate; v->tied=tied;
    v->type=psg; v->A=e[8]; v->D=e[9]; v->S=e[10]; v->R=e[11]; v->rpan=rpan;
    uint32_t w=e[4]|e[5]<<8|e[6]<<16|(uint32_t)e[7]<<24;
    if(psg==0){
        long o=(long)w-ROMBASE; if(o<0||o+16>romsize) return;
        mark(o,16); if(rom[o]==1) return;  /* 圧縮波形は未対応 */
        v->looped=(rom[o+3]&0xC0)!=0; v->basefreq=u32(o+4)/1024.0;
        v->loopst=u32(o+8); v->len=u32(o+12); v->wav=o+16; v->fixed=(e[0]&8)!=0;
        if(v->len<=0||v->wav+v->len>romsize) return;
        if(v->loopst>=v->len) v->looped=0;
        mark(v->wav,v->len); v->data=dry?NULL:clean_sample(v->wav,v->len,v->loopst,v->looped);
    } else if(psg==3){
        long o=(long)w-ROMBASE; if(o<0||o+16>romsize) return; v->wav=o; mark(o,16);
    } else v->duty=w&3;
    if(psg){ v->A&=7; v->D&=7; v->S&=15; v->R&=7; v->lfsr=0x7FFF; }
    v->on=1; v->stage=0;
    used[ti][psg<5?psg:0]++; if(!psg) rate[ti]+=v->basefreq;
    if(!lo[ti]||key<lo[ti]) lo[ti]=key; if(key>hi[ti]) hi[ti]=key;
    if(solo>=0 && ti!=solo) v->on=0;
}

static void track_tick(int ti){
    Track *t=&T[ti]; if(!t->on) return;
    for(int i=0;i<MAXV;i++){ Voice *v=&V[i];
        if(v->on && v->track==ti && !v->rel && !v->tied && --v->gate<=0) v->rel=1; }
    int guard=0;
    while(t->on && t->wait==0){
        if(++guard>10000){ t->on=0; break; }
        int c=u8(t->pc);
        if(c<0x80){ c=t->status; if(c<0xBD){ t->on=0; break; } }
        else { t->pc++; if(c>=0xBD) t->status=c; }
        if(c>=0xCF){  /* 音符 */
            int tied=(c==0xCF), gate=tied?0:LEN[c-0xCF];
            if(u8(t->pc)<0x80){ t->key=u8(t->pc++);
                if(u8(t->pc)<0x80){ t->vel=u8(t->pc++);
                    if(u8(t->pc)<0x80) gate+=u8(t->pc++); } }
            note_on(ti,t->key,t->vel,gate,tied);
        } else if(c<=0xB0){ t->wait=LEN[c-0x80]; }
        else switch(c){
            case 0xB1: t->on=0;
                for(int i=0;i<MAXV;i++) if(V[i].on&&V[i].track==ti) V[i].rel=1; break;
            case 0xB2: { long d=ptr(t->pc); if(d<0){t->on=0;break;} if(d<t->pc) t->loops++; t->pc=d; } break;
            case 0xB3: if(t->depth<3){ t->ret[t->depth++]=t->pc+4; long d=ptr(t->pc); if(d<0) t->on=0; else t->pc=d; } else t->on=0; break;
            case 0xB4: if(t->depth>0) t->pc=t->ret[--t->depth]; break;
            case 0xB5: { int n=u8(t->pc); long d=ptr(t->pc+1);
                if(n==0||++t->rept<n){ if(d>=0) t->pc=d; else t->on=0; } else { t->rept=0; t->pc+=5; } } break;
            case 0xB9: { int op=u8(t->pc); t->pc+=3; if(op>5) t->pc+=4; } break;
            case 0xBA: t->pc++; break;
            case 0xBB: tempo=u8(t->pc++)*2; break;
            case 0xBC: t->keyshift=(int8_t)u8(t->pc++); break;
            case 0xBD: { int p=u8(t->pc++); long o=vg+12L*p; t->prog=p;
                if(o>=0&&o+12<=romsize){ mark(o,12); memcpy(t->voice,rom+o,12); t->hasvoice=1; } } break;
            case 0xBE: t->vol=u8(t->pc++); break;
            case 0xBF: t->pan=u8(t->pc++)-64; break;
            case 0xC0: t->bend=u8(t->pc++)-64; break;
            case 0xC1: t->bendr=u8(t->pc++); break;
            case 0xC2: t->lfos=u8(t->pc++); if(!t->lfos){t->modm=0;t->lfoc=0;} break;
            case 0xC3: t->lfodl=u8(t->pc++); break;
            case 0xC4: t->mod=u8(t->pc++); if(!t->mod){t->modm=0;t->lfoc=0;} break;
            case 0xC5: t->modt=u8(t->pc++); break;
            case 0xC8: t->tune=u8(t->pc++)-64; break;
            case 0xCD: { int x=u8(t->pc++);  /* XCMD */
                if(x==8||x==9) t->pc++;               /* 疑似エコー */
                else if(x==1) t->pc+=4;
                else if(x==12) t->pc+=2; else t->pc++; } break;
            case 0xCE: { int k=t->key; if(u8(t->pc)<0x80) k=t->key=u8(t->pc++);
                for(int i=0;i<MAXV;i++){ Voice *v=&V[i];
                    if(v->on&&v->track==ti&&v->tied&&!v->rel&&v->midikey==k){ v->rel=1; break; } } } break;
            default: t->pc++; break;
        }
    }
    if(t->wait>0) t->wait--;
    if(t->lfos && t->mod){
        if(t->lfodlc) t->lfodlc--;
        else { t->lfoc=(t->lfoc+t->lfos)&255;
            int s=(int8_t)t->lfoc; int val=(s>=-64&&s<=63)?s:128-t->lfoc;
            t->modm=t->mod*val>>6; }
    }
}

/* 60Hzごとのエンベロープと音量 */
static void env_frame(Voice *v){
    if(v->dying) return;
    Track *t=&T[v->track]; int mr,ml; trk_vol(t,&mr,&ml);
    int r=v->vel*mr*(128+v->rpan)>>14, l=v->vel*ml*(127-v->rpan)>>14;
    if(r>255) r=255; if(l>255) l=255;
    if(!v->type){
        if(v->rel && v->stage<3) v->stage=3;
        if(v->stage==0){ v->env+=v->A; if(v->env>=255){v->env=255;v->stage=1;} }
        else if(v->stage==1){ v->env=v->env*v->D>>8; if(v->env<=v->S){v->env=v->S;v->stage=2; if(!v->S) v->on=0;} }
        else if(v->stage==3){ v->env=v->env*v->R>>8; if(!v->env) v->on=0; }
        v->r=r*v->env/255.0/256.0; v->l=l*v->env/255.0/256.0;
    } else {
        int goal=(r+l)>>4; if(goal>15) goal=15;
        int sus=(goal*v->S+15)>>4;
        if(v->rel && v->stage<3){ v->stage=3; v->cnt=v->R; if(!v->R) v->on=0; }
        if(v->stage==0){
            if(!v->A){ v->env=goal; v->stage=1; v->cnt=v->D; }
            else if(++v->cnt>=v->A){ v->cnt=0; if(++v->env>=goal){ v->env=goal; v->stage=1; v->cnt=v->D; } }
        }
        if(v->stage==1){
            if(!v->D || v->env<=sus){ v->env=sus; v->stage=2; }
            else if(--v->cnt<=0){ v->cnt=v->D; v->env--; }
        } else if(v->stage==2) v->env=sus;
        else if(v->stage==3 && v->R){ if(--v->cnt<=0){ v->cnt=v->R; if(--v->env<=0) v->on=0; } }
        double a=(v->env>0?v->env:0)/15.0*0.22;
        v->l=a; v->r=a;
        if(r>=2*l) v->l=0; else if(l>=2*r) v->r=0;
    }
    if(!v->on){ v->on=1; v->dying=1; v->l=v->r=0; }
}

/* ---- 波形の読み出し(窓付きsinc) ---- */
#define NCUT 8
static float K[NCUT][PHASES+1][TAPS];
static void init_kernel(void){
    for(int c=0;c<NCUT;c++){ double fc=0.95/pow(2,c*0.5);
      for(int p=0;p<=PHASES;p++){ double sum=0;
        for(int i=0;i<TAPS;i++){
            double x=i-(TAPS/2-1)-(double)p/PHASES, s=x==0?fc:sin(M_PI*fc*x)/(M_PI*x);
            double w=0.42+0.5*cos(2*M_PI*x/TAPS)+0.08*cos(4*M_PI*x/TAPS);
            K[c][p][i]=s*w; sum+=s*w; }
        for(int i=0;i<TAPS;i++) K[c][p][i]/=sum;
      } }
}
static double smp(Voice *v,long i){
    if(i<0) return 0;
    if(i>=v->len){ if(!v->looped) return 0; i=v->loopst+(i-v->loopst)%(v->len-v->loopst); }
    return v->data[i];
}

static double render_voice(Voice *v,double pitch){
    double semi=v->key+pitch-60;
    if(!v->type){
        double f=v->fixed?mixrate:v->basefreq*pow(2,semi/12), step=f/SR;
        long i=(long)v->pos; double fr=v->pos-i;
        int c=0; if(step>1){ c=(int)ceil(2*log2(step)); if(c>=NCUT) c=NCUT-1; }
        const float *k=K[c][(int)(fr*PHASES+0.5)];
        double s=0; for(int j=0;j<TAPS;j++) s+=k[j]*smp(v,i+j-(TAPS/2-1));
        v->pos+=step;
        if(v->pos>=v->len){ if(!v->looped){ if(v->pos>=v->len+TAPS/2) v->on=0; } else if(v->pos>=v->len+TAPS) v->pos-=v->len-v->loopst; }
        return s;
    }
    double f=440*pow(2,(v->key+pitch-69)/12), s=0;
    if(v->type==4){
        int i=(int)floor(v->key+pitch+0.5)-21; if(i<0) i=0; if(i>59) i=59;
        int sh=i<56?13-i/4:0, r=i<56?7-i%4:3-(i-56);
        double clk=524288.0/(r?r:0.5)/pow(2,sh+1), step=clk/SR/16;
        for(int k=0;k<16;k++){
            v->nph+=step;
            while(v->nph>=1){ v->nph-=1; int bit=(v->lfsr^(v->lfsr>>1))&1;
                v->lfsr=(v->lfsr>>1)|(bit<<14);
                if(v->duty&1) v->lfsr=(v->lfsr&~(1u<<6))|(bit<<6); }
            s+=(v->lfsr&1)?-1:1;
        }
        return s/16;
    }
    if(v->type==3) f/=2;
    for(int k=0;k<32;k++){
        double x=v->pos-floor(v->pos);
        if(v->type==3){ int n=(int)(x*32); int b=rom[v->wav+n/2]; s+=(((n&1)?b&15:b>>4)-7.5)/7.5; }
        else { static const double d[4]={0.125,0.25,0.5,0.75}; s+=(x<d[v->duty]?1:-1)-(2*d[v->duty]-1); }
        v->pos+=f/SR/32;
    }
    return s/32;
}

/* 音を作らずに楽譜だけ進めて、書き出すフレーム数を先に出す。分からなければ 0 */
static long dry_frames(long h){
    int n=u8(h); if(!n||n>16) return 0;
    ntr=n; vg=ptr(h+4); memset(V,0,sizeof V); memset(T,0,sizeof T); tempo=150;
    for(int i=0;i<n;i++){ T[i].pc=ptr(h+8+4*i); T[i].on=1; T[i].vol=100; T[i].bendr=2; T[i].lfos=22; T[i].key=60; T[i].vel=127; }
    dry=1; int tc=0; double next=0; long total=0, max=SR*300L;
    for(;;){
        long at=(long)ceil(next); if(at>=max) { total=max; break; }
        next+=SR/FPS; tc+=tempo;
        while(tc>=150){ tc-=150; for(int i=0;i<ntr;i++) track_tick(i); }
        int playing=0, looping=0, done=1;
        for(int i=0;i<ntr;i++) if(T[i].on){ playing=1; if(T[i].loops) looping=1; if(T[i].loops<2) done=0; }
        if(!playing) break;  /* 鳴り終わる曲は短いので、まとめて書く */
        if(looping&&done){ total=at+(long)(SR*8); if(total>max) total=max; break; }
    }
    dry=0; return total;
}

/* 曲ヘッダー h を鳴らして wav に書く。0=成功 1=曲が読めない 2=書けない */
static int last_reverb; static double last_sec;
static int render(long h,const char *path,const char *src){
    ntr=u8(h); if(!ntr||ntr>16) return 1;
    long total=dry_frames(h);
    ntr=u8(h);
    memset(V,0,sizeof V); memset(T,0,sizeof T); memset(used,0,sizeof used); memset(rate,0,sizeof rate); memset(lo,0,sizeof lo); memset(hi,0,sizeof hi); tempo=150;
    for(int i=0;i<nc;i++) free(C[i].d); nc=0;
    mark(h,8+4*ntr);
    vg=ptr(h+4); int reverb=(u8(h+3)&0x80)?u8(h+3)&0x7F:0; last_reverb=reverb;
    for(int i=0;i<ntr;i++){ T[i].pc=ptr(h+8+4*i); T[i].on=1; T[i].vol=100; T[i].bendr=2; T[i].lfos=22; T[i].key=60; T[i].vel=127; }
    init_kernel();
    long max=SR*300L; float *out=calloc(max*2,sizeof(float)); if(!out) return 2;
    int D1=(int)(SR*7/FPS), D2=(int)(SR*6/FPS);
    float *bus=calloc(max*2,sizeof(float)); if(!bus){ free(out); return 2; }
    double next=0, fade=-1; int tc=0; long n;
    double pitch[16]={0};
    WavSink ws; if(ws_open(&ws,src,path,(int)SR,total,1)){ free(out); free(bus); return 2; }
    double xl=0,yl=0,xr=0,yr=0; long filtered=0; int aborted=0;
/* 直流を除いてから、できた分を書き足す */
#define EMIT(last) do{ for(;filtered<n;filtered++){ double a=out[2*filtered], b=out[2*filtered+1]; \
        yl=a-xl+0.999*yl; xl=a; yr=b-xr+0.999*yr; xr=b; out[2*filtered]=yl; out[2*filtered+1]=yr; } ws_pump(&ws,out,n,last); }while(0)
    for(n=0;n<max;n++){
        if(n && !(n&8191)){ if(render_abort_flag){ aborted=1; break; } if(total) EMIT(0); }
        if(n>=next){
            next+=SR/FPS;
            tc+=tempo;
            while(tc>=150){ tc-=150; for(int i=0;i<ntr;i++) track_tick(i); }
            for(int i=0;i<ntr;i++) pitch[i]=trk_pitch(&T[i]);
            for(int i=0;i<MAXV;i++) if(V[i].on) env_frame(&V[i]);
            /* 終わりの判定 */
            int playing=0, looping=0, done=1;
            for(int i=0;i<ntr;i++) if(T[i].on){ playing=1; if(T[i].loops){looping=1;} if(T[i].loops<2) done=0; }
            for(int i=0;i<MAXV;i++) if(V[i].on && !playing) done=0;
            if(looping && done && fade<0) fade=n;
            if(!playing){ int any=0; for(int i=0;i<MAXV;i++) any|=V[i].on; if(!any) break; }
        }
        double dl=0,dr=0,pl=0,pr=0;
        for(int i=0;i<MAXV;i++){ Voice *v=&V[i]; if(!v->on) continue;
            double s=render_voice(v,pitch[v->track]);
            v->pl+=(v->l-v->pl)*0.01; v->pr+=(v->r-v->pr)*0.01;  /* 約2msでならす */
            if(v->dying && v->pl<1e-4 && v->pr<1e-4) v->on=0;
            if(v->type){ pl+=s*v->pl; pr+=s*v->pr; } else { dl+=s*v->pl; dr+=s*v->pr; }
        }
        if(reverb && n>=D1){
            double w=(bus[2*(n-D1)]+bus[2*(n-D1)+1]+bus[2*(n-D2)]+bus[2*(n-D2)+1])*reverb/512.0;
            dl+=w; dr+=w;
        }
        bus[2*n]=dl; bus[2*n+1]=dr;
        double g=1;
        if(fade>=0){ g=1-(n-fade)/(SR*8.0); if(g<=0) break; }
        out[2*n]=(dl+pl)*g; out[2*n+1]=(dr+pr)*g;
    }
    int rc=RENDER_ABORTED;
    if(!aborted) EMIT(1);
    { int w=ws_close(&ws,!aborted); if(!aborted) rc=w; }
#undef EMIT
    free(out); free(bus); last_sec=(double)n/SR; return rc;
}

/* ---- 読み込み: ROMそのもの、または1曲ぶんを詰めた .agb ---- */
static long agb_song=-1;
static uint32_t le(const uint8_t *p){ return p[0]|p[1]<<8|p[2]<<16|(uint32_t)p[3]<<24; }
static int load(const char *path){
    free(rom); rom=NULL; romsize=0; agb_song=-1;
    FILE *f=fopen(path,"rb"); if(!f) return 1;
    fseek(f,0,SEEK_END); long n=ftell(f); rewind(f);
    if(n<16||n>0x2000000){ fclose(f); return 1; }
    uint8_t *d=malloc(n); int ok=d&&fread(d,1,n,f)==(size_t)n; fclose(f);
    if(!ok){ free(d); return 1; }
    if(memcmp(d,"AGB1",4)){ rom=d; romsize=n; return 0; }
    uint32_t size=le(d+4), cnt=le(d+12); long p=16;
    if(size<16||size>0x2000000){ free(d); return 1; }
    rom=calloc(size,1); if(!rom){ free(d); return 1; }
    romsize=size; agb_song=le(d+8);
    for(uint32_t i=0;i<cnt;i++){
        if(p+8>n) break;
        uint32_t o=le(d+p), l=le(d+p+4); p+=8;
        if(l>(uint32_t)(n-p)||o>size||l>size-o) break;
        memcpy(rom+o,d+p,l); p+=l;
    }
    free(d); return 0;
}
static int pack(long h,const char *path){
    FILE *f=fopen(path,"wb"); if(!f) return 2;
    uint32_t cnt=0, v; 
#define P4(x) v=(x); fwrite(&v,4,1,f)
    fwrite("AGB1",1,4,f); P4(romsize); P4(h); P4(0);
    for(long i=0;i<romsize;){
        if(!seen[i]){ i++; continue; }
        long e=i+1, k=i+1;
        for(;k<romsize && k<e+8;k++) if(seen[k]) e=k+1;  /* 近いものはまとめる */
        P4(i); P4(e-i); fwrite(rom+i,1,e-i,f); cnt++; i=e;
    }
    fseek(f,12,SEEK_SET); P4(cnt);
    return fclose(f)?2:0;
}

/* ---- ROMから直接取り込む ---- */
/* 音を作らずに楽譜をたどり、書き出したときの長さ(秒)を返す。使う場所には印が付く */
static double walk(long h){
    int n=u8(h); if(!n||n>16) return 0;
    ntr=n; vg=ptr(h+4); if(vg<0) return 0;
    memset(V,0,sizeof V); memset(T,0,sizeof T); tempo=150; mark(h,8+4*n);
    for(int i=0;i<n;i++){ T[i].pc=ptr(h+8+4*i); if(T[i].pc<0) return 0;
        T[i].on=1; T[i].vol=100; T[i].bendr=2; T[i].lfos=22; T[i].key=60; T[i].vel=127; }
    dry=1; int tc=0; long f, fade=-1, max=(long)(300*FPS);
    for(f=0;f<max;f++){
        tc+=tempo;
        while(tc>=150){ tc-=150; for(int i=0;i<ntr;i++) track_tick(i); }
        int playing=0, looping=0, done=1;
        for(int i=0;i<ntr;i++) if(T[i].on){ playing=1; if(T[i].loops) looping=1; if(T[i].loops<2) done=0; }
        if(!playing) break;
        if(looping&&done&&fade<0) fade=f;
        if(fade>=0 && f-fade>(long)(8*FPS)) break;
    }
    dry=0; return f/FPS;
}
/* min_sec 秒以上の曲だけ outdir/番号.agb にする。戻り値は曲数、-1は対応していないROM */
static int scan(const char *outdir,int min_sec){
    int count; long tab=find_table(&count); if(tab<0||count<5) return -1;
    int out=0; free(seen); seen=malloc(romsize); if(!seen) return -1;
    for(int i=0;i<count && i<1000;i++){
        long h=ptr(tab+8*i), j; if(h<0) continue;
        for(j=0;j<i;j++) if(ptr(tab+8*j)==h) break;
        if(j<i) continue;  /* 同じ曲 */
        memset(seen,0,romsize);
        if(walk(h)<min_sec) continue;
        char path[1024]; snprintf(path,sizeof path,"%s/%03d.agb",outdir,i);
        if(!pack(h,path)) out++;
    }
    free(seen); seen=NULL; return out;
}

#ifdef GBA_APP
/* ---- アプリから呼ぶ入口 ---- */
#define API __attribute__((visibility("default")))
API int gba_probe(const char *path,const char *lib,char *title,char *compo){
    if(title) title[0]=0; if(compo) compo[0]=0;
    int r=!load(path) && agb_song>=0 && agb_song<romsize && rom[agb_song]>0 && rom[agb_song]<=16;
    free(rom); rom=NULL; return r;
}
API int gba_to_wav(const char *path,const char *lib,const char *wav,int sr,int loops,int fade_sec,char *title,char *compo){
    if(title) title[0]=0; if(compo) compo[0]=0;
    if(load(path)||agb_song<0){ free(rom); rom=NULL; return 1; }
    int rc=render(agb_song,wav,path); free(rom); rom=NULL; return rc;
}
API int gba_scan(const char *path,const char *outdir,int min_sec){
    if(load(path)||agb_song>=0){ free(rom); rom=NULL; return -1; }
    int n=scan(outdir,min_sec); free(rom); rom=NULL; return n;
}
#else
int main(int argc,char **argv){
    if(argc<3){ fprintf(stderr,"usage: gba_synth ROM list|番号 [out.wav [パート]] / gba_synth ROM pack 番号 out.agb / gba_synth 曲.agb play out.wav\n"); return 1; }
    if(load(argv[1])){ perror(argv[1]); return 1; }
    if(getenv("GBA_NR")) NRK=atof(getenv("GBA_NR"));
    if(!strcmp(argv[2],"scan")){ if(argc<4) return 1;
        printf("%d曲\n",scan(argv[3],argc>4?atoi(argv[4]):30)); return 0; }
    if(!strcmp(argv[2],"play")) return argc<4||agb_song<0?1:render(agb_song,argv[3],argv[1]);
    int count; long tab=find_table(&count);
    if(tab<0){ puts("曲テーブルが見つかりません"); return 1; }
    if(!strcmp(argv[2],"list")){
        printf("table=0x%lX count=%d\n番号:トラック数/プレーヤー\n",tab,count);
        int col=0;
        for(int i=0;i<count;i++){ long h=ptr(tab+8*i); if(!rom[h]) continue;
            printf("%d:%d/%d%s",i,rom[h],rom[tab+8*i+4],++col%10?"  ":"\n"); }
        printf("\n"); return 0;
    }
    if(!strcmp(argv[2],"pack")){
        if(argc<5) return 1;
        int song=atoi(argv[3]); if(song<0||song>=count) return 1;
        long h=ptr(tab+8*song); seen=calloc(romsize,1);
        /* 一度鳴らして、使った場所だけを詰める */
        int rc=render(h,"/dev/null","/dev/null"); if(rc) return rc;
        return pack(h,argv[4]);
    }
    int song=atoi(argv[2]); if(argc<4||song<0||song>=count) return 1;
    if(argc>4) solo=atoi(argv[4])-1;
    int rc=render(ptr(tab+8*song),argv[3],argv[1]); if(rc){ puts("鳴らせない曲"); return rc; }
    printf("song %d: %d tracks, reverb %d, %.1f秒\n",song,ntr,last_reverb,last_sec);
    const char *nm[5]={"PCM","矩形波1","矩形波2","波形(4bit)","ノイズ"};
    for(int i=0;i<ntr;i++){ if(solo>=0&&i!=solo) continue;
        printf(" パート%d: 音程%d〜%d",i+1,lo[i],hi[i]);
        for(int k=0;k<5;k++) if(used[i][k]) printf(" %s×%d",nm[k],used[i][k]);
        if(used[i][0]) printf(" (元の周波数 平均%.0fHz)",rate[i]/used[i][0]);
        printf("\n"); }
    return 0;
}
#endif
