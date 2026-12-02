import AVFoundation
import SwiftUI
import VisionKit
import UIKit
import UserNotifications

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let notifications = UNUserNotificationCenter.current()
        notifications.delegate = self
        let answer = UNNotificationAction(identifier: "bridge-answer", title: "Answer on Android",
                                          options: [.foreground, .authenticationRequired])
        notifications.setNotificationCategories([
            UNNotificationCategory(identifier: "bridge-call", actions: [answer], intentIdentifiers: [])
        ])
        Relay.shared.start()
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.actionIdentifier == "bridge-answer" {
            await Relay.shared.answerNotification(callID: response.notification.request.identifier)
        }
    }
}

@main
struct BridgeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var systemCommunication = SystemCommunication()

    var body: some Scene {
        WindowGroup {
            BridgePrivacyGate(relay: Relay.shared)
                .environment(systemCommunication)
                .onOpenURL(perform: systemCommunication.receive)
                .onContinueUserActivity(SystemCommunication.startCall, perform: systemCommunication.receive)
                .onContinueUserActivity(SystemCommunication.startAudioCall, perform: systemCommunication.receive)
        }
    }
}

struct BridgeView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case calls, contacts, messages, settings, keypad

        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .calls: "Calls"
            case .contacts: "Contacts"
            case .messages: "Messages"
            case .settings: "Settings"
            case .keypad: "Keypad"
            }
        }

        var icon: String {
            switch self {
            case .calls: "phone.fill"
            case .contacts: "person.crop.circle.fill"
            case .messages: "bubble.fill"
            case .settings: "gearshape.fill"
            case .keypad: "circle.grid.3x3.fill"
            }
        }
    }

    let relay: Relay
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(SystemCommunication.self) private var systemCommunication
    @AppStorage("nativeCalls") private var nativeCalls = false
    @State private var tab: Tab = .calls
    @State private var communicationSheet: SystemCommunication.Request?
    @State private var pairing = false
    @State private var callScreen = false
    @State private var minimizedCall: String?
    @State private var callStarts: [String: Date] = [:]
    @State private var contactQuery = ""
    @State private var messageQuery = ""

    private var focusedCall: String? {
        relay.ringingCall ?? relay.activeCall
            ?? relay.phoneCalls.first(where: { $0.state == .dialing || $0.state == .held })?.id
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                BridgeCanvas()
                VStack(spacing: 0) {
                    if focusedCall != nil && !callScreen { resumeCallBar }
                    tabContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .safeAreaPadding(.bottom, 71)
                tabBar
                    .padding(.horizontal, 20)
                    .padding(.bottom, 2)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(BridgePalette.accent(scheme))
        .sheet(item: $communicationSheet, onDismiss: showSystemRequest) { request in
            switch request.action {
            case .call:
                DialSheet(relay: relay, number: request.number)
            case .message:
                SMSComposer(relay: relay, recipient: request.number)
            }
        }
        .sheet(isPresented: $pairing, onDismiss: showSystemRequest) {
            BridgePairingView(relay: relay)
        }
        .fullScreenCover(isPresented: $callScreen, onDismiss: showSystemRequest) {
            BridgeCallScreen(relay: relay, activeSince: relay.activeCall.flatMap { callStarts[$0] }) {
                minimizedCall = focusedCall
                callScreen = false
            }
            .preferredColorScheme(.dark)
        }
        .onChange(of: systemCommunication.pending, initial: true) { _, _ in showSystemRequest() }
        .onChange(of: focusedCall, initial: true) { previous, next in
            if next == nil {
                callScreen = false
                minimizedCall = nil
                callStarts.removeAll()
            } else if next != previous {
                showIncomingCall()
            }
        }
        .onChange(of: relay.activeCall, initial: true) { _, active in
            if let active, callStarts[active] == nil { callStarts[active] = .now }
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { showIncomingCall() }
        }
        .alert("Phone number unavailable", isPresented: Binding(
            get: { systemCommunication.invalidHandle },
            set: { if !$0 { systemCommunication.dismissInvalidHandle() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Bridge can call and text phone numbers through your Android SIM.")
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .calls:
            CallsTab(relay: relay, onPair: { pairing = true }, onDial: dial, onMessage: compose)
        case .contacts:
            ContactsTab(relay: relay, query: $contactQuery, onDial: dial, onMessage: compose)
        case .messages:
            MessagesView(relay: relay, query: $messageQuery) { compose("") }
        case .settings:
            BridgeSettingsView(relay: relay) { pairing = true }
        case .keypad:
            BridgeDialPad(relay: relay)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 1) {
                ForEach(Tab.allCases.filter { $0 != .keypad }) { item in
                    Button {
                        tab = item
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: item.icon)
                                .font(.system(size: 23, weight: .semibold))
                                .accessibilityHidden(true)
                            Text(item.title)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                        }
                        .foregroundStyle(tab == item ? BridgePalette.accent(scheme) : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background {
                            if tab == item {
                                Capsule().fill(BridgePalette.selection(scheme))
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
            }
            .padding(4)
            .background { BridgeGlass() }
            Button {
                tab = .keypad
            } label: {
                Image(systemName: "circle.grid.3x3.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(tab == .keypad ? BridgePalette.accent(scheme) : Color.primary)
                    .frame(width: 60, height: 60)
                    .background { BridgeGlass() }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Keypad")
            .accessibilityAddTraits(tab == .keypad ? .isSelected : [])
        }
    }

    private var resumeCallBar: some View {
        Button {
            minimizedCall = nil
            callScreen = true
        } label: {
            HStack {
                Label(relay.ringingCall == nil ? "Return to call" : "Incoming call", systemImage: "phone.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 9)
            .foregroundStyle(.primary)
            .background { BridgeGlass() }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    private func showIncomingCall() {
        guard let focusedCall, focusedCall != minimizedCall, phase == .active,
              !pairing, communicationSheet == nil, !callScreen else { return }
        if nativeCalls && relay.ringingCall != nil { return }
        callScreen = true
    }

    private func dial(_ number: String) {
        communicationSheet = .init(action: .call, number: number)
    }

    private func compose(_ number: String) {
        communicationSheet = .init(action: .message, number: number)
    }

    private func showSystemRequest() {
        guard let pending = systemCommunication.pending else {
            showIncomingCall()
            return
        }
        if let current = communicationSheet {
            if current.action == pending.action && current.number == pending.number {
                _ = systemCommunication.takeRequest()
            }
            return
        }
        guard !pairing, !callScreen else { return }
        communicationSheet = systemCommunication.takeRequest()
    }
}

enum BridgePalette {
    static let blue = Color(red: 0.32, green: 0.36, blue: 0.92)
    static let violet = Color(red: 0.47, green: 0.29, blue: 0.85)

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.71, green: 0.74, blue: 1) : Color(red: 0.23, green: 0.25, blue: 0.72)
    }

    static func panel(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.72).opacity(0.15) : Color(white: 0.92).opacity(0.76)
    }

    static func line(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.13) : .black.opacity(0.105)
    }

    static func selection(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.12, green: 0.10, blue: 0.25).opacity(0.85)
                        : Color(red: 0.55, green: 0.55, blue: 0.68).opacity(0.20)
    }
}

struct BridgeCanvas: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if scheme == .dark {
                Color(red: 0.082, green: 0.086, blue: 0.138)
                RadialGradient(colors: [Color(red: 0.17, green: 0.19, blue: 0.35), .clear],
                               center: .topTrailing, startRadius: 8, endRadius: 550)
                RadialGradient(colors: [Color(red: 0.14, green: 0.12, blue: 0.29).opacity(0.8), .clear],
                               center: .bottomLeading, startRadius: 0, endRadius: 380)
            } else {
                Color(red: 0.949, green: 0.945, blue: 0.982)
                RadialGradient(colors: [Color(red: 0.87, green: 0.89, blue: 0.985), .clear],
                               center: .topTrailing, startRadius: 12, endRadius: 610)
                RadialGradient(colors: [Color(red: 0.91, green: 0.89, blue: 0.98).opacity(0.60), .clear],
                               center: .bottomLeading, startRadius: 0, endRadius: 380)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct BridgeGlass: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Capsule()
            .fill(.ultraThinMaterial)
            .overlay {
                Capsule().fill(
                    scheme == .dark
                    ? Color(red: 0.55, green: 0.57, blue: 0.83).opacity(0.16)
                    : .white.opacity(0.28)
                )
            }
            .overlay { Capsule().strokeBorder(BridgePalette.line(scheme), lineWidth: 0.65) }
            .allowsHitTesting(false)
    }
}

struct BridgeSearchField: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .accessibilityHidden(true)
            TextField("Search", text: $text)
                .submitLabel(.search)
            if !text.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background { Capsule().fill(scheme == .dark ? .white.opacity(0.105) : .black.opacity(0.065)) }
    }
}

struct BridgeAvatar: View {
    let name: String
    var data: Data?
    var diameter: CGFloat = 43

    private var initials: String {
        let words = name.split(whereSeparator: \.isWhitespace)
        if words.count > 1 {
            return String([words[0].first, words[words.count - 1].first].compactMap { $0 }).uppercased()
        }
        return String(name.filter(\.isLetter).prefix(2)).uppercased()
    }

    private var colors: [Color] {
        if initials.isEmpty { return [Color(white: 0.60), Color(white: 0.35)] }
        switch initials.unicodeScalars.reduce(0, { $0 + Int($1.value) }) % 4 {
        case 0: return [.init(red: 1, green: 0.67, blue: 0.68), .init(red: 1, green: 0.38, blue: 0.52)]
        case 1: return [.init(red: 0.61, green: 0.58, blue: 1), .init(red: 0.53, green: 0.39, blue: 0.97)]
        case 2: return [.init(red: 0.32, green: 0.84, blue: 0.75), .init(red: 0.18, green: 0.62, blue: 0.91)]
        default: return [.init(red: 1, green: 0.73, blue: 0.37), .init(red: 1, green: 0.52, blue: 0.34)]
        }
    }

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            if let data, let photo = UIImage(data: data) {
                Image(uiImage: photo).resizable().scaledToFill()
            } else if initials.isEmpty {
                Image(systemName: "person.fill")
                    .font(.system(size: diameter * 0.52, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                Text(initials)
                    .font(.system(size: diameter * 0.37, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct BridgeColumnHeading: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
            .allowsHitTesting(false)
    }
}

struct BridgeSmallDate: View {
    let date: Date

    var body: some View {
        Group {
            if Calendar.current.isDateInToday(date) {
                Text(date, format: .dateTime.hour().minute())
            } else if Calendar.current.isDateInYesterday(date) {
                Text("Yesterday")
            } else if let weekAgo = Calendar.current.date(byAdding: .day, value: -6, to: .now),
                      date > weekAgo {
                Text(date, format: .dateTime.weekday(.wide))
            } else {
                Text(date, format: .dateTime.month(.abbreviated).day())
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

private struct CallsTab: View {
    let relay: Relay
    let onPair: () -> Void
    let onDial: (String) -> Void
    let onMessage: (String) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var missedOnly = false
    @State private var detail: BridgeCallEntry?
    @State private var followUp: SystemCommunication.Request?

    private var entries: [BridgeCallEntry] {
        let history = (relay.store.history ?? []).filter { !$0.type.contains("SMS") }.map(BridgeCallEntry.init)
        let newEvents = relay.store.events.filter { event in
            event.kind == "call" && !history.contains { record in
                !record.outgoing && (record.number == event.sender || event.sender.isEmpty)
                    && abs(record.date.timeIntervalSince(event.date)) < 90
            }
        }.map(BridgeCallEntry.init)
        let all = (newEvents + history).sorted { $0.date > $1.date }
        return missedOnly ? all.filter(\.missed) : all
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Menu {
                    Picker("Filter calls", selection: $missedOnly) {
                        Text("All Calls").tag(false)
                        Text("Missed").tag(true)
                    }
                    Divider()
                    Button("Sync Android history", systemImage: "arrow.clockwise", action: relay.syncHistory)
                        .disabled(!relay.connected || relay.syncing || relay.syncingHistory)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.body.weight(.medium))
                        .frame(width: 44, height: 44)
                        .background { BridgeGlass() }
                }
                .accessibilityLabel("Call history options")
            }
            .padding(.horizontal, 16)

            HStack {
                Text("Calls")
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if relay.syncingHistory { ProgressView().accessibilityLabel("Syncing history") }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            if let result = relay.callResult {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 5)
            }

            if entries.isEmpty {
                ContentUnavailableView {
                    Label(missedOnly ? "No Missed Calls" : "No Calls", systemImage: "phone")
                } description: {
                    if !relay.paired {
                        Text("Pair with the Android phone that holds your SIM.")
                    } else if !relay.connected {
                        Text("Call history appears when Android is connected.")
                    }
                } actions: {
                    if !relay.paired {
                        Button("Pair Android", action: onPair).buttonStyle(.borderedProminent)
                    } else if relay.connected, !missedOnly {
                        Button("Sync Android history", systemImage: "arrow.clockwise", action: relay.syncHistory)
                            .buttonStyle(.bordered)
                            .disabled(relay.syncingHistory || relay.syncing)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Rectangle().fill(BridgePalette.line(scheme))
                    .frame(height: 0.65)
                    .padding(.leading, 70)
                    .padding(.trailing, 16)
                    .accessibilityHidden(true)
                List(entries) { entry in
                    callRow(entry)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !entry.number.isEmpty {
                                Button("Message", systemImage: "message.fill") { onMessage(entry.number) }
                                    .tint(.blue)
                                Button("Call", systemImage: "phone.fill") { onDial(entry.number) }
                                    .tint(.green)
                            }
                        }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .sheet(item: $detail, onDismiss: performFollowUp) { entry in
            NavigationStack {
                BridgeContactDetail(relay: relay, name: displayName(entry), number: entry.number,
                                    note: entry.note, date: entry.date,
                                    onDial: { number in
                                        followUp = .init(action: .call, number: number)
                                        detail = nil
                                    },
                                    onMessage: { number in
                                        followUp = .init(action: .message, number: number)
                                        detail = nil
                                    })
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { detail = nil } }
                }
            }
        }
    }

    private func performFollowUp() {
        guard let request = followUp else { return }
        followUp = nil
        switch request.action {
        case .call: onDial(request.number)
        case .message: onMessage(request.number)
        }
    }

    private func displayName(_ entry: BridgeCallEntry) -> String {
        if !entry.name.isEmpty { return entry.name }
        let key = MessageThread.key(entry.number)
        if let contact = relay.store.contacts.first(where: { MessageThread.key($0.number) == key }),
           !contact.name.isEmpty { return contact.name }
        return entry.number.isEmpty ? String(localized: "Unknown number") : entry.number
    }

    private func callRow(_ entry: BridgeCallEntry) -> some View {
        let name = displayName(entry)
        let key = MessageThread.key(entry.number)
        return HStack(spacing: 12) {
            Button {
                if entry.number.isEmpty { detail = entry }
                else { onDial(entry.number) }
            } label: {
                HStack(spacing: 12) {
                    BridgeAvatar(name: entry.number.isEmpty && entry.name.isEmpty ? "" : name,
                                 data: relay.store.contactPhotos?[key], diameter: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name)
                            .font(.headline)
                            .foregroundStyle(entry.missed ? Color.red : .primary)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            if entry.outgoing {
                                Image(systemName: "phone.arrow.up.right.fill")
                                    .font(.caption2.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                            Text(entry.number.isEmpty ? entry.note : entry.number)
                                .lineLimit(1)
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    BridgeSmallDate(date: entry.date)
                }
                .frame(minHeight: 75)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button("Call details", systemImage: "info.circle") { detail = entry }
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(minWidth: 28, minHeight: 44)
                .buttonStyle(.borderless)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(BridgePalette.line(scheme)).frame(height: 0.65).padding(.leading, 54)
                .accessibilityHidden(true)
        }
    }
}

private struct BridgeCallEntry: Identifiable {
    let id: String
    let number: String
    let name: String
    let date: Date
    let note: String
    let missed: Bool
    let outgoing: Bool

    init(_ item: HistoryItem) {
        id = item.id
        number = item.number
        name = item.name
        date = item.date
        note = item.type + (item.duration.map { $0 > 0 ? " · \($0) s" : "" } ?? "")
        missed = item.type == "Missed call"
        outgoing = item.type == "Outgoing call"
    }

    init(_ event: RelayEvent) {
        id = event.id
        number = event.sender
        name = ""
        date = event.date
        note = event.body
        missed = false
        outgoing = false
    }
}

private struct ContactsTab: View {
    let relay: Relay
    @Binding var query: String
    let onDial: (String) -> Void
    let onMessage: (String) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var favoritesOnly = false
    @State private var addingContact = false

    private struct IndexEntry: Identifiable {
        let id: String
        let contactID: UUID
    }

    private var contacts: [Contact] {
        relay.store.contacts.filter { contact in
            (!favoritesOnly || isFavorite(contact)) &&
                (query.isEmpty || contact.name.localizedCaseInsensitiveContains(query)
                 || contact.number.localizedCaseInsensitiveContains(query))
        }.sorted {
            if isFavorite($0) != isFavorite($1) { return isFavorite($0) }
            return name($0).localizedStandardCompare(name($1)) == .orderedAscending
        }
    }

    private var indexed: [IndexEntry] {
        var used = Set<String>()
        return contacts.compactMap { contact in
            guard let first = name(contact).first, first.isLetter else { return nil }
            let letter = first.uppercased()
            return used.insert(letter).inserted ? IndexEntry(id: letter, contactID: contact.id) : nil
        }
        .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 10) {
            BridgeColumnHeading(title: "Contacts")
                .frame(height: 44)
                .overlay(alignment: .trailing) {
                    Menu {
                        Button("New iPhone contact", systemImage: "person.crop.circle.badge.plus") { addingContact = true }
                        Button("Sync Android contacts", systemImage: "arrow.clockwise", action: relay.syncContacts)
                            .disabled(!relay.connected || relay.syncing || relay.syncingHistory)
                        Toggle(isOn: $favoritesOnly) { Label("Favorites only", systemImage: "star") }
                    } label: {
                        Image(systemName: relay.syncing ? "arrow.clockwise" : "plus")
                            .font(.title2.weight(.regular))
                            .frame(width: 44, height: 44)
                            .background { BridgeGlass() }
                    }
                    .accessibilityLabel("Contact options")
                }
                .padding(.horizontal, 16)
            BridgeSearchField(text: $query).padding(.horizontal, 16)

            if contacts.isEmpty {
                ContentUnavailableView {
                    Label(query.isEmpty ? "No Contacts" : "No Results", systemImage: "person.crop.circle")
                } description: {
                    if query.isEmpty {
                        Text(favoritesOnly ? "Favorite contacts appear here." : "Sync contacts from your paired Android phone.")
                    }
                } actions: {
                    if query.isEmpty && !favoritesOnly && relay.connected {
                        Button("Sync Android contacts", systemImage: "arrow.clockwise", action: relay.syncContacts)
                            .buttonStyle(.bordered)
                            .disabled(relay.syncing || relay.syncingHistory)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    List(contacts) { contact in
                        contactRow(contact)
                            .id(contact.id)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .swipeActions(allowsFullSwipe: false) {
                                Button(isFavorite(contact) ? "Unfavorite" : "Favorite", systemImage: "star") {
                                    relay.toggleFavorite(contact.number)
                                }
                                .tint(.orange)
                            }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .overlay(alignment: .trailing) {
                        if query.isEmpty && indexed.count > 3 {
                            VStack(spacing: 1) {
                                ForEach(indexed) { entry in
                                    Button(entry.id) {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            scroll.scrollTo(entry.contactID, anchor: .top)
                                        }
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .buttonStyle(.plain)
                                    .frame(minWidth: 15, minHeight: 12)
                                    .foregroundStyle(BridgePalette.accent(scheme))
                                }
                            }
                            .accessibilityLabel("Alphabetical index")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $addingContact) {
            BridgeNewContact(number: "") { addingContact = false }
        }
    }

    private func isFavorite(_ contact: Contact) -> Bool {
        relay.store.favorites?.contains(MessageThread.key(contact.number)) == true
    }

    private func name(_ contact: Contact) -> String {
        contact.name.isEmpty ? contact.number : contact.name
    }

    private func contactRow(_ contact: Contact) -> some View {
        NavigationLink {
            BridgeContactDetail(relay: relay, name: name(contact), number: contact.number,
                                onDial: onDial, onMessage: onMessage)
        } label: {
            HStack(spacing: 14) {
                BridgeAvatar(name: name(contact), data: relay.store.contactPhotos?[MessageThread.key(contact.number)])
                Text(name(contact))
                    .font(.headline)
                    .lineLimit(1)
                if isFavorite(contact) {
                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.orange)
                        .accessibilityLabel("Favorite")
                }
                Spacer()
            }
            .frame(minHeight: 76)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Rectangle().fill(BridgePalette.line(scheme)).frame(height: 0.65).padding(.leading, 57)
                .accessibilityHidden(true)
        }
    }
}

struct BridgeContactDetail: View {
    let relay: Relay
    let name: String
    let number: String
    var note: String?
    var date: Date?
    let onDial: (String) -> Void
    let onMessage: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    private var key: String { MessageThread.key(number) }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                BridgeAvatar(name: number.isEmpty ? "" : name, data: relay.store.contactPhotos?[key], diameter: 88)
                Text(name).font(.largeTitle.weight(.semibold)).multilineTextAlignment(.center)
                if !number.isEmpty { Text(number).font(.title3).foregroundStyle(.secondary).textSelection(.enabled) }
                if let date {
                    Text(date, format: .dateTime.month().day().hour().minute())
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let note {
                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                }
                if !number.isEmpty {
                    HStack(spacing: 10) {
                        action("Call", icon: "phone.fill") { onDial(number) }
                        action("Message", icon: "bubble.left.fill") { onMessage(number) }
                    }
                    if relay.store.contacts.contains(where: { MessageThread.key($0.number) == key }) {
                        VStack(alignment: .leading, spacing: 14) {
                            Button(relay.store.favorites?.contains(key) == true ? "Remove Favorite" : "Add to Favorites",
                                   systemImage: "star") { relay.toggleFavorite(number) }
                            if relay.store.contactPhotos?[key] == nil {
                                Button("Load Android contact photo", systemImage: "person.crop.circle") {
                                    relay.requestContactPhoto(key)
                                }
                                .disabled(!relay.connected)
                            }
                            if let result = relay.photoResult {
                                Text(result).font(.footnote).foregroundStyle(.secondary)
                            }
                            NavigationLink {
                                ConversationView(relay: relay, key: key, number: number)
                            } label: {
                                Label("Conversation", systemImage: "message")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(17)
                        .background { RoundedRectangle(cornerRadius: 22).fill(BridgePalette.panel(scheme)) }
                    }
                }
            }
            .padding(20)
        }
        .background { BridgeCanvas() }
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private func action(_ title: LocalizedStringKey, icon: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.subheadline)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
            .background { RoundedRectangle(cornerRadius: 21).fill(BridgePalette.panel(scheme)) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(BridgePalette.accent(scheme))
    }
}

private struct BridgePairingView: View {
    let relay: Relay
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var confirmingForget = false
    @State private var scanning = false
    @State private var scannerUnavailable = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(relay.status, systemImage: relay.connected ? "checkmark.circle.fill" : "circle.dashed")
                        .accessibilityIdentifier("connection-status")
                    if !relay.connected {
                        SecureField("Android pairing key", text: $key)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .font(.system(.body, design: .monospaced))
                    }
                    if relay.paired {
                        if !relay.connected {
                            Button("Reconnect") {
                                relay.reconnect(code: key)
                                key = ""
                            }
                        }
                        Button("Forget Android", role: .destructive) { confirmingForget = true }
                    } else {
                        Button("Scan pairing QR code", systemImage: "qrcode.viewfinder") {
                            Task {
                                if DataScannerViewController.isSupported,
                                   await AVCaptureDevice.requestAccess(for: .video),
                                   DataScannerViewController.isAvailable {
                                    scanning = true
                                } else {
                                    scannerUnavailable = true
                                }
                            }
                        }
                        Button(relay.usesSystemPicker ? LocalizedStringKey("Choose Android accessory") : LocalizedStringKey("Pair Android"),
                               systemImage: "iphone.radiowaves.left.and.right") {
                            Task {
                                await relay.pair(code: key)
                                key = ""
                            }
                        }
                        .disabled(!relay.pickerReady || key.trimmingCharacters(in: .whitespacesAndNewlines).count != 32)
                    }
                } footer: {
                    if !relay.paired {
                        Text("Start the relay in Bridge on Android, then scan its QR code or enter its pairing key.")
                    }
                }
                Section {
                    Button("Enable iPhone alerts", systemImage: "bell") { Task { await relay.enableAlerts() } }
                }
            }
            .scrollContentBackground(.hidden)
            .background { BridgeCanvas() }
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .sheet(isPresented: $scanning) {
            PairingScanner {
                scanning = false
                key = $0
            }
            .ignoresSafeArea()
        }
        .alert("QR scanner unavailable", isPresented: $scannerUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Allow camera access in iPhone Settings or enter the pairing key manually.")
        }
        .confirmationDialog("Forget Android and clear this feed?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget and clear", role: .destructive) { Task { await relay.forget() } }
        }
    }
}

struct BridgeHistoryView: View {
    let relay: Relay

    var body: some View {
        if let history = relay.store.history {
            HistoryView(relay: relay, history: history)
                .toolbar(.visible, for: .navigationBar)
        } else {
            List(relay.store.events) { event in
                EventRow(event: event).listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background { BridgeCanvas() }
            .navigationTitle("Recent Activity")
            .toolbar(.visible, for: .navigationBar)
        }
    }
}

struct BridgeActivityView: View {
    let relay: Relay

    var body: some View {
        List(relay.store.events) { event in
            EventRow(event: event).listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { BridgeCanvas() }
        .navigationTitle("Relay Activity")
        .toolbar(.visible, for: .navigationBar)
    }
}

private struct DialSheet: View {
    let relay: Relay
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var rejected = false
    @State private var account: String?

    init(relay: Relay, number: String) {
        self.relay = relay
        _number = State(initialValue: number)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Phone number", text: $number)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                if !relay.callAccounts.isEmpty {
                    Picker("Voice SIM", selection: $account) {
                        Text("Android default").tag(nil as String?)
                        ForEach(relay.callAccounts) { item in Text(item.label).tag(Optional(item.id)) }
                    }
                }
                Button("Call from Android", systemImage: "phone") {
                    if relay.dial(number, account: account) { dismiss() }
                    else { rejected = true }
                }
                .disabled(number.isEmpty || !relay.connected || !relay.canDial)
                if !relay.connected {
                    Text("Connect to your Android phone to place the call.").foregroundStyle(.secondary)
                } else if !relay.canDial {
                    Text("Allow dialing in Bridge on Android.").foregroundStyle(.secondary)
                }
                if rejected { Text("Check the number and the Android connection.").foregroundStyle(.secondary) }
            }
            .navigationTitle("Dial")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct SMSComposer: View {
    let relay: Relay
    @Environment(\.dismiss) private var dismiss
    @State private var recipient = ""
    @State private var message = ""
    @State private var showError = false
    @State private var subscription: Int?

    init(relay: Relay, recipient: String) {
        self.relay = relay
        _recipient = State(initialValue: recipient)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Phone number", text: $recipient)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                Section("Message") {
                    TextEditor(text: $message)
                        .frame(minHeight: 130)
                        .accessibilityLabel("Message")
                }
                if !relay.sims.isEmpty { SIMPicker(sims: relay.sims, selection: $subscription) }
                if !relay.connected {
                    Text("Connect to your Android phone to send the message.").foregroundStyle(.secondary)
                } else if !relay.canSendSMS {
                    Text("Allow SMS sending in Bridge on Android.").foregroundStyle(.secondary)
                }
                Text("Sends through your Android phone. Carrier charges may apply.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("New SMS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        if relay.sendSMS(to: recipient, body: message, subscription: subscription) { dismiss() }
                        else { showError = true }
                    }
                    .disabled(recipient.isEmpty || message.isEmpty || !relay.connected || !relay.canSendSMS)
                }
            }
            .alert("Couldn’t start SMS", isPresented: $showError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Enter a phone number and a message up to 900 characters, and check the Android connection.")
            }
        }
    }
}

private struct HistoryView: View {
    let relay: Relay
    let history: [HistoryItem]
    @State private var query = ""

    var body: some View {
        List {
            ForEach(filtered) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name.isEmpty ? (item.number.isEmpty ? "Unknown number" : item.number) : item.name)
                        .font(.headline)
                    Text(item.type + (item.duration.map { $0 > 0 ? " · \($0) s" : "" } ?? ""))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !item.body.isEmpty { Text(item.body) }
                    Text(item.date, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !item.number.isEmpty {
                        HStack {
                            Button("Call", systemImage: "phone") { _ = relay.dial(item.number) }
                                .buttonStyle(.borderless)
                                .disabled(!relay.canDial || relay.activeCall != nil || relay.ringingCall != nil)
                            NavigationLink {
                                ConversationView(relay: relay, key: MessageThread.key(item.number), number: item.number)
                            } label: {
                                Label("Message", systemImage: "message")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Android history")
        .searchable(text: $query, prompt: "Name, number, or message")
    }

    private var filtered: [HistoryItem] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return history }
        return history.filter { [$0.name, $0.number, $0.body, $0.type].contains { $0.localizedCaseInsensitiveContains(text) } }
    }
}

private struct EventRow: View {
    let event: RelayEvent

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if event.kind == "command_result" {
                    Text(event.body)
                } else {
                    Text(event.kind == "call" ? "Incoming Android call" : (event.sender.isEmpty ? "SMS" : event.sender))
                        .font(.headline)
                    if event.kind == "sms" { Text(event.body) }
                }
                Text(event.date, format: .dateTime.month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: event.kind == "call" ? "phone" : (event.kind == "command_result" ? "info.circle" : "message"))
                .foregroundStyle(.tint)
        }
    }
}


private struct PairingScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, recognizesMultipleItems: false,
                                                isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning && !context.coordinator.finished { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        var finished = false

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !finished else { return }
            for item in addedItems {
                guard case let .barcode(barcode) = item, let value = barcode.payloadStringValue,
                      value.hasPrefix("bridge-pair:") else { continue }
                let key = String(value.dropFirst("bridge-pair:".count))
                guard (try? Wire(code: key)) != nil else { continue }
                finished = true
                scanner.stopScanning()
                onCode(key)
                return
            }
        }
    }
}
