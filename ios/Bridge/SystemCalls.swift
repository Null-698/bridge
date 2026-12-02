import AVFAudio
import CallKit
import Foundation
import SwiftUI

@MainActor
final class SystemCalls: NSObject, @preconcurrency CXProviderDelegate {
    private weak var relay: Relay?
    private let provider: CXProvider
    private let controller = CXCallController()
    private var presented: [UUID: CallPresentation] = [:]
    private var ending: Set<UUID> = []
    private(set) var audioActive = false

    private struct CallPresentation: Equatable {
        let number: String?
        let name: String?
        let canHold: Bool
        let canPlayTones: Bool

        var update: CXCallUpdate {
            let update = CXCallUpdate()
            if let number, !number.isEmpty {
                update.remoteHandle = CXHandle(type: .phoneNumber, value: number)
            } else {
                update.remoteHandle = CXHandle(type: .generic, value: "Android call")
            }
            update.localizedCallerName = name?.isEmpty == false ? name : nil
            update.supportsHolding = canHold
            update.supportsGrouping = false
            update.supportsUngrouping = false
            update.supportsDTMF = canPlayTones
            return update
        }
    }

    init(relay: Relay) {
        self.relay = relay
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = false
        configuration.supportedHandleTypes = [.phoneNumber, .generic]
        configuration.maximumCallsPerCallGroup = 1
        configuration.maximumCallGroups = 2
        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    func contains(_ id: String?) -> Bool {
        guard let id, let uuid = UUID(uuidString: id) else { return false }
        return presented[uuid] != nil
    }

    func update(ringing: String?, active: String?, calls: [PhoneCall], number: String?, name: String?, canManage: Bool) {
        let live = Set(([ringing, active].compactMap { $0 } + calls.map(\.id)).compactMap(UUID.init(uuidString:)))
        for id in Array(presented.keys) where !live.contains(id) && !ending.contains(id) {
            provider.reportCall(with: id, endedAt: Date(), reason: .remoteEnded)
            presented[id] = nil
        }
        for call in calls {
            guard let id = UUID(uuidString: call.id), presented[id] != nil else { continue }
            let presentation = CallPresentation(number: call.number, name: call.name,
                                                canHold: call.canHold || call.state == .ringing, canPlayTones: canManage)
            if presented[id] != presentation {
                presented[id] = presentation
                provider.reportCall(with: id, updated: presentation.update)
            }
        }
        guard let ringing, let id = UUID(uuidString: ringing), presented[id] == nil else { return }
        let presentation = CallPresentation(number: number, name: name, canHold: canManage, canPlayTones: canManage)
        presented[id] = presentation
        provider.reportNewIncomingCall(with: id, update: presentation.update) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                guard let self, self.presented.removeValue(forKey: id) != nil else { return }
                self.relay?.nativeCallUnavailable(ringing)
            }
        }
    }

    func finish(_ reason: CXCallEndedReason) {
        for id in presented.keys { provider.reportCall(with: id, endedAt: Date(), reason: reason) }
        presented.removeAll()
        ending.removeAll()
        audioActive = false
    }

    func providerDidReset(_ provider: CXProvider) {
        presented.removeAll()
        ending.removeAll()
        audioActive = false
        relay?.leaveSystemAudio()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task {
            guard presented[action.callUUID] != nil, let relay, let id = relay.ringingCall,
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
        submit(CXAnswerCallAction(call: id))
    }

    func requestEnd(_ id: UUID) {
        submit(CXEndCallAction(call: id))
    }

    func requestHold(_ id: UUID, held: Bool) {
        submit(CXSetHeldCallAction(call: id, onHold: held))
    }

    private func submit(_ action: CXAction) {
        controller.request(CXTransaction(action: action), completion: { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in self?.relay?.systemCallFailed() }
        })
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard presented[action.callUUID] != nil, ending.insert(action.callUUID).inserted else {
            action.fail()
            return
        }
        Task {
            let didEnd = await relay?.endSystemCall(action.callUUID) == true
            ending.remove(action.callUUID)
            guard didEnd else { action.fail(); return }
            presented[action.callUUID] = nil
            action.fulfill()
        }
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        Task {
            guard presented[action.callUUID] != nil, let relay,
                  await relay.setSystemCallHeld(action.callUUID, held: action.isOnHold) else {
                action.fail()
                return
            }
            action.fulfill()
        }
    }

    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        guard presented[action.callUUID] != nil, let relay,
              relay.sendSystemKeypadDigits(action.digits, call: action.callUUID) else {
            action.fail()
            return
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        guard presented[action.callUUID] != nil, let relay else { action.fail(); return }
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

struct ManagedCallControls: View {
    let relay: Relay

    var body: some View {
        if relay.canManageCalls {
            ForEach(relay.phoneCalls) { call in
                switch call.state {
                case .held:
                    let label = !call.name.isEmpty ? call.name : call.number
                    Label(label.isEmpty ? "Held Android call" : "Held: \(label)", systemImage: "pause.circle")
                    if call.canHold {
                        Button("Resume held call", systemImage: "play.fill") { relay.setCallHeld(call, held: false) }
                            .disabled(relay.pendingAnswer != nil)
                    }
                    Button("End held call", systemImage: "phone.down", role: .destructive) { relay.endCall(call.id) }
                        .disabled(relay.pendingAnswer != nil)
                case .active:
                    if call.canHold {
                        Button("Hold active call", systemImage: "pause.fill") { relay.setCallHeld(call, held: true) }
                            .disabled(relay.pendingAnswer != nil)
                    }
                case .dialing:
                    Label("Android is dialing", systemImage: "phone.arrow.up.right")
                    Button("Cancel outgoing call", systemImage: "phone.down", role: .destructive) { relay.endCall(call.id) }
                        .disabled(relay.pendingAnswer != nil)
                case .ringing:
                    EmptyView()
                }
            }
        }
    }
}
