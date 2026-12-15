#pragma once
#include <stdint.h>
#include <AudioToolbox/AudioToolbox.h>
typedef struct Mixer Mixer;
Mixer *mixCreate(int length);
void mixSetTrack(Mixer *m, int version, const float *left, const float *right, float gain);
void mixFree(Mixer *m);
void mixSeek(Mixer *m, int frame);
void mixPlay(Mixer *m, int state);
void mixSelect(Mixer *m, int version);
void mixVolume(Mixer *m, float volume);
void mixLoop(Mixer *m, int begin, int end);
int mixPosition(Mixer *m);
int mixPlaying(Mixer *m);
OSStatus mixRender(Mixer *m, uint32_t count, AudioBufferList *audio);
