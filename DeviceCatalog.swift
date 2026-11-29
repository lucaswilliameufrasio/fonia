import CoreAudio
import Foundation

func transportKind(code: UInt32) -> TransportKind {
    if code == UInt32(kAudioDeviceTransportTypeVirtual) {
        return .virtual
    }
    if code == UInt32(kAudioDeviceTransportTypeAggregate) {
        return .aggregate
    }
    return .other
}

func currentOutputs() -> [OutputEndpoint] {
    var outputs: [OutputEndpoint] = []
    for number in FoniaOutputs() {
        let device = number.uint32Value
        let uid = String(FoniaDeviceUID(device))
        let name = String(FoniaOutputName(device))
        outputs.append(OutputEndpoint(
            id: device,
            uid: uid,
            name: name,
            kind: interfaceKind(uid: uid, transport: transportKind(code: FoniaTransport(device)))))
    }
    return outputs
}

func outputID(uid: String, in outputs: [OutputEndpoint]) -> UInt32? {
    for output in outputs where output.uid == uid && !uid.isEmpty {
        return output.id
    }
    return nil
}
