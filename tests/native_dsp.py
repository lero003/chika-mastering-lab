"""Compare the shipping C++ DSP to the original NumPy/SciPy reference."""
from pathlib import Path
import sys,subprocess,tempfile
import numpy as np

base=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(base/'scripts'))
from master import render,controls,windows
from finishing import highpass,limit

source=r"""
#include "DSP.hpp"
using namespace chika;
int main(){
    Audio x((96000+71)*2);
    if(fread(x.data(),sizeof(float),x.size(),stdin)!=x.size()) return 1;
    Filter f;
    highpass(x);
    auto env=f.controls(x);
    for(float strength:{0.f,1.f,1.75f,2.5f}){
        auto y=f.render(x,env,strength);
        fwrite(y.data(),sizeof(float),y.size(),stdout);
        double gain=6;
        limit(y,gain,-1.2);
        fwrite(y.data(),sizeof(float),y.size(),stdout);
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    binary=Path(tmp)/'dsp'
    subprocess.run(['xcrun','clang++','-std=c++17','-O3','-I',base/'engine','-framework','Accelerate',
                    '-x','c++','-','-o',binary],input=source,text=True,check=True)
    x=np.random.default_rng(44).normal(size=(96071,2)).astype('f')*.09
    x[48000]=.97
    x[12000:22000]*=.002
    raw=subprocess.check_output([binary],input=x.tobytes())
    actual=np.frombuffer(raw,'<f4').reshape(4,2,-1,2)
    x=highpass(x)
    env=controls(windows(x))
    for pair,strength in zip(actual,[0.,1.,1.75,2.5]):
        y=render(x,env,strength)
        limited,_,_=limit(y,6,-1.2)
        error=np.max(np.abs(pair-[y,limited]))
        assert error<.00001,(strength,error)
        print('PASS Accelerate',strength,float(error))
