#pragma once
#include "Codec.hpp"
#include <chrono>
#include <fcntl.h>
#include <functional>
#include <string>

namespace chika {
inline int countOccurrences(const std::string& haystack,const std::string& needle){
    int count=0;
    for(size_t at=0;(at=haystack.find(needle,at))!=std::string::npos;at+=needle.size()) count++;
    return count;
}

inline int expectedApolloRuns(Text wav){
    Dict info=probe(wav),a=stream(info);
    int channels=[a[@"channels"] intValue];
    double seconds=[(a[@"duration"]?:info[@"format"][@"duration"]) doubleValue];
    require(channels>=1&&isfinite(seconds)&&seconds>0,@"帯域復元の入力音声を確認できません");
    long long frames=llround(seconds*44100);
    const long long chunk=6*44100,step=5*44100;
    int chunks=frames<=chunk?1:int(1+ceil(double(frames-chunk)/step));
    return max(1,chunks*channels);
}

// Runs the Apollo helper while streaming its stdout. The helper is a direct sibling
// of ChikaEngine; no shell or PATH lookup is used. SIGTERM is escalated to SIGKILL
// and the child is always reaped before returning/raising a stop.
inline int runApolloCli(Text executable,List arguments,Text errorLog,
                        const std::function<bool()>& isStopped,
                        const std::function<void(int)>& onRuns,
                        Text launchLabel=@"AI 帯域復元（Apollo）"){
    NSTask *p=[NSTask new];
    p.executableURL=[NSURL fileURLWithPath:executable];
    p.arguments=arguments;
    p.environment=@{@"PATH":@"/usr/bin:/bin",@"LC_ALL":@"C"};
    p.standardInput=NSFileHandle.fileHandleWithNullDevice;
    NSPipe *pipe=[NSPipe pipe];
    p.standardOutput=pipe;
    [fm() createFileAtPath:errorLog contents:nil attributes:nil];
    NSFileHandle *error=[NSFileHandle fileHandleForWritingAtPath:errorLog];
    p.standardError=error;
    NSError *launchError=nil;
    require([p launchAndReturnError:&launchError],
            [NSString stringWithFormat:@"%@の実行ファイルを起動できません",launchLabel]);
    [error closeFile];
    int fd=pipe.fileHandleForReading.fileDescriptor;
    fcntl(fd,F_SETFL,fcntl(fd,F_GETFL)|O_NONBLOCK);

    auto terminate=[&]{
        if(!p.isRunning) return;
        [p terminate];
        auto deadline=std::chrono::steady_clock::now()+std::chrono::milliseconds(1500);
        while(p.isRunning&&std::chrono::steady_clock::now()<deadline) usleep(20000);
        if(p.isRunning) kill(p.processIdentifier,SIGKILL);
        [p waitUntilExit];
    };

    std::string text;
    int seen=0;
    bool eof=false;
    try{
        while(!eof){
            char chunk[65536];
            while(true){
                ssize_t n=read(fd,chunk,sizeof chunk);
                if(n>0) text.append(chunk,size_t(n));
                else if(n==0){eof=true;break;}
                else if(errno==EINTR) continue;
                else if(errno==EAGAIN||errno==EWOULDBLOCK) break;
                else {eof=true;break;}
            }
            int runs=countOccurrences(text,"apollo.graph.run_ms");
            if(runs>seen){seen=runs;onRuns(seen);}
            if(isStopped()){
                terminate();
                [pipe.fileHandleForReading closeFile];
                return -1;
            }
            if(!eof) usleep(50000);
        }
        [p waitUntilExit];
    }catch(...){
        terminate();
        [pipe.fileHandleForReading closeFile];
        throw;
    }
    [pipe.fileHandleForReading closeFile];
    return p.terminationStatus;
}
}
