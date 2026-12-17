#pragma once
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

namespace chika {
using namespace std;
using Audio = vector<float>; // 48 kHz, interleaved stereo
constexpr int rate=48000, N=2048, H=512, bins=N/2+1;
using Row=array<float,4>;
inline double db(double x){ return 10*log10(max(x,1e-15)); }
inline double ramp(double v,double a,double b){
    double u=clamp((v-a)/(b-a),0.,1.);
    return u*u*(3-2*u);
}
inline int mirror(int i,int n){return i<0?-i:(i>=n?2*n-2-i:i);}
inline double quantile(vector<float>& v,double p){
    sort(v.begin(),v.end());
    double i=(v.size()-1)*p;
    return v[int(i)]+(i-int(i))*(v[int(ceil(i))]-v[int(i)]);
}
template<size_t C> void smooth(vector<array<float,C>>& x,int sigma){
    vector<array<float,C>> out(x.size());
    int n=int(x.size());
    for(int d=-4*sigma;d<=4*sigma;d++){
        double w=exp(-.5*d*d/(sigma*sigma));
        for(int i=0;i<n;i++){
            int j=i+d;
            j=j<0?-j-1:(j>=n?2*n-1-j:j);
            for(size_t k=0;k<C;k++) out[i][k]+=x[j][k]*w;
        }
    }
    double sum=0;
    for(int d=-4*sigma;d<=4*sigma;d++) sum+=exp(-.5*d*d/(sigma*sigma));
    for(auto& r:out) for(float& v:r) v/=sum;
    x.swap(out);
}
struct Filter {
    FFTSetup fft=vDSP_create_fftsetup(11,kFFTRadix2);
    array<float,N> window{},re{},im{};
    array<Row,bins> bands{};
    DSPSplitComplex z{re.data(),im.data()};
    Filter(){
        if(!fft) throw bad_alloc();
        for(int j=0;j<N;j++) window[j]=.5-.5*cos(2*M_PI*j/N);
        for(int k=0;k<bins;k++){
            double f=double(k*rate)/N;
            float a=ramp(f,1800,3800),b=ramp(f,3800,5600),c=ramp(f,6800,9400),d=ramp(f,10600,14100);
            bands[k]={a-b,b-c,c-d,d};
        }
    }
    Filter(const Filter&)=delete;
    ~Filter(){vDSP_destroy_fftsetup(fft);}
    void transform(const Audio& x,int offset,int ch){
        int n=int(x.size()/2);
        for(int j=0;j<N;j++) re[j]=window[j]*x[2*mirror(offset+j,n)+ch];
        im.fill(0);
        vDSP_fft_zip(fft,&z,1,11,FFT_FORWARD);
    }
    vector<Row> controls(const Audio& x){
        int frames=(int(x.size()/2)+H-1)/H+5;
        vector<array<float,5>> energy(frames);
        for(int i=0;i<frames;i++) for(int ch=0;ch<2;ch++){
            transform(x,i*H-N,ch);
            for(int k=0;k<bins;k++){
                float p=(re[k]*re[k]+im[k]*im[k])/(N*N*.375f);
                energy[i][0]+=p;
                for(int b=0;b<4;b++) energy[i][b+1]+=bands[k][b]*p;
            }
        }
        smooth(energy,6);
        for(auto& e:energy) for(float& v:e) v=db(v);
        vector<Row> result(frames);
        const Row low{-25,-28,-31,-39},high{-15,-18,-21,-26},dark{-18,-23,-26,-34},bright{-9,-13,-14,-19};
        const Row floorDB{-46,-48,-49,-54},harsh{.48,1.45,1.85,1.75},shelf{.12,.46,.80,1.15},bed{.55,1.35,2.05,2.6};
        for(int b=0;b<4;b++){
            vector<float> balance,live;
            for(auto& e:energy) if(e[0]>-55){balance.push_back(e[b+1]-e[0]);live.push_back(e[b+1]);}
            if(live.empty()) return result;
            double med=quantile(balance,.5),hinge=clamp(med,double(low[b]),double(high[b]))+2.5;
            double floor=min(quantile(live,.12),double(floorDB[b]));
            for(int i=0;i<frames;i++){
                double level=energy[i][0],band=energy[i][b+1];
                double excess=ramp(band-level,hinge-2,hinge+9)*ramp(band,-58,-32);
                double quiet=(1-ramp(band,floor+1,floor+17))*(1-ramp(level,-42,-21));
                result[i][b]=excess*harsh[b]+ramp(med,dark[b],bright[b])*shelf[b]+quiet*bed[b];
            }
        }
        smooth(result,4);
        return result;
    }
    Audio render(const Audio& x,const vector<Row>& env,float strength){
        Audio out=x;
        for(int i=0;i<int(env.size());i++){
            int offset=i*H-N;
            array<float,bins> delta{};
            for(int k=0;k<bins;k++){
                float mask=0;
                for(int b=0;b<4;b++) mask+=env[i][b]*bands[k][b];
                delta[k]=expm1f(-.11512925465f*strength*mask);
            }
            for(int ch=0;ch<2;ch++){
                transform(x,offset,ch);
                for(int j=0;j<N;j++){
                    float weight=delta[min(j,N-j)];
                    re[j]*=weight; im[j]*=weight;
                }
                vDSP_fft_zip(fft,&z,1,11,FFT_INVERSE);
                for(int j=max(0,-offset);j<min(N,int(x.size()/2)-offset);j++)
                    out[2*(offset+j)+ch]+=re[j]*window[j]/(N*1.5f);
            }
        }
        return out;
    }
};
inline void highpass(Audio& x){
    // 2nd order Butterworth, 30 Hz at 48 kHz.
    for(int ch=0;ch<2;ch++){
        double a=0,b=0;
        for(size_t i=ch;i<x.size();i+=2){
            double in=.9972270499044702*x[i],y=in+a;
            a=b-2*in+1.9944464105419268*y;
            b=in-.9944617890759538*y;
            x[i]=y;
        }
    }
}
inline void scale(Audio& x,double gain){
    float g=pow(10.,gain/20);
    vDSP_vsmul(x.data(),1,&g,x.data(),1,x.size());
}
inline vector<float> peaks(const Audio& x){
    // Symmetric 81-tap Kaiser-windowed sinc. Four polyphase outputs per input sample.
    static constexpr float taps[]={
        0,-.001130597579,-.002103167862,-.001901667935,0,.002926514109,.005018530923,.004252319067,
        0,-.005932051844,-.009790833971,-.008026125461,0,.010605090077,.017115155029,.013753959071,
        0,-.017579165251,-.027983277011,-.022219885568,0,.02786691636,.0440514841,.03479525475,
        0,-.043423086442,-.068688534986,-.054425491069,0,.068972338798,.110589730073,.089283348532,
        0,-.120134350155,-.201884422823,-.173977742972,0,.296542819604,.63347608688,.89963257101,1.000636565089};
    int n=int(x.size()/2);
    vector<float> p((n+47)/48);
    constexpr int batch=48000;
    vector<float> a(batch+32),y(batch);
    for(int i=0;i<n;i+=batch) for(int c=0;c<2;c++){
        int m=min(batch,n-i);
        for(int j=-10;j<m+10;j++) a[j+10]=(i+j>=0&&i+j<n)?x[(i+j)*2+c]:0;
        for(int f=0;f<4;f++){
            float coeff[21]{};
            for(int k=0;k<21;k++){
                int t=abs(4*(k-10)-f);
                if(t<=40) coeff[k]=taps[40-t];
            }
            vDSP_conv(a.data(),1,coeff,1,y.data(),1,m,21);
            for(int j=0;j<m;j+=48){
                float peak=0;
                vDSP_maxmgv(y.data()+j,1,&peak,min(48,m-j));
                p[(i+j)/48]=max(p[(i+j)/48],peak);
            }
        }
    }
    for(float& v:p) v=20*log10f(max(1.e-10f,v));
    return p;
}
// Reuse the original intersample peaks when refining a louder master.
inline double limit(Audio& x,const vector<float>& p,double& gain,double ceiling,bool cd){
    // A shorter hold lets the level recover between drum hits. Keep both
    // channels linked and cover the peak on either side of interpolation.
    const int attack=cd?3:5,release=cd?12:61;
    const double decay=exp(-1./(cd?24:45));
    int n=int(p.size());
    gain=min(gain,ceiling+(cd?8:3)-*max_element(p.begin(),p.end()));
    vector<float> hold(n),curve(n);
    for(int i=0;i<n;i++)
        hold[i]=max(0.,*max_element(p.begin()+max(0,i-release-2),p.begin()+min(n,i+attack+2))+gain-ceiling);
    for(int i=0;i<n;i++){
        double a=0,r=0;
        for(int j=0;j<release;j++){double v=hold[max(0,i-j)]; r+=v; if(j<attack) a+=v;}
        curve[i]=max({a/attack,r/release,i?curve[i-1]*decay:0.});
    }
    for(int i=0;i<n;i++){
        double slope=(curve[min(i+1,n-1)]-curve[i])/48;
        for(int j=0;j<48&&size_t(2*(48*i+j))<x.size();j++){
            float g=expf(.11512925465f*(gain-curve[i]-slope*j));
            x[2*(48*i+j)]*=g;
            x[2*(48*i+j)+1]*=g;
        }
    }
    return *max_element(curve.begin(),curve.end());
}
}
