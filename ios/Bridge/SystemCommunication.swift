import Foundation
import Intents
import Observation

@MainActor
@Observable
final class SystemCommunication {
    static let startCall = "INStartCallIntent"
    static let startAudioCall = "INStartAudioCallIntent"

    enum Action: Equatable {
        case call
        case message
    }

    struct Request: Identifiable, Equatable {
        let id = UUID()
        let action: Action
        var number = ""
    }

    private(set) var pending: Request?
    private(set) var invalidHandle = false

    func receive(_ url: URL) {
        let action: Action
        switch url.scheme?.lowercased() {
        case "tel": action = .call
        case "im": action = .message
        default: return
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host == nil, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            invalidHandle = true
            return
        }
        receive(action, number: components.path)
    }

    func receive(_ activity: NSUserActivity) {
        let contacts: [INPerson]?
        switch activity.interaction?.intent {
        case let intent as INStartCallIntent where intent.callCapability != .videoCall:
            contacts = intent.contacts
        case let intent as INStartAudioCallIntent:
            contacts = intent.contacts
        default:
            invalidHandle = true
            return
        }
        let contact = contacts?.count == 1 ? contacts?.first : nil
        guard let handle = contact?.personHandle, handle.type != .emailAddress else {
            invalidHandle = true
            return
        }
        receive(.call, number: handle.value)
    }

    func takeRequest() -> Request? {
        defer { pending = nil }
        return pending
    }

    func dismissInvalidHandle() {
        invalidHandle = false
    }

    private func receive(_ action: Action, number value: String?) {
        let number = value?.filter { !" ()-.".contains($0) } ?? ""
        let digits = number.first == "+" ? number.dropFirst() : number[...]
        guard (3...20).contains(digits.utf8.count),
              digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
            invalidHandle = true
            return
        }
        invalidHandle = false
        pending = Request(action: action, number: number)
    }
}
