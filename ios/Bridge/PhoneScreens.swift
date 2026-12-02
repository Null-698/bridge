import Contacts
import ContactsUI
import SwiftUI
import UIKit
import UserNotifications

struct BridgeDialPad: View {
    let relay: Relay
    @Binding var number: String
    let onClose: () -> Void
    @State private var account: String?
    @State private var addingContact = false
    @State private var dialError: String?

    var body: some View {
        GeometryReader { geometry in
            let gridWidth = 3 * PhoneDigitGrid.diameter + 2 * PhoneDigitGrid.columnSpacing
            let scale = max(0.1, min(1.25, (geometry.size.width - 36) / gridWidth, (geometry.size.height - 44) / 530))
            VStack(spacing: 0) {
                toolbar
                Spacer(minLength: 0)
                Text(formattedNumber)
                    .font(.system(size: 38 * scale))
                    .lineLimit(1)
                    .minimumScaleFactor(0.42)
                    .frame(height: 56 * scale)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .accessibilityLabel(number.isEmpty ? Text("Enter a phone number") : Text(number))
                    .contextMenu {
                        if !number.isEmpty {
                            Button("Copy Number", systemImage: "doc.on.doc") { UIPasteboard.general.string = number }
                        }
                        Button("Paste", systemImage: "doc.on.clipboard", action: pasteNumber)
                    }
                PhoneDigitGrid(scale: scale, inCall: false, onDigit: append)
                    .padding(.top, 18 * scale)
                dialActions(scale: scale)
                    .padding(.top, 12 * scale)
                    .padding(.bottom, 20 * scale)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
        }
        .sheet(isPresented: $addingContact) {
            BridgeNewContact(number: number) { addingContact = false }
        }
        .alert("Couldn’t place call", isPresented: Binding(
            get: { dialError != nil },
            set: { if !$0 { dialError = nil } }
        )) {
            Button("OK", role: .cancel) { dialError = nil }
        } message: {
            Text(dialError ?? "")
        }
    }

    private var formattedNumber: String {
        if number.count == 7, number.allSatisfy(\.isNumber) {
            return "\(number.prefix(4)) \(number.suffix(3))"
        }
        return number
    }

    private func dialActions(scale: CGFloat) -> some View {
        let diameter = PhoneDigitGrid.diameter * scale
        let canCall = !number.isEmpty && relay.pendingAnswer == nil

        return Button(action: dial) {
            Image(systemName: "phone.fill")
                .font(.system(size: 28 * scale, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background(Color(uiColor: .systemGreen), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canCall)
        .opacity(canCall ? 1 : 0.55)
        .accessibilityLabel("Call")
        .frame(width: diameter * 3 + PhoneDigitGrid.columnSpacing * scale * 2)
        .overlay(alignment: .trailing) {
            if !number.isEmpty {
                Button {
                    if !number.isEmpty { number.removeLast() }
                } label: {
                    Image(systemName: "delete.left.fill")
                        .font(.system(size: 23 * scale))
                        .foregroundStyle(.secondary)
                        .frame(width: diameter, height: diameter)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.55).onEnded { _ in number = "" })
                .accessibilityLabel("Delete digit")
                .accessibilityAction(named: Text("Clear number")) { number = "" }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button("Done", action: onClose)
                .frame(minHeight: 44)
            Spacer()
            if !relay.callAccounts.isEmpty {
                Menu {
                    Picker("Voice SIM", selection: $account) {
                        Text("Android default").tag(nil as String?)
                        ForEach(relay.callAccounts) { item in
                            Text(item.label).tag(Optional(item.id))
                        }
                    }
                } label: {
                    Label(relay.callAccounts.first(where: { $0.id == account })?.label ?? "SIM", systemImage: "simcard")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(BridgePalette.accent)
                }
            }
            Button { addingContact = true } label: {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.title2)
                    .foregroundStyle(BridgePalette.accent)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .disabled(number.isEmpty)
            .opacity(number.isEmpty ? 0.55 : 1)
            .accessibilityLabel("Add contact")
        }
        .frame(minHeight: 44)
    }

    private func append(_ digit: Character) {
        guard (digit != "+" || number.isEmpty), number.count < 21 else { return }
        number.append(digit)
    }

    private func pasteNumber() {
        guard let text = UIPasteboard.general.string else { return }
        let digits = text.filter { "0123456789+*#".contains($0) }
        number = String(digits.prefix(21))
    }

    private func dial() {
        guard relay.connected else {
            dialError = "Connect to your Android phone to place the call."
            return
        }
        guard relay.canDial else {
            dialError = "Allow dialing in Bridge on Android."
            return
        }
        let selected = relay.callAccounts.first(where: { $0.id == account })?.id
        if !relay.dial(number, account: selected) {
            dialError = "Check the number and finish any call already on your Android phone."
        }
    }
}

struct BridgeCallScreen: View {
    let relay: Relay
    let activeSince: Date?
    let onMinimize: () -> Void
    @AppStorage("callAudioTransport") private var transport: VoiceTransport = .bluetooth
    @State private var localStarts: [String: Date] = [:]
    @State private var showsKeypad = false
    @State private var keypadDigits = ""
    @State private var remind = false
    @State private var reply = false
    @State private var actionError: String?
    @State private var switchToSpeakerWhenReady = false

    init(relay: Relay, activeSince: Date? = nil, onMinimize: @escaping () -> Void) {
        self.relay = relay
        self.activeSince = activeSince
        self.onMinimize = onMinimize
    }

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / 402, geometry.size.height / 650)
            let call = currentCall
            VStack(spacing: 0) {
                header(scale)
                if let call {
                    caller(call, scale: scale)
                        .padding(.top, (showsKeypad ? 23 : 56) * scale)
                    Spacer(minLength: 8)
                    if call.state == .ringing {
                        incomingControls(call, scale: scale)
                    } else {
                        ongoingControls(call, scale: scale)
                    }
                } else {
                    Spacer()
                    Text("Call ended")
                    Spacer()
                }
            }
            .padding(.horizontal, 20 * scale)
            .padding(.top, 12 * scale)
            .padding(.bottom, 34 * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onChange(of: relay.activeCall, initial: true) { _, id in
            if let id, localStarts[id] == nil { localStarts[id] = Date() }
            showsKeypad = false
            keypadDigits = ""
        }
        .onChange(of: relay.ringingCall) { _, ringing in
            if ringing != nil {
                showsKeypad = false
                keypadDigits = ""
            }
        }
        .onChange(of: relay.audioRunning) { _, running in
            if running && switchToSpeakerWhenReady {
                switchToSpeakerWhenReady = false
                if !relay.speakerEnabled { relay.toggleSpeaker() }
            }
        }
        .onChange(of: relay.audioRequested) { _, requested in
            if !requested { switchToSpeakerWhenReady = false }
        }
        .confirmationDialog("Decline and send SMS?", isPresented: $reply) {
            ForEach(["I can’t talk right now.", "I’ll call you back soon.", "Can you text me?"], id: \.self) { message in
                Button(message) {
                    if !relay.quickReply(message) { actionError = "Bridge couldn’t send the reply." }
                }
            }
        }
        .confirmationDialog("Remind me to call back", isPresented: $remind) {
            Button("In one hour") { scheduleReminder(3600) }
            Button("In 15 minutes") { scheduleReminder(900) }
        }
        .alert("Call action unavailable", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    private var currentCall: PhoneCall? {
        if let id = relay.ringingCall {
            return relay.phoneCalls.first { $0.id == id }
                ?? PhoneCall(id: id, state: .ringing, number: relay.incomingNumber ?? "", name: relay.incomingName ?? "", canHold: false)
        }
        if let id = relay.activeCall {
            return relay.phoneCalls.first { $0.id == id }
                ?? PhoneCall(id: id, state: .active, number: "", name: "", canHold: false)
        }
        return relay.phoneCalls.first { $0.state == .dialing || $0.state == .held }
    }

    private var canAnswer: Bool {
        relay.canAnswer && relay.pendingAnswer == nil && (!relay.callWaiting || relay.canManageCalls)
    }

    private func header(_ scale: CGFloat) -> some View {
        HStack {
            Button(action: onMinimize) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16 * scale, weight: .semibold))
                    .frame(width: max(40 * scale, 44), height: max(40 * scale, 44))
                    .background { Circle().fill(.white.opacity(0.085)) }
                    .overlay { Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.65) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Minimize call")
            Spacer()
            Menu {
                audioRoutes
            } label: {
                Label("via Android", systemImage: "iphone")
                    .font(.system(size: 12 * scale, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .padding(.vertical, 7 * scale)
                    .padding(.horizontal, 12 * scale)
                    .background { Capsule().fill(.white.opacity(0.075)) }
                    .overlay { Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.65) }
            }
            .disabled(relay.activeCall == nil || !relay.canRootAudio)
            .accessibilityLabel("Call audio route")
        }
    }

    private func caller(_ call: PhoneCall, scale: CGFloat) -> some View {
        let size = (showsKeypad ? 68 : 96) * scale
        let name = nameFor(call)
        let key = MessageThread.key(call.number)
        let initials = name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
        return VStack(spacing: 0) {
            ZStack {
                Circle().fill(Color(uiColor: .systemIndigo))
                if let stored = relay.store.contactPhotos?[key], let photo = UIImage(data: stored) {
                    Image(uiImage: photo).resizable().scaledToFill().clipShape(Circle())
                } else if name == call.number || call.number.isEmpty && call.name.isEmpty {
                    Image(systemName: "person.fill").font(.system(size: 34 * scale, weight: .medium))
                } else {
                    Text(String(initials).uppercased())
                        .font(.system(size: 41 * scale, weight: .semibold, design: .rounded))
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)

            Text(name)
                .font(.system(size: (showsKeypad ? 23 : 30) * scale, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .padding(.top, (showsKeypad ? 16 : 39) * scale)

            callerStatus(call).padding(.top, 7 * scale)
        }
        .font(.system(size: 17 * scale))
        .foregroundStyle(.white.opacity(0.74))
        .multilineTextAlignment(.center)
    }

    @ViewBuilder
    private func callerStatus(_ call: PhoneCall) -> some View {
        switch call.state {
        case .active:
            if let start = activeSince ?? localStarts[call.id] {
                TimelineView(.periodic(from: start, by: 1)) { time in
                    let seconds = max(0, Int(time.date.timeIntervalSince(start)))
                    Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                        .monospacedDigit()
                }
            } else {
                Text("00:00").monospacedDigit()
            }
        case .ringing:
            Text(relay.callWaiting ? "Waiting call" : "Mobile")
        case .held:
            Text("On hold")
        case .dialing:
            Text("Calling…")
        }
    }

    private func incomingControls(_ call: PhoneCall, scale: CGFloat) -> some View {
        VStack(spacing: 22 * scale) {
            if !relay.canAnswer || (relay.callWaiting && !relay.canManageCalls) {
                Text("Answer on your Android phone.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.78))
            }
            HStack(spacing: 25 * scale) {
                Button { remind = true } label: {
                    CallControlLabel("Remind Me", symbol: "alarm.fill", size: 52 * scale)
                }
                .disabled(!canAnswer)
                Button { reply = true } label: {
                    CallControlLabel("message", symbol: "bubble.fill", size: 52 * scale)
                }
                .disabled(!canAnswer || !relay.canSendSMS || relay.incomingNumber?.isEmpty != false || relay.pendingSMS != nil)
                Button { relay.endCall(call.id) } label: {
                    CallControlLabel("Decline", symbol: "phone.down.fill", size: 52 * scale, tint: PhoneScreenStyle.hangUp)
                }
                .disabled(!canAnswer)
            }
            .buttonStyle(.plain)
            AnswerCallSlider(scale: scale, enabled: canAnswer, action: relay.answerCall)
                .padding(.horizontal, 6 * scale)
        }
    }

    private func ongoingControls(_ call: PhoneCall, scale: CGFloat) -> some View {
        VStack(spacing: showsKeypad ? 13 * scale : 25 * scale) {
            if showsKeypad && call.state == .active {
                Text(keypadDigits)
                    .font(.system(size: 28 * scale, weight: .light))
                    .lineLimit(1)
                    .frame(height: 32 * scale)
                PhoneDigitGrid(scale: 0.86 * scale, inCall: true) { digit in
                    if keypadDigits.count == 28 { keypadDigits.removeFirst() }
                    keypadDigits.append(digit)
                    relay.sendKeypadDigit(digit)
                }
                Button("Hide Keypad") { showsKeypad = false }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            } else {
                if call.state == .active, !relay.audioRunning, let status = relay.audioStatus {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                }
                HStack {
                    if call.state == .held && call.canHold && relay.canManageCalls {
                        Button { relay.setCallHeld(call, held: false) } label: {
                            CallControlLabel("resume", symbol: "play.fill", size: 68 * scale)
                        }
                        .disabled(relay.pendingAnswer != nil)
                    } else {
                        Button(action: useSpeaker) {
                            CallControlLabel("speaker", symbol: "speaker.wave.2.fill", size: 68 * scale, on: relay.speakerEnabled)
                        }
                        .disabled(call.state != .active || !relay.canRootAudio)
                    }
                    Spacer(minLength: 2)
                    Button(action: relay.toggleMicrophone) {
                        CallControlLabel("mute", symbol: "mic.slash.fill", size: 68 * scale, on: relay.microphoneMuted)
                    }
                    .disabled(!relay.audioRunning)
                    Spacer(minLength: 2)
                    Button { showsKeypad = true } label: {
                        CallControlLabel("Keypad", symbol: "circle.grid.3x3.fill", size: 68 * scale)
                    }
                    .disabled(call.state != .active || !(relay.audioRunning || relay.canManageCalls))
                    Spacer(minLength: 2)
                    Menu {
                        callActions(call)
                        if relay.canRootAudio && relay.activeCall != nil { audioRoutes }
                    } label: {
                        CallControlLabel("more", symbol: "ellipsis", size: 68 * scale)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12 * scale)
            }

            Button { relay.endCall(call.id) } label: {
                Circle()
                    .fill(PhoneScreenStyle.hangUp)
                    .overlay {
                        Image(systemName: "phone.down.fill")
                            .font(.system(size: 29 * scale, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 76 * scale, height: 76 * scale)
            }
            .buttonStyle(.plain)
            .disabled(!canAnswer)
            .accessibilityLabel("End call")
        }
    }

    @ViewBuilder
    private func callActions(_ call: PhoneCall) -> some View {
        if call.state == .active && call.canHold && relay.canManageCalls {
            Button("Hold Call", systemImage: "pause") { relay.setCallHeld(call, held: true) }
                .disabled(relay.pendingAnswer != nil)
        }
        ForEach(relay.phoneCalls.filter { $0.state == .held && $0.canHold }) { held in
            Button {
                relay.setCallHeld(held, held: false)
            } label: {
                Label("Resume \(nameFor(held))", systemImage: "play")
            }
            .disabled(relay.pendingAnswer != nil)
        }
        Button("Minimize Call", systemImage: "chevron.down", action: onMinimize)
    }

    @ViewBuilder
    private var audioRoutes: some View {
        Button("iPhone Audio via Bluetooth", systemImage: "wave.3.right") { useAudio(.bluetooth) }
        Button("iPhone Audio via Wi-Fi", systemImage: "wifi") { useAudio(.wifi) }
        Button("Use Android Audio", systemImage: "iphone", action: relay.leaveCallAudio)
            .disabled(!relay.audioRequested)
    }

    private func nameFor(_ call: PhoneCall) -> String {
        if !call.name.isEmpty { return call.name }
        if !call.number.isEmpty {
            let key = MessageThread.key(call.number)
            if let contact = relay.store.contacts.first(where: { MessageThread.key($0.number) == key }),
               !contact.name.isEmpty { return contact.name }
            return call.number
        }
        return "Unknown caller"
    }

    private func useSpeaker() {
        if relay.audioRunning {
            relay.toggleSpeaker()
        } else {
            switchToSpeakerWhenReady = true
            if !relay.audioRequested { useAudio(transport) }
        }
    }

    private func useAudio(_ selection: VoiceTransport) {
        let changed = selection != transport
        transport = selection
        if changed && relay.audioRequested { relay.leaveCallAudio() }
        guard !relay.audioRequested else { return }
        Task { await relay.startCallAudio(transport: selection) }
    }

    private func scheduleReminder(_ seconds: TimeInterval) {
        guard let call = currentCall, call.state == .ringing else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            do {
                let settings = await center.notificationSettings()
                if settings.authorizationStatus == .notDetermined {
                    guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                        actionError = "Enable notifications to set a call reminder."
                        return
                    }
                } else if settings.authorizationStatus == .denied {
                    actionError = "Enable Bridge notifications in Settings to set a call reminder."
                    return
                }
                let notice = UNMutableNotificationContent()
                notice.title = "Return call"
                notice.body = "Open Bridge to call \(nameFor(call)) back."
                notice.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
                try await center.add(UNNotificationRequest(identifier: "bridge-reminder-\(call.id)", content: notice, trigger: trigger))
                if relay.ringingCall == call.id { relay.endCall(call.id) }
            } catch {
                actionError = "Bridge couldn’t schedule a call reminder."
            }
        }
    }

}

struct BridgeNewContact: UIViewControllerRepresentable {
    let number: String
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let contact = CNMutableContact()
        if !number.isEmpty {
            contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: number))]
        }
        let editor = CNContactViewController(forNewContact: contact)
        editor.delegate = context.coordinator
        return UINavigationController(rootViewController: editor)
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, CNContactViewControllerDelegate {
        private let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

        func contactViewController(_ viewController: CNContactViewController, didCompleteWith contact: CNContact?) {
            onFinish()
        }
    }
}

private struct PhoneDigitGrid: View {
    let scale: CGFloat
    let inCall: Bool
    let onDigit: (Character) -> Void

    static let diameter: CGFloat = 76
    static let columnSpacing: CGFloat = 24

    private let digits = Array("123456789*0#")
    private let letters = ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ", "", "+", ""]

    var body: some View {
        let column = GridItem(.fixed(Self.diameter * scale), spacing: Self.columnSpacing * scale)
        LazyVGrid(columns: Array(repeating: column, count: 3), spacing: 10 * scale) {
            ForEach(digits.indices, id: \.self) { index in
                let digit = digits[index]
                if digit == "0" && !inCall {
                    key(digit, letters: letters[index])
                        .contentShape(Rectangle())
                        .gesture(LongPressGesture(minimumDuration: 0.50).exclusively(before: TapGesture())
                            .onEnded { gesture in
                                switch gesture {
                                case .first: onDigit("+")
                                case .second: onDigit("0")
                                }
                            })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("0")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { onDigit("0") }
                        .accessibilityAction(named: Text("Plus")) { onDigit("+") }
                } else {
                    Button { onDigit(digit) } label: {
                        key(digit, letters: letters[index])
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(digit))
                }
            }
        }
    }

    private func key(_ digit: Character, letters: String) -> some View {
        VStack(spacing: -1 * scale) {
            Text(String(digit))
                .font(.system(size: 32 * scale))
            if !letters.isEmpty {
                Text(letters)
                    .tracking((digit == "0" ? 0 : 1.9) * scale)
                    .font(.system(size: (digit == "0" ? 14 : 9) * scale, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.diameter * scale, height: Self.diameter * scale)
        .background(Color(uiColor: .systemGray5), in: Circle())
        .contentShape(Circle())
    }
}

private struct CallControlLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    let size: CGFloat
    let tint: Color?
    let on: Bool
    @Environment(\.isEnabled) private var enabled

    init(_ title: LocalizedStringKey, symbol: String, size: CGFloat, tint: Color? = nil, on: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.size = size
        self.tint = tint
        self.on = on
    }

    var body: some View {
        VStack(spacing: 6) {
            Circle()
                .fill(tint ?? .white.opacity(on ? 0.83 : 0.11))
                .overlay {
                    if tint == nil { Circle().strokeBorder(.white.opacity(0.15), lineWidth: 0.65) }
                }
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.40, weight: .semibold))
                        .foregroundStyle(on ? Color(uiColor: .systemBackground) : .white)
                }
                .frame(width: size, height: size)
            Text(title)
                .font(.system(size: max(11, size * 0.175)))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
        }
        .opacity(enabled ? 1 : 0.46)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
    }
}

private struct AnswerCallSlider: View {
    let scale: CGFloat
    let enabled: Bool
    let action: () -> Void
    @Environment(\.layoutDirection) private var direction
    @State private var drag: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let knob = 60 * scale
            let limit = max(0, geometry.size.width - knob - 10 * scale)
            let translation = direction == .rightToLeft ? -drag : drag
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.12))
                    .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.7) }
                Text("slide to answer")
                    .font(.system(size: 15 * scale, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .opacity(1 - 0.78 * min(1, drag / max(1, limit)))
                Circle()
                    .fill(PhoneScreenStyle.answer)
                    .overlay {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 24 * scale, weight: .semibold))
                            .foregroundStyle(Color.white)
                    }
                    .frame(width: knob, height: knob)
                    .padding(.leading, 5 * scale)
                    .offset(x: translation)
            }
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { value in
                    guard enabled else { return }
                    let distance = direction == .rightToLeft ? -value.translation.width : value.translation.width
                    drag = min(limit, max(0, distance))
                }
                .onEnded { _ in
                    let answered = enabled && limit > 0 && drag >= limit * 0.72
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { drag = 0 }
                    if answered { action() }
                })
        }
        .frame(height: 70 * scale)
        .opacity(enabled ? 1 : 0.46)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Answer call")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if enabled { action() } }
    }
}

private enum PhoneScreenStyle {
    static let hangUp = Color(uiColor: .systemRed)
    static let answer = Color(uiColor: .systemGreen)
}
