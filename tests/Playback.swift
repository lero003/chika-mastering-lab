import Foundation
import AVFoundation

@main struct PlaybackCheck {
    static func main() throws {
        let root = URL(filePath:CommandLine.arguments[1])
        let songs = try JSONDecoder().decode([Song].self,from:Data(contentsOf:root.appending(path:CommandLine.arguments[2])))
        for song in songs {
            try autoreleasepool {
                let a = try AudioSet(song,root:root)
                let buffer = AVAudioPCMBuffer(pcmFormat:a.buffers[0].format,frameCapacity:4096)!
                buffer.frameLength = 4096
                let m = a.mix
                let frame = Int32(song.cues[0].time*48000)
                mixSeek(m,frame)
                mixPlay(m,1)
                mixVolume(m,1)
                precondition(a.buffers.count == 4)
                for n in 0...3 {
                    mixSelect(m,Int32(n))
                    precondition(mixRender(m,4096,buffer.mutableAudioBufferList)==0)
                    precondition(mixPosition(m)==frame+Int32((n+1)*4096))
                    let gain = Float(pow(10,(song.matched-song.level(n))/20))
                    for ch in 0..<2 {
                        for i in 3200..<4096 {
                            let want = a.buffers[n].floatChannelData![ch][Int(frame)+n*4096+i]*gain
                            let got = buffer.floatChannelData![ch][i]
                            precondition(abs(got-want)<0.00002)
                        }
                    }
                }
                // Like Player.setCue, center the ten-second loop on the cue, even near EOF.
                let length = min(Int32(song.frames), 480000)
                for cue in song.cues {
                    let center = Int32((cue.time*48000).rounded())
                    let start = max(0, min(center-length/2, Int32(song.frames)-length))
                    mixLoop(m,start,start+length)
                    mixSeek(m,start+length-1000)
                    precondition(mixRender(m,4096,buffer.mutableAudioBufferList)==0)
                    precondition(mixPosition(m)==start+3096, song.title+" "+cue.label)
                }
                mixPlay(m,0)
                for _ in 0..<2 { precondition(mixRender(m,4096,buffer.mutableAudioBufferList)==0) }
                precondition(buffer.floatChannelData![0][4095]==0)
                mixLoop(m,0,0)
                mixPlay(m,1)
                mixSeek(m,Int32(song.frames)-50)
                precondition(mixRender(m,4096,buffer.mutableAudioBufferList)==0)
                precondition(mixPlaying(m)==0 && mixPosition(m)==0)
                print("PASS",song.title)
            }
        }
    }
}
