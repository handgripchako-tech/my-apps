#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
static uint8_t ram[0x800],wram[0x2000],rom[0x8000],R[0x18];
static uint8_t A,X,Y,S,P; static uint16_t PC;
/* APU */
typedef struct{int len,envstart,envdiv,decay,swdiv,swreload,period,lin,linreload;double ph;uint16_t lfsr;}Ch;
static Ch ch[4]; static int en,dmc_level,dmc_addr,dmc_left,dmc_bits,dmc_n; static double dmc_t;
static const int LT[32]={10,254,20,2,40,4,80,6,160,8,60,10,14,12,26,14,12,16,24,18,48,20,96,22,192,24,72,26,16,28,32,30};
static const int NP[16]={4,8,16,32,64,96,128,160,202,254,380,508,762,1016,2034,4068};
static const int DP[16]={428,380,340,320,286,254,226,214,190,160,142,128,106,84,72,54};
static int trig,dmcstart;
static void apu_w(int a,int v){
  int r=a-0x4000; R[r]=v;
  if(r<16){int c=r>>2,k=r&3;
    if(k==1&&c<2)ch[c].swreload=1;
    if(k==2)ch[c].period=(ch[c].period&0x700)|v;
    if(k==3){ch[c].period=(ch[c].period&0xff)|((v&7)<<8); if(en>>c&1)ch[c].len=LT[v>>3]; ch[c].envstart=1; trig|=1<<c; ch[c].linreload=1;}
  }
  if(r==0x11)dmc_level=v&127;
  if(r==0x15){en=v;for(int c=0;c<4;c++)if(!(v>>c&1))ch[c].len=0;
    if(!(v&16))dmc_left=0; else if(!dmc_left){dmc_addr=0xC000+R[0x12]*64;dmc_left=R[0x13]*16+1;dmcstart++;}}
}
static uint8_t rd(uint16_t a){ if(a<0x2000)return ram[a&0x7ff]; if(a>=0x8000)return rom[a-0x8000]; if(a>=0x6000)return wram[a-0x6000];
  if(a==0x4015){int v=0;for(int c=0;c<4;c++)if(ch[c].len)v|=1<<c;return v;} return 0;}
static void wr(uint16_t a,uint8_t v){ if(a<0x2000)ram[a&0x7ff]=v; else if(a>=0x4000&&a<0x4018)apu_w(a,v); else if(a>=0x6000&&a<0x8000)wram[a-0x6000]=v;}
#define NZ(v) (P=(P&0x7d)|((v)&0x80)|(((uint8_t)(v))?0:2))
static void push(int v){ram[0x100+S--]=v;} static int pop(void){return ram[0x100+(uint8_t)++S];}
static int f8(void){return rd(PC++);} static int f16(void){int l=f8();return l|f8()<<8;}
static void br(int c){int8_t o=f8();if(c)PC+=o;}
static void adc(int v){int r=A+v+(P&1);P=(P&~0x41)|(r>255)|((~(A^v)&(A^r)&0x80)?0x40:0);A=r;NZ(A);}
static void cmp(int r,int v){P=(P&~1)|(r>=v);NZ(r-v);}
static int sh(int op,int v){int c=P&1,r;switch(op){case 0:r=v<<1;P=(P&~1)|(v>>7);break;case 1:r=(v<<1)|c;P=(P&~1)|(v>>7);break;
  case 2:r=v>>1;P=(P&~1)|(v&1);break;default:r=(v>>1)|(c<<7);P=(P&~1)|(v&1);}r&=255;NZ(r);return r;}
static int zi(int i){int z=(f8()+i)&255;return z;}
static int izx(void){int z=zi(X);return ram[z]|ram[(z+1)&255]<<8;}
static int izy(void){int z=f8();return ((ram[z]|ram[(z+1)&255]<<8)+Y)&0xffff;}
static int step(void){ int op=f8(),a,v,t;
  switch(op){
  case 0x00:return -1; case 0xEA:break;
  case 0x20:a=f16();t=PC-1;push(t>>8);push(t&255);PC=a;break;
  case 0x60:t=pop();t|=pop()<<8;PC=t+1;break;
  case 0x40:P=pop();t=pop();t|=pop()<<8;PC=t;break;
  case 0x4C:PC=f16();break;
  case 0x6C:a=f16();PC=rd(a)|rd((a&0xff00)|((a+1)&255))<<8;break;
  case 0x10:br(!(P&128));break;case 0x30:br(P&128);break;case 0x50:br(!(P&64));break;case 0x70:br(P&64);break;
  case 0x90:br(!(P&1));break;case 0xB0:br(P&1);break;case 0xD0:br(!(P&2));break;case 0xF0:br(P&2);break;
  case 0x18:P&=~1;break;case 0x38:P|=1;break;case 0x58:P&=~4;break;case 0x78:P|=4;break;case 0xB8:P&=~64;break;case 0xD8:P&=~8;break;case 0xF8:P|=8;break;
  case 0x48:push(A);break;case 0x68:A=pop();NZ(A);break;case 0x08:push(P|0x30);break;case 0x28:P=pop();break;
  case 0xAA:X=A;NZ(X);break;case 0x8A:A=X;NZ(A);break;case 0xA8:Y=A;NZ(Y);break;case 0x98:A=Y;NZ(A);break;case 0xBA:X=S;NZ(X);break;case 0x9A:S=X;break;
  case 0xE8:X++;NZ(X);break;case 0xCA:X--;NZ(X);break;case 0xC8:Y++;NZ(Y);break;case 0x88:Y--;NZ(Y);break;
  case 0x24:v=rd(f8());goto bit;case 0x2C:v=rd(f16());bit:P=(P&0x3d)|(v&0xc0)|((A&v)?0:2);break;
  case 0xA2:X=f8();NZ(X);break;case 0xA6:X=rd(f8());NZ(X);break;case 0xB6:X=rd(zi(Y));NZ(X);break;case 0xAE:X=rd(f16());NZ(X);break;case 0xBE:X=rd(f16()+Y);NZ(X);break;
  case 0xA0:Y=f8();NZ(Y);break;case 0xA4:Y=rd(f8());NZ(Y);break;case 0xB4:Y=rd(zi(X));NZ(Y);break;case 0xAC:Y=rd(f16());NZ(Y);break;case 0xBC:Y=rd(f16()+X);NZ(Y);break;
  case 0x86:wr(f8(),X);break;case 0x96:wr(zi(Y),X);break;case 0x8E:wr(f16(),X);break;
  case 0x84:wr(f8(),Y);break;case 0x94:wr(zi(X),Y);break;case 0x8C:wr(f16(),Y);break;
  case 0xE0:cmp(X,f8());break;case 0xE4:cmp(X,rd(f8()));break;case 0xEC:cmp(X,rd(f16()));break;
  case 0xC0:cmp(Y,f8());break;case 0xC4:cmp(Y,rd(f8()));break;case 0xCC:cmp(Y,rd(f16()));break;
  case 0x0A:A=sh(0,A);break;case 0x2A:A=sh(1,A);break;case 0x4A:A=sh(2,A);break;case 0x6A:A=sh(3,A);break;
  default:{int aaa=op>>5,bbb=(op>>2)&7,cc=op&3;
    if(cc==1){switch(bbb){case 0:a=izx();break;case 1:a=f8();break;case 2:a=PC++;break;case 3:a=f16();break;case 4:a=izy();break;case 5:a=zi(X);break;case 6:a=f16()+Y;break;default:a=f16()+X;}
      a&=0xffff;if(aaa==4){wr(a,A);break;} v=rd(a);
      switch(aaa){case 0:A|=v;NZ(A);break;case 1:A&=v;NZ(A);break;case 2:A^=v;NZ(A);break;case 3:adc(v);break;case 5:A=v;NZ(A);break;case 6:cmp(A,v);break;case 7:adc(v^255);break;}break;}
    if(cc==2&&(bbb==1||bbb==3||bbb==5||bbb==7)&&aaa!=4&&aaa!=5){a=bbb==1?f8():bbb==3?f16():bbb==5?zi(X):(f16()+X)&0xffff;v=rd(a);
      if(aaa<4)v=sh(aaa,v);else{v=(v+(aaa==6?-1:1))&255;NZ(v);}wr(a,v);break;}
    fprintf(stderr,"bad op %02x at %04x\n",op,PC-1);return -1;}
  } return 0;}
static void call(int addr){S=0xfd;push(0x50);push(0xff);PC=addr;for(int n=0;n<200000;n++){if(PC==0x5100)return;if(step())return;}}
static void envl(int c){Ch*h=&ch[c];int v=R[c*4];if(h->envstart){h->envstart=0;h->decay=15;h->envdiv=v&15;}else if(h->envdiv--==0){h->envdiv=v&15;if(h->decay)h->decay--;else if(v&32)h->decay=15;}}
static int target(int c){int s=R[c*4+1],d=ch[c].period>>(s&7);return s&8?ch[c].period-d-(c==0):ch[c].period+d;}
static void quarter(void){envl(0);envl(1);envl(3);Ch*t=&ch[2];if(t->linreload)t->lin=R[8]&127;else if(t->lin)t->lin--;if(!(R[8]&128))t->linreload=0;}
static void half(void){for(int c=0;c<4;c++){int halt=c==2?R[8]&128:R[c*4]&32;if(ch[c].len&&!halt)ch[c].len--;}
  for(int c=0;c<2;c++){Ch*h=&ch[c];int s=R[c*4+1];int tg=target(c);if(!h->swdiv&&(s&128)&&(s&7)&&h->period>=8&&tg<=0x7ff&&tg>=0)h->period=tg;
    if(!h->swdiv||h->swreload){h->swdiv=(s>>4)&7;h->swreload=0;}else h->swdiv--;}}
#define SR 44100
#define CPU 1789773.0
static int vol(int c){return R[c*4]&16?R[c*4]&15:ch[c].decay;}
static double sample(int *audible){
  static const int DT[4]={0x02,0x06,0x1e,0xf9}; int p[2]={0,0},tr=0,no=0;
  for(int c=0;c<2;c++){Ch*h=&ch[c];if(h->len&&h->period>=8&&target(c)<=0x7ff){h->ph+=CPU/(16.0*(h->period+1))/SR;h->ph-=(int)h->ph;p[c]=(DT[R[c*4]>>6]>>(int)(h->ph*8)&1)?vol(c):0;if(vol(c))*audible=1;}}
  {Ch*h=&ch[2];if(h->len&&h->lin&&h->period>=2){h->ph+=CPU/(32.0*(h->period+1))/SR;h->ph-=(int)h->ph;*audible=1;}int s=(int)(h->ph*32)&31;tr=s<16?15-s:s-16;}
  {Ch*h=&ch[3];if(h->len){h->ph+=CPU/NP[R[14]&15]/SR;while(h->ph>=1){h->ph-=1;int fb=(h->lfsr^(h->lfsr>>(R[14]&128?6:1)))&1;h->lfsr=(h->lfsr>>1)|(fb<<14);}no=(h->lfsr&1)?0:vol(3);if(vol(3))*audible=1;}}
  dmc_t+=CPU/DP[R[16]&15]/SR;while(dmc_t>=1){dmc_t-=1;if(!dmc_bits&&dmc_left){dmc_n=rd(dmc_addr);dmc_addr=dmc_addr==0xffff?0x8000:dmc_addr+1;dmc_bits=8;if(!--dmc_left&&(R[16]&64)){dmc_addr=0xC000+R[18]*64;dmc_left=R[19]*16+1;}}
    if(dmc_bits){if(dmc_n&1){if(dmc_level<=125)dmc_level+=2;}else if(dmc_level>=2)dmc_level-=2;dmc_n>>=1;dmc_bits--;*audible=1;}}
  double po=p[0]+p[1]?95.88/(8128.0/(p[0]+p[1])+100):0; double x=tr/8227.0+no/12241.0+dmc_level/22638.0; double to=x>0?159.79/(1/x+100):0; return po+to;}
int main(int argc,char**argv){
  FILE*f=fopen(argv[1],"rb");uint8_t h[128];if(!f||fread(h,1,128,f)!=128)return 1;int load=h[8]|h[9]<<8,init=h[10]|h[11]<<8,play=h[12]|h[13]<<8;
  if(fread(rom+(load-0x8000),1,0x10000-load,f)==0)return 1;fclose(f);
  int song=atoi(argv[2]),maxs=atoi(argv[3]);ch[3].lfsr=1;
  for(int a=0x4000;a<0x4014;a++)apu_w(a,0);apu_w(0x4015,15);A=song;X=0;Y=0;P=0x24;call(init);
  static int16_t buf[SR*200];int n=0,last=0;double hp=0,prev=0,seq=0;int q=0;
  for(int fr=0;fr<maxs*60;fr++){call(play);
 if(getenv("LOG")){for(int c=0;c<4;c++){int on=ch[c].len>0,vl=c==2?(ch[c].lin?15:0):vol(c);if(c<2&&(ch[c].period<8||target(c)>0x7ff))on=0;if(!on)vl=0;fprintf(stderr,"%d %d %d ",vl,c==3?R[14]&15:ch[c].period,trig>>c&1);} fprintf(stderr,"%d %d ",R[0]>>6,R[4]>>6);fprintf(stderr,"%d\n",dmcstart);trig=0;}
    for(int i=0;i<SR/60;i++){seq+=240.0/SR;if(seq>=1){seq-=1;quarter();if(q&1)half();q++;}
      int au=0;double s=sample(&au);hp=0.996*(hp+s-prev);prev=s;int v=hp*40000;buf[n++]=v>32767?32767:v<-32768?-32768:v;if(au)last=n;}
    if(n-last>SR*2)break;}
  int ended=n-last>SR*2; if(ended)n=last+SR/10<n?last+SR/10:n;
  FILE*o=fopen(argv[4],"wb");uint32_t d=n*2,t;uint16_t s;fwrite("RIFF",1,4,o);t=36+d;fwrite(&t,4,1,o);fwrite("WAVEfmt ",1,8,o);t=16;fwrite(&t,4,1,o);s=1;fwrite(&s,2,1,o);fwrite(&s,2,1,o);t=SR;fwrite(&t,4,1,o);t=SR*2;fwrite(&t,4,1,o);s=2;fwrite(&s,2,1,o);s=16;fwrite(&s,2,1,o);fwrite("data",1,4,o);fwrite(&d,4,1,o);fwrite(buf,2,n,o);fclose(o);
  printf("%d %.1f %d\n",song+1,last/(double)SR,ended);return 0;}
