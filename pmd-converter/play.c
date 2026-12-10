#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "fmdriver/fmdriver.h"
#include "fmdriver/fmdriver_pmd.h"
#include "fmdriver/ppz8.h"
#include "libopna/opna.h"
#include "libopna/opnatimer.h"
static struct opna opna; static struct opna_timer timer; static struct fmdriver_work work; static struct driver_pmd pmd; static struct ppz8 ppz8;
static uint8_t reg[512],data[65536],ram[0x40000]; static int key,keys,ticks,hits;
static void wr(struct fmdriver_work*w,unsigned a,unsigned v){reg[a&511]=v; if(a==0x28&&(v&7)==0)key=(v&0xf0)!=0; if(a==0x28&&(v&7)<3){if(v&0xf0)keys|=1<<(v&7);else keys&=~(1<<(v&7));} if(a==0x10&&!(v&0x80))hits++; opna_timer_writereg(&timer,a,v);}
static unsigned rr(struct fmdriver_work*w,unsigned a){return opna_readreg(&opna,a);}
static uint8_t st(struct fmdriver_work*w,bool a1){uint8_t s=opna_timer_status(&timer);return a1?s:s&0x83;}
static void cb(void*u){
  int tb=opna_timer_status(&timer)&2; pmd_opna_cb: ; work.driver_opna_interrupt(&work);
  if(tb){ double fa=key?((reg[0xa4]&7)<<8|reg[0xa0])*7987200.0/144/(1<<(21-((reg[0xa4]>>3)&7))):0;
    double f[3]={fa,0,0}; for(int c=0;c<2;c++){int tp=reg[c*2]|(reg[c*2+1]&15)<<8; f[c+1]=(!(reg[7]>>c&1)&&(reg[8+c]&15)&&tp)?7987200.0/64/tp:0;}
    int nz=!(reg[7]&32)&&(reg[10]&15); for(int c=1;c<3;c++){int tl=reg[0x48+c]; double h=(keys&(1<<c))&&tl<127?((reg[0xa4+c]&7)<<8|reg[0xa0+c])*7987200.0/144/(1<<(21-((reg[0xa4+c]>>3)&7))):0; f[c]=h;} printf("%.2f %.2f %.2f %d\n",f[0],f[1],f[2],nz?reg[6]&31:0); ticks++; } }
int main(){FILE*f=fopen("TENCHI06.M","rb");int n=fread(data,1,sizeof data,f);fclose(f);
  opna_reset(&opna);opna_adpcm_set_ram_256k(&opna.adpcm,ram);opna_timer_reset(&timer,&opna);ppz8_init(&ppz8,55467,0xa000);
  work.opna_writereg=wr;work.opna_readreg=rr;work.opna_status=st;work.opna=&timer;work.ppz8=&ppz8;work.ppz8_functbl=&ppz8_functbl;
  opna_timer_set_int_callback(&timer,cb,0);
  if(!pmd_load(&pmd,data,n)){fprintf(stderr,"load failed\n");return 1;} pmd_init(&work,&pmd);
  FILE*o=fopen("m.raw","wb"); static int16_t buf[1024*2];
  for(int i=0;i<55467/1024*55;i++){memset(buf,0,sizeof buf);opna_timer_mix(&timer,buf,1024);fwrite(buf,4,1024,o);}
  fclose(o);fprintf(stderr,"ticks %d drum hits %d\n",ticks,hits);return 0;}
