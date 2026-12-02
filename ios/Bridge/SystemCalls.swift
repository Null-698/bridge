import AVFAudio
import CallKit
import Foundation

@MainActor
final class SystemCalls: NSObject, @preconcurrency CXProviderDelegate {
    private weak var relay: Relay?
    private let provider: CXProvider
    private let controller = CXCallController()
    private var ending: UUID?
    private(set) var incoming: UUID?
    private(set) var audioActive = false

    init(relay: Relay) {
        self.relay = relay
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = false
        configuration.supportedHandleTypes = [.phoneNumber, .generic]
        configuration.maximumCallsPerCallGroup = 1
        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    func update(ringing: String?, active: String?, number: String?, name: String?) {
        if let incoming, incoming != ringing.flatMap(UUID.init(uuidString:)),
           incoming != active.flatMap(UUID.init(uuidString:)) {
            if ending != incoming { finish(.remoteEnded) }
        }
        guard let ringing, let id = UUID(uuidString: ringing), incoming == nil else { return }
        incoming = id
        let update = CXCallUpdate()
        if let number, !number.isEmpty {
            update.remoteHandle = CXHandle(type: .phoneNumber, value: number)
        } else {
            update.remoteHandle = CXHandle(type: .generic, value: "Android call")
        }
        update.localizedCallerName = name
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        provider.reportNewIncomingCall(with: id, update: update) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                guard let self, self.incoming == id else { return }
                self.incoming = nil
                self.relay?.nativeCallUnavailable(ringing)
            }
        }
    }

    func finish(_ reason: CXCallEndedReason) {
        if let incoming { provider.reportCall(with: incoming, endedAt: Date(), reason: reason) }
        incoming = nil
        audioActive = false
    }

    func providerDidReset(_ provider: CXProvider) {
        incoming = nil
        audioActive = false
        relay?.leaveCallAudio()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task {
            guard incoming == action.callUUID, let relay, let id = relay.ringingCall,
                  UUID(uuidString: id) == action.callUUID,
                  await relay.answerSystemCall(id) else {
                action.fail()
                return
            }
            try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            action.fulfill()
        }
    }

    func requestAnswer(_ id: UUID) {
        controller.request(CXTransaction(action: CXAnswerCallAction(call: id)), completion: { _ in })
    }

    func requestEnd(_ id: UUID) {
        controller.request(CXTransaction(action: CXEndCallAction(call: id)), completion: { _ in })
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard incoming == action.callUUID, ending == nil, let relay else {
            action.fail()
            return
        }
        ending = action.callUUID
        Task {
            let didEnd = await relay.endSystemCall(action.callUUID)
            ending = nil
            guard didEnd else { action.fail(); return }
            incoming = nil
            audioActive = false
            action.fulfill()
        }
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        guard incoming == action.callUUID, let relay else { action.fail(); return }
        relay.setMicrophoneMuted(action.isMuted)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        audioActive = true
        relay?.startSystemAudio()
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        audioActive = false
        relay?.leaveSystemAudio()
    }
}
