// Offline harness for the Stage 3-5 DSP helpers.  It reads/writes raw 48 kHz
// interleaved stereo float files and emits a small JSON report.  Production
// builds never contain this test executable.
#include "../engine/Body.hpp"
#include "../engine/DeHarsh.hpp"
#include "../engine/LocalizedApollo.hpp"
#include "../engine/PreserveAir.hpp"
#include "../engine/RestoreSpectral.hpp"
#include "../engine/SidePresence.hpp"
#include "../engine/StemBlend.hpp"
#include "../engine/StemRepair.hpp"
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

using chika::Audio;

static Audio readAudio(const char* path) {
    std::ifstream in(path, std::ios::binary | std::ios::ate);
    if (!in) throw std::runtime_error(std::string("cannot read ")+path);
    const std::streamsize bytes=in.tellg();
    if (bytes<0||bytes%8!=0) throw std::runtime_error("input is not stereo float");
    in.seekg(0);
    Audio audio(size_t(bytes)/sizeof(float));
    if(!in.read(reinterpret_cast<char*>(audio.data()),bytes))
        throw std::runtime_error("short read");
    return audio;
}
static void writeAudio(const char* path,const Audio& audio) {
    std::ofstream out(path,std::ios::binary);
    if(!out) throw std::runtime_error("cannot write output");
    out.write(reinterpret_cast<const char*>(audio.data()),std::streamsize(audio.size()*sizeof(float)));
    if(!out) throw std::runtime_error("short write");
}
static std::string j(bool v){return v?"true":"false";}
static std::string shape(const std::string& s){
    std::string out="\"";
    for(char c:s){if(c=='"'||c=='\\')out+='\\';out+=c;}
    return out+"\"";
}

int main(int argc,char** argv){
    try{
        if(argc<5){std::cerr<<"usage: mode input output report [args]\n";return 2;}
        std::string mode=argv[1];
        if(mode=="stem-blend"){
            if(argc<7){std::cerr<<"usage: stem-blend base input processed original out report\n";return 2;}
            Audio base=readAudio(argv[2]);
            Audio input=readAudio(argv[3]);
            Audio processed=readAudio(argv[4]);
            Audio original=readAudio(argv[5]);
            auto r=chika::stemBlend::apply(base,input,processed,original);
            writeAudio(argv[6],base);
            std::ofstream out(argv[7]);
            out<<"{\"mode\":\"stem-blend\",\"ok\":"<<j(r.ok)
               <<",\"applied\":"<<j(r.applied)
               <<",\"reason\":"<<shape(r.reason)
               <<",\"adoptionRangeCount\":"<<r.adoptionRangeCount
               <<",\"adoptionSeconds\":"<<r.adoptionSeconds
               <<",\"stemDeltaSeconds\":"<<r.stemDeltaSeconds
               <<",\"changedFromInputSeconds\":"<<r.changedFromInputSeconds
               <<",\"changedFromBaseSeconds\":"<<r.changedFromBaseSeconds
               <<",\"maxSampleDelta\":"<<r.maxSampleDelta
               <<",\"maxDeltaRmsDb\":"<<r.maxDeltaRmsDb
               <<",\"fadeSeconds\":"<<r.fadeSeconds
               <<",\"ranges\":[";
            for(size_t i=0;i<r.adoptionRanges.size();++i){
                if(i) out<<",";
                out<<"["<<r.adoptionRanges[i].startSeconds<<","<<r.adoptionRanges[i].endSeconds<<"]";
            }
            out<<"]}";
            return 0;
        }
        if(mode=="side"){
            Audio audio=readAudio(argv[2]);
            chika::sideClarity::Options o; o.enabled=true;
            chika::sideClarity::Report r=chika::sideClarity::process(audio,o);
            writeAudio(argv[3],audio);
            std::ofstream out(argv[4]);
            out<<"{\"mode\":\"side\",\"applied\":"<<j(r.applied)
               <<",\"reason\":"<<shape(r.reason)
               <<",\"eligibleBlocks\":"<<r.eligibleBlocks
               <<",\"appliedBlocks\":"<<r.appliedBlocks
               <<",\"appliedSeconds\":"<<r.appliedSeconds
               <<",\"changedSeconds\":"<<r.changedSeconds
               <<",\"maxReductionDb\":"<<r.observedMaxReductionDb
               <<",\"maxMidDelta\":"<<r.maxMidDelta
               <<",\"protectionIntervals\":"<<r.protectionIntervals
               <<",\"protectedSeconds\":"<<r.protectedSeconds
               <<",\"ranges\":"<<r.ranges.size()<<"}";
            return 0;
        }
        if(mode=="side-presence"){
            Audio audio=readAudio(argv[2]);
            chika::sidePresence::Result r=chika::sidePresence::process(audio);
            writeAudio(argv[3],audio);
            std::ofstream out(argv[4]);
            auto emit=[&](const char* key,const auto& s)->void{
                out<<"\""<<key<<"\":{\"applied\":"<<j(s.applied)
                 <<",\"reason\":"<<shape(s.reason)
                 <<",\"eligibleBlocks\":"<<s.eligibleBlocks
                 <<",\"appliedBlocks\":"<<s.appliedBlocks
                 <<",\"appliedSeconds\":"<<s.appliedSeconds
                 <<",\"influenceSeconds\":"<<s.influenceSeconds
                 <<",\"changedSeconds\":"<<s.changedSeconds
                 <<",\"changedStartSeconds\":"<<s.changedStartSeconds
                 <<",\"changedEndSeconds\":"<<s.changedEndSeconds
                 <<",\"maxReductionDb\":"<<s.observedMaxReductionDb
                 <<",\"maxMidDelta\":"<<s.maxMidDelta
                 <<",\"ranges\":"<<s.ranges.size()
                 <<",\"combined\":{\"valid\":"<<j(s.combined.valid)
                 <<",\"applied\":"<<j(s.combined.applied)
                 <<",\"changedSeconds\":"<<s.combined.changedSeconds
                 <<",\"changedStartSeconds\":"<<s.combined.changedStartSeconds
                 <<",\"changedEndSeconds\":"<<s.combined.changedEndSeconds
                 <<",\"influenceSeconds\":"<<s.combined.influenceSeconds
                 <<",\"changedFrames\":"<<s.combined.changedFrames
                 <<",\"maxMidDelta\":"<<s.combined.maxMidDelta<<"}}";
            };
            out<<"{\"mode\":\"side-presence\",";
            emit("side",r.side);
            out<<",";
            emit("presence",r.presence);
            out<<"}";
            return 0;
        }
        if(mode=="presence-detect"){
            Audio audio=readAudio(argv[2]);
            const int cancelAfter=argc>5?std::atoi(argv[5]):0;
            int cancelCalls=0;
            auto cancel=[&](){
                if(cancelAfter>0&&++cancelCalls>=cancelAfter)
                    throw std::runtime_error("test-cancel");
            };
            const bool eligible=chika::presence::hasEligibleBlocks(audio,cancel);
            writeAudio(argv[3],audio);
            std::ofstream out(argv[4]);
            out<<"{\"mode\":\"presence-detect\",\"eligible\":"<<j(eligible)
               <<",\"cancelCalls\":"<<cancelCalls<<"}";
            return 0;
        }
        if(mode=="upper"||mode=="presence"||mode=="presence-avoid"||mode=="body"||mode=="air"){
            Audio audio=readAudio(argv[2]);
            std::ostringstream report;
            if(mode=="upper"){
                chika::SpectralReport r=chika::upperSide::process(audio,true);
                writeAudio(argv[3],audio);
                report<<"{\"mode\":\"upper\",\"applied\":"<<j(r.applied)
                    <<",\"reason\":"<<shape(r.reason)
                    <<",\"eligibleBlocks\":"<<r.eligibleBlocks
                    <<",\"appliedBlocks\":"<<r.appliedBlocks
                    <<",\"appliedSeconds\":"<<r.appliedSeconds
                    <<",\"changedSeconds\":"<<r.changedSeconds
                    <<",\"maxReductionDb\":"<<r.observedMaxReductionDb
                    <<",\"maxMidDelta\":"<<r.maxMidDelta
                    <<",\"protectionIntervals\":"<<r.protectionIntervals
                    <<",\"protectedSeconds\":"<<r.protectedSeconds
                    <<",\"ranges\":"<<r.ranges.size()<<"}";
            }else if(mode=="presence"||mode=="presence-avoid"){
                chika::SpectralReport r=chika::presence::process(audio,true,mode=="presence-avoid");
                writeAudio(argv[3],audio);
                report<<"{\"mode\":"<<shape(mode)
                    <<",\"applied\":"<<j(r.applied)
                    <<",\"reason\":"<<shape(r.reason)
                    <<",\"eligibleBlocks\":"<<r.eligibleBlocks
                    <<",\"appliedBlocks\":"<<r.appliedBlocks
                    <<",\"appliedSeconds\":"<<r.appliedSeconds
                    <<",\"changedSeconds\":"<<r.changedSeconds
                    <<",\"maxReductionDb\":"<<r.observedMaxReductionDb
                    <<",\"maxMidDelta\":"<<r.maxMidDelta
                    <<",\"protectionIntervals\":"<<r.protectionIntervals
                    <<",\"protectedSeconds\":"<<r.protectedSeconds
                    <<",\"ranges\":"<<r.ranges.size()<<"}";
            }else if(mode=="body"){
                chika::body::Report r=chika::body::process(audio,true);
                writeAudio(argv[3],audio);
                report<<"{\"mode\":\"body\",\"applied\":"<<j(r.applied)
                    <<",\"reason\":"<<shape(r.reason)
                    <<",\"gainDb\":"<<r.gainDb
                    <<",\"overallLowRatioDb\":"<<r.overallLowRatioDb
                    <<",\"sustainedThinFraction\":"<<r.sustainedThinFraction
                    <<",\"fullBlocks\":"<<r.fullBlocks
                    <<",\"activeBlocks\":"<<r.activeBlocks
                    <<",\"durationSeconds\":"<<r.durationSeconds
                    <<",\"peakBefore\":"<<r.peakBefore
                    <<",\"peakAfter\":"<<r.peakAfter<<"}";
            }else{
                int preset=argc>5?std::atoi(argv[5]):1;
                bool apollo=argc>6&&std::string(argv[6])=="apollo";
                bool have=argc>7&&std::string(argv[7])=="have";
                double pre=argc>8?std::atof(argv[8]):-120.0;
                bool havePost=argc>9;
                double post=havePost?std::atof(argv[9]):(have?pre:-120.0);
                chika::preserveAir::Report r=chika::preserveAir::evaluate(
                    audio,preset,apollo,have,pre,havePost,post);
                if(r.applied) audio=chika::deHarsh(audio,preset,float(r.cutoffAfterHz));
                writeAudio(argv[3],audio);
                report<<"{\"mode\":\"air\",\"applied\":"<<j(r.applied)
                    <<",\"reason\":"<<shape(r.reason)
                    <<",\"cutoffBeforeHz\":"<<r.cutoffBeforeHz
                    <<",\"cutoffAfterHz\":"<<r.cutoffAfterHz
                    <<",\"cutoffCandidateHz\":"<<r.cutoffCandidateHz
                    <<",\"cutoffIncreaseHz\":"
                    <<(r.applied?r.cutoffAfterHz-r.cutoffBeforeHz:0.0)
                    <<",\"highShareDb\":"<<r.highShareDb
                    <<",\"highBandMeasured\":"<<j(r.highBandMeasured)
                    <<",\"activeFrames\":"<<r.activeFrames
                    <<",\"preApolloHighShareDb\":"<<r.preApolloHighShareDb
                    <<",\"postApolloHighShareDb\":"<<r.postApolloHighShareDb
                    <<",\"apolloHighGainDb\":"<<r.apolloHighGainDb
                    <<",\"dark\":"<<j(r.dark)
                    <<",\"apolloRestored\":"<<j(r.apolloRestored)<<"}";
            }
            std::ofstream out(argv[4]);
            out<<report.str();
            return 0;
        }
        if(mode=="deharsh"){
            Audio audio=readAudio(argv[2]);
            int preset=argc>5?std::atoi(argv[5]):1;
            float cutoff=argc>6?float(std::atof(argv[6])):0.f;
            Audio y=chika::deHarsh(audio,preset,cutoff);
            writeAudio(argv[3],y);
            std::ofstream out(argv[4]);
            out<<"{\"mode\":\"deharsh\",\"preset\":"<<preset<<",\"cutoffHz\":"<<cutoff<<"}";
            return 0;
        }
        if(mode=="localized"){
            Audio b=readAudio(argv[2]);
            Audio a=readAudio(argv[3]);
            double floor=argc>6?std::atof(argv[6]):-50.0;
            chika::localizedApollo::Report r=chika::localizedApollo::process(
                a,b,true,true,{}, {}, floor);
            writeAudio(argv[4],a);
            std::ofstream out(argv[5]);
            out<<"{\"mode\":\"localized\",\"applied\":"<<j(r.applied)
               <<",\"inferenceExecuted\":"<<j(r.inferenceExecuted)
               <<",\"reason\":"<<shape(r.reason)
               <<",\"windowCount\":"<<r.windowCount
               <<",\"selectedWindowCount\":"<<r.selectedWindowCount
               <<",\"candidateWindowCount\":"<<r.candidateWindowCount
               <<",\"candidateRangeCount\":"<<r.candidateRangeCount
               <<",\"selectedRangeCount\":"<<r.selectedRangeCount
               <<",\"rejectedRangeCount\":"<<r.rejectedRangeCount
               <<",\"acceptedReducedRangeCount\":"<<r.acceptedReducedRangeCount
               <<",\"baselineDb\":"<<r.baselineDb
               <<",\"candidateSeconds\":"<<r.candidateSeconds
               <<",\"activityFloorDb\":"<<r.activityFloorDb
               <<",\"transitionHz\":"<<r.transitionHz
               <<",\"outerTransitionHz\":"<<r.outerTransitionHz
               <<",\"remainingPeakIncreaseDb\":"<<r.remainingPeakIncreaseDb
               <<",\"maxDropDb\":"<<r.maxDropDb
               <<",\"maxUsableDropTotalDb\":"<<r.maxUsableDropTotalDb
               <<",\"maxUsableDropSlopeDb\":"<<r.maxUsableDropSlopeDb
               <<",\"maxUsableBandDropDb\":"<<r.maxUsableBandDropDb
               <<",\"maxUsableBandSpreadDb\":"<<r.maxUsableBandSpreadDb
               <<",\"mixedSeconds\":"<<r.mixedSeconds
               <<",\"influenceSeconds\":"<<r.influenceSeconds
               <<",\"changedSeconds\":"<<r.changedSeconds
               <<",\"maxSampleDelta\":"<<r.maxSampleDelta
               <<",\"maxDeltaRmsDb\":"<<r.maxDeltaRmsDb
               <<",\"mixWeight\":"<<r.mixWeight
               <<",\"narrowPeakIncreaseDb\":"<<r.narrowPeakIncreaseDb
               <<",\"peakControl\":"<<j(r.peakControl)
               <<",\"protectionIntervals\":"<<r.protectionIntervals
               <<",\"protectedSeconds\":"<<r.protectedSeconds
               <<",\"ranges\":[";
            for(size_t i=0;i<r.ranges.size();++i){
                if(i) out<<",";
                out<<"["<<r.ranges[i].coreStartSeconds<<","<<r.ranges[i].coreEndSeconds<<"]";
            }
            out<<"]";
            out<<",\"candidates\":[";
            for(size_t i=0;i<r.candidates.size();++i){
                if(i) out<<",";
                const auto& c=r.candidates[i];
                out<<"{\"startSeconds\":"<<c.range.coreStartSeconds
                   <<",\"endSeconds\":"<<c.range.coreEndSeconds
                   <<",\"influenceStartSeconds\":"<<c.range.influenceStartSeconds
                   <<",\"influenceEndSeconds\":"<<c.range.influenceEndSeconds
                   <<",\"targetBands\":[";
                for(size_t k=0;k<c.range.bands.size();++k){
                    if(k) out<<",";
                    out<<shape(c.range.bands[k]);
                }
                out<<"],\"accepted\":"<<j(c.accepted)
                   <<",\"reason\":"<<shape(c.reason)
                   <<",\"weight\":"<<c.weight
                   <<",\"peakAtFullDb\":"<<c.peakAtFullDb
                   <<",\"peakAtHalfDb\":"<<c.peakAtHalfDb
                   <<",\"improvementAtFullDb\":"<<c.improvementAtFullDb
                   <<",\"improvementAtHalfDb\":"<<c.improvementAtHalfDb
                   <<",\"boundaryContrastDb\":"<<c.boundaryContrastDb
                   <<",\"targetMask\":"<<c.targetMask<<"}";
            }
            out<<"]}";
            return 0;
        }
        if(mode=="stem-validate"){
            if(argc<6) return 2;
            Audio x=readAudio(argv[2]);
            Audio v=readAudio(argv[3]);
            Audio i=readAudio(argv[4]);
            chika::stemRepair::Report r;
            chika::stemRepair::validate(x,v,i,r);
            std::ofstream out(argv[5]);
            out<<"{\"mode\":\"stem-validate\",\"reason\":"<<shape(r.reason)
               <<",\"residualRmsDb\":"<<r.residualRmsDb
               <<",\"remixCorrelation\":"<<r.remixCorrelation
               <<",\"invertedCorrelation\":"<<r.invertedCorrelation
               <<",\"swappedCorrelation\":"<<r.swappedCorrelation
               <<",\"delayMeasured\":"<<j(r.delayMeasured)
               <<",\"delaySearchRange\":"<<r.delaySearchRange
               <<",\"delayWindowCount\":"<<r.delayWindowCount
               <<",\"delaySegmentCount\":"<<r.delaySegmentCount
               <<",\"delayLagCorrelation\":"<<r.delayLagCorrelation
               <<",\"delayZeroCorrelation\":"<<r.delayZeroCorrelation
               <<",\"delayLagImprovement\":"<<r.delayLagImprovement
               <<",\"bestLagSamples\":";
            if(r.bestLagSamples) out<<*r.bestLagSamples; else out<<"null";
            out<<",\"vocalInstrumentalCorrelation\":"<<r.vocalInstrumentalCorrelation
               <<",\"vocalPeak\":"<<r.vocalPeak
               <<",\"instrumentalPeak\":"<<r.instrumentalPeak
               <<",\"inputFrames\":";
            if(r.inputFramesMeasured) out<<r.inputFrames; else out<<"null";
            out<<",\"vocalFrames\":";
            if(r.vocalFramesMeasured) out<<r.vocalFrames; else out<<"null";
            out<<",\"instrumentalFrames\":";
            if(r.instrumentalFramesMeasured) out<<r.instrumentalFrames; else out<<"null";
            out<<",\"alignedFrames\":";
            if(r.alignedFramesMeasured) out<<r.alignedFrames; else out<<"null";
            out<<",\"lengthAdjusted\":"<<j(r.lengthAdjusted)
               <<",\"inputFramesMeasured\":"<<j(r.inputFramesMeasured)
               <<",\"vocalFramesMeasured\":"<<j(r.vocalFramesMeasured)
               <<",\"instrumentalFramesMeasured\":"<<j(r.instrumentalFramesMeasured)
               <<",\"alignedFramesMeasured\":"<<j(r.alignedFramesMeasured)<<"}";
            return 0;
        }
        if(mode=="stem-align"){
            if(argc<8) return 2;
            Audio mix=readAudio(argv[2]);
            Audio vocals=readAudio(argv[3]);
            Audio instrumental=readAudio(argv[4]);
            chika::stemRepair::Report r;
            const bool aligned=chika::stemRepair::alignStems(
                mix,vocals,instrumental,4800,r);
            writeAudio(argv[5],vocals);
            writeAudio(argv[6],instrumental);
            std::ofstream out(argv[7]);
            out<<"{\"mode\":\"stem-align\",\"aligned\":"<<j(aligned)
               <<",\"reason\":"<<shape(r.reason)
               <<",\"lengthAdjusted\":"<<j(r.lengthAdjusted)
               <<",\"inputFrames\":";
            if(r.inputFramesMeasured) out<<r.inputFrames; else out<<"null";
            out<<",\"vocalFrames\":";
            if(r.vocalFramesMeasured) out<<r.vocalFrames; else out<<"null";
            out<<",\"instrumentalFrames\":";
            if(r.instrumentalFramesMeasured) out<<r.instrumentalFrames; else out<<"null";
            out<<",\"alignedFrames\":";
            if(r.alignedFramesMeasured) out<<r.alignedFrames; else out<<"null";
            out<<",\"inputFramesMeasured\":"<<j(r.inputFramesMeasured)
               <<",\"vocalFramesMeasured\":"<<j(r.vocalFramesMeasured)
               <<",\"instrumentalFramesMeasured\":"<<j(r.instrumentalFramesMeasured)
               <<",\"alignedFramesMeasured\":"<<j(r.alignedFramesMeasured)<<"}";
            return 0;
        }
        if(mode=="stem-unmeasured"){
            chika::stemRepair::Report r;
            std::ofstream out(argv[4]);
            out<<"{\"mode\":\"stem-unmeasured\",\"reason\":"<<shape(r.reason)
               <<",\"inputFrames\":";
            if(r.inputFramesMeasured) out<<r.inputFrames; else out<<"null";
            out<<",\"vocalFrames\":";
            if(r.vocalFramesMeasured) out<<r.vocalFrames; else out<<"null";
            out<<",\"instrumentalFrames\":";
            if(r.instrumentalFramesMeasured) out<<r.instrumentalFrames; else out<<"null";
            out<<",\"alignedFrames\":";
            if(r.alignedFramesMeasured) out<<r.alignedFrames; else out<<"null";
            out<<",\"inputFramesMeasured\":"<<j(r.inputFramesMeasured)
               <<",\"vocalFramesMeasured\":"<<j(r.vocalFramesMeasured)
               <<",\"instrumentalFramesMeasured\":"<<j(r.instrumentalFramesMeasured)
               <<",\"alignedFramesMeasured\":"<<j(r.alignedFramesMeasured)
               <<",\"lengthAdjusted\":"<<j(r.lengthAdjusted)<<"}";
            return 0;
        }
        std::cerr<<"unknown mode\n";
        return 2;
    }catch(const std::exception& e){
        std::cerr<<"ERROR "<<e.what()<<"\n";
        return 1;
    }
}
