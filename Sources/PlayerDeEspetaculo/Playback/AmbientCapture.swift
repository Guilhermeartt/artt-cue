import Foundation
import AVFoundation
import AudioToolbox
import CoreAudio
import PlayerCore

/// Lê uma entrada de áudio (BlackHole, linha, interface) e põe o som na fila do canal secundário.
/// O callback não aloca nem trava: só copia para a fila.
final class AmbientCapture {
    let ring = AuxRing()
    private(set) var sampleRate: Double = 48_000
    private(set) var deviceID: AudioDeviceID = 0
    private var unit: AudioUnit?
    private var abl: UnsafeMutableAudioBufferListPointer?
    private var bufL: UnsafeMutablePointer<Float>?
    private var bufR: UnsafeMutablePointer<Float>?
    private var channels = 2
    private let maxFrames = 8192
    /// Callbacks recebidos: se para de subir, a entrada parou.
    private(set) var callbacks = 0

    var isRunning: Bool { unit != nil }

    /// Permissão de Microfone do macOS (toda entrada de áudio passa por ela, mesmo as virtuais).
    static func permission(_ done: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: done(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
        default: done(false)
        }
    }

    /// Devolve nil se começou; senão, o motivo.
    func start(device: AudioDeviceID) -> String? {
        stop()
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else { return "sem unidade de entrada" }
        var au: AudioUnit?
        guard AudioComponentInstanceNew(comp, &au) == noErr, let u = au else { return "não criou a unidade de entrada" }
        func fail(_ what: String, _ st: OSStatus) -> String {
            AudioComponentInstanceDispose(u)
            return "\(what) (erro \(st))"
        }
        var on: UInt32 = 1, off: UInt32 = 0
        var st = AudioUnitSetProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, 4)
        if st != noErr { return fail("não ligou a entrada", st) }
        st = AudioUnitSetProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, 4)
        if st != noErr { return fail("não desligou a saída", st) }
        var dev = device
        st = AudioUnitSetProperty(u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        if st != noErr { return fail("não abriu o aparelho", st) }
        var hw = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        st = AudioUnitGetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hw, &size)
        if st != noErr || hw.mSampleRate <= 0 || hw.mChannelsPerFrame == 0 { return fail("o aparelho não informou o formato", st) }
        channels = min(2, Int(hw.mChannelsPerFrame))
        sampleRate = hw.mSampleRate
        var fmt = AudioStreamBasicDescription(mSampleRate: hw.mSampleRate, mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                                              mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                              mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        st = AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &fmt, size)
        if st != noErr { return fail("não aceitou o formato", st) }
        var cb = AURenderCallbackStruct(inputProc: ambientInputProc, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        st = AudioUnitSetProperty(u, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &cb,
                                  UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        if st != noErr { return fail("não registrou a leitura", st) }
        bufL = .allocate(capacity: maxFrames)
        bufR = .allocate(capacity: maxFrames)
        abl = AudioBufferList.allocate(maximumBuffers: 2)
        st = AudioUnitInitialize(u)
        if st != noErr { release(); return fail("não inicializou", st) }
        unit = u
        deviceID = device
        callbacks = 0
        st = AudioOutputUnitStart(u)
        if st != noErr { stop(); return "não começou a ler (erro \(st))" }
        return nil
    }

    func stop() {
        if let u = unit {
            AudioOutputUnitStop(u)
            AudioUnitUninitialize(u)
            AudioComponentInstanceDispose(u)
        }
        unit = nil
        deviceID = 0
        release()
    }

    private func release() {
        bufL?.deallocate(); bufL = nil
        bufR?.deallocate(); bufR = nil
        if let a = abl { Darwin.free(a.unsafeMutablePointer) }
        abl = nil
    }

    deinit { stop() }

    fileprivate func input(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ ts: UnsafePointer<AudioTimeStamp>, _ frames: UInt32) -> OSStatus {
        guard let u = unit, let abl, let l = bufL, let r = bufR, Int(frames) <= maxFrames else { return noErr }
        abl.count = channels
        abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: UnsafeMutableRawPointer(l))
        if channels > 1 { abl[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: UnsafeMutableRawPointer(r)) }
        let st = AudioUnitRender(u, flags, ts, 1, frames, abl.unsafeMutablePointer)
        guard st == noErr else { return st }
        ring.write(l, channels > 1 ? r : l, count: Int(frames))
        callbacks &+= 1
        return noErr
    }
}

private func ambientInputProc(_ refCon: UnsafeMutableRawPointer, _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                              _ ts: UnsafePointer<AudioTimeStamp>, _ bus: UInt32, _ frames: UInt32,
                              _ data: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
    Unmanaged<AmbientCapture>.fromOpaque(refCon).takeUnretainedValue().input(flags, ts, frames)
}
