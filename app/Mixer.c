#include "Mixer.h"
#include <stdlib.h>
#include <stdatomic.h>
#include <math.h>
// Single render thread. UI publishes commands only. PCM is immutable for the mixer's lifetime.
enum { MaxTracks = 4 };
struct Mixer {
    int tracks;
    int length, frame;
    const float *pcm[MaxTracks][2];
    float gain[MaxTracks], weights[MaxTracks], level;
    _Atomic int target, playing, position, seek;
    _Atomic float volume;
    _Atomic uint64_t loop;
};
Mixer *mixCreate(int length) {
    Mixer *m=calloc(1,sizeof *m);
    if (m) {
        m->length=length; m->weights[0]=1;
        atomic_init(&m->seek,-1); atomic_init(&m->position,0); atomic_init(&m->target,0);
        atomic_init(&m->playing,0); atomic_init(&m->volume,0.7f); atomic_init(&m->loop,0);
    }
    return m;
}
void mixSetTrack(Mixer *m,int v,const float *l,const float *r,float gain) {
    if(v<0 || v>=MaxTracks || v!=m->tracks || !l || !r) return;
    m->tracks++;
    m->pcm[v][0]=l; m->pcm[v][1]=r; m->gain[v]=gain;
}
void mixFree(Mixer *m){free(m);}
void mixSeek(Mixer *m,int frame){atomic_store(&m->seek,frame);}
void mixPlay(Mixer *m,int state){atomic_store(&m->playing,state);}
void mixSelect(Mixer *m,int v){if(v>=0 && v<m->tracks) atomic_store(&m->target,v);}
void mixVolume(Mixer *m,float v){atomic_store(&m->volume,v);}
void mixLoop(Mixer *m,int b,int e){
    uint64_t loop=b>=0 && e<=m->length && e>b ? ((uint64_t)b<<32)|(uint32_t)e : 0;
    atomic_store(&m->loop,loop);
}
int mixPosition(Mixer *m){return atomic_load(&m->position);}
int mixPlaying(Mixer *m){return atomic_load(&m->playing);}
OSStatus mixRender(Mixer *m,uint32_t count,AudioBufferList *audio){
    if(audio->mNumberBuffers!=2) return kAudio_ParamError;
    float *l=audio->mBuffers[0].mData,*r=audio->mBuffers[1].mData;
    int seek=atomic_exchange(&m->seek,-1);
    if(seek>=0 && seek<m->length){m->frame=seek;m->level=0;}
    uint64_t loop=atomic_load(&m->loop);
    int begin=loop>>32, end=loop?(int)(uint32_t)loop:m->length;
    int playing=atomic_load(&m->playing), target=atomic_load(&m->target);
    float level=playing?atomic_load(&m->volume):0;
    for(uint32_t i=0;i<count;i++){
        l[i]=r[i]=0;
        if(!playing && m->level<0.00001f){
            // Silent: keep the weights on the selected version so a later play
            // (or a B-then-play sequence) never starts with a leak from A.
            for(int v=0;v<m->tracks;v++) m->weights[v]=(v==target)?1.f:0.f;
            continue;
        }
        if(m->level<0.00001f)
            for(int v=0;v<m->tracks;v++) m->weights[v]=(v==target)?1.f:0.f;
        if(m->frame>=end || m->frame<begin){
            m->frame=begin; m->level=0;
            if(!loop){atomic_store(&m->playing,0);playing=0;continue;}
        }
        // Smooth the A/B/C/D switch with complementary weights. Never run independent clocks.
        m->level+=(level-m->level)*.025f;
        float amp=m->level*fminf(1.f,(end-m->frame)/144.f);
        for(int v=0;v<m->tracks;v++){
            float w=m->weights[v]+((v==target)-m->weights[v])*.008f;
            if (w<1e-8f) w=0;
            m->weights[v]=w;
            float g=w*m->gain[v]*amp;
            l[i]+=m->pcm[v][0][m->frame]*g;
            r[i]+=m->pcm[v][1][m->frame]*g;
        }
        m->frame++;
    }
    atomic_store(&m->position,m->frame);
    return noErr;
}
