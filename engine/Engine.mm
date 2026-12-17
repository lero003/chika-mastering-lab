#include "Analysis.hpp"
#include <atomic>
#include <mutex>
#include <thread>
#include <signal.h>

namespace chika {
inline void emit(Dict event){
    NSData *data=json(event);
    fwrite(data.bytes,1,data.length,stdout);
    puts(""); fflush(stdout);
}
inline Text label(int i){return @[@"自然補正",@"強め補正",@"最高補正"][i];}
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
inline Text allocate(Text parent,int preset,double target,Text format){
    NSDateFormatter *f=[NSDateFormatter new];
    f.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat=@"yyyy-MM-dd HHmmss";
    Text base=[NSString stringWithFormat:@"%@ %@ %g LUFS %@",[f stringFromDate:NSDate.date],label(preset),target,format.uppercaseString];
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
    List paths,known;
    int preset;
    bool hpf,compare;
    double target;
    vector<double> fractions;
    NSMutableArray *names;
    mutex output;
    Batch(Dict req,Text cancel):marker(cancel),format(req[@"format"]),library(req[@"library"]),paths(req[@"paths"]),known(req[@"known"]),
        hpf([req[@"highpass"] boolValue]),compare(![req[@"destination"] length]),target([req[@"target"] doubleValue]),
        fractions(paths.count),names([NSMutableArray array]){
        preset=int([@[@"natural",@"strong",@"maximum"] indexOfObject:req[@"preset"]]);
        if(compare){
            folder=join(req[@"root"],@"Library");
            mkdirs(folder);
        }else{
            require(preset>=0&&preset<3&&codecs()[format]&&(target==-14||target==-17.5||target==-10),@"書き出し設定が不正です");
            if(NSNumber *reference=req[@"referenceLUFS"]){
                require(target==-10&&[reference isKindOfClass:NSNumber.class]&&
                    reference.doubleValue>=-30&&reference.doubleValue<=-8,@"基準曲の音量が不正です");
                target=reference.doubleValue;
            }
            folder=allocate(req[@"destination"],preset,target,format);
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
        Text b=join(dir,@"B 自然補正.m4a");
        if(!s.originalTags[@"artist"]&&[fm() fileExistsAtPath:b]){
            try{
                Text artist=probe(b)[@"format"][@"tags"][@"artist"];
                if(artist.length) s.tags[@"artist"]=artist;
            }catch(const exception&){}
        }
        Text cover=join(dir,@"cover.jpg");
        if(!s.cover&&[fm() fileExistsAtPath:cover]) s.cover=cover;
    }
    void exportTrack(int i){
        Staging tmp(folder);
        report(i,.03,@"音源を読み込み中");
        Source s(paths[i],tmp.path);
        restoreTags(s,paths[i]);
        report(i,.24,@"音質を調整中");
        if(hpf) highpass(s.audio);
        Filter filter;
        Audio audio=filter.render(s.audio,filter.controls(s.audio),1+.75*preset);
        Audio().swap(s.audio);
        report(i,.55,@"音量調整・書き出し・検証中");
        s.tags[@"album"]=[NSString stringWithFormat:@"%@ [%@]",s.tags[@"album"],label(preset)];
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
        Text key=sha256(path),dest=join(folder,key),relative=join(@"Library",key);
        if([known containsObject:key]||[fm() fileExistsAtPath:join(dest,@"song.json")]){
            report(i,1,@"登録済み",@"skip",@{@"key":key}); return;
        }
        Staging tmp(folder);
        Source s(path,tmp.path);
        require([sha256(path) isEqual:key],@"読み込み中にファイルが変わりました");
        Text original=join(tmp.path,@"A.m4a");
        encode(s.audio,original,@"alac",s.tags,s.cover);
        Meter m=measure(nullptr,original);
        require(m.lufs>-70,@"音量を測定できません");
        report(i,.2,@"試聴区間を抽出");
        Filter filter;
        Features before(s.audio,filter);
        List cues=before.cues();
        NSMutableArray *outputs=[NSMutableArray array];
        NSMutableDictionary *song=[m.record() mutableCopy];
        [song addEntriesFromDictionary:@{@"sha":key,@"title":s.tags[@"title"],@"album":s.tags[@"album"],
            @"track":@([s.tags[@"track"] integerValue]),@"path":join(relative,@"A.m4a"),
            @"cover":s.cover?join(relative,@"cover.jpg"):@"",@"sourceInfo":s.description,
            @"added":@(NSDate.date.timeIntervalSince1970),@"frames":@(s.audio.size()/2),
            @"duration":@(double(s.audio.size())/(rate*2)),@"wave":before.waveform(),@"cues":cues,@"outputs":outputs}];
        auto env=filter.controls(s.audio);
        vector<Audio> signals;
        signals.push_back(std::move(s.audio));
        vector<double> levels{m.lufs};
        for(int j=0;j<3;j++) @autoreleasepool {
            report(i,.3+j*.2,label(j));
            Text name=[NSString stringWithFormat:@"%c %@.m4a",'B'+j,label(j)];
            NSMutableDictionary *tags=[s.tags mutableCopy];
            tags[@"album"]=[NSString stringWithFormat:@"%@ [%@]",tags[@"album"],label(j)];
            Output o=deliver(filter.render(signals.front(),env,1+j*.75),join(tmp.path,name),@"alac",tags,s.cover,-17.5);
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
        moveFile(tmp.path,dest);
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
