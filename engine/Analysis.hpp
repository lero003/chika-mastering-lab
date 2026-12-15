#pragma once
#include "Codec.hpp"

namespace chika {
struct Features {
    vector<float> level,peak,high,mid;
    explicit Features(const Audio& audio,Filter& fft){
        // 100 ms grid. Integrate the upper bands separately from the midrange.
        for(int i=0;i+4800<=int(audio.size()/2);i+=4800){
            float rms=0,p=0;
            vDSP_measqv(audio.data()+2*i,1,&rms,9600);
            vDSP_maxmgv(audio.data()+2*i,1,&p,9600);
            level.push_back(rms);peak.push_back(p);
            double h=0,m=0;
            for(int j=0;j<=2400;j+=1200) for(int ch=0;ch<2;ch++){
                fft.transform(audio,i+j,ch);
                for(int k=18;k<683;k++){
                    double v=fft.re[k]*fft.re[k]+fft.im[k]*fft.im[k];
                    if(k<205) m+=v; else h+=v;
                }
            }
            high.push_back(h/(N*N*.375*3));
            mid.push_back(m/(N*N*.375*3));
        }
    }
    static double sum(const vector<float>& v,int i,int n){
        double r=0;
        for(int k=max(0,i);k<min(int(v.size()),i+n);k++) r+=v[k];
        return r;
    }
    double upper(int center=-1)const{
        return center<0?sum(high,0,int(high.size())):sum(high,center-5,10);
    }
    List waveform()const{
        NSMutableArray *a=[NSMutableArray array];
        int count=min(800,int(peak.size()));
        for(int i=0;i<count;i++){
            float p=*max_element(peak.begin()+i*peak.size()/count,peak.begin()+(i+1)*peak.size()/count);
            [a addObject:@(p)];
        }
        return a;
    }
    List cues()const{
        int n=int(level.size());
        NSMutableArray *a=[NSMutableArray array];
        auto add=[&](Text name,double time){
            [a addObject:[@{@"label":name,@"time":@(time),@"delta":[NSMutableArray array]} mutableCopy]];
        };
        if(n<=102){add(@"全体",n/20.);return a;}
        vector<float> levels(n),color(n),sorted;
        for(int i=0;i<n;i++){
            levels[i]=db(sum(level,i-5,10)/10);
            color[i]=db(sum(high,i-2,5))-db(sum(mid,i-2,5));
            if(i>=50&&i<n-50) sorted.push_back(levels[i]);
        }
        double active=max(-65.,quantile(sorted,.60)-12),quiet=quantile(sorted,.30);
        vector<int> chosen;
        List names=@[@"高域が目立つ",@"密度が高い",@"静かな部分",@"高域の変化"];
        for(int mode=0;mode<4;mode++){
            double best=-1.e10;
            int pick=-1;
            for(int i=50;i<n-50;i++){
                if(any_of(chosen.begin(),chosen.end(),[&](int v){return abs(i-v)<100;})) continue;
                double hi=db(sum(high,i-5,10)/10),l=levels[i],score;
                if(mode==0){
                    if(l<=active||hi<=-75) continue;
                    score=hi-l;
                }else if(mode==1){
                    if(l<=active) continue;
                    float p=*max_element(peak.begin()+i-5,peak.begin()+i+5);
                    score=l-db(p*p);
                }else if(mode==2){
                    if(l<=-60||l>quiet) continue;
                    score=-l;
                }else{
                    score=min(color[i-7],color[i+7])-color[i];
                    if(score<=6||db(mid[i])<=-45) continue;
                }
                if(score>best){best=score;pick=i;}
            }
            if(pick>=0){chosen.push_back(pick);add(names[mode],pick/10.);}
        }
        if(!a.count) add(@"中央",n/20.);
        return a;
    }
};
inline void snippets(Text work,Text folder,List cues,const vector<Audio>& signals,const vector<double>& levels){
    double matched=*min_element(levels.begin(),levels.end());
    int n=int(signals.front().size()/2),length=min(n,rate*10);
    int count=0;
    for(NSMutableDictionary *cue in cues){
        int start=clamp(int(round([cue[@"time"] doubleValue]*rate))-length/2,0,n-length);
        Audio clip(2*(4*length+3*rate/2));
        for(int i=0;i<4;i++){
            double gain=pow(10.,(matched-levels[i])/20);
            for(int j=0;j<length;j++){
                float fade=gain*min({1.,j/959.,(length-1-j)/959.});
                for(int c=0;c<2;c++) clip[2*(i*(length+rate/2)+j)+c]=signals[i][2*(start+j)+c]*fade;
            }
        }
        Text name=[NSString stringWithFormat:@"%02d %@ ABCD.wav",++count,cue[@"label"]];
        encode(clip,join(work,name),@"wav");
        cue[@"sample"]=join(folder,name);
    }
}
}
