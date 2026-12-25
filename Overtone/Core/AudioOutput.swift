import AVFoundation
import AudioToolbox

/// The hardware side: a RemoteIO unit pulling finished samples from the engine, with the session following the file's sample rate.
final class AudioOutput: @unchecked Sendable {
    let player: OpaquePointer
    private var unit: AudioUnit? = nil
    private(set) var running = false
    private(set) var rate: Double = 48000

    init() { ot_global_init(); player = ot_player_new() }

    struct Route: Equatable { var name = "", type = "", isUSB = false, isWireless = false, uid = "" }
    var route: Route {
        guard let o = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return Route() }
        let wireless: [AVAudioSession.Port] = [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .airPlay]
        return Route(name: o.portName, type: o.portType.rawValue, isUSB: o.portType == .usbAudio, isWireless: wireless.contains(o.portType), uid: o.uid)
    }

    func activate() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try s.setActive(true)
    }
    func deactivate() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }

    /// Asks the hardware for a rate and returns the one it settled on.
    func negotiate(_ wanted: Double) -> Double {
        let s = AVAudioSession.sharedInstance()
        if abs(s.sampleRate - wanted) > 1 {
            try? s.setPreferredSampleRate(wanted)
            try? s.setActive(true)
            var n = 0; while abs(s.sampleRate - wanted) > 1, n < 12 { usleep(15000); n += 1 }   // the route needs a moment to switch
        }
        return s.sampleRate > 0 ? s.sampleRate : 48000
    }

    func configure(rate r: Double) -> Bool {
        if unit != nil, abs(r - rate) < 1 { return true }
        teardown(); rate = r
        var d = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_RemoteIO, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let c = AudioComponentFindNext(nil, &d) else { return false }
        var u: AudioUnit? = nil
        guard AudioComponentInstanceNew(c, &u) == noErr, let u else { return false }
        var f = AudioStreamBasicDescription(mSampleRate: r, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        guard AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, UInt32(MemoryLayout.size(ofValue: f))) == noErr else { AudioComponentInstanceDispose(u); return false }
        var most: UInt32 = 4096
        AudioUnitSetProperty(u, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &most, 4)
        var cb = AURenderCallbackStruct(inputProc: { ref, _, _, _, frames, data in
            guard let b = data?.pointee.mBuffers, let p = b.mData else { return noErr }
            ot_player_render(OpaquePointer(ref), p.assumingMemoryBound(to: Float.self), Int32(frames))
            return noErr
        }, inputProcRefCon: UnsafeMutableRawPointer(player))
        guard AudioUnitSetProperty(u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, UInt32(MemoryLayout.size(ofValue: cb))) == noErr, AudioUnitInitialize(u) == noErr else { AudioComponentInstanceDispose(u); return false }
        unit = u; return true
    }
    @discardableResult func start() -> Bool { guard let u = unit else { return false }; if !running { running = AudioOutputUnitStart(u) == noErr }; return running }
    func stop() { if let u = unit, running { AudioOutputUnitStop(u) }; running = false }
    func teardown() { stop(); if let u = unit { AudioUnitUninitialize(u); AudioComponentInstanceDispose(u) }; unit = nil }
}
