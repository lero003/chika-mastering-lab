#include "Analysis.hpp"
#include "Apollo.hpp"
#include "DeHarsh.hpp"
#include <atomic>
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
inline Text allocate(Text parent,int preset,int deHarsh,double target,Text format,bool apollo){
    NSDateFormatter *f=[NSDateFormatter new];
    f.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat=@"yyyy-MM-dd HHmmss";
    Text suffix=deHarsh>0?[@"・トゲ抜き" stringByAppendingString:deHarshLabel(deHarsh)]:@"";
    if(apollo) suffix=[suffix stringByAppendingString:@"・帯域復元"];
    Text base=[NSString stringWithFormat:@"%@ %@ %g LUFS %@%@",[f stringFromDate:NSDate.date],label(preset),target,format.uppercaseString,suffix];
    for(int i=1;i<=10000;i++){
        Text path=join(parent,i==1?base:[NSString stringWithFormat:@"%@ (%d)",base,i]);
        NSError *err=nil;
        if([fm() createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:&err]) return path;
        if(err.code!=NSFileWriteFileExistsError) break;
    }
    throw runtime_error("書き出し先のフォルダを確認してください");
}
struct Stopped {};
struct Batch {
    Text marker,folder,format,library;
    List paths;
    int preset,deHarshPreset;
    bool deHarshComparison;
    bool hpf,compare,reprocess,apollo;
    double target;
    vector<double> fractions;
    NSMutableArray *names;
    mutex output;
    Batch(Dict req,Text cancel):marker(cancel),format(req[@"format"]),library(req[@"library"]),paths(req[@"paths"]),
        hpf([req[@"highpass"] boolValue]),compare(![req[@"destination"] length]),
        reprocess([req[@"reprocess"] boolValue]),apollo([req[@"apollo"] boolValue]),target([req[@"target"] doubleValue]),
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
        if(compare){
            folder=join(req[@"root"],@"Library");
            mkdirs(folder);
        }else{
            require(preset>=-1&&preset<3&&codecs()[format]&&(target==-14||target==-17.5||target==-10),@"書き出し設定が不正です");
            if(NSNumber *reference=req[@"referenceLUFS"]){
                require(target==-10&&[reference isKindOfClass:NSNumber.class]&&
                    reference.doubleValue>=-30&&reference.doubleValue<=-8,@"基準曲の音量が不正です");
                target=reference.doubleValue;
            }
            folder=allocate(req[@"destination"],preset,deHarshPreset,target,format,apollo);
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
        if(apollo) require(library.length>0&&[fm() fileExistsAtPath:join(library,@"Addons/Apollo/apollo-orig.gguf")],
            @"AI 帯域復元（Apollo）のモデルが見つかりません。マスタリング画面の「AI 帯域復元（Apollo）」から導入してください。");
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
    Audio restoreBandwidth(const Source& s,int i,Text work,double from,double to){
        Text input=join(work,@"apollo-in-44k.wav"),output=join(work,@"apollo-out-44k.wav"),errors=join(work,@"apollo-stderr.log");
        report(i,from,@"帯域復元の準備中");
        runTool(@"ffmpeg",[baseArgs() arrayByAddingObjectsFromArray:@[
            @"-protocol_whitelist",@"file",@"-i",paths[i],
            @"-vn",@"-sn",@"-dn",@"-map",@"0:a:0",@"-map_metadata",@"-1",@"-map_chapters",@"-1",
            @"-ar",@"44100",@"-c:a",@"pcm_f32le",input]]);
        int runs=expectedApolloRuns(input);
        report(i,from+.01,@"帯域を復元中（Apollo）");
        unique_lock<mutex> inference(apolloInferenceMutex,defer_lock);
        while(!inference.try_lock()){
            if(stopped()) throw Stopped{};
            usleep(50000);
        }
        if(stopped()) throw Stopped{};
        report(i,from+.02,[NSString stringWithFormat:@"帯域を復元中（Apollo） 0 / %d チャンク",runs]);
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
        int status=runApolloCli(join(directory,@"audiocpp_cli"),args,errors,[&]{return stopped();},[&](int done){
            int clamped=min(done,runs);
            double f=from+.02+(to-from-.02)*min(1.0,double(clamped)/runs);
            report(i,f,[NSString stringWithFormat:@"帯域を復元中（Apollo） %d / %d チャンク",clamped,runs]);
        });
        if(status<0) throw Stopped{};
        if(status!=0) throw runtime_error("AI 帯域復元（Apollo）に失敗しました。追加データと空き容量を確認してください。");
        require([fm() fileExistsAtPath:output],@"AI 帯域復元（Apollo）の出力を作成できませんでした。");
        inference.unlock();
        if(stopped()) throw Stopped{};
        report(i,to,@"帯域を復元中（Apollo）完了");
        Audio restored=decode(output,double(s.audio.size())/(rate*2));
        auto n=s.audio.size();
        if(restored.size()<n) restored.resize(n,0);
        else if(restored.size()>n) restored.resize(n);
        for(Text file in @[input,output,errors]) [fm() removeItemAtPath:file error:nil];
        return restored;
    }
    void exportTrack(int i){
        Staging tmp(folder);
        report(i,.03,@"音源を読み込み中");
        Source s(paths[i],tmp.path);
        restoreTags(s,paths[i]);
        if(apollo) s.audio=restoreBandwidth(s,i,tmp.path,.04,.68);
        report(i,apollo?.70:.24,@"音質を調整中");
        if(hpf) highpass(s.audio);
        if(deHarshPreset){
            Audio clean=deHarsh(s.audio,deHarshPreset);
            s.audio.swap(clean);
        }
        Audio audio;
        if(preset>=0){
            Filter filter;
            audio=filter.render(s.audio,filter.controls(s.audio),1+.75*preset);
        }else audio=std::move(s.audio);
        Audio().swap(s.audio);
        report(i,apollo?.84:.55,@"音量調整・書き出し・検証中");
        Text variant=label(preset);
        if(deHarshPreset) variant=[variant stringByAppendingString:[@"・トゲ抜き" stringByAppendingString:deHarshLabel(deHarshPreset)]];
        if(apollo) variant=[variant stringByAppendingString:@"・帯域復元"];
        s.tags[@"album"]=[NSString stringWithFormat:@"%@ [%@]",s.tags[@"album"],variant];
        Text dest=join(folder,names[i]),temp=join(tmp.path,names[i]);
        Output o=deliver(std::move(audio),temp,format,s.tags,s.cover,target);
        report(i,.97,@"保存中");
        moveFile(temp,dest);
        Text msg=[NSString stringWithFormat:@"%.1f LUFS · %.1f dBTP",o.stats.lufs,o.stats.peak];
        report(i,1,msg,@"saved",@{@"key":dest,@"lufs":@(o.stats.lufs),@"peak":@(o.stats.peak),@"reduction":@(o.reduction)});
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
    void run(){
        emit(@{@"kind":@"start",@"total":@(paths.count),@"key":folder});
        auto sys=NSProcessInfo.processInfo;
        int slots=compare?1:max(1,min({4,int(sys.physicalMemory/(6ULL<<30)),int(sys.activeProcessorCount)/2,int(paths.count)}));
        atomic<int> next{0};
        auto worker=[&]{
            while(true) @autoreleasepool {
                int i=next++;
                if(i>=int(paths.count)||stopped()) break;
                try{if(compare) importTrack(i); else exportTrack(i);}
                catch(Stopped&){break;}
                catch(const exception& e){report(i,1,@(e.what()),@"failed");}
            }
        };
        vector<thread> pool;
        for(int i=1;i<slots;i++) pool.emplace_back(worker);
        worker();
        for(auto& t:pool) t.join();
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
            require([request isKindOfClass:NSDictionary.class]&&[request[@"paths"] isKindOfClass:NSArray.class]&&
                [request[@"root"] isAbsolutePath],@"処理設定を読み取れません");
            if([request[@"measureOnly"] boolValue]){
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
