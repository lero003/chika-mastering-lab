#include "Analysis.hpp"
#include "Apollo.hpp"
#include "Body.hpp"
#include "DeHarsh.hpp"
#include "IntraTrack.hpp"
#include "LocalizedApollo.hpp"
#include "NoisePreview.hpp"
#include "PreserveAir.hpp"
#include "Restore.hpp"
#include "RestoreSpectral.hpp"
#include "SidePresence.hpp"
#include "SideClarity.hpp"
#include "StemBlend.hpp"
#include "StemRepair.hpp"
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <memory>
#include <mutex>
#include <thread>
#include <signal.h>

namespace chika {
mutex apolloInferenceMutex;
inline void emit(Dict event){
    NSData *data=json(event);
    fwrite(data.bytes,1,data.length,stdout);
    puts(""); fflush(stdout);
}
inline Text label(int i){return @[@"補正なし",@"自然補正",@"強め補正",@"最高補正"][i+1];}
inline Text deHarshLabel(int i){return @[@"OFF",@"弱",@"中",@"強",@"極"][i];}
inline Text deHarshCode(int i){return @[@"off",@"gentle",@"medium",@"strong",@"extreme"][i];}
inline void mkdirs(Text path){
    require([fm() createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil],@"保存先を作成できません");
}
inline void moveFile(Text src,Text dst){
    require([fm() moveItemAtPath:src toPath:dst error:nil],@"保存先の空き容量・アクセス権を確認してください");
}
struct Staging {
    Text path;
    Staging(Text parent):path(join(parent,[@".working-" stringByAppendingString:NSUUID.UUID.UUIDString])){
        require([fm() createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:nil],@"一時フォルダを作成できません");
    }
    ~Staging(){[fm() removeItemAtPath:path error:nil];}
};
struct RestoreOptionFlags {
    bool sideClarity=false;
    bool upperSide=false;
    bool preserveAir=false;
    bool presence=false;
    bool body=false;
    bool localizedApollo=false;
    bool stemRepair=false;
    bool any() const {
        return sideClarity||upperSide||preserveAir||presence
            ||body||localizedApollo||stemRepair;
    }
};
inline Text allocate(Text parent,int preset,int deHarsh,double target,Text format,bool apollo,bool matchSelection,
                     bool restoreMode=false,bool intraTrackLevel=false,
                     const RestoreOptionFlags& restoreOptions={}){
    NSDateFormatter *f=[NSDateFormatter new];
    f.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat=@"yyyy-MM-dd HHmmss";
    Text suffix=deHarsh>0?[@"・トゲ抜き" stringByAppendingString:deHarshLabel(deHarsh)]:@"";
    if(apollo) suffix=[suffix stringByAppendingString:@"・帯域復元"];
    if(matchSelection) suffix=[suffix stringByAppendingString:@"・音量統一"];
    if(restoreMode) suffix=[suffix stringByAppendingString:@"・リストア β"];
    if(intraTrackLevel) suffix=[suffix stringByAppendingString:@"・曲内音量補正"];
    int optionCount=0;
    for(bool enabled:{restoreOptions.sideClarity,restoreOptions.upperSide,
                       restoreOptions.preserveAir,restoreOptions.presence,
                       restoreOptions.body,restoreOptions.localizedApollo,
                       restoreOptions.stemRepair})
        if(enabled) ++optionCount;
    if(optionCount>=4){
        // The seven long Japanese labels can exceed the filesystem's byte
        // limit.  Keep the short legacy naming for zero to three options and
        // retain every detailed option in export.json.
        suffix=[suffix stringByAppendingFormat:@"・追加%d項目",optionCount];
    }else{
        if(restoreOptions.sideClarity) suffix=[suffix stringByAppendingString:@"・左右の滲み抑制"];
        if(restoreOptions.upperSide) suffix=[suffix stringByAppendingString:@"・超高域の広がり"];
        if(restoreOptions.preserveAir) suffix=[suffix stringByAppendingString:@"・高域の抜け"];
        if(restoreOptions.presence) suffix=[suffix stringByAppendingString:@"・中高域の濁り"];
        if(restoreOptions.body) suffix=[suffix stringByAppendingString:@"・中低域の厚み"];
        if(restoreOptions.localizedApollo) suffix=[suffix stringByAppendingString:@"・Apollo限定"];
        if(restoreOptions.stemRepair) suffix=[suffix stringByAppendingString:@"・2ステム補正"];
    }
    Text timestamp=[f stringFromDate:NSDate.date];
#ifdef CHIKA_ENABLE_TEST_HOOKS
    const char *fixedStamp=getenv("CHIKA_TEST_FOLDER_STAMP");
    if(fixedStamp&&*fixedStamp) timestamp=@(fixedStamp);
#endif
    Text base=[NSString stringWithFormat:@"%@ %@ %g LUFS %@%@",timestamp,label(preset),target,format.uppercaseString,suffix];
    for(int i=1;i<=10000;i++){
        Text path=join(parent,i==1?base:[NSString stringWithFormat:@"%@ (%d)",base,i]);
        NSError *err=nil;
        if([fm() createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:&err]) return path;
        if(err.code!=NSFileWriteFileExistsError) break;
    }
    throw runtime_error("書き出し先のフォルダを確認してください");
}
struct Stopped {};
#ifdef CHIKA_ENABLE_TEST_HOOKS
std::atomic<int> testInferenceActive{0};
std::atomic<int> testInferencePeak{0};
std::atomic<int> testInferenceCalls{0};
std::atomic<long long> testInferenceWaitMicros{0};
std::atomic<long long> testInferenceHoldMicros{0};
#endif
struct InferenceLease {
    std::unique_lock<std::mutex> lock;
#ifdef CHIKA_ENABLE_TEST_HOOKS
    std::chrono::steady_clock::time_point acquired;
#endif
    explicit InferenceLease(std::unique_lock<std::mutex>&& value):lock(std::move(value)){
#ifdef CHIKA_ENABLE_TEST_HOOKS
        acquired=std::chrono::steady_clock::now();
        ++testInferenceCalls;
        const int now=++testInferenceActive;
        int peak=testInferencePeak.load();
        while(now>peak&&!testInferencePeak.compare_exchange_weak(peak,now)){}
#endif
    }
    ~InferenceLease(){
#ifdef CHIKA_ENABLE_TEST_HOOKS
        const auto used=std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::steady_clock::now()-acquired).count();
        testInferenceHoldMicros+=used;
        --testInferenceActive;
#endif
    }
    InferenceLease(const InferenceLease&)=delete;
    InferenceLease& operator=(const InferenceLease&)=delete;
};
// The single Metal inference gate is shared by Apollo and BS-RoFormer.  CPU
// work (decoding, FFmpeg conversion, analysis) stays outside the lock.
inline InferenceLease acquireInference(const std::function<bool()>& stopped){
#ifdef CHIKA_ENABLE_TEST_HOOKS
    const auto begin=std::chrono::steady_clock::now();
#endif
    std::unique_lock<std::mutex> lock(apolloInferenceMutex,std::defer_lock);
    while(!lock.try_lock()){
        if(stopped()) throw Stopped{};
        usleep(50000);
    }
    if(stopped()) throw Stopped{};
#ifdef CHIKA_ENABLE_TEST_HOOKS
    testInferenceWaitMicros+=std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now()-begin).count();
#endif
    return InferenceLease(std::move(lock));
}
inline void previewKeyCheck(Dict req,NSArray *allowed){
    NSSet *keys=[NSSet setWithArray:allowed];
    for(id key in req)
        require([key isKindOfClass:NSString.class]&&[keys containsObject:key],@"試聴リクエストの項目が不正です");
}
inline double previewNumber(Dict req,Text key){
    id v=req[key];
    require([v isKindOfClass:NSNumber.class]&&strcmp([v objCType],"c")!=0&&strcmp([v objCType],"B")!=0,
        @"試聴リクエストの数値が不正です");
    double d=[v doubleValue];
    require(std::isfinite(d),@"試聴リクエストの数値が不正です");
    return d;
}
inline BOOL previewBool(Dict req,Text key,BOOL fallback){
    id v=req[key];
    if(!v) return fallback;
    require([v isKindOfClass:NSNumber.class],@"試聴リクエストの設定が不正です");
    return [v boolValue];
}
inline void writePreviewPCM(Text path,const Audio& x){
    NSData *data=[NSData dataWithBytes:x.data() length:x.size()*sizeof(float)];
    require([data writeToFile:path atomically:YES],@"試聴用の一時音声を保存できません");
}
inline bool masteringModeIsRestore(Dict req){
    id value=req[@"masteringMode"];
    if(!value) return false;
    require([value isKindOfClass:NSString.class]&&
            [@[@"standard",@"restore"] containsObject:value],@"マスタリング方式が不正です");
    return [value isEqual:@"restore"];
}
inline bool exportBool(Dict req,Text key,bool fallback=false){
    id value=req[key];
    if(!value) return fallback;
    require([value isKindOfClass:NSNumber.class]&&
            (strcmp([value objCType],"c")==0||strcmp([value objCType],"B")==0),@"書き出し設定が不正です");
    return [value boolValue];
}
inline double previewDuration(Text path,Dict info){
    Dict audio=stream(info);
    int channels=[audio[@"channels"] intValue];
    require(channels==1||channels==2,@"モノラルまたはステレオの音源を選んでください");
    double duration=double(decodedFrameCount(path))/rate;
    require(duration>=0.999&&duration<=1800.1,@"1秒〜30分の音源を選んでください");
    return duration;
}
inline RestoreOptionFlags parseRestoreOptions(Dict req){
    RestoreOptionFlags options;
    id value=req[@"restoreOptions"];
    if(!value) return options;
    require([value isKindOfClass:NSDictionary.class],@"追加オプションの設定が不正です");
    Dict dictionary=(Dict)value;
    for(id key in dictionary){
        require([key isKindOfClass:NSString.class],@"追加オプションの設定が不正です");
        id entry=dictionary[key];
        require([entry isKindOfClass:NSNumber.class]&&
                (strcmp([entry objCType],"c")==0||strcmp([entry objCType],"B")==0),
                @"追加オプションの設定が不正です");
        BOOL enabled=[entry boolValue];
        if([key isEqual:@"sideClarity"]){
            options.sideClarity=enabled;
        }else if([key isEqual:@"upperSide"]){
            options.upperSide=enabled;
        }else if([key isEqual:@"preserveAir"]){
            options.preserveAir=enabled;
        }else if([key isEqual:@"presence"]){
            options.presence=enabled;
        }else if([key isEqual:@"body"]){
            options.body=enabled;
        }else if([key isEqual:@"localizedApollo"]){
            options.localizedApollo=enabled;
        }else if([key isEqual:@"stemRepair"]){
            options.stemRepair=enabled;
        }else{
            require(NO,@"追加オプションの設定が不正です");
        }
    }
    return options;
}
inline Text sideClarityReasonText(const std::string& reason){
    if(reason=="applied") return @"適用";
    if(reason=="no-full-block") return @"4秒ブロックが不足";
    if(reason=="no-multiband-block") return @"複数帯域条件に該当する4秒区間なし";
    if(reason=="protected") return @"片側無音・強い左右振りの保護で見送り";
    if(reason=="restore-fallback") return @"標準処理へ復帰したため休止";
    if(reason=="not-processed") return @"未処理";
    if(reason=="failed") return @"左右の滲み抑制の処理に失敗";
    if(reason=="off") return @"OFF";
    return @(reason.c_str());
}
inline void appendCombinedInfo(
    NSMutableDictionary *info,
    const sideClarity::Report::CombinedReport& combined
){
    if(!combined.valid) return;
    auto rounded=[](double value,int places){
        const double scale=std::pow(10.0,places);
        return std::round(value*scale)/scale;
    };
    info[@"combined"]=@{
        @"valid":@YES,
        @"applied":@(combined.applied),
        @"changedSeconds":@(rounded(combined.changedSeconds,3)),
        @"changedStartSeconds":@(rounded(combined.changedStartSeconds,3)),
        @"changedEndSeconds":@(rounded(combined.changedEndSeconds,3)),
        @"influenceSeconds":@(rounded(combined.influenceSeconds,3)),
        @"maxMidDelta":@(combined.maxMidDelta),
        @"changedFrames":@(combined.changedFrames)};
}
inline NSMutableDictionary *sideClarityInfo(const sideClarity::Report& report,bool detailed=false){
    auto rounded=[](double value,int places){
        const double scale=std::pow(10.0,places);
        return std::round(value*scale)/scale;
    };
    const Text status=report.applied?@"applied":@(report.reason.c_str());
    NSMutableDictionary *info=[@{
        @"requested":@YES,
        @"applied":@(report.applied),
        @"status":status,
        @"reason":status,
        @"reasonText":sideClarityReasonText(report.reason),
        @"eligibleBlockCount":@(report.eligibleBlocks),
        @"appliedBlockCount":@(report.appliedBlocks),
        @"appliedSeconds":@(rounded(report.appliedSeconds,3)),
        @"influenceSeconds":@(rounded(report.influenceSeconds,3)),
        @"changedSeconds":@(rounded(report.changedSeconds,3)),
        @"maxReductionDb":@(rounded(report.observedMaxReductionDb,2)),
        @"maxMidDelta":@(report.maxMidDelta)} mutableCopy];
    if(detailed){
        info[@"changedStartSeconds"]=@(rounded(report.changedStartSeconds,3));
        info[@"changedEndSeconds"]=@(rounded(report.changedEndSeconds,3));
        info[@"protection"]=@{
            @"windowMs":@20,
            @"floorDb":@-65,
            @"imbalanceDb":@-12,
            @"fadeInMs":@10,
            @"fadeOutMs":@100,
            @"intervals":@(report.protectionIntervals),
            @"protectedSeconds":@(rounded(report.protectedSeconds,3))};
        int count48=0,count812=0;
        for(const auto& block:report.blocks){
            if(!block.eligible||!block.applied) continue;
            if(block.targetMask&1) count48++;
            if(block.targetMask&2) count812++;
        }
        const double maxReduction=rounded(report.observedMaxReductionDb,2);
        info[@"bands"]=@{
            @"4-8":@{@"blockCount":@(count48),@"seconds":@(rounded(count48*4.0,1)),
                       @"maxReductionDb":@(count48>0?maxReduction:0.0)},
            @"8-12":@{@"blockCount":@(count812),@"seconds":@(rounded(count812*4.0,1)),
                        @"maxReductionDb":@(count812>0?maxReduction:0.0)}};
        NSMutableArray *ranges=[NSMutableArray array];
        for(const auto& range:report.ranges){
            NSMutableArray *bands=[NSMutableArray array];
            if(range.target48) [bands addObject:@"4-8"];
            if(range.target812) [bands addObject:@"8-12"];
            [ranges addObject:@{
                @"firstBlock":@(range.firstBlock),
                @"lastBlock":@(range.lastBlock),
                @"startSeconds":@(rounded(range.coreStartSeconds,3)),
                @"endSeconds":@(rounded(range.coreEndSeconds,3)),
                @"influenceStartSeconds":@(rounded(range.influenceStartSeconds,3)),
                @"influenceEndSeconds":@(rounded(range.influenceEndSeconds,3)),
                @"targetBands":bands}];
        }
        info[@"ranges"]=ranges;
    }
    appendCombinedInfo(info,report.combined);
    return info;
}

inline Text restoreCommonReason(const std::string& reason){
    if(reason=="applied") return @"適用";
    if(reason=="off") return @"OFF";
    if(reason=="not-processed") return @"未処理";
    if(reason=="not-run") return @"未処理";
    if(reason=="restore-fallback") return @"標準処理へ復帰したため休止";
    if(reason=="failed") return @"処理に失敗";
    if(reason=="no-full-block") return @"4秒ブロックが不足";
    if(reason=="protected") return @"片側無音・強い左右振りの保護で見送り";
    if(reason=="empty") return @"音声が空";
    if(reason=="short") return @"解析区間が不足";
    return @(reason.c_str());
}
inline Text upperSideReason(const std::string& reason){
    if(reason=="no-eligible-block")
        return @"12〜20 kHzの低相関・平坦度・帯域エネルギーが持続する4秒区間なし";
    return restoreCommonReason(reason);
}
inline Text presenceReason(const std::string& reason){
    if(reason=="no-eligible-block")
        return @"2〜4.5 kHzの突出と平坦度上昇が持続する4秒区間なし";
    return restoreCommonReason(reason);
}
inline Text bodyReason(const std::string& reason){
    if(reason=="not-thin") return @"150〜350 Hzの不足が曲全体で継続していない";
    return restoreCommonReason(reason);
}
inline Text preserveAirReason(const std::string& reason){
    if(reason=="deharsh-off") return @"トゲ抜きOFFのため無処理";
    if(reason=="high-band-not-deficient") return @"高域は不足しておらず、固定ローパスの緩和は不要";
    if(reason=="applied-dark-high-band") return @"高域が暗いため固定ローパスを緩和";
    if(reason=="applied-apollo-restored-high-band")
        return @"Apolloで復元した高域を保つため固定ローパスを緩和";
    if(reason=="applied-dark-and-apollo-restored")
        return @"高域が暗くApollo復元があるため固定ローパスを緩和";
    if(reason=="not-measurable")
        return @"有音区間の基準帯域が不足し高域を測定できない";
    return restoreCommonReason(reason);
}
inline Text localizedApolloReason(const std::string& reason,bool inferenceExecuted=false){
    if(reason=="off") return @"OFF";
    if(reason=="inference-not-run") return @"Apollo推論を実行していない";
    if(reason=="no-baseline-high-band")
        return inferenceExecuted ? @"Apolloで解析しましたが、比較できる高域の基準がないため補完していません"
                                 : @"比較できる高域の基準区間がない";
    if(reason=="no-sustained-high-band-drop")
        return inferenceExecuted ? @"Apolloで解析しましたが、補完が必要な高域の落ち込みは見つかりませんでした"
                                 : @"持続する高域帯域の急落なし";
    if(reason=="narrowband-peak")
        return inferenceExecuted ? @"Apolloで解析しましたが、細い音が強くなりすぎるため、補完は使いませんでした"
                                 : @"新しい狭帯域ピークが続くため見送り";
    if(reason=="applied-reduced-mix") return @"Apolloの補完を弱めて適用";
    if(reason=="applied") return @"Apolloの補完を欠けた帯域に適用";
    if(reason=="no-change") return @"補完しても音が変わらないため見送り";
    if(reason=="no-deficit-improvement")
        return inferenceExecuted ? @"Apolloで解析しましたが、欠損が十分に改善しないため、補完は使いませんでした"
                                 : @"混合しても欠損が改善しないため見送り";
    if(reason=="no-active-context")
        return inferenceExecuted ? @"Apolloで解析しましたが、周囲との差が緩やかなため、補完は使いませんでした"
                                 : @"周辺の有音区間との差が緩やかで、急落として扱わない";
    if(reason=="restore-fallback") return @"標準処理へ復帰したため休止";
    if(reason=="failed") return @"Apolloの補完処理に失敗";
    if(reason=="not-processed") return @"未処理";
    if(reason=="short") return @"解析区間が不足";
    return restoreCommonReason(reason);
}
inline Text stemRepairReason(const std::string& reason){
    if(reason=="no-overlap-suspected") return @"歌と伴奏の重なりが疑われる区間なし";
    if(reason=="model-unavailable") return @"BS-RoFormerアドオンが見つからない";
    if(reason=="model-checksum") return @"BS-RoFormerアドオンのサイズまたはSHA-256が一致しない";
    if(reason=="runtime-failed") return @"分離ランタイムが失敗したため2mixへ復帰";
    if(reason=="runtime-launch-failed") return @"分離ランタイムを起動できないため2mixへ復帰";
    if(reason=="output-missing") return @"分離後のステムを取得できないため2mixへ復帰";
    if(reason=="decode-failed") return @"分離後のステムを読み取れないため2mixへ復帰";
    if(reason=="length-mismatch") return @"ステムの長さが一致しないため2mixへ復帰";
    if(reason=="invalid-audio") return @"ステムに無効な音声サンプルがあるため2mixへ復帰";
    if(reason=="abnormal-peak") return @"ステムに異常なピークがあるため2mixへ復帰";
    if(reason=="resynthesis-residual") return @"再合成残差が大きいため2mixへ復帰";
    if(reason=="remix-correlation") return @"再合成の相関が低いため2mixへ復帰";
    if(reason=="polarity") return @"ステムの極性不一致を検出したため2mixへ復帰";
    if(reason=="channel-swap") return @"ステムの左右不一致を検出したため2mixへ復帰";
    if(reason=="delay") return @"ステムの時間ずれを検出したため2mixへ復帰";
    if(reason=="delay-unmeasurable") return @"有音区間が不足し時間ずれを測定できないため2mixへ復帰";
    if(reason=="separation-leak") return @"分離漏れの疑いがあるため2mixへ復帰";
    if(reason=="level-balance") return @"ステムの音量バランスが異常なため2mixへ復帰";
    if(reason=="no-change") return @"伴奏への補正で差分なし";
    if(reason=="restore-fallback") return @"標準処理へ復帰したため休止";
    return restoreCommonReason(reason);
}
inline NSMutableDictionary *spectralInfo(
    const SpectralReport& report,
    Text optionName,
    bool detailed=false
){
    auto rounded=[](double value,int places){
        const double scale=std::pow(10.0,places);
        return std::round(value*scale)/scale;
    };
    const Text status=report.applied?@"applied":@(report.reason.c_str());
    const Text reasonText=[optionName isEqual:@"upperSide"]
        ?upperSideReason(report.reason):presenceReason(report.reason);
    NSMutableDictionary *info=[@{
        @"requested":@YES,
        @"applied":@(report.applied),
        @"status":status,
        @"reason":status,
        @"reasonText":reasonText,
        @"eligibleBlockCount":@(report.eligibleBlocks),
        @"appliedBlockCount":@(report.appliedBlocks),
        @"appliedSeconds":@(rounded(report.appliedSeconds,3)),
        @"influenceSeconds":@(rounded(report.influenceSeconds,3)),
        @"changedSeconds":@(rounded(report.changedSeconds,3)),
        @"maxReductionDb":@(rounded(report.observedMaxReductionDb,2)),
        @"maxMidDelta":@(report.maxMidDelta)} mutableCopy];
    if(detailed){
        info[@"changedStartSeconds"]=@(rounded(report.changedStartSeconds,3));
        info[@"changedEndSeconds"]=@(rounded(report.changedEndSeconds,3));
        info[@"protection"]=@{
            @"windowMs":@20,
            @"floorDb":@-65,
            @"imbalanceDb":@-12,
            @"fadeInMs":@10,
            @"fadeOutMs":@100,
            @"intervals":@(report.protectionIntervals),
            @"protectedSeconds":@(rounded(report.protectedSeconds,3))};
        const double maxReduction=rounded(report.observedMaxReductionDb,2);
        NSMutableDictionary *bands=[NSMutableDictionary dictionary];
        for(const auto& label:report.bands){
            bands[@(label.c_str())]=@{
                @"blockCount":@(report.appliedBlocks),
                @"seconds":@(rounded(report.appliedSeconds,3)),
                @"maxReductionDb":@(maxReduction)};
        }
        info[@"bands"]=bands;
        NSMutableArray *ranges=[NSMutableArray array];
        for(const auto& range:report.ranges){
            NSMutableArray *rangeBands=[NSMutableArray array];
            for(const auto& band:range.bands) [rangeBands addObject:@(band.c_str())];
            [ranges addObject:@{
                @"firstBlock":@(range.firstBlock),
                @"lastBlock":@(range.lastBlock),
                @"startSeconds":@(rounded(range.coreStartSeconds,3)),
                @"endSeconds":@(rounded(range.coreEndSeconds,3)),
                @"influenceStartSeconds":@(rounded(range.influenceStartSeconds,3)),
                @"influenceEndSeconds":@(rounded(range.influenceEndSeconds,3)),
                @"targetBands":rangeBands}];
        }
        info[@"ranges"]=ranges;
    }
    appendCombinedInfo(info,report.combined);
    return info;
}
inline NSMutableDictionary *bodyInfo(const body::Report& report,bool detailed=false){
    auto rounded=[](double value,int places){
        const double scale=std::pow(10.0,places);
        return std::round(value*scale)/scale;
    };
    const Text status=report.applied?@"applied":@(report.reason.c_str());
    NSMutableDictionary *info=[@{
        @"requested":@YES,
        @"applied":@(report.applied),
        @"status":status,
        @"reason":status,
        @"reasonText":bodyReason(report.reason),
        @"fullBlockCount":@(report.fullBlocks),
        @"activeBlockCount":@(report.activeBlocks),
        @"overallLowRatioDb":@(rounded(report.overallLowRatioDb,2)),
        @"sustainedThinFraction":@(rounded(report.sustainedThinFraction,3)),
        @"maxGainDb":@(rounded(report.gainDb,2)),
        @"gainDb":@(rounded(report.gainDb,2)),
        @"changedSeconds":@(rounded(report.applied?report.durationSeconds:0.0,3)),
        @"peakBefore":@(report.peakBefore),
        @"peakAfter":@(report.peakAfter)} mutableCopy];
    if(detailed){
        info[@"bands"]=@{@"150-350":@{
            @"seconds":@(rounded(report.applied?report.durationSeconds:0.0,3)),
            @"maxGainDb":@(rounded(report.gainDb,2))}};
        info[@"ranges"]=report.applied?@[@{
            @"startSeconds":@0,
            @"endSeconds":@(rounded(report.durationSeconds,3)),
            @"influenceStartSeconds":@0,
            @"influenceEndSeconds":@(rounded(report.durationSeconds,3)),
            @"targetBands":@[@"150-350"]}]:@[];
    }
    return info;
}
inline NSMutableDictionary *preserveAirInfo(const preserveAir::Report& report){
    auto rounded=[](double value,int places){
        const double scale=std::pow(10.0,places);
        return std::round(value*scale)/scale;
    };
    const Text status=report.applied?@"applied":@(report.reason.c_str());
    return [@{
        @"requested":@YES,
        @"applied":@(report.applied),
        @"status":status,
        @"reason":status,
        @"reasonText":preserveAirReason(report.reason),
        @"cutoffBeforeHz":@(rounded(report.cutoffBeforeHz,1)),
        @"cutoffAfterHz":@(rounded(report.cutoffAfterHz,1)),
        @"cutoffCandidateHz":@(rounded(report.cutoffCandidateHz,1)),
        @"cutoffChangeHz":@(rounded(report.cutoffAfterHz-report.cutoffBeforeHz,1)),
        @"highShareDb":@(rounded(report.highShareDb,2)),
        @"highBandMeasured":@(report.highBandMeasured),
        @"activeFrames":@(report.activeFrames),
        @"preApolloHighShareDb":@(rounded(report.preApolloHighShareDb,2)),
        @"postApolloHighShareDb":@(rounded(report.postApolloHighShareDb,2)),
        @"apolloHighGainDb":@(rounded(report.apolloHighGainDb,2)),
        @"dark":@(report.dark),
        @"apolloRestored":@(report.apolloRestored),
        @"darkThresholdDb":@(report.darkThresholdDb),
        @"referenceBand":@"1-4 kHz (L/R power)",
        @"dynamicSuppressionUnchanged":@YES,
        @"cutoffIncreaseHz":@(report.applied
            ?rounded(report.cutoffAfterHz-report.cutoffBeforeHz,1):0.0),
        @"bands":@{@"8-20":@{
            @"highShareDb":@(rounded(report.highShareDb,2)),
            @"preApolloHighShareDb":@(rounded(report.preApolloHighShareDb,2)),
            @"postApolloHighShareDb":@(rounded(report.postApolloHighShareDb,2))}}} mutableCopy];
}
inline NSMutableDictionary *localizedApolloInfo(
    const localizedApollo::Report& report,
    bool detailed=false
){
    auto rounded=[](double value,int places){
        const double scale=std::pow(10.0,places);
        return std::round(value*scale)/scale;
    };
    const Text status=report.applied?@"applied":@(report.reason.c_str());
    NSMutableDictionary *info=[@{
        @"requested":@YES,
        @"applied":@(report.applied),
        @"status":status,
        @"reason":status,
        @"reasonText":localizedApolloReason(report.reason,report.inferenceExecuted),
        @"inferenceExecuted":@(report.inferenceExecuted),
        @"windowCount":@(report.windowCount),
        @"candidateWindowCount":@(report.candidateWindowCount),
        @"selectedWindowCount":@(report.selectedWindowCount),
        @"candidateRangeCount":@(report.candidateRangeCount),
        @"selectedRangeCount":@(report.selectedRangeCount),
        @"rejectedRangeCount":@(report.rejectedRangeCount),
        @"acceptedReducedRangeCount":@(report.acceptedReducedRangeCount),
        @"baselineDb":@(rounded(report.baselineDb,2)),
        @"maxDropDb":@(rounded(report.maxDropDb,2)),
        @"activityFloorDb":@(report.activityFloorDb),
        @"transitionHz":@(report.transitionHz),
        @"outerTransitionHz":@(report.outerTransitionHz),
        @"protectionIntervals":@(report.protectionIntervals),
        @"protectedSeconds":@(rounded(report.protectedSeconds,3)),
        @"maximumMixWeight":@(rounded(report.mixWeight,2)),
        @"candidateSeconds":@(rounded(report.candidateSeconds,3)),
        @"mixedSeconds":@(rounded(report.mixedSeconds,3)),
        @"influenceSeconds":@(rounded(report.influenceSeconds,3)),
        @"changedSeconds":@(rounded(report.changedSeconds,3)),
        @"maxSampleDelta":@(report.maxSampleDelta),
        @"maxDeltaRmsDb":@(rounded(report.maxDeltaRmsDb,2)),
        @"narrowPeakIncreaseDb":@(rounded(report.narrowPeakIncreaseDb,2)),
        @"remainingPeakIncreaseDb":@(rounded(report.remainingPeakIncreaseDb,2)),
        @"peakControl":@(report.peakControl),
        @"fadeSeconds":@(report.fadeSeconds),
        @"modelId":@(report.modelId.c_str()),
        @"modelVersion":@(report.modelVersion.c_str()),
        @"modelSha256":@(report.modelSha256.c_str()),
        @"input":@"48k-stereo",
        @"inference":@"Apollo full-track; band-limited high-band difference mixed only in inspected ranges"} mutableCopy];
    NSMutableSet *bandNames=[NSMutableSet set];
    for(const auto& candidate:report.candidates){
        if(!candidate.accepted) continue;
        for(const auto& band:candidate.range.bands)
            [bandNames addObject:@(band.c_str())];
    }
    NSMutableDictionary *bandInfo=[NSMutableDictionary dictionary];
    for(NSString *name in bandNames){
        bandInfo[name]=@{
            @"selectedSeconds":@(rounded(report.mixedSeconds,3)),
            @"maxDropDb":@(rounded(report.maxDropDb,2))};
    }
    info[@"bands"]=bandInfo;
    NSMutableArray *candidates=[NSMutableArray array];
    for(const auto& candidate:report.candidates){
        NSMutableArray *bands=[NSMutableArray array];
        for(const auto& band:candidate.range.bands)
            [bands addObject:@(band.c_str())];
        [candidates addObject:@{
            @"startSeconds":@(rounded(candidate.range.coreStartSeconds,3)),
            @"endSeconds":@(rounded(candidate.range.coreEndSeconds,3)),
            @"influenceStartSeconds":@(rounded(candidate.range.influenceStartSeconds,3)),
            @"influenceEndSeconds":@(rounded(candidate.range.influenceEndSeconds,3)),
            @"targetBands":bands,
            @"accepted":@(candidate.accepted),
            @"reason":@(candidate.reason.c_str()),
            @"reasonText":localizedApolloReason(candidate.reason),
            @"weight":@(candidate.weight),
            @"peakAtFullDb":@(rounded(candidate.peakAtFullDb,2)),
            @"peakAtHalfDb":@(rounded(candidate.peakAtHalfDb,2)),
            @"improvementAtFullDb":@(rounded(candidate.improvementAtFullDb,2)),
            @"improvementAtHalfDb":@(rounded(candidate.improvementAtHalfDb,2)),
            @"boundaryContrastDb":@(rounded(candidate.boundaryContrastDb,2))}];
    }
    info[@"candidates"]=candidates;
    if(detailed){
        NSMutableArray *ranges=[NSMutableArray array];
        for(const auto& range:report.ranges){
            NSMutableArray *bands=[NSMutableArray array];
            for(const auto& band:range.bands)
                [bands addObject:@(band.c_str())];
            [ranges addObject:@{
                @"startSeconds":@(rounded(range.coreStartSeconds,3)),
                @"endSeconds":@(rounded(range.coreEndSeconds,3)),
                @"influenceStartSeconds":@(rounded(range.influenceStartSeconds,3)),
                @"influenceEndSeconds":@(rounded(range.influenceEndSeconds,3)),
                @"targetBands":bands}];
        }
        info[@"ranges"]=ranges;
    }
    return info;
}
inline NSMutableDictionary *stemRepairInfo(
    const stemRepair::Report& report,
    const SpectralReport& tone,
    bool presenceWasRequested,
    bool sideRequested,
    const sideClarity::Report& stemSide,
    bool upperRequested,
    const SpectralReport& stemUpper,
    const sideClarity::Report& baseSide,
    const SpectralReport& basePresence,
    const SpectralReport& baseUpper,
    bool detailed=false
){
    auto rounded=[](double value,int places){
        const double scale=std::pow(10.0,places);
        return std::round(value*scale)/scale;
    };
    auto measuredFrames=[](int frames,bool measured)->id{
        return measured?(id)@(frames):(id)NSNull.null;
    };
    const Text status=report.applied?@"applied":@(report.reason.c_str());
    NSMutableDictionary *info=[@{
        @"requested":@YES,
        @"applied":@(report.applied),
        @"status":status,
        @"reason":status,
        @"reasonText":stemRepairReason(report.reason),
        @"inferenceExecuted":@(report.inferenceExecuted),
        @"mode":@(report.mode.c_str()),
        @"modelId":@(report.modelId.c_str()),
        @"modelVersion":@(report.modelVersion.c_str()),
        @"modelSha256":@(report.modelSha256.c_str()),
        @"runtimeId":@(report.runtimeId.c_str()),
        @"runtimeVersion":@(report.runtimeVersion.c_str()),
        @"backend":@(report.backend.c_str()),
        @"inputSampleRate":@(report.inputSampleRate),
        @"stemSampleRate":@(report.stemSampleRate),
        @"inputFrames":measuredFrames(report.inputFrames,report.inputFramesMeasured),
        @"vocalFrames":measuredFrames(report.vocalFrames,report.vocalFramesMeasured),
        @"instrumentalFrames":measuredFrames(report.instrumentalFrames,report.instrumentalFramesMeasured),
        @"alignedFrames":measuredFrames(report.alignedFrames,report.alignedFramesMeasured),
        @"inputFramesMeasured":@(report.inputFramesMeasured),
        @"vocalFramesMeasured":@(report.vocalFramesMeasured),
        @"instrumentalFramesMeasured":@(report.instrumentalFramesMeasured),
        @"alignedFramesMeasured":@(report.alignedFramesMeasured),
        @"lengthAdjusted":@(report.lengthAdjusted),
        @"durationSeconds":@(rounded(report.durationSeconds,3)),
        @"residualRmsDb":@(rounded(report.residualRmsDb,2)),
        @"remixCorrelation":@(rounded(report.remixCorrelation,6)),
        @"invertedCorrelation":@(rounded(report.invertedCorrelation,6)),
        @"swappedCorrelation":@(rounded(report.swappedCorrelation,6)),
        @"bestLagSamples":report.bestLagSamples
            ? (id)@(*report.bestLagSamples) : (id)NSNull.null,
        @"delayMeasured":@(report.delayMeasured),
        @"delaySearchRange":@(report.delaySearchRange),
        @"delayWindowCount":@(report.delayWindowCount),
        @"delaySegmentCount":@(report.delaySegmentCount),
        @"delayLagCorrelation":@(rounded(report.delayLagCorrelation,6)),
        @"delayZeroCorrelation":@(rounded(report.delayZeroCorrelation,6)),
        @"delayLagImprovement":@(report.delayLagImprovement),
        @"vocalInstrumentalCorrelation":@(rounded(report.vocalInstrumentalCorrelation,5)),
        @"vocalRmsDb":@(rounded(report.vocalRmsDb,2)),
        @"instrumentalRmsDb":@(rounded(report.instrumentalRmsDb,2)),
        @"vocalPeak":@(report.vocalPeak),
        @"instrumentalPeak":@(report.instrumentalPeak),
        @"changedSeconds":@(rounded(report.changedSeconds,3)),
        @"changedFromInputSeconds":@(rounded(report.changedFromInputSeconds,3)),
        @"changedFromBaseSeconds":@(rounded(report.changedFromBaseSeconds,3)),
        @"changedFrames":@(report.changedFrames),
        @"maxSampleDelta":@(report.maxSampleDelta),
        @"maxDeltaRmsDb":@(rounded(report.maxDeltaRmsDb,2)),
        @"adoptionRangeCount":@(report.adoptionRangeCount),
        @"adoptionSeconds":@(rounded(report.adoptionSeconds,3)),
        @"adoptionInfluenceSeconds":@(rounded(report.adoptionInfluenceSeconds,3)),
        @"stemDeltaSeconds":@(rounded(report.stemDeltaSeconds,3)),
        @"adoptionFadeSeconds":@(report.adoptionFadeSeconds),
        @"instrumentalToneApplied":@(tone.applied),
        @"instrumentalToneSeconds":@(rounded(tone.appliedSeconds,3)),
        @"instrumentalToneRangeCount":@(tone.ranges.size()),
        @"vocalPath":@"x + (instrumentalCorrection)",
        @"reconstruction":@"original + (corrected instrumental - instrumental)",
        @"bands":@{@"2000-4500":@{
            @"toneApplied":@(tone.applied),
            @"toneSeconds":@(rounded(tone.appliedSeconds,3))}}} mutableCopy];
    NSMutableArray *adoption=[NSMutableArray array];
    for(const auto& range:report.adoptionRanges){
        [adoption addObject:@{
            @"startSeconds":@(rounded(range.startSeconds,3)),
            @"endSeconds":@(rounded(range.endSeconds,3)),
            @"influenceStartSeconds":@(rounded(range.influenceStartSeconds,3)),
            @"influenceEndSeconds":@(rounded(range.influenceEndSeconds,3)),
            @"fadeSeconds":@(report.adoptionFadeSeconds)}];
    }
    info[@"adoptionRanges"]=adoption;
        if(detailed){
            info[@"ranges"]=adoption;
            NSMutableDictionary *toneInfo=spectralInfo(tone,@"presence",detailed);
            toneInfo[@"requested"]=@(presenceWasRequested);
        toneInfo[@"scope"]=@"instrumental-only";
        toneInfo[@"alsoServesRequestedPresence"]=@(presenceWasRequested);
        info[@"instrumentalTone"]=toneInfo;
        if(sideRequested){
            NSMutableDictionary *moved=sideClarityInfo(stemSide,detailed);
            moved[@"scope"]=@"instrumental-only";
            info[@"movedSideClarity"]=moved;
            NSMutableDictionary *base=sideClarityInfo(baseSide,detailed);
            base[@"scope"]=@"2mix-base";
            info[@"baseSideClarity"]=base;
        }
        if(upperRequested){
            NSMutableDictionary *moved=spectralInfo(stemUpper,@"upperSide",detailed);
            moved[@"scope"]=@"instrumental-only";
            info[@"movedUpperSide"]=moved;
            NSMutableDictionary *base=spectralInfo(baseUpper,@"upperSide",detailed);
            base[@"scope"]=@"2mix-base";
            info[@"baseUpperSide"]=base;
        }
        if(presenceWasRequested){
            NSMutableDictionary *base=spectralInfo(basePresence,@"presence",detailed);
            base[@"scope"]=@"2mix-base";
            info[@"basePresence"]=base;
        }
        if(sideRequested||upperRequested||presenceWasRequested){
            NSMutableDictionary *paths=[NSMutableDictionary dictionary];
            if(sideRequested) paths[@"sideClarity"]=stemSide.applied?@"stem-instrumental":@"none";
            if(presenceWasRequested) paths[@"presence"]=tone.applied?@"stem-instrumental":@"none";
            if(upperRequested) paths[@"upperSide"]=stemUpper.applied?@"stem-instrumental":@"none";
            info[@"instrumentalPathApplied"]=paths;
        }
    }
    return info;
}
#ifdef CHIKA_ENABLE_TEST_HOOKS
inline Text testCaptureDir(){
    const char *value=getenv("CHIKA_TEST_CAPTURE_AUDIO");
    return value&&*value?@(value):nil;
}
inline void testCaptureAudio(Text dir,Text name,const Audio& x){
    if(!dir) return;
    NSData *data=[NSData dataWithBytes:x.data() length:x.size()*sizeof(float)];
    require([data writeToFile:join(dir,name) atomically:YES],@"検証用の音声を保存できません");
}
inline void testCaptureFile(Text dir,Text name,Text source){
    if(!dir) return;
    NSData *data=[NSData dataWithContentsOfFile:source];
    require(data&&[data writeToFile:join(dir,name) atomically:YES],@"検証用の音声を保存できません");
}
#endif
// The dedicated preview operation never enters Batch, never touches the
// library, and only writes the requested a.f32 / b.f32 (plus optional braw.f32
// for the numeric reference test) into the caller-owned temporary directory.
inline void runNoisePreview(Dict req,Text marker){
    auto started=std::chrono::steady_clock::now();
    auto elapsed=[&](){return std::chrono::duration<double>(std::chrono::steady_clock::now()-started).count();};
    id op=req[@"operation"];
    require([op isKindOfClass:NSString.class]&&[op isEqual:@"noisePreview"],@"操作を確認できません");
    id action=req[@"action"];
    require([action isKindOfClass:NSString.class]&&[@[@"inspect",@"render"] containsObject:action],@"試聴操作が不正です");
    id pathValue=req[@"path"];
    require([pathValue isKindOfClass:NSString.class]&&[pathValue length]&&[pathValue isAbsolutePath],@"音源ファイルを確認できません");
    Text path=pathValue;
    require([fm() fileExistsAtPath:path],@"音源ファイルが見つかりません");
    if([action isEqual:@"inspect"]){
        previewKeyCheck(req,@[@"operation",@"action",@"path"]);
        Dict info=probe(path);
        double duration=previewDuration(path,info);
        long long estimatedFrames=llround(duration*rate);
        emit(@{@"kind":@"info",@"duration":@(duration),@"frames":@(estimatedFrames),
            @"name":path.lastPathComponent});
        emit(@{@"kind":@"done"});
        return;
    }
    previewKeyCheck(req,@[@"operation",@"action",@"path",@"output",@"center",@"mode",@"rawOutput"]);
    id outputValue=req[@"output"];
    require([outputValue isKindOfClass:NSString.class]&&[outputValue length]&&[outputValue isAbsolutePath],
        @"試聴用の出力先を確認できません");
    Text output=outputValue;
    BOOL isDirectory=NO;
    require([fm() fileExistsAtPath:output isDirectory:&isDirectory]&&isDirectory,@"試聴用の出力先を確認できません");
    require([output hasPrefix:NSTemporaryDirectory()]||[output hasPrefix:@"/tmp/"]||[output hasPrefix:@"/private/tmp/"]||
            [output hasPrefix:@"/private/var/folders/"]||[output hasPrefix:@"/var/folders/"],@"試聴用の一時フォルダを確認できません");
    id modeValue=req[@"mode"];
    require([modeValue isKindOfClass:NSString.class]&&[@[@"auto",@"weak"] containsObject:modeValue],@"試聴方式が不正です");
    Text mode=modeValue;
    double center=previewNumber(req,@"center");
    BOOL rawOutput=previewBool(req,@"rawOutput",NO);
    require(![fm() fileExistsAtPath:join(output,@"a.f32")]&&![fm() fileExistsAtPath:join(output,@"b.f32")]&&
            ![fm() fileExistsAtPath:join(output,@"braw.f32")],@"試聴用の出力先が空ではありません");
    auto cancelled=[&](){if([fm() fileExistsAtPath:marker]) throw Stopped{};};
    try{
        cancelled();
        Dict info=probe(path);
        double duration=previewDuration(path,info);
        require(center>=0,@"選択位置が曲の範囲外です");
        long long totalFrames=llround(duration*rate);
        long long intervalFrames=min<long long>(12LL*rate,totalFrames);
        require(intervalFrames>=rate,@"1秒以上の音源を選んでください");
        long long centerFrame=llround(center*rate);
        require(centerFrame>=0&&centerFrame<=totalFrames,@"選択位置が曲の範囲外です");
        centerFrame=std::clamp(centerFrame,0LL,totalFrames);
        long long startFrame=std::clamp(centerFrame-intervalFrames/2,0LL,totalFrames-intervalFrames);
        emit(@{@"kind":@"progress",@"progress":@0.05,@"message":@"区間を読み込み中"});
        Audio input=decodeRange(path,double(startFrame)/rate,double(intervalFrames)/rate);
        cancelled();
        require(input.size()%2==0&&!input.empty(),@"選択した区間を読み込めません");
        require(std::all_of(input.begin(),input.end(),[](float v){return std::isfinite(v);}),@"無効な音声サンプルがあります");
        long long decoded=input.size()/2;
        if(decoded>intervalFrames) input.resize(size_t(intervalFrames)*2);
        if(decoded<intervalFrames){
            require(startFrame+decoded+4800>=totalFrames||decoded+1>=intervalFrames,@"選択した区間を読み込めません");
            intervalFrames=decoded;
        }
        require(intervalFrames>=rate,@"1秒以上の音源を選んでください");
        long long outputFrames=intervalFrames;

        auto featureNumber=[](double v)->id{return std::isfinite(v)?(id)@(v):(id)NSNull.null;};
        auto featureDict=[&](const preview::Features27& f)->Dict{
            return @{@"valid":@(f.valid),@"activeFrames":@(f.activeFrames),@"totalFrames":@(f.totalFrames),
                @"activeFraction":@(f.activeFraction),@"activeFrameDb":@(f.activeFrameDb),
                @"flatHfMedian":featureNumber(f.flatHfMedian),@"flatHfP90":featureNumber(f.flatHfP90),
                @"hfFloorDb":featureNumber(f.hfFloorDb),@"hfFloorRelDb":featureNumber(f.hfFloorRelDb),
                @"hfMedianRelDb":featureNumber(f.hfMedianRelDb),@"flat58":featureNumber(f.flat58),
                @"flat812":featureNumber(f.flat812),@"flat1216":featureNumber(f.flat1216),
                @"flatHfIqr":featureNumber(f.flatHfIqr),@"flatHfGt42":featureNumber(f.flatHfGt42),
                @"flatHfGt50":featureNumber(f.flatHfGt50),@"subbandFlatMin":featureNumber(f.subbandFlatMin),
                @"hfEnvelopeCorr":featureNumber(f.hfEnvelopeCorr),@"hfTimeStdDb":featureNumber(f.hfTimeStdDb),
                @"prominenceMed":featureNumber(f.prominenceMed),@"confidence":featureNumber(f.confidence)};
        };

        emit(@{@"kind":@"progress",@"progress":@0.15,@"message":@"音の特徴を解析中"});
        preview::Features27 feat=preview::features27(input,cancelled);
        preview::Decision27 autoD=preview::choose27(feat);
        auto emitUnanalyzable=[&](Text reason,BOOL forced){
            emit(@{@"kind":@"unanalyzable",@"reason":reason,@"forcedOff":@(forced),@"mode":mode,
                @"autoChoice":@(autoD.choice.c_str()),@"features":featureDict(feat),
                @"intervalStart":@(double(startFrame)/rate),@"intervalFrames":@(outputFrames),
                @"trackDuration":@(duration),@"elapsed":@(elapsed())});
            emit(@{@"kind":@"done"});
        };
        if(autoD.forcedOff){
            emitUnanalyzable(@(autoD.reason.c_str()),YES);
            return;
        }
        std::string applied=[mode isEqual:@"weak"]?"weak":autoD.choice;
        Audio rawB;
        if(applied=="off"){
            rawB=input;
        }else{
            emit(@{@"kind":@"progress",@"progress":@0.35,@"message":@"ノイズ軽減を計算中"});
            rawB=preview::reduceNoise(input,applied,cancelled);
            require(rawB.size()==input.size(),@"軽減結果の長さが一致しません");
            if(!std::all_of(rawB.begin(),rawB.end(),[](float v){return std::isfinite(v);})){
                emitUnanalyzable(@"診断値異常（出力が有限ではありません）",NO);
                return;
            }
        }
        auto measureChecked=[&](const Audio& x,Meter& result)->bool{
            try{
                Meter m=measure(&x);
                if(!std::isfinite(m.lufs)||!std::isfinite(m.peak)) return false;
                result=m;
                return true;
            }catch(const exception&){return false;}
        };
        emit(@{@"kind":@"progress",@"progress":@0.55,@"message":@"音量とピークを測定中"});
        cancelled();
        Meter ma{},mb{};
        if(!measureChecked(input,ma)||!measureChecked(rawB,mb)||ma.lufs<=-70.0||mb.lufs<=-70.0){
            emitUnanalyzable(@"音量を測定できません（無音または −70 LUFS 以下）",NO);
            return;
        }
        double target=std::min(ma.lufs,mb.lufs);
        double maxPeakAfter=std::max(ma.peak+target-ma.lufs,mb.peak+target-mb.lufs);
        double excess=std::max(0.0,maxPeakAfter+1.0);
        if(excess>0) target-=std::ceil(excess*10.0)/10.0;
        Audio outA,outB;
        double gainA=0,gainB=0;
        Meter va{},vb{};
        bool verified=false;
        for(int pass=0;pass<4;pass++){
            cancelled();
            gainA=target-ma.lufs;
            gainB=target-mb.lufs;
            outA=input;
            scale(outA,gainA);
            if(applied=="off") outB=outA;
            else{
                outB=rawB;
                scale(outB,gainB);
            }
            if(!measureChecked(outA,va)||!measureChecked(outB,vb)||va.lufs<=-70.0||vb.lufs<=-70.0){
                emitUnanalyzable(@"音量を再測定できません",NO);
                return;
            }
            bool peakOK=va.peak<=-1.0+1e-9&&vb.peak<=-1.0+1e-9;
            bool spreadOK=std::fabs(va.lufs-vb.lufs)<=0.2+1e-9;
            if(peakOK&&spreadOK){verified=true;break;}
            if(!peakOK){
                double over=std::max(va.peak,vb.peak)+1.0;
                target-=std::max(0.1,std::ceil(over*10.0)/10.0);
            }else{
                target=std::min(va.lufs,vb.lufs);
            }
        }
        if(!verified){
            emitUnanalyzable(@"音量を揃えられませんでした。別の区間を選んでください",NO);
            return;
        }
        emit(@{@"kind":@"progress",@"progress":@0.9,@"message":@"試聴用の音声を準備中"});
        cancelled();
        require(outA.size()==size_t(outputFrames)*2&&outB.size()==size_t(outputFrames)*2,@"試聴結果の長さが一致しません");
        writePreviewPCM(join(output,@"a.f32"),outA);
        writePreviewPCM(join(output,@"b.f32"),outB);
        if(rawOutput) writePreviewPCM(join(output,@"braw.f32"),rawB);
        emit(@{@"kind":@"ready",@"path":path,@"mode":mode,
            @"autoChoice":@(autoD.choice.c_str()),@"appliedChoice":@(applied.c_str()),
            @"reason":@(autoD.reason.c_str()),@"forcedOff":@NO,
            @"intervalStart":@(double(startFrame)/rate),@"intervalFrames":@(outputFrames),
            @"frames":@(outputFrames),@"trackDuration":@(duration),
            @"sampleRate":@48000,@"channels":@2,@"features":featureDict(feat),
            @"lufsBeforeA":@(ma.lufs),@"lufsBeforeB":@(mb.lufs),
            @"tpBeforeA":@(ma.peak),@"tpBeforeB":@(mb.peak),
            @"gainA":@(gainA),@"gainB":@(gainB),@"targetLufs":@(target),
            @"lufsAfterA":@(va.lufs),@"lufsAfterB":@(vb.lufs),
            @"tpAfterA":@(va.peak),@"tpAfterB":@(vb.peak),
            @"lufsSpread":@(std::fabs(va.lufs-vb.lufs)),
            @"elapsed":@(elapsed()),@"hasRawB":@(rawOutput)});
        emit(@{@"kind":@"done"});
    }catch(Stopped&){
        emit(@{@"kind":@"stopped"});
        emit(@{@"kind":@"done"});
    }
}
// Cache the limited float samples, never a decoded MP3. Only active workers hold PCM in RAM.
struct TrackOutcome {
    bool attempted=false;
    bool saved=false;
    bool failed=false;
    Text mode=@"standard";
    Text restoreStatus=@"";
    Text fallbackReason=@"";
    bool apolloRequested=false;
    bool apolloApplied=false;
    bool apolloInferenceExecuted=false;
    Text apolloInput=@"";
    int restoreWindows=0;
    int restoreReducedWindows=0;
    int restoreForcedOffWindows=0;
    int restoreSwitches=0;
    vector<restore::WindowDecision> decisions;
    bool intraRequested=false;
    bool intraApplied=false;
    double intraMaxReduction=0;
    Text intraSkipCode=@"";
    Text intraSkipText=@"";
    vector<intra::Segment> intraSegments;
    bool sideRequested=false;
    sideClarity::Report sideReport;
    bool upperRequested=false;
    SpectralReport upperReport;
    bool presenceRequested=false;
    SpectralReport presenceReport;
    SpectralReport stemToneReport;
    bool bodyRequested=false;
    body::Report bodyReport;
    bool preserveAirRequested=false;
    preserveAir::Report airReport;
    bool localizedApolloRequested=false;
    localizedApollo::Report localizedReport;
    bool stemRequested=false;
    stemRepair::Report stemReport;
    bool havePreApolloHighShare=false;
    double preApolloHighShareDb=-120;
    bool havePostApolloHighShare=false;
    double postApolloHighShareDb=-120;
    bool stemAdopted=false;
    bool baseSpectralProcessed=false;
    sideClarity::Report stemSideReport;
    SpectralReport stemUpperReport;
    Text error=@"";
    double lufs=0,peak=0,reduction=0;
};
struct PreparedTrack {
    unique_ptr<Staging> work;
    Text pcm=nil,cover=nil;
    Dict tags=nil;
    LevelAdjustment level{};
    size_t count=0;
    double lufs=0;
};
struct Batch {
    Text marker,folder,format,library;
    List paths;
    int preset,deHarshPreset;
    bool deHarshComparison;
    bool hpf,compare,reprocess,apollo,restoreMode=false,matchRequested=false;
    bool intraRequested=false;
    bool sideClarityRequested=false;
    bool upperSideRequested=false;
    bool preserveAirRequested=false;
    bool presenceRequested=false;
    bool bodyRequested=false;
    bool localizedApolloRequested=false;
    bool stemRepairRequested=false;
    RestoreOptionFlags restoreOptions;
    bool hasReference=false;
    double referenceLevel=0,requestedTarget=0;
    double target;
    vector<double> fractions;
    vector<PreparedTrack> prepared;
    vector<TrackOutcome> outcomes;
    double commonLevel=0;
    bool matchApplied=false;
    NSMutableArray *names;
    mutex output;
    mutex stemVerifyMutex;
    bool stemVerifyDone=false;
    bool stemVerifyOK=false;
    Text stemVerifyReason=@"";
    Batch(Dict req,Text cancel):marker(cancel),format(req[@"format"]),library(req[@"library"]),paths(req[@"paths"]),
        hpf([req[@"highpass"] boolValue]),compare(![req[@"destination"] length]),
        reprocess([req[@"reprocess"] boolValue]),apollo([req[@"apollo"] boolValue]),
        intraRequested(exportBool(req,@"intraTrackLevel")),
        target([req[@"target"] doubleValue]),
        fractions(paths.count),names([NSMutableArray array]){
        NSUInteger presetIndex=req[@"preset"]?[@[@"none",@"natural",@"strong",@"maximum"] indexOfObject:req[@"preset"]]:NSNotFound;
        if(!compare) require(presetIndex!=NSNotFound,@"書き出し設定が不正です");
        preset=presetIndex==NSNotFound?0:int(presetIndex)-1;
        NSUInteger degree=[@[@"off",@"gentle",@"medium",@"strong",@"extreme"] indexOfObject:(req[@"deHarsh"]?:@"off")];
        require(degree!=NSNotFound,@"書き出し設定が不正です");
        deHarshPreset=int(degree);
        id comparison=req[@"comparison"]?:@"correction";
        require([comparison isKindOfClass:NSString.class]&&
                [@[@"correction",@"deharsh"] containsObject:comparison],@"比較設定が不正です");
        deHarshComparison=[comparison isEqual:@"deharsh"];
        restoreMode=masteringModeIsRestore(req);
        restoreOptions=parseRestoreOptions(req);
        sideClarityRequested=restoreOptions.sideClarity;
        upperSideRequested=restoreOptions.upperSide;
        preserveAirRequested=restoreOptions.preserveAir;
        presenceRequested=restoreOptions.presence;
        bodyRequested=restoreOptions.body;
        localizedApolloRequested=restoreOptions.localizedApollo;
        stemRepairRequested=restoreOptions.stemRepair;
        if(restoreOptions.any()){
            require(restoreMode,@"追加オプションはリストア β の書き出しでのみ指定できます");
            require(!compare,@"比較取り込みでは追加オプションを指定できません");
            require(!reprocess,@"再作成では追加オプションを指定できません");
            require(!preserveAirRequested||deHarshPreset>0,
                    @"「高域の抜けを保つ」は自動トゲ抜きON時のみ指定できます");
            require(!localizedApolloRequested||apollo,
                    @"「Apolloを欠けた高域に限定」はAI 帯域復元（Apollo）ON時のみ指定できます");
            require(!stemRepairRequested||(library.length&&[fm() fileExistsAtPath:
                    join(library,@"Addons/Stems/bs-roformer-ep368-q8_0.gguf")]),
                    @"「歌と伴奏を分けて補正」の分離モデルが見つかりません。設定画面からBS-RoFormerアドオンを導入してください");
        }
        requestedTarget=target;
        matchRequested=[req[@"matchSelection"] boolValue];
        if(compare) require(!restoreMode,@"比較取り込みではマスタリング方式を指定できません");
        if(compare) require(!intraRequested,@"曲内音量補正は書き出しでのみ指定できます");
        if(apollo) require(library.length>0&&[fm() fileExistsAtPath:join(library,@"Addons/Apollo/apollo-orig.gguf")],
            @"AI 帯域復元（Apollo）のモデルが見つかりません。マスタリング画面の「AI 帯域復元（Apollo）」から導入してください。");
        if(compare){
            folder=join(req[@"root"],@"Library");
            mkdirs(folder);
        }else{
            require(preset>=-1&&preset<3&&codecs()[format]&&(target==-14||target==-17.5||target==-10),@"書き出し設定が不正です");
            if(NSNumber *reference=req[@"referenceLUFS"]){
                require(target==-10&&[reference isKindOfClass:NSNumber.class]&&
                    reference.doubleValue>=-30&&reference.doubleValue<=-8,@"基準曲の音量が不正です");
                hasReference=true;
                referenceLevel=reference.doubleValue;
                target=reference.doubleValue;
            }
            if(paths.count>1 && matchRequested) prepared.resize(paths.count);
            folder=allocate(req[@"destination"],preset,deHarshPreset,target,format,apollo,!prepared.empty(),
                            restoreMode,intraRequested,restoreOptions);
            NSMutableSet *used=[NSMutableSet set];
            for(Text file in paths){
                Text stem=file.lastPathComponent.stringByDeletingPathExtension;
                while([stem lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>192)
                    stem=[stem substringToIndex:[stem rangeOfComposedCharacterSequenceAtIndex:stem.length-1].location];
                if(!stem.length) stem=@"Track";
                int v=1;
                Text name=stem;
                while([used containsObject:name.lowercaseString.precomposedStringWithCanonicalMapping])
                    name=[NSString stringWithFormat:@"%@ (%d)",stem,++v];
                [used addObject:name.lowercaseString.precomposedStringWithCanonicalMapping];
                [names addObject:[name stringByAppendingPathExtension:codecs()[format][0]]];
            }
        }
        outcomes.resize(paths.count);
        if(!compare) for(auto& o:outcomes){
            o.mode=restoreMode?@"restore":@"standard";
            o.restoreStatus=restoreMode?@"pending":@"standard";
            o.apolloRequested=apollo;
            o.intraRequested=intraRequested;
            o.sideRequested=sideClarityRequested;
            if(o.sideRequested) o.sideReport.reason="not-processed";
            o.upperRequested=upperSideRequested;
            if(o.upperRequested) o.upperReport.reason="not-processed";
            o.presenceRequested=presenceRequested;
            if(o.presenceRequested) o.presenceReport.reason="not-processed";
            o.bodyRequested=bodyRequested;
            if(o.bodyRequested) o.bodyReport.reason="not-processed";
            o.preserveAirRequested=preserveAirRequested;
            if(o.preserveAirRequested) o.airReport.reason="not-processed";
            o.localizedApolloRequested=localizedApolloRequested;
            if(o.localizedApolloRequested) o.localizedReport.reason="not-processed";
            o.stemRequested=stemRepairRequested;
            if(o.stemRequested) o.stemReport.reason="not-processed";
        }
    }
    bool stopped(){return [fm() fileExistsAtPath:marker];}
    void report(int i,double f,Text msg,Text kind=@"progress",Dict extra=nil){
        if([kind isEqual:@"progress"]&&stopped()) throw Stopped{};
        lock_guard<mutex> lock(output);
        fractions[i]=f;
        double total=0;
        for(double v:fractions) total+=v;
        NSMutableDictionary *event=[@{@"kind":kind,@"progress":@(total/fractions.size()),@"index":@(i+1),
            @"total":@(paths.count),@"name":[paths[i] lastPathComponent],@"message":msg} mutableCopy];
        if(extra) [event addEntriesFromDictionary:extra];
        emit(event);
    }
    NSMutableDictionary *outcomeInfo(int i,bool detailed=false){
        const auto& o=outcomes[i];
        NSMutableDictionary *info=[@{
            @"masteringMode":o.mode,
            @"restoreStatus":o.restoreStatus,
            @"fallbackReason":o.fallbackReason,
            @"apolloRequested":@(o.apolloRequested),
            @"apolloApplied":@(o.apolloApplied),
            @"apolloInferenceExecuted":@(o.apolloInferenceExecuted),
            @"apolloInput":o.apolloInput,
            @"restoreWindows":@(o.restoreWindows),
            @"restoreReducedWindows":@(o.restoreReducedWindows),
            @"restoreForcedOffWindows":@(o.restoreForcedOffWindows),
            @"restoreSwitches":@(o.restoreSwitches)} mutableCopy];
        if(detailed&&!o.decisions.empty()){
            NSMutableArray *windows=[NSMutableArray array];
            for(const auto& d:o.decisions)
                [windows addObject:@{@"startSeconds":@(double(d.startFrame)/rate),@"frames":@(d.frames),
                    @"choice":@(d.choice.c_str()),@"state":@(d.state.c_str()),@"forcedOff":@(d.forcedOff),
                    @"transition":@(d.transition.c_str()),@"reason":@(d.reason.c_str())}];
            info[@"restoreDecisions"]=windows;
        }
        auto rounded=[](double v,int places){
            const double scale=std::pow(10.0,places);
            return std::round(v*scale)/scale;
        };
        NSMutableDictionary *intraInfo=[@{
            @"requested":@(o.intraRequested),
            @"applied":@(o.intraApplied),
            @"maxReductionDb":@(rounded(o.intraMaxReduction,2))} mutableCopy];
        if(o.intraApplied){
            intraInfo[@"segments"]=@[];
            if(detailed){
                NSMutableArray *segments=[NSMutableArray array];
                for(const auto& s:o.intraSegments)
                    [segments addObject:@{@"startSeconds":@(rounded(s.startSeconds,3)),
                        @"endSeconds":@(rounded(s.endSeconds,3)),
                        @"reductionDb":@(rounded(s.reductionDb,2)),@"riseLU":@(rounded(s.riseLu,2)),
                        @"heldToEnd":@(s.heldToEnd),@"kind":@(s.kind.c_str())}];
                intraInfo[@"segments"]=segments;
            }
        }else{
            Text code=o.intraSkipCode,text=o.intraSkipText;
            if(!o.intraRequested){code=@"off";text=@"OFF";}
            else if(!o.attempted){code=@"not-processed";text=@"未処理";}
            else if(o.failed&&!code.length){code=@"failed";text=@"曲内音量補正の処理に失敗";}
            else if(!o.saved&&!code.length){code=@"not-processed";text=@"未処理";}
            if(!code.length){code=@"no-candidate";text=@"該当箇所なし";}
            intraInfo[@"skipReason"]=code;
            intraInfo[@"skipReasonText"]=text;
        }
        info[@"intraTrackLevel"]=intraInfo;
        if(o.sideRequested||o.upperRequested||o.presenceRequested||o.bodyRequested
           ||o.preserveAirRequested||o.localizedApolloRequested||o.stemRequested){
            NSMutableDictionary *options=[NSMutableDictionary dictionary];
            const bool stemAdopted=o.stemRequested&&o.stemReport.applied;
            auto mergeStemPath=[&](NSMutableDictionary *baseInfo,
                                   NSMutableDictionary *stemInfo,
                                   bool baseApplied,bool stemApplied)
                -> NSMutableDictionary *{
                baseInfo[@"basePathApplied"]=@(baseApplied);
                baseInfo[@"stemPathApplied"]=@(stemAdopted&&stemApplied);
                baseInfo[@"scope"]=@"2mix-base";
                if(stemAdopted&&stemApplied&&!baseApplied){
                    stemInfo[@"basePathApplied"]=@NO;
                    stemInfo[@"stemPathApplied"]=@YES;
                    stemInfo[@"scope"]=@"stem-instrumental";
                    stemInfo[@"metricScope"]=@"stem-path-only";
                    stemInfo[@"basePath"]=baseInfo;
                    stemInfo[@"applied"]=@YES;
                    stemInfo[@"status"]=@"applied";
                    stemInfo[@"reason"]=@"applied";
                    stemInfo[@"reasonText"]=@"適用";
                    return stemInfo;
                }
                if(stemAdopted&&stemApplied){
                    stemInfo[@"scope"]=@"stem-instrumental";
                    baseInfo[@"stemPath"]=stemInfo;
                    baseInfo[@"metricScope"]=@"base-path-only; stem ranges are in stemRepair";
                    baseInfo[@"applied"]=@YES;
                    baseInfo[@"status"]=@"applied";
                    baseInfo[@"reason"]=@"applied";
                    baseInfo[@"reasonText"]=@"適用";
                }
                return baseInfo;
            };
            if(o.sideRequested){
                options[@"sideClarity"]=mergeStemPath(
                    sideClarityInfo(o.sideReport,detailed),
                    sideClarityInfo(o.stemSideReport,detailed),
                    o.sideReport.applied,o.stemSideReport.applied);
            }
            if(o.upperRequested){
                options[@"upperSide"]=mergeStemPath(
                    spectralInfo(o.upperReport,@"upperSide",detailed),
                    spectralInfo(o.stemUpperReport,@"upperSide",detailed),
                    o.upperReport.applied,o.stemUpperReport.applied);
            }
            if(o.presenceRequested){
                options[@"presence"]=mergeStemPath(
                    spectralInfo(o.presenceReport,@"presence",detailed),
                    spectralInfo(o.stemToneReport,@"presence",detailed),
                    o.presenceReport.applied,o.stemToneReport.applied);
            }
            if(o.bodyRequested) options[@"body"]=bodyInfo(o.bodyReport,detailed);
            if(o.preserveAirRequested) options[@"preserveAir"]=preserveAirInfo(o.airReport);
            if(o.localizedApolloRequested)
                options[@"localizedApollo"]=localizedApolloInfo(o.localizedReport,detailed);
            if(o.stemRequested)
                options[@"stemRepair"]=stemRepairInfo(
                    o.stemReport,o.stemToneReport,o.presenceRequested,
                    o.sideRequested,o.stemSideReport,o.upperRequested,
                    o.stemUpperReport,o.sideReport,o.presenceReport,
                    o.upperReport,detailed);
            info[@"restoreOptions"]=options;
        }
        return info;
    }
    void writeManifest(){
        if(compare) return;
        int savedCount=0;
        for(const auto& o:outcomes) if(o.saved) savedCount++;
        if(savedCount==0) return;
        NSMutableArray *tracks=[NSMutableArray array];
        for(NSUInteger i=0;i<paths.count;i++){
            const auto& o=outcomes[i];
            NSMutableDictionary *entry=outcomeInfo(i,true);
            entry[@"index"]=@(i+1);
            entry[@"source"]=[paths[i] lastPathComponent];
            entry[@"fileName"]=names[i];
            entry[@"status"]=o.saved?@"saved":(o.failed?@"failed":@"notProcessed");
            if(o.saved){
                entry[@"lufs"]=@(o.lufs);
                entry[@"peak"]=@(o.peak);
                entry[@"reduction"]=@(o.reduction);
            }
            if(o.failed&&o.error.length) entry[@"error"]=o.error;
            [tracks addObject:entry];
        }
        NSMutableDictionary *manifest=[@{
            @"schema":@1,
            @"masteringMode":restoreMode?@"restore":@"standard",
            @"format":format,
            @"preset":label(preset),
            @"deHarsh":deHarshCode(deHarshPreset),
            @"apollo":@(apollo),
            @"highpass":@(hpf),
            @"matchSelection":@(matchRequested),
            @"matchSelectionApplied":@(matchApplied),
            @"intraTrackLevel":@(intraRequested),
            @"targetLUFS":@(target),
            @"requestedTargetLUFS":@(requestedTarget),
            @"completed":@(!stopped()),
            @"cancelled":@(stopped()),
            @"createdAt":[[NSISO8601DateFormatter new] stringFromDate:NSDate.date],
            @"tracks":tracks} mutableCopy];
        if(hasReference) manifest[@"referenceLUFS"]=@(referenceLevel);
        if(matchApplied) manifest[@"commonLUFS"]=@(commonLevel);
        if(restoreOptions.any()){
            NSMutableDictionary *options=[NSMutableDictionary dictionary];
            if(sideClarityRequested) options[@"sideClarity"]=@YES;
            if(upperSideRequested) options[@"upperSide"]=@YES;
            if(preserveAirRequested) options[@"preserveAir"]=@YES;
            if(presenceRequested) options[@"presence"]=@YES;
            if(bodyRequested) options[@"body"]=@YES;
            if(localizedApolloRequested) options[@"localizedApollo"]=@YES;
            if(stemRepairRequested) options[@"stemRepair"]=@YES;
            manifest[@"restoreOptions"]=options;
        }
#ifdef CHIKA_ENABLE_TEST_HOOKS
        manifest[@"testDiagnostics"]=@{
            @"inferenceCalls":@(testInferenceCalls.load()),
            @"inferencePeakConcurrent":@(testInferencePeak.load()),
            @"inferenceWaitMs":@(double(testInferenceWaitMicros.load())/1000.0),
            @"inferenceHoldMs":@(double(testInferenceHoldMicros.load())/1000.0)};
#endif
        NSData *data=[NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingPrettyPrinted error:nil];
        require(data&&[data writeToFile:join(folder,@"export.json") atomically:YES],@"書き出し結果の記録を保存できません");
    }
    // Recover missing album metadata from the same audio already in the local library.
    void restoreTags(Source& s,Text input){
        if(!library || (s.originalTags[@"album"]&&s.originalTags[@"artist"])) return;
        Text key=sha256(input),dir=join(join(library,@"Library"),key);
        Dict record=parse([NSData dataWithContentsOfFile:join(dir,@"song.json")]);
        if(![record isKindOfClass:NSDictionary.class]||![record[@"sha"] isEqual:key]) return;
        for(Text field in @[@"title",@"album",@"track"]){
            Text value=[record[field] description];
            if(!s.originalTags[field]&&value.length&&![value isEqual:@"0"]) s.tags[field]=value;
        }
        Text b=join(dir,@"A.m4a");
        if(!s.originalTags[@"artist"]&&[fm() fileExistsAtPath:b]){
            try{
                Text artist=probe(b)[@"format"][@"tags"][@"artist"];
                if(artist.length) s.tags[@"artist"]=artist;
            }catch(const exception&){}
        }
        Text cover=join(dir,@"cover.jpg");
        if(!s.cover&&[fm() fileExistsAtPath:cover]) s.cover=cover;
    }
    Text stemModelPath() const{
        return join(library,@"Addons/Stems/bs-roformer-ep368-q8_0.gguf");
    }
    bool stemModelReady(std::string& reason){
        lock_guard<mutex> lock(stemVerifyMutex);
        if(stemVerifyDone){
            reason=std::string(stemVerifyReason.UTF8String);
            return stemVerifyOK;
        }
        stemVerifyDone=true;
        stemVerifyOK=false;
        Text path=stemModelPath();
        if(!library.length||![fm() fileExistsAtPath:path]){
            stemVerifyReason=@"model-unavailable";
            reason="model-unavailable";
            return false;
        }
        NSError *error=nil;
        NSDictionary *attrs=[fm() attributesOfItemAtPath:path error:&error];
        long long bytes=[attrs[NSFileSize] longLongValue];
        if(!attrs||bytes!=stemRepair::kModelBytes){
            stemVerifyReason=@"model-checksum";
            reason="model-checksum";
            return false;
        }
        try{
            Text digest=sha256(path);
            if(![digest isEqual:@(stemRepair::kModelSha256)]){
                stemVerifyReason=@"model-checksum";
                reason="model-checksum";
                return false;
            }
        }catch(const exception&){
            stemVerifyReason=@"model-checksum";
            reason="model-checksum";
            return false;
        }
        stemVerifyOK=true;
        stemVerifyReason=@"";
        reason="";
        return true;
    }
    Audio restoreBandwidth(const Source& s,int i,Text work,double from,double to,const Audio* sourceAudio=nullptr){
        Text input=join(work,@"apollo-in-44k.wav"),output=join(work,@"apollo-out-44k.wav"),errors=join(work,@"apollo-stderr.log");
        report(i,from,@"帯域復元の準備中");
        if(sourceAudio){
            NSMutableArray *args=[baseArgs() mutableCopy];
            [args addObjectsFromArray:pcmArgs()];
            [args addObjectsFromArray:@[
                @"-vn",@"-sn",@"-dn",@"-map",@"0:a:0",@"-map_metadata",@"-1",@"-map_chapters",@"-1",
                @"-ar",@"44100",@"-c:a",@"pcm_f32le",input]];
            runTool(@"ffmpeg",args,sourceAudio);
        }else{
            runTool(@"ffmpeg",[baseArgs() arrayByAddingObjectsFromArray:@[
                @"-protocol_whitelist",@"file",@"-i",paths[i],
                @"-vn",@"-sn",@"-dn",@"-map",@"0:a:0",@"-map_metadata",@"-1",@"-map_chapters",@"-1",
                @"-ar",@"44100",@"-c:a",@"pcm_f32le",input]]);
        }
#ifdef CHIKA_ENABLE_TEST_HOOKS
        Text capture=testCaptureDir();
        testCaptureAudio(capture,[NSString stringWithFormat:@"apollo-pre48k-%d.f32",i+1],
                         sourceAudio?*sourceAudio:s.audio);
        testCaptureFile(capture,[NSString stringWithFormat:@"apollo-input44k-%d.wav",i+1],input);
#endif
        int runs=expectedApolloRuns(input);
        report(i,from+.01,@"帯域を復元中（Apollo）");
        int status=0;
        {
            auto inference=acquireInference([&]{return stopped();});
            report(i,from+.02,[NSString stringWithFormat:@"帯域を復元中（Apollo） 0 / %d チャンク",runs]);
#ifdef CHIKA_ENABLE_TEST_HOOKS
            {
                const char *failIndex=getenv("CHIKA_TEST_INFERENCE_FAIL_INDEX");
                if(failIndex&&*failIndex&&std::atoi(failIndex)==i+1)
                    throw runtime_error("テスト用にApollo推論を失敗させました");
                const char *hold=getenv("CHIKA_TEST_APOLLO_HOLD_MS");
                if(hold&&*hold){
                    const int ms=std::max(0,std::atoi(hold));
                    for(int elapsed=0;elapsed<ms;elapsed+=50){
                        if(stopped()) throw Stopped{};
                        usleep(50000);
                    }
                }
            }
#endif
            Text directory=NSProcessInfo.processInfo.arguments.firstObject.stringByStandardizingPath.stringByDeletingLastPathComponent;
            if(!directory.isAbsolutePath) directory=join(fm().currentDirectoryPath,directory);
            List args=@[
                @"--task",@"s2s",@"--family",@"apollo",@"--mode",@"offline",@"--backend",@"metal",
                @"--model",join(library,@"Addons/Apollo/apollo-orig.gguf"),
                @"--audio",input,@"--out",output,@"--out-format",@"float32",
                @"--request-option",@"audio_chunk_duration_sec=6",
                @"--request-option",@"audio_chunk_overlap_sec=1",
                @"--request-option",@"edge_pad_duration_sec=1",
                @"--log"];
            status=runApolloCli(join(directory,@"audiocpp_cli"),args,errors,[&]{return stopped();},[&](int done){
                int clamped=min(done,runs);
                double f=from+.02+(to-from-.02)*min(1.0,double(clamped)/runs);
                report(i,f,[NSString stringWithFormat:@"帯域を復元中（Apollo） %d / %d チャンク",clamped,runs]);
            });
        }
        if(status<0) throw Stopped{};
        if(status!=0) throw runtime_error("AI 帯域復元（Apollo）に失敗しました。追加データと空き容量を確認してください。");
        require([fm() fileExistsAtPath:output],@"AI 帯域復元（Apollo）の出力を作成できませんでした。");
        if(stopped()) throw Stopped{};
        report(i,to,@"帯域を復元中（Apollo）完了");
        Audio restored=decode(output,double(s.audio.size())/(rate*2));
        auto n=s.audio.size();
        const auto tolerance=static_cast<size_t>(rate/2);
        const auto inputFrames=n/2,outputFrames=restored.size()/2;
        const auto mismatch=inputFrames>outputFrames?inputFrames-outputFrames:outputFrames-inputFrames;
        require(n%2==0&&restored.size()%2==0&&mismatch<tolerance,
            @"AI 帯域復元（Apollo）の出力長が入力と一致しません");
        if(restored.size()<n) restored.resize(n,0);
        else if(restored.size()>n) restored.resize(n);
        for(Text file in @[input,output,errors]) [fm() removeItemAtPath:file error:nil];
        return restored;
    }
    void exportTrack(int i){
        auto work=make_unique<Staging>(folder);
        Staging& tmp=*work;
        auto& outcome=outcomes[i];
        report(i,.03,@"音源を読み込み中");
        Source s(paths[i],tmp.path);
        restoreTags(s,paths[i]);
#ifdef CHIKA_ENABLE_TEST_HOOKS
        Text capture=testCaptureDir();
        testCaptureAudio(capture,[NSString stringWithFormat:@"source-48k-%d.f32",i+1],s.audio);
#endif
        bool reduced=false;
        if(restoreMode){
            report(i,.06,@"ノイズ軽減を解析中");
            try{
#ifdef CHIKA_ENABLE_TEST_HOOKS
                if(const char *force=getenv("CHIKA_TEST_RESTORE_FAIL");force&&*force)
                    throw runtime_error("テスト用に軽減段を失敗させました");
#endif
                auto restored=restore::full(s.audio,
                    [&]{if(stopped()) throw Stopped{};},
                    [&](int done,int total){
                        double f=.06+(.54-.06)*double(done)/max(1,total);
                        report(i,f,[NSString stringWithFormat:@"ノイズ軽減を解析中 %d / %d 区間",done,total]);
                    });
                const auto& summary=restored.summary;
                outcome.restoreWindows=summary.windows;
                outcome.restoreReducedWindows=summary.reducedWindows;
                outcome.restoreForcedOffWindows=summary.forcedOffWindows;
                outcome.restoreSwitches=summary.switches;
                outcome.decisions=summary.decisions;
                if(summary.applied){
                    s.audio=std::move(restored.audio);
                    outcome.restoreStatus=@"reduced";
                    reduced=true;
                }else{
                    outcome.restoreStatus=@"off";
                }
            }catch(const bad_alloc&){
                outcome.restoreStatus=@"fallback";
                outcome.fallbackReason=@"軽減処理のメモリを確保できませんでした";
            }catch(const exception& e){
                outcome.restoreStatus=@"fallback";
                outcome.fallbackReason=@(e.what());
            }
            if([outcome.restoreStatus isEqual:@"fallback"]){
                report(i,.54,@"軽減を適用せず標準の処理で続行");
#ifdef CHIKA_ENABLE_TEST_HOOKS
                if(const char *force=getenv("CHIKA_TEST_STANDARD_FAIL");force&&*force)
                    throw runtime_error("テスト用に標準への復帰処理を失敗させました");
#endif
            }
        }
#ifdef CHIKA_ENABLE_TEST_HOOKS
        testCaptureAudio(capture,[NSString stringWithFormat:@"restore-48k-%d.f32",i+1],s.audio);
#endif
        double apolloFrom=restoreMode?.56:.04;
        if(preserveAirRequested&&apollo&&![outcome.restoreStatus isEqual:@"fallback"]){
            outcome.havePreApolloHighShare=true;
            outcome.preApolloHighShareDb=preserveAir::highBandShareDb(s.audio);
        }
        if(apollo){
            const bool localizedActive=localizedApolloRequested
                &&![outcome.restoreStatus isEqual:@"fallback"];
            Audio apolloBefore;
            if(localizedActive) apolloBefore=s.audio;
            if(restoreMode&&reduced){
                Audio restored=restoreBandwidth(s,i,tmp.path,apolloFrom,.68,&s.audio);
                s.audio=std::move(restored);
                outcome.apolloInput=@"reduced";
            }else if(localizedActive){
                // A localized mix must compare the same 48 kHz input b with
                // Apollo's output a.  Do not reload the source file here.
                Audio restored=restoreBandwidth(s,i,tmp.path,apolloFrom,.68,&s.audio);
                s.audio=std::move(restored);
                outcome.apolloInput=@"original";
            }else{
                s.audio=restoreBandwidth(s,i,tmp.path,apolloFrom,.68);
                outcome.apolloInput=@"original";
            }
            outcome.apolloInferenceExecuted=true;
            if(!localizedActive) outcome.apolloApplied=true;
#ifdef CHIKA_ENABLE_TEST_HOOKS
            if(capture)
                testCaptureAudio(capture,[NSString stringWithFormat:@"apollo-normal48k-%d.f32",i+1],s.audio);
#endif
            if(localizedActive){
                auto cancelLocalized=[&](){if(stopped()) throw Stopped{};};
                auto progressLocalized=[&](double value){
                    report(i,apolloFrom+.11+.03*value,@"Apolloを欠けた高域に限定中");
                };
                try{
                    report(i,apolloFrom+.11,@"Apolloを欠けた高域に限定中");
                    outcome.localizedReport=localizedApollo::process(
                        s.audio,apolloBefore,true,true,cancelLocalized,progressLocalized);
                    outcome.apolloApplied=outcome.localizedReport.applied;
                }catch(const Stopped&){
                    throw;
                }catch(const exception&){
                    outcome.localizedReport.reason="failed";
                    throw;
                }
            }
        }
        if(preserveAirRequested&&apollo&&![outcome.restoreStatus isEqual:@"fallback"]){
            outcome.havePostApolloHighShare=true;
            outcome.postApolloHighShareDb=preserveAir::highBandShareDb(s.audio);
        }
#ifdef CHIKA_ENABLE_TEST_HOOKS
        if(capture){
            if(apollo)
                testCaptureAudio(capture,[NSString stringWithFormat:@"apollo-post48k-%d.f32",i+1],s.audio);
            if(apollo&&localizedApolloRequested)
                testCaptureAudio(capture,[NSString stringWithFormat:@"localized-post48k-%d.f32",i+1],s.audio);
        }
#endif
        report(i,restoreMode?(apollo?.70:.60):(apollo?.70:.24),@"音質を調整中");
        if(hpf) highpass(s.audio);
#ifdef CHIKA_ENABLE_TEST_HOOKS
        if(capture)
            testCaptureAudio(capture,[NSString stringWithFormat:@"post-hpf48k-%d.f32",i+1],s.audio);
#endif
        const double optionBase=restoreMode?(apollo?.70:.60):(apollo?.70:.24);
        auto cancelOptions=[&](){if(stopped()) throw Stopped{};};
        auto runSide=[&](Audio& target,sideClarity::Report& result){
#ifdef CHIKA_ENABLE_TEST_HOOKS
            {
                const char *force=getenv("CHIKA_TEST_SIDE_FAIL");
                const char *failIndex=getenv("CHIKA_TEST_SIDE_FAIL_INDEX");
                const bool selectedFailure=!failIndex||!*failIndex||std::atoi(failIndex)==i+1;
                if(force&&*force&&selectedFailure){
                    result=sideClarity::Report();
                    result.reason="failed";
                    throw runtime_error("テスト用に左右の滲み抑制を失敗させました");
                }
            }
#endif
            sideClarity::Options options;
            options.enabled=true;
            double lastProgress=-1;
            auto cancelSide=[&](){ if(stopped()) throw Stopped{}; };
            auto progressSide=[&](double value){
                if(value<lastProgress+.08&&value<1.0) return;
                lastProgress=value;
#ifdef CHIKA_ENABLE_TEST_HOOKS
                const char *delay=getenv("CHIKA_TEST_SIDE_DELAY_MS");
                if(delay&&*delay) usleep(static_cast<useconds_t>(std::max(0,std::atoi(delay)))*1000);
#endif
                report(i,optionBase+.02*value,@"左右の滲みを抑制中");
            };
            try{
                report(i,optionBase,@"左右の滲みを抑制中");
                result=sideClarity::process(target,options,cancelSide,progressSide);
            }catch(const Stopped&){
                throw;
            }catch(const exception&){
                result=sideClarity::Report();
                result.reason="failed";
                throw;
            }
        };
        auto runSidePresence=[&](Audio& target,double progressBase,
                                 sideClarity::Report& sideResult,
                                 SpectralReport& presenceResult){
#ifdef CHIKA_ENABLE_TEST_HOOKS
            {
                const char *force=getenv("CHIKA_TEST_SIDE_FAIL");
                const char *failIndex=getenv("CHIKA_TEST_SIDE_FAIL_INDEX");
                const bool selectedFailure=!failIndex||!*failIndex||std::atoi(failIndex)==i+1;
                if(force&&*force&&selectedFailure){
                    sideResult=sideClarity::Report();
                    sideResult.reason="failed";
                    throw runtime_error("テスト用に左右の滲み抑制を失敗させました");
                }
            }
#endif
            double lastProgress=-1;
            auto progressCombined=[&](double value){
                if(value<lastProgress+.08&&value<1.0) return;
                lastProgress=value;
#ifdef CHIKA_ENABLE_TEST_HOOKS
                const char *delay=getenv("CHIKA_TEST_SIDE_DELAY_MS");
                if(delay&&*delay) usleep(static_cast<useconds_t>(std::max(0,std::atoi(delay)))*1000);
#endif
                report(i,progressBase+.04*value,@"左右の滲みと中高域の濁りを抑制中");
            };
            try{
                report(i,progressBase,@"左右の滲みと中高域の濁りを抑制中");
                auto result=sidePresence::process(target,cancelOptions,progressCombined);
                sideResult=result.side;
                presenceResult=result.presence;
            }catch(const Stopped&){
                throw;
            }catch(const exception&){
                sideResult=sideClarity::Report();
                sideResult.reason="failed";
                presenceResult=SpectralReport();
                presenceResult.reason="failed";
                throw;
            }
        };
        auto runPresence=[&](Audio& target,double progressBase,
                             Text message)->SpectralReport{
            auto progressPresence=[&](double value){
                report(i,progressBase+.02*value,message);
            };
            return presence::process(target,true,false,cancelOptions,progressPresence);
        };
        auto runUpperSide=[&](Audio& target,double progressBase)->SpectralReport{
            auto progressUpper=[&](double value){
                report(i,progressBase+.02*value,@"超高域の広がりを整え中");
            };
            return upperSide::process(target,true,cancelOptions,progressUpper);
        };

        if([outcome.restoreStatus isEqual:@"fallback"]){
            if(sideClarityRequested){ outcome.sideReport=sideClarity::Report(); outcome.sideReport.reason="restore-fallback"; }
            if(upperSideRequested){ outcome.upperReport=SpectralReport(); outcome.upperReport.reason="restore-fallback"; }
            if(presenceRequested){ outcome.presenceReport=SpectralReport(); outcome.presenceReport.reason="restore-fallback"; }
            if(bodyRequested){ outcome.bodyReport=body::Report(); outcome.bodyReport.reason="restore-fallback"; }
            if(preserveAirRequested){ outcome.airReport=preserveAir::Report(); outcome.airReport.reason="restore-fallback"; }
            if(stemRepairRequested){ outcome.stemReport=stemRepair::Report(); outcome.stemReport.reason="restore-fallback"; }
            if(localizedApolloRequested){
                outcome.localizedReport.inferenceExecuted=apollo;
                outcome.localizedReport.reason="restore-fallback";
            }
        }else{
            // The 2mix base path is always computed.  If separation is
            // adopted, only the selected instrumental correction ranges are
            // cross-faded from this base (never stacked on top of it).
            Audio stemMixture;
            if(stemRepairRequested) stemMixture=s.audio;
            if(sideClarityRequested&&presenceRequested){
                runSidePresence(s.audio,optionBase+.02,
                                outcome.sideReport,outcome.presenceReport);
            }else{
                if(sideClarityRequested) runSide(s.audio,outcome.sideReport);
                if(presenceRequested){
                    outcome.presenceReport=runPresence(
                        s.audio,optionBase+.03,@"中高域の濁りを抑制中");
                }
            }
            if(upperSideRequested)
                outcome.upperReport=runUpperSide(s.audio,optionBase+.05);
            outcome.baseSpectralProcessed=true;
#ifdef CHIKA_ENABLE_TEST_HOOKS
            if(capture)
                testCaptureAudio(capture,[NSString stringWithFormat:@"post-base-options48k-%d.f32",i+1],s.audio);
#endif

            if(stemRepairRequested){
                const bool suspected=presence::hasEligibleBlocks(stemMixture,[&]{if(stopped()) throw Stopped{};});
                if(!suspected){
                    outcome.stemReport.reason="no-overlap-suspected";
                }else{
                    std::string why;
                    bool modelReady=stemModelReady(why);
                    std::string blockedReason=modelReady?std::string():why;
#ifdef CHIKA_ENABLE_TEST_HOOKS
                    if(modelReady){
                        const char *force=getenv("CHIKA_TEST_STEM_FAIL");
                        if(force&&*force){
                            blockedReason="runtime-failed";
                            modelReady=false;
                        }
                    }
#endif
                    if(!modelReady){
                        outcome.stemReport.reason=blockedReason;
                    }else{
                        Staging stemWork(tmp.path);
                        const Text stemDir=stemWork.path;
                        const Text stemInput=join(stemDir,@"stem-input-44k.wav");
                        const Text stemOutput=join(stemDir,@"stems");
                        const Text stemErrors=join(stemDir,@"stem-stderr.log");
                        mkdirs(stemOutput);
                        bool runtimeOK=false;
                        try{
                            report(i,optionBase+.06,@"歌と伴奏を分離中（BS-RoFormer）");
                            NSMutableArray *convertArgs=[baseArgs() mutableCopy];
                            [convertArgs addObjectsFromArray:pcmArgs()];
                            [convertArgs addObjectsFromArray:@[
                                @"-vn",@"-sn",@"-dn",@"-map",@"0:a:0",
                                @"-map_metadata",@"-1",@"-map_chapters",@"-1",
                                @"-ar",@"44100",@"-c:a",@"pcm_f32le",stemInput]];
                            runTool(@"ffmpeg",convertArgs,&stemMixture);
#ifdef CHIKA_ENABLE_TEST_HOOKS
                            const char *delay=getenv("CHIKA_TEST_STEM_DELAY_MS");
                            if(delay&&*delay){
                                const int ms=std::max(0,std::atoi(delay));
                                for(int elapsed=0;elapsed<ms;elapsed+=100){
                                    if(stopped()) throw Stopped{};
                                    usleep(100000);
                                }
                            }
#endif
                            if(stopped()) throw Stopped{};
                            int status=0;
                            {
                                auto inference=acquireInference([&]{return stopped();});
#ifdef CHIKA_ENABLE_TEST_HOOKS
                                {
                                    const char *failIndex=getenv("CHIKA_TEST_STEM_INFERENCE_FAIL_INDEX");
                                    if(failIndex&&*failIndex&&std::atoi(failIndex)==i+1)
                                        throw runtime_error("テスト用にステム推論を失敗させました");
                                }
#endif
                                Text directory=NSProcessInfo.processInfo.arguments.firstObject
                                    .stringByStandardizingPath.stringByDeletingLastPathComponent;
                                if(!directory.isAbsolutePath)
                                    directory=join(fm().currentDirectoryPath,directory);
                                List cliArgs=@[
                                    @"--task",@"sep",@"--family",@"bs_roformer",
                                    @"--model",stemModelPath(),
                                    @"--backend",@"metal",
                                    @"--audio",stemInput,@"--out-dir",stemOutput,
                                    @"--session-option",@"bs_roformer.num_overlap=4",
                                    @"--threads",@"4",@"--log"];
                                status=runApolloCli(
                                    join(directory,@"audiocpp_cli"),cliArgs,stemErrors,
                                    [&]{return stopped();},[&](int){},@"歌と伴奏の分離");
                            }
                            if(status<0) throw Stopped{};
                            outcome.stemReport.inferenceExecuted=true;
                            outcome.stemReport.backend="metal";
                            runtimeOK=(status==0);
                            if(!runtimeOK) outcome.stemReport.reason="runtime-failed";
                        }catch(const Stopped&){
                            throw;
                        }catch(const exception&){
                            outcome.stemReport.reason="runtime-launch-failed";
                        }
                        if(runtimeOK){
                            Text vocalPath=join(stemOutput,@"vocals.wav");
                            Text instrumentalPath=join(stemOutput,@"instrumental.wav");
                            if(![fm() fileExistsAtPath:vocalPath]||
                               ![fm() fileExistsAtPath:instrumentalPath]){
                                outcome.stemReport.reason="output-missing";
                            }else{
                                Audio vocals, instrumental;
                                bool decoded=true;
                                try{
                                    const double seconds=double(stemMixture.size()/2)/double(rate);
                                    vocals=decode(vocalPath,seconds);
                                    instrumental=decode(instrumentalPath,seconds);
                                }catch(const exception&){
                                    decoded=false;
                                }
                                if(!decoded){
                                    outcome.stemReport.reason="decode-failed";
                                }else{
                                    if(!stemRepair::alignStems(stemMixture,vocals,instrumental,
                                                               size_t(rate/10),outcome.stemReport)){
                                        outcome.stemReport.reason="length-mismatch";
                                    }else{
                                        stemRepair::validate(stemMixture,vocals,instrumental,outcome.stemReport);
                                        if(outcome.stemReport.reason=="valid"){
                                            Audio instrumentalOriginal=instrumental;
                                            sideClarity::Report stemSide;
                                            SpectralReport stemTone;
                                            if(sideClarityRequested){
                                                runSidePresence(instrumental,optionBase+.07,
                                                                stemSide,stemTone);
                                            }else{
                                                stemTone=runPresence(
                                                    instrumental,optionBase+.07,
                                                    @"伴奏の中高域を補正中");
                                            }
                                            SpectralReport stemUpper;
                                            if(upperSideRequested)
                                                stemUpper=runUpperSide(instrumental,optionBase+.08);
                                            outcome.stemToneReport=stemTone;
                                            outcome.stemSideReport=stemSide;
                                            outcome.stemUpperReport=stemUpper;
                                            outcome.stemReport.instrumentalToneApplied=stemTone.applied;
                                            outcome.stemReport.instrumentalToneEligibleBlocks=stemTone.eligibleBlocks;
                                            outcome.stemReport.instrumentalToneSeconds=stemTone.appliedSeconds;
                                            const auto blended=stemBlend::apply(
                                                s.audio,stemMixture,instrumental,instrumentalOriginal);
                                            if(!blended.ok){
                                                outcome.stemReport.reason="invalid-audio";
                                            }else{
                                                outcome.stemReport.applied=blended.applied;
                                                outcome.stemReport.reason=blended.reason;
                                                outcome.stemReport.changedFrames
                                                    =int(blended.changedFromInputFrames);
                                                outcome.stemReport.changedSeconds
                                                    =blended.changedFromInputSeconds;
                                                outcome.stemReport.changedFromInputSeconds
                                                    =blended.changedFromInputSeconds;
                                                outcome.stemReport.changedFromBaseSeconds
                                                    =blended.changedFromBaseSeconds;
                                                outcome.stemReport.maxSampleDelta
                                                    =blended.maxSampleDelta;
                                                outcome.stemReport.maxDeltaRmsDb
                                                    =blended.maxDeltaRmsDb;
                                                outcome.stemReport.adoptionRangeCount
                                                    =blended.adoptionRangeCount;
                                                outcome.stemReport.adoptionSeconds
                                                    =blended.adoptionSeconds;
                                                outcome.stemReport.adoptionInfluenceSeconds
                                                    =blended.adoptionInfluenceSeconds;
                                                outcome.stemReport.stemDeltaSeconds
                                                    =blended.stemDeltaSeconds;
                                                outcome.stemReport.adoptionFadeSeconds
                                                    =blended.fadeSeconds;
                                                outcome.stemReport.adoptionRanges
                                                    =blended.adoptionRanges;
                                                outcome.stemAdopted=blended.applied;
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
#ifdef CHIKA_ENABLE_TEST_HOOKS
            if(capture&&stemRepairRequested)
                testCaptureAudio(capture,[NSString stringWithFormat:@"post-stem-blend48k-%d.f32",i+1],s.audio);
#endif
            if(bodyRequested){
                auto progressBody=[&](double value){
                    report(i,optionBase+.10+.02*value,@"中低域の厚みを補正中");
                };
                report(i,optionBase+.10,@"中低域の厚みを補正中");
                outcome.bodyReport=body::process(s.audio,true,cancelOptions,progressBody);
            }
        }
#ifdef CHIKA_ENABLE_TEST_HOOKS
        if(capture)
            testCaptureAudio(capture,[NSString stringWithFormat:@"pre-deharsh48k-%d.f32",i+1],s.audio);
#endif
        if(deHarshPreset){
            float cutoffOverride=0.f;
            if(preserveAirRequested&&![outcome.restoreStatus isEqual:@"fallback"]){
                outcome.airReport=preserveAir::evaluate(
                    s.audio,deHarshPreset,apollo,
                    outcome.havePreApolloHighShare,outcome.preApolloHighShareDb,
                    outcome.havePostApolloHighShare,outcome.postApolloHighShareDb);
                if(outcome.airReport.applied)
                    cutoffOverride=float(outcome.airReport.cutoffAfterHz);
            }
#ifdef CHIKA_ENABLE_TEST_HOOKS
            // Development-only control for the fixed-low-pass listening
            // comparison.  It never enters the evaluation or release build and
            // does not mark PreserveAir as applied.
            if(const char *forced=getenv("CHIKA_TEST_FORCE_AIR_CUTOFF_HZ");
               forced&&*forced){
                const double hz=std::atof(forced);
                if(hz>=1000.0&&hz<=24000.0) cutoffOverride=float(hz);
            }
#endif
            Audio clean=deHarsh(s.audio,deHarshPreset,cutoffOverride);
            s.audio.swap(clean);
#ifdef CHIKA_ENABLE_TEST_HOOKS
            if(capture)
                testCaptureAudio(capture,[NSString stringWithFormat:@"deharsh-post48k-%d.f32",i+1],s.audio);
#endif
        }
        Audio audio;
        if(preset>=0){
            Filter filter;
            audio=filter.render(s.audio,filter.controls(s.audio),1+.75*preset);
        }else audio=std::move(s.audio);
        Audio().swap(s.audio);
        const double volumeProgress=restoreMode?.84:(apollo?.84:.55);
        if(intraRequested){
            report(i,volumeProgress-.01,@"曲内の音量変化を解析中");
#ifdef CHIKA_ENABLE_TEST_HOOKS
            const char *delay=getenv("CHIKA_TEST_INTRA_DELAY_MS");
            const char *delayIndex=getenv("CHIKA_TEST_INTRA_DELAY_INDEX");
            const bool selectedDelay=!delayIndex||!*delayIndex||std::atoi(delayIndex)==i+1;
            if(delay&&*delay&&selectedDelay)
                usleep(static_cast<useconds_t>(std::max(0,std::atoi(delay)))*1000);
            testCaptureAudio(capture,[NSString stringWithFormat:@"intra-pre-48k-%d.f32",i+1],audio);
            const char *force=getenv("CHIKA_TEST_INTRA_FAIL");
            const char *failIndex=getenv("CHIKA_TEST_INTRA_FAIL_INDEX");
            const bool selectedFailure=failIndex&&*failIndex&&std::atoi(failIndex)==i+1;
            if((force&&*force)||selectedFailure)
                throw runtime_error("テスト用に曲内音量補正を失敗させました");
#endif
            try{
                auto levels=shortTermLoudness(audio);
                if(stopped()) throw Stopped{};
                auto summary=intra::analyze(audio,levels);
                outcome.intraSkipCode=@(summary.reason.c_str());
                outcome.intraSkipText=@(summary.reasonText.c_str());
                outcome.intraApplied=summary.applied;
                outcome.intraMaxReduction=summary.maxReductionDb;
                outcome.intraSegments=summary.segments;
                if(summary.applied){
                    Audio adjusted=intra::render(audio,summary);
                    if(stopped()) throw Stopped{};
                    audio.swap(adjusted);
                }
            }catch(const Stopped&){
                throw;
            }catch(const exception& e){
                outcome.intraApplied=false;
                outcome.intraSkipCode=@"failed";
                outcome.intraSkipText=@(e.what());
                throw;
            }
#ifdef CHIKA_ENABLE_TEST_HOOKS
            testCaptureAudio(capture,[NSString stringWithFormat:@"intra-post-48k-%d.f32",i+1],audio);
#endif
        }
        report(i,volumeProgress,@"音量調整・書き出し・検証中");
        Text variant=label(preset);
        if(deHarshPreset) variant=[variant stringByAppendingString:[@"・トゲ抜き" stringByAppendingString:deHarshLabel(deHarshPreset)]];
        if(apollo) variant=[variant stringByAppendingString:@"・帯域復元"];
        if(restoreMode) variant=[variant stringByAppendingString:@"・リストア β"];
        if(sideClarityRequested) variant=[variant stringByAppendingString:@"・左右の滲み抑制"];
        if(upperSideRequested) variant=[variant stringByAppendingString:@"・超高域の広がり"];
        if(preserveAirRequested) variant=[variant stringByAppendingString:@"・高域の抜け"];
        if(presenceRequested) variant=[variant stringByAppendingString:@"・中高域の濁り"];
        if(bodyRequested) variant=[variant stringByAppendingString:@"・中低域の厚み"];
        if(localizedApolloRequested) variant=[variant stringByAppendingString:@"・Apollo限定"];
        if(stemRepairRequested) variant=[variant stringByAppendingString:@"・2ステム補正"];
        s.tags[@"album"]=[NSString stringWithFormat:@"%@ [%@]",s.tags[@"album"],variant];
        if(prepared.empty()){
            Text temp=join(tmp.path,names[i]);
            auto out=deliver(std::move(audio),temp,format,s.tags,s.cover,target);
            saveTrack(i,temp,out);
            return;
        }
        auto& track=prepared[i];
        track.level=prepareLevel(audio,format,target);
        track.lufs=measure(&audio).lufs;
        require(track.lufs>-70,@"音量を測定できません");
        track.pcm=join(tmp.path,@"limited.f32");
        track.count=audio.size();
        NSData *bytes=[NSData dataWithBytesNoCopy:audio.data() length:audio.size()*sizeof(float) freeWhenDone:NO];
        require([bytes writeToFile:track.pcm atomically:NO],@"音量統一の一時保存に失敗しました。空き容量を確認してください");
        track.tags=s.tags;
        track.cover=s.cover;
        track.work=std::move(work);
        report(i,.86,@"全曲の音量を確認中",@"prepared");
    }
    void saveTrack(int i,Text temp,const Output& o){
        report(i,.97,@"保存中");
        Text dest=join(folder,names[i]);
        moveFile(temp,dest);
        auto& outcome=outcomes[i];
        outcome.saved=true;
        outcome.lufs=o.stats.lufs;
        outcome.peak=o.stats.peak;
        outcome.reduction=o.reduction;
        Text msg=[NSString stringWithFormat:@"%.1f LUFS · %.1f dBTP",o.stats.lufs,o.stats.peak];
        NSMutableDictionary *info=outcomeInfo(i,true);
        [info addEntriesFromDictionary:@{@"key":dest,@"lufs":@(o.stats.lufs),@"peak":@(o.stats.peak),
            @"reduction":@(o.reduction)}];
        report(i,1,msg,@"saved",info);
    }
    void finishMatched(int i){
        auto& track=prepared[i];
        if(!track.work) return; // A failed source never affects the shared target.
        auto tmp=std::move(track.work);
        report(i,.88,@"選んだ曲の音量を揃えています");
        NSData *data=[NSData dataWithContentsOfFile:track.pcm options:NSDataReadingMappedIfSafe error:nil];
        require(data && data.length==track.count*sizeof(float),@"一時音源を読み取れません");
        Text temp=join(tmp->path,names[i]);
        double trim=commonLevel-track.lufs;
        for(int n=0;n<3;n++){
            Audio x(track.count);
            [data getBytes:x.data() length:data.length];
            scale(x,trim);
            auto out=encodeDelivery(std::move(x),temp,format,track.tags,track.cover,commonLevel,
                                    {track.level.gain+trim,track.level.reduction});
            double delta=commonLevel-out.stats.lufs;
            if(abs(delta)<=.101){
                saveTrack(i,temp,out);
                return;
            }
            trim+=delta;
            if(stopped()) throw Stopped{};
        }
        throw runtime_error("ピークを保護しながら音量を揃えられません。低い目標をお試しください");
    }
    void importTrack(int i){
        Text path=paths[i];
        report(i,.01,@"読み込み中");
        Text key,dest,relative;
        Dict previous=nil;
        if(reprocess){
            Text parent=path.stringByDeletingLastPathComponent;
            require([path.lastPathComponent isEqual:@"A.m4a"]&&parent.lastPathComponent.length==64,@"再処理する曲を確認できません");
            key=parent.lastPathComponent;
            dest=join(folder,key);
            relative=join(@"Library",key);
            Text expected=join(dest,@"A.m4a");
            require([path.stringByStandardizingPath isEqual:expected.stringByStandardizingPath]&&
                    [fm() fileExistsAtPath:expected],@"再処理する曲を確認できません");
            previous=parse([NSData dataWithContentsOfFile:join(dest,@"song.json")]);
            require([previous isKindOfClass:NSDictionary.class]&&[previous[@"sha"] isEqual:key],@"再処理する曲を確認できません");
        }else{
            key=sha256(path);
            dest=join(folder,key);
            relative=join(@"Library",key);
            if([fm() fileExistsAtPath:join(dest,@"song.json")]){
                report(i,1,@"登録済み",@"skip",@{@"key":key}); return;
            }
        }
        Staging tmp(folder);
        Source s(path,tmp.path);
        if(!reprocess) require([sha256(path) isEqual:key],@"読み込み中にファイルが変わりました");
        Text original=join(tmp.path,@"A.m4a");
        Text sourceInfo=s.description;
        NSNumber *added=@(NSDate.date.timeIntervalSince1970);
        if(reprocess){
            require([fm() copyItemAtPath:join(dest,@"A.m4a") toPath:original error:nil],@"再処理する音源を準備できません");
            for(Text field in @[@"title",@"album",@"track",@"artist"]){
                id value=previous[field];
                if(!value||[value isEqual:NSNull.null]) continue;
                Text text=[value description];
                if([field isEqual:@"track"]&&[text isEqual:@"0"]) continue;
                s.tags[field]=text;
            }
            Text info=previous[@"sourceInfo"];
            if([info isKindOfClass:NSString.class]&&info.length) sourceInfo=info;
            NSNumber *prior=previous[@"added"];
            if([prior isKindOfClass:NSNumber.class]) added=prior;
            Text oldCover=join(dest,@"cover.jpg"),newCover=join(tmp.path,@"cover.jpg");
            if([fm() fileExistsAtPath:newCover]) [fm() removeItemAtPath:newCover error:nil];
            if([fm() fileExistsAtPath:oldCover]){
                require([fm() copyItemAtPath:oldCover toPath:newCover error:nil],@"ジャケットを準備できません");
                s.cover=newCover;
            }else s.cover=nil;
        }else encode(s.audio,original,@"alac",s.tags,s.cover);
        Meter m=measure(nullptr,original);
        require(m.lufs>-70,@"音量を測定できません");
        report(i,.2,@"試聴区間を抽出");
        Filter filter;
        Features before(s.audio,filter);
        List cues=before.cues();
        Audio restoredBase;
        if(apollo) restoredBase=restoreBandwidth(s,i,tmp.path,.21,.70);
        NSMutableArray *outputs=[NSMutableArray array];
        NSMutableDictionary *song=[m.record() mutableCopy];
        [song addEntriesFromDictionary:@{@"sha":key,@"title":s.tags[@"title"],@"album":s.tags[@"album"],
            @"track":@([s.tags[@"track"] integerValue]),@"path":join(relative,@"A.m4a"),
            @"cover":s.cover?join(relative,@"cover.jpg"):@"",@"sourceInfo":sourceInfo,
            @"added":added,@"frames":@(s.audio.size()/2),
            @"duration":@(double(s.audio.size())/(rate*2)),@"wave":before.waveform(),@"cues":cues,@"outputs":outputs,
            @"comparison":deHarshComparison?@"deharsh":@"correction",
            @"deHarsh":deHarshComparison?@"off":deHarshCode(deHarshPreset),@"apollo":@(apollo)}];
        vector<Audio> signals;
        signals.reserve(4);
        signals.push_back(std::move(s.audio));
        vector<double> levels{m.lufs};
        const Audio& base=apollo?restoredBase:signals.front();
        Audio sharedClean;
        vector<Row> sharedEnvelope;
        if(!deHarshComparison){
            if(deHarshPreset){
                sharedClean=deHarsh(base,deHarshPreset);
            }
            sharedEnvelope=filter.controls(deHarshPreset?sharedClean:base);
        }
        const double variantStart=apollo?.72:.3,variantStep=apollo?.06:.2;
        for(int j=0;j<3;j++) @autoreleasepool {
            const int degree=deHarshComparison?j+1:deHarshPreset;
            const float tone=deHarshComparison?1.f:1.f+.75f*j;
            Text variant=deHarshComparison?[@"トゲ抜き" stringByAppendingString:deHarshLabel(j+1)]:label(j);
            report(i,variantStart+j*variantStep,variant);
            Text name=[NSString stringWithFormat:@"%c %@.m4a",'B'+j,variant];
            NSMutableDictionary *tags=[s.tags mutableCopy];
            Text tagged=variant;
            if(!deHarshComparison&&deHarshPreset)
                tagged=[tagged stringByAppendingString:[@"・トゲ抜き" stringByAppendingString:deHarshLabel(deHarshPreset)]];
            if(apollo) tagged=[tagged stringByAppendingString:@"・帯域復元"];
            tags[@"album"]=[NSString stringWithFormat:@"%@ [%@]",tags[@"album"],tagged];
            Audio clean;
            vector<Row> localEnvelope;
            const Audio* input;
            const vector<Row>* envelope;
            if(deHarshComparison){
                clean=deHarsh(base,degree);
                input=&clean;
                localEnvelope=filter.controls(*input);
                envelope=&localEnvelope;
            }else{
                input=deHarshPreset?&sharedClean:&base;
                envelope=&sharedEnvelope;
            }
            Output o=deliver(filter.render(*input,*envelope,tone),join(tmp.path,name),@"alac",tags,s.cover,-17.5);
            Features after(o.samples,filter);
            auto change=[&](int pos){double p=before.upper(pos);return p>1e-13?db(after.upper(pos)/p)-o.gain:0.;};
            for(Dict cue in cues) [cue[@"delta"] addObject:@(change(int(round([cue[@"time"] doubleValue]*10))))];
            NSMutableDictionary *entry=[o.stats.record() mutableCopy];
            entry[@"high"]=@(change(-1));entry[@"path"]=join(relative,name);
            [outputs addObject:entry];
            signals.push_back(std::move(o.samples));
            levels.push_back(o.stats.lufs);
        }
        report(i,.92,@"比較 WAV を保存");
        snippets(tmp.path,relative,cues,signals,levels);
        require([json(song) writeToFile:join(tmp.path,@"song.json") atomically:YES],@"試聴情報を保存できません");
        report(i,.99,@"検証完了");
        if([fm() fileExistsAtPath:dest]){
            Text backup=join(folder,[@".replacing-" stringByAppendingString:NSUUID.UUID.UUIDString]);
            require([fm() moveItemAtPath:dest toPath:backup error:nil],@"保存先を置き換えできません");
            try{
                require([fm() moveItemAtPath:tmp.path toPath:dest error:nil],@"保存先に書き出せません");
            }catch(...){
                [fm() moveItemAtPath:backup toPath:dest error:nil];
                throw;
            }
            [fm() removeItemAtPath:backup error:nil];
        }else moveFile(tmp.path,dest);
        report(i,1,@"追加",@"added",@{@"key":key});
    }
    void processTracks(bool finishing){
        auto sys=NSProcessInfo.processInfo;
        int slots=compare?1:max(1,min({4,int(sys.physicalMemory/(6ULL<<30)),int(sys.activeProcessorCount)/2,int(paths.count)}));
        atomic<int> next{0};
        auto worker=[&]{
            while(true) @autoreleasepool {
                int i=next++;
                if(i>=int(paths.count)||stopped()) break;
                if(!finishing&&!compare){
                    outcomes[i].attempted=true;
                }
                try{if(compare) importTrack(i); else if(finishing) finishMatched(i); else exportTrack(i);}
                catch(Stopped&){break;}
                catch(const exception& e){
                    auto& outcome=outcomes[i];
                    outcome.failed=true;
                    outcome.error=@(e.what());
                    if(restoreMode&&[outcome.restoreStatus isEqual:@"pending"]) outcome.restoreStatus=@"failed";
                    report(i,1,@(e.what()),@"failed",outcomeInfo(i));
                }
            }
        };
        vector<thread> pool;
        for(int i=1;i<slots;i++) pool.emplace_back(worker);
        worker();
        for(auto& t:pool) t.join();
    }
    void run(){
        emit(@{@"kind":@"start",@"total":@(paths.count),@"key":folder});
        processTracks(false);
        bool matchReady=false;
        for(const auto& t:prepared) if(t.work){matchReady=true;break;}
        if(matchReady && !stopped()){
            commonLevel=target;
            for(const auto& t:prepared) if(t.work) commonLevel=min(commonLevel,t.lufs);
            matchApplied=true;
            emit(@{@"kind":@"matched",@"lufs":@(commonLevel)});
            processTracks(true);
        }
        prepared.clear();
        writeManifest();
        if(!compare) rmdir(folder.fileSystemRepresentation);
        emit(@{@"kind":stopped()?@"stopped":@"done"});
    }
};
}
int main(int argc,char **argv){
    using namespace chika;
    @autoreleasepool {
        if(argc!=2) return 2;
        signal(SIGPIPE,SIG_IGN);
        try{
            Text file=@(argv[1]);
            Dict request=parse([NSData dataWithContentsOfFile:file]);
            require([request isKindOfClass:NSDictionary.class],@"処理設定を読み取れません");
            if([request objectForKey:@"operation"]){
                runNoisePreview(request,[file.stringByDeletingPathExtension stringByAppendingPathExtension:@"cancel"]);
                return 0;
            }
            require(![request objectForKey:@"noisePreview"]&&![request objectForKey:@"action"]&&
                ![request objectForKey:@"center"]&&![request objectForKey:@"mode"],@"処理設定を読み取れません");
            require([request[@"paths"] isKindOfClass:NSArray.class]&&[request[@"root"] isAbsolutePath],@"処理設定を読み取れません");
            if([request[@"measureOnly"] boolValue]){
                require(!masteringModeIsRestore(request),@"基準曲の測定ではマスタリング方式を指定できません");
                require(!exportBool(request,@"intraTrackLevel"),@"曲内音量補正は書き出しでのみ指定できます");
                require(!parseRestoreOptions(request).any(),@"基準曲の測定では追加オプションを指定できません");
                List paths=request[@"paths"];
                require(paths.count==1,@"基準曲を1曲選んでください");
                Text path=paths.firstObject;
                Dict info=probe(path);
                // Measure the decoded reference before any peak trim or mastering.
                Audio samples=decode(path,checkedDuration(info,stream(info)));
                Meter m=measure(&samples);
                require(m.lufs>-70,@"基準曲の音量を測定できません");
                emit(@{@"kind":@"measured",@"lufs":@(m.lufs)});
                emit(@{@"kind":@"done"});
                return 0;
            }
            Batch batch(request,[file.stringByDeletingPathExtension stringByAppendingPathExtension:@"cancel"]);
            batch.run();
        }catch(const exception& e){
            emit(@{@"kind":@"failed",@"message":@(e.what())});emit(@{@"kind":@"done"});
        }
    }
}
