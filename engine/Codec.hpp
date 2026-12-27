#pragma once
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#include "DSP.hpp"
#include <cmath>
#include <cstdlib>
#include <limits>
#include <stdexcept>
#include <string>
#include <unistd.h>

namespace chika {
using Text=NSString*;
using Dict=NSDictionary*;
using List=NSArray*;
inline auto fm(){return NSFileManager.defaultManager;}
inline Text join(Text a,Text b){return [a stringByAppendingPathComponent:b];}
inline void require(bool ok,Text msg){
    if(!ok) throw runtime_error(msg.UTF8String);
}
inline Text sha256(Text path){
    NSInputStream *s=[NSInputStream inputStreamWithFileAtPath:path];
    [s open];
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    vector<uint8_t> chunk(1<<18);
    NSInteger n;
    while((n=[s read:chunk.data() maxLength:chunk.size()])>0) CC_SHA256_Update(&ctx,chunk.data(),CC_LONG(n));
    [s close];
    require(n==0,@"音源を読み取れません");
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(hash,&ctx);
    NSMutableString *out=[NSMutableString string];
    for(auto v:hash) [out appendFormat:@"%02x",v];
    return out;
}
inline Text number(double d){return [NSString stringWithFormat:@"%.1f",d];}
inline NSData* json(id object){
    NSData *bytes=[NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    require(bytes!=nil,@"測定結果を記録できません");
    return bytes;
}
inline id parse(NSData* data){
    return data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
}
inline List pcmArgs(){
    return @[@"-f",@"f32le",@"-ar",@"48000",@"-ac",@"2",@"-i",@"pipe:0"];
}
// Only sibling helpers can be executed. No shell, network protocols or PATH lookup.
inline NSData* runTool(Text tool,List args,const Audio* input=nullptr,bool log=false,Audio* output=nullptr){
    @autoreleasepool {
        NSTask *p=[NSTask new];
        Text dir=NSProcessInfo.processInfo.arguments.firstObject.stringByStandardizingPath.stringByDeletingLastPathComponent;
        if(!dir.isAbsolutePath) dir=join(fm().currentDirectoryPath,dir);
        p.executableURL=[NSURL fileURLWithPath:join(dir,tool)];
        p.arguments=args;
        p.environment=@{@"PATH":@"/usr/bin:/bin",@"LC_ALL":@"C"};
        NSPipe *in=[NSPipe pipe],*out=[NSPipe pipe];
        NSFileHandle *null=NSFileHandle.fileHandleWithNullDevice;
        p.standardInput=input?(id)in:null;
        p.standardOutput=log?(id)null:out;
        p.standardError=log?(id)out:null;
        require([p launchAndReturnError:nil],@"同梱の音声ツールを起動できません");
        // Drain the meter log while feeding PCM, even with verbose metadata.
        dispatch_group_t writes=dispatch_group_create();
        if(input) dispatch_group_async(writes,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            @autoreleasepool {
                int fd=in.fileHandleForWriting.fileDescriptor;
                auto ptr=reinterpret_cast<const char*>(input->data());
                size_t remaining=input->size()*sizeof(float);
                while(remaining){
                    ssize_t n=write(fd,ptr,min(remaining,size_t(262144)));
                    if(n<0&&errno==EINTR) continue;
                    if(n<=0) break;
                    ptr+=n; remaining-=n;
                }
                [in.fileHandleForWriting closeFile];
            }
        });
        NSData *data=nil;
        if(output){
            vector<float> tmp(65536);
            int fd=out.fileHandleForReading.fileDescriptor;
            while(true){
                ssize_t bytes=read(fd,tmp.data(),tmp.size()*sizeof(float));
                if(bytes<0&&errno==EINTR) continue;
                if(!bytes) break;
                if(bytes<0||bytes%4||output->size()+bytes/4>size_t(rate)*1801*2){
                    [out.fileHandleForReading closeFile]; [p waitUntilExit];
                    throw runtime_error("音声データの長さを確認してください");
                }
                output->insert(output->end(),tmp.begin(),tmp.begin()+bytes/4);
            }
        }else data=[out.fileHandleForReading readDataToEndOfFile];
        [p waitUntilExit];
        dispatch_group_wait(writes,DISPATCH_TIME_FOREVER);
        require(p.terminationStatus==0,@"音源形式・ファイルの破損・空き容量を確認してください");
        return data;
    }
}
inline List baseArgs(){return @[@"-nostdin",@"-v",@"error",@"-xerror",@"-y"];}
inline Dict probe(Text path){
    Dict result=parse(runTool(@"ffprobe",@[@"-v",@"error",@"-of",@"json",@"-show_format",@"-show_streams",@"-protocol_whitelist",@"file",@"-i",path]));
    require([result isKindOfClass:NSDictionary.class],@"音源情報を読み取れません");
    return result;
}
inline Dict stream(Dict info){
    for(Dict s in info[@"streams"]) if([s[@"codec_type"] isEqual:@"audio"]) return s;
    throw runtime_error("音声トラックがありません");
}
inline Audio decode(Text path,double seconds){
    Audio x;
    if(seconds>0 && seconds<=1800) x.reserve((size_t(seconds)+1)*rate*2);
    runTool(@"ffmpeg",[baseArgs() arrayByAddingObjectsFromArray:@[@"-protocol_whitelist",@"file",@"-i",path,@"-t",@"1801",@"-map",@"0:a:0",@"-ar",@"48000",@"-ac",@"2",@"-f",@"f32le",@"-"]],nullptr,false,&x);
    require(x.size()>=2*rate&&x.size()<=1800*rate*2&&x.size()%2==0,@"1秒〜30分の音源を選んでください");
    require(all_of(x.begin(),x.end(),[](float v){return isfinite(v);}),@"無効な音声サンプルがあります");
    return x;
}
// Read one preview interval through the same 48 kHz stereo float conversion as
// decode(). Both sides of the A/B preview always come from this single result.
inline Audio decodeRange(Text path,double start,double duration){
    Audio x;
    if(duration>0 && duration<=12.01) x.reserve((size_t(duration)+1)*rate*2);
    runTool(@"ffmpeg",[baseArgs() arrayByAddingObjectsFromArray:@[
        @"-threads",@"1",@"-protocol_whitelist",@"file",
        @"-ss",[NSString stringWithFormat:@"%.9f",start],
        @"-i",path,
        @"-t",[NSString stringWithFormat:@"%.9f",duration],
        @"-map",@"0:a:0",@"-ar",@"48000",@"-ac",@"2",@"-f",@"f32le",@"-"]],nullptr,false,&x);
    return x;
}
inline double checkedDuration(Dict info,Dict audio){
    int channels=[audio[@"channels"] intValue];
    require(channels==1||channels==2,@"モノラルまたはステレオの音源を選んでください");
    double duration=[(audio[@"duration"]?:info[@"format"][@"duration"]) doubleValue];
    require(duration<=1800.1,@"30分以内の音源を選んでください");
    return duration;
}
// Some ADTS AAC and VBR MP3 headers only give a rough duration. Decode to the
// null muxer, bounded to 30 minutes, and use the actual 48 kHz frame count.
inline long long decodedFrameCount(Text path){
    List args=@[
        @"-nostdin",@"-v",@"error",@"-xerror",@"-progress",@"pipe:1",
        @"-protocol_whitelist",@"file",@"-i",path,@"-t",@"1801",
        @"-map",@"0:a:0",@"-ar",@"48000",@"-ac",@"2",@"-f",@"null",@"-"];
    NSData *data=runTool(@"ffmpeg",args);
    Text output=data?[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]:nil;
    double microseconds=-1;
    for(Text line in [output componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){
        if(![line hasPrefix:@"out_time_us="]) continue;
        Text value=[line substringFromIndex:12];
        if([value isEqual:@"N/A"]) continue;
        double parsed=value.doubleValue;
        if(std::isfinite(parsed)&&parsed>=0) microseconds=parsed;
    }
    require(output&&microseconds>=0,@"音声の長さを確認できません");
    long long frames=llround(microseconds/1e6*rate);
    require(frames>0,@"音声の長さを確認できません");
    return frames;
}
struct Source {
    Audio audio;
    NSMutableDictionary *tags;
    Text cover=nil, description;
    Dict originalTags;
    Source(Text path,Text work){
        Dict info=probe(path),a=stream(info);
        int channels=[a[@"channels"] intValue];
        double duration=checkedDuration(info,a);
        description=[NSString stringWithFormat:@"%@  ·  %g kHz  ·  %@",[a[@"codec_name"] uppercaseString],[a[@"sample_rate"] doubleValue]/1000,channels==1?@"Mono":@"Stereo"];
        tags=[NSMutableDictionary dictionary];
        Dict original=info[@"format"][@"tags"];
        for(Text key in original) tags[key.lowercaseString]=original[key];
        originalTags=[tags copy];
        if(![tags[@"title"] length]) tags[@"title"]=path.lastPathComponent.stringByDeletingPathExtension;
        if(![tags[@"album"] length]) tags[@"album"]=path.stringByDeletingLastPathComponent.lastPathComponent;
        audio=decode(path,duration);
        float peak=0;
        vDSP_maxmgv(audio.data(),1,&peak,audio.size());
        require(peak>=.0003,@"無音または音量が小さすぎます");
        if(peak>=1) scale(audio,20*log10(.999/peak));
        for(Dict s in info[@"streams"]) if([s[@"disposition"][@"attached_pic"] boolValue]){
            Text image=join(work,@"cover.jpg");
            try{
                Text index=[NSString stringWithFormat:@"0:%@",s[@"index"]];
                runTool(@"ffmpeg",[baseArgs() arrayByAddingObjectsFromArray:@[@"-protocol_whitelist",@"file",@"-i",path,@"-map",index,@"-frames:v",@"1",@"-vf",@"scale=480:-2",image]]);
                if([fm() fileExistsAtPath:image]) cover=image;
            }catch(const exception&){[fm() removeItemAtPath:image error:nil];}
            break;
        }
    }
};
struct Meter {
    double lufs,range,peak;
    Dict record()const{return @{@"lufs":@(lufs),@"lra":@(range),@"tp":@(peak)};}
};
inline Meter measure(const Audio* input,Text path=nil){
    NSMutableArray *args=[@[@"-hide_banner",@"-nostats",@"-nostdin",@"-xerror"] mutableCopy];
    [args addObjectsFromArray:input?pcmArgs():@[@"-protocol_whitelist",@"file",@"-i",path]];
    [args addObjectsFromArray:@[@"-map",@"0:a:0",@"-af",@"ebur128=peak=true:framelog=verbose",@"-f",@"null",@"-"]];
    NSData *data=runTool(@"ffmpeg",args,input,true);
    Text lines=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    Text summary=[lines componentsSeparatedByString:@"Summary:"].lastObject;
    auto readValue=[&](Text key){
        NSRange range=[summary rangeOfString:key];
        require(summary&&range.location!=NSNotFound,@"ラウドネスを測定できません");
        double v;
        NSScanner *scanner=[NSScanner scannerWithString:[summary substringFromIndex:NSMaxRange(range)]];
        require([scanner scanDouble:&v]&&isfinite(v),@"音量またはピークを測定できません");
        return v;
    };
    return {readValue(@"I:"),readValue(@"LRA:"),readValue(@"Peak:")};
}
// 3-second short-term loudness on the same 100 ms grid as ebur128.  The first
// incomplete windows and values at or below -70 LUFS (silence) are NaN.  A
// malformed or missing frame-log line is an error, not a silent skip.
inline vector<double> shortTermLoudness(const Audio& input){
    NSMutableArray *args=[@[@"-hide_banner",@"-nostats",@"-nostdin",@"-xerror",@"-loglevel",@"verbose"] mutableCopy];
    [args addObjectsFromArray:pcmArgs()];
    [args addObjectsFromArray:@[@"-map",@"0:a:0",@"-af",@"ebur128=peak=true:framelog=verbose",@"-f",@"null",@"-"]];
    NSData *data=runTool(@"ffmpeg",args,&input,true);
    require(data.length>0,@"短時間ラウドネスを測定できません");
    Text lines=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    require(lines!=nil,@"短時間ラウドネスを測定できません");
    vector<double> levels((input.size()/2+4799)/4800,std::numeric_limits<double>::quiet_NaN());
    int timeLines=0,levelTokens=0;
    for(Text line in [lines componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){
        NSRange marker=[line rangeOfString:@"] t:"];
        if(marker.location==NSNotFound) continue;
        timeLines++;
        NSScanner *timeScanner=[NSScanner scannerWithString:[line substringFromIndex:NSMaxRange(marker)]];
        double time=0;
        require([timeScanner scanDouble:&time]&&std::isfinite(time)&&time>=0,@"短時間ラウドネスの時刻を読み取れません");
        NSRange levelRange=[line rangeOfString:@" S:"];
        require(levelRange.location!=NSNotFound,@"短時間ラウドネスの値がありません");
        NSCharacterSet *space=NSCharacterSet.whitespaceAndNewlineCharacterSet;
        Text valueText=[[line substringFromIndex:NSMaxRange(levelRange)] stringByTrimmingCharactersInSet:space];
        NSRange end=[valueText rangeOfCharacterFromSet:space];
        Text token=end.location==NSNotFound?valueText:[valueText substringToIndex:end.location];
        char *parsedEnd=nullptr;
        double level=std::strtod(token.UTF8String,&parsedEnd);
        require(parsedEnd!=token.UTF8String&&*parsedEnd=='\0',@"短時間ラウドネスの値を読み取れません");
        levelTokens++;
        if(time+1e-3<3.0||!std::isfinite(level)||level<=-70.0) continue;
        const long long index=llround(time*10.0)-1;
        if(index>=0&&index<static_cast<long long>(levels.size())) levels[static_cast<size_t>(index)]=level;
    }
    require(timeLines>0&&levelTokens>0,@"短時間ラウドネスの出力が不足しています");
    return levels;
}
inline Dict codecs(){
    return @{@"alac":@[@"m4a",@"alac",@"-sample_fmt",@"s32p",@"-movflags",@"+faststart"],
             @"wav":@[@"wav",@"pcm_s24le"],
             @"flac":@[@"flac",@"flac",@"-sample_fmt",@"s32",@"-bits_per_raw_sample",@"24"],
             @"mp3":@[@"mp3",@"mp3",@"-b:a",@"320k",@"-id3v2_version",@"3"]};
}
inline void encode(const Audio& x,Text dest,Text fmt,Dict tags=nil,Text art=nil){
    List spec=codecs()[fmt];
    NSMutableArray *args=[baseArgs() mutableCopy];
    [args addObjectsFromArray:pcmArgs()];
    if(art&&![fmt isEqual:@"wav"]){
        [args addObjectsFromArray:@[@"-protocol_whitelist",@"file",@"-i",art,@"-map",@"0:a:0",@"-map",@"1:v:0",@"-c:v",@"copy",@"-disposition:v:0",@"attached_pic"]];
    }else [args addObjectsFromArray:@[@"-map",@"0:a:0"]];
    for(Text key in @[@"artist",@"album_artist",@"title",@"album",@"track",@"disc",@"genre",@"date",@"composer",@"lyrics",@"copyright"]){
        Text value=tags[key];
        if(value.length && [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<100000)
            [args addObjectsFromArray:@[@"-metadata",[NSString stringWithFormat:@"%@=%@",key,value]]];
    }
    [args addObjectsFromArray:@[@"-c:a",[fmt isEqual:@"mp3"]?@"libmp3lame":spec[1]]];
    [args addObjectsFromArray:[spec subarrayWithRange:NSMakeRange(2,spec.count-2)]];
    [args addObject:dest];
    runTool(@"ffmpeg",args,&x);
}
struct Output {
    Meter stats;
    double gain,reduction;
    Audio samples;
};
struct LevelAdjustment { double gain, reduction; };
inline LevelAdjustment prepareLevel(Audio& x,Text fmt,double target){
    bool mp3=[fmt isEqual:@"mp3"];
    double ceiling=mp3?-1.65:-1.2;
    Meter stats=measure(&x);
    require(stats.lufs>-70,@"音量を測定できません");
    double gain=target-stats.lufs,reduction=0;
    if(stats.peak+gain>ceiling){
        auto envelope=peaks(x);
        const bool cd=target>-14;
        Audio original;
        if(cd) original=x;
        for(int pass=0;;pass++){
            reduction=limit(x,envelope,gain,ceiling,cd);
            stats=measure(&x);
            // Limiting can lower integrated loudness. Retry from untouched PCM
            // without stacking gain reduction or relaxing the peak ceiling.
            double deficit=target-stats.lufs;
            if(!cd||pass==2||deficit<=.15||reduction>=7.99) break;
            x=original;
            gain+=1.5*deficit;
        }
        double trim=min(target-stats.lufs,ceiling-stats.peak);
        scale(x,trim); gain+=trim;
    }else scale(x,gain);
    return {gain,reduction};
}
inline Output encodeDelivery(Audio x,Text dest,Text fmt,Dict tags,Text art,double target,LevelAdjustment level){
    auto [gain,reduction]=level;
    bool mp3=[fmt isEqual:@"mp3"];
    Meter stats;
    for(int i=0;i<(mp3?3:1);i++){
        encode(x,dest,fmt,tags,art);
        stats=measure(nullptr,dest);
        if(stats.peak<=-1.1&&stats.lufs<=target+.15) break;
        double trim=min(-1.5-stats.peak,target-stats.lufs);
        scale(x,trim); gain+=trim;
    }
    Dict a=stream(probe(dest));
    int bits=[(a[@"bits_per_raw_sample"]?:a[@"bits_per_sample"]) intValue];
    require([a[@"codec_name"] isEqual:codecs()[fmt][1]]&&[a[@"sample_rate"] intValue]==rate&&
            [a[@"channels"] intValue]==2&&(mp3||bits==24),@"保存形式の検証に失敗しました");
    auto count=x.size();
    Audio().swap(x);
    Audio actual=decode(dest,double(count)/(2*rate));
    require(actual.size()==count&&stats.peak<=-1.1&&stats.lufs>-70&&stats.lufs<=target+.15,@"長さ・音量・ピークの検証に失敗しました");
    return {stats,gain,reduction,std::move(actual)};
}
inline Output deliver(Audio x,Text dest,Text fmt,Dict tags,Text art,double target){
    auto level=prepareLevel(x,fmt,target);
    return encodeDelivery(std::move(x),dest,fmt,tags,art,target,level);
}
}
