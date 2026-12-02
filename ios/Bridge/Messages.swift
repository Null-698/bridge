import SwiftUI
import UIKit

struct MessageThread: Identifiable {
    let id: String
    let number: String
    var messages: [MessageRow] = []

    static func key(_ number: String) -> String {
        let trimmed = number.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.filter { !" ()-.".contains($0) }
        if digits.range(of: #"^\+?[0-9]+$"#, options: .regularExpression) != nil { return digits }
        return trimmed.lowercased()
    }

    static func list(_ store: RelayStore) -> [Self] {
        var messages = (store.history ?? []).compactMap { item -> MessageRow? in
            guard item.type == "Sent SMS" || item.type == "Received SMS" else { return nil }
            return MessageRow(id: item.id, number: item.number, body: item.body, date: item.date,
                              incoming: item.type == "Received SMS", status: nil)
        }
        let synced = messages
        var replaced: Set<String> = []
        let incoming = store.events.filter { $0.kind == "sms" }.map {
            MessageRow(id: $0.id, number: $0.sender, body: $0.body, date: $0.date, incoming: true, status: nil)
        }
        let outgoing = (store.outgoingSMS ?? []).map {
            MessageRow(id: $0.id, number: $0.number, body: $0.body, date: $0.date, incoming: false, status: $0.status)
        }
        for message in incoming + outgoing {
            if let duplicate = synced.filter({
                !replaced.contains($0.id) && $0.incoming == message.incoming && $0.body == message.body
                    && key($0.number) == key(message.number) && abs($0.date.timeIntervalSince(message.date)) < 60
            }).min(by: { abs($0.date.timeIntervalSince(message.date)) < abs($1.date.timeIntervalSince(message.date)) }) {
                replaced.insert(duplicate.id)
            }
            messages.append(message)
        }
        let ordered = messages.filter { !replaced.contains($0.id) }.sorted { $0.date < $1.date }
        return Dictionary(grouping: ordered, by: { key($0.number) }).map { id, rows in
            Self(id: id, number: rows.last?.number ?? id, messages: rows)
        }.sorted { ($0.messages.last?.date ?? .distantPast) > ($1.messages.last?.date ?? .distantPast) }
    }

    func name(in store: RelayStore) -> String {
        let name = store.contacts.first { Self.key($0.number) == id }?.name
        return (name?.isEmpty == false ? name : nil) ?? (number.isEmpty ? "Unknown sender" : number)
    }

    func unread(in store: RelayStore) -> Int {
        let lastRead = store.smsRead?[id] ?? .distantPast
        return messages.count(where: { $0.incoming && $0.date > lastRead })
    }
}

struct MessageRow: Identifiable {
    let id: String
    let number: String
    let body: String
    let date: Date
    let incoming: Bool
    let status: String?
}

struct MessagesView: View {
    let relay: Relay
    @Binding var query: String
    let onCompose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var unreadOnly = false
    @State private var editing = false
    @State private var selected = Set<String>()

    private var threads: [MessageThread] {
        MessageThread.list(relay.store).filter { thread in
            (!unreadOnly || thread.unread(in: relay.store) > 0)
                && (query.isEmpty || thread.name(in: relay.store).localizedCaseInsensitiveContains(query)
                    || thread.number.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(spacing: 9) {
            heading
            BridgeSearchField(text: $query).padding(.horizontal, 16)
            if threads.isEmpty {
                ContentUnavailableView {
                    Label(query.isEmpty ? (unreadOnly ? "No Unread Messages" : "No Messages") : "No Results",
                          systemImage: "bubble.left")
                } description: {
                    if query.isEmpty && !unreadOnly {
                        Text("Texts from your Android phone appear here.")
                    }
                } actions: {
                    if query.isEmpty && !unreadOnly && relay.connected {
                        Button("Sync Android history", systemImage: "arrow.clockwise", action: relay.syncHistory)
                            .buttonStyle(.bordered)
                            .disabled(relay.syncingHistory || relay.syncing)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(threads) { thread in
                    destination(thread)
                        .listRowInsets(EdgeInsets(top: 0, leading: 27, bottom: 0, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            if let status = relay.smsResult {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
        }
    }

    private var heading: some View {
        BridgeColumnHeading(title: "Messages")
            .frame(height: 44)
            .overlay(alignment: .leading) {
                Button(editing ? "Done" : "Edit") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        editing.toggle()
                        if !editing { selected.removeAll() }
                    }
                }
                .font(.subheadline)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background { BridgeGlass() }
                .buttonStyle(.plain)
                .foregroundStyle(BridgePalette.accent(scheme))
            }
            .overlay(alignment: .trailing) {
                HStack(spacing: 0) {
                    Menu {
                        Picker("Filter messages", selection: $unreadOnly) {
                            Text("All Messages").tag(false)
                            Text("Unread").tag(true)
                        }
                        Divider()
                        Button("Sync Android history", systemImage: "arrow.clockwise", action: relay.syncHistory)
                            .disabled(!relay.connected || relay.syncing || relay.syncingHistory)
                        if editing {
                            Button("Mark Selected as Read", systemImage: "envelope.open") {
                                markRead(threads.filter { selected.contains($0.id) })
                            }
                            .disabled(selected.isEmpty)
                        } else {
                            Button("Mark All as Read", systemImage: "envelope.open") {
                                markRead(MessageThread.list(relay.store))
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.body.weight(.medium))
                            .frame(width: 49, height: 44)
                    }
                    .accessibilityLabel("Message options")
                    Button("Compose SMS", systemImage: "square.and.pencil", action: onCompose)
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .frame(width: 50, height: 44)
                        .buttonStyle(.plain)
                }
                .foregroundStyle(BridgePalette.accent(scheme))
                .background { BridgeGlass() }
            }
            .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func destination(_ thread: MessageThread) -> some View {
        if editing {
            Button {
                if !selected.insert(thread.id).inserted { selected.remove(thread.id) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: selected.contains(thread.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(BridgePalette.accent(scheme))
                        .accessibilityHidden(true)
                    row(thread)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected.contains(thread.id) ? .isSelected : [])
        } else {
            NavigationLink {
                ConversationView(relay: relay, key: thread.id, number: thread.number)
            } label: {
                row(thread)
            }
            .buttonStyle(.plain)
        }
    }

    private func row(_ thread: MessageThread) -> some View {
        let unread = thread.unread(in: relay.store)
        let draft = relay.store.drafts?[thread.id]
        let name = thread.name(in: relay.store)
        return HStack(spacing: 11) {
            BridgeAvatar(name: name == thread.number || thread.number.isEmpty ? "" : name,
                         data: relay.store.contactPhotos?[thread.id], diameter: 45)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(name).font(.headline).lineLimit(1)
                    if unread > 0 {
                        Text("\(unread)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .foregroundStyle(BridgePalette.accent(scheme))
                            .background { Capsule().fill(BridgePalette.selection(scheme)) }
                            .accessibilityLabel("\(unread) unread")
                    }
                    Spacer(minLength: 0)
                    if let last = thread.messages.last { BridgeSmallDate(date: last.date) }
                }
                if let draft {
                    Text("Draft: \(draft)").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                } else if let last = thread.messages.last {
                    Text(last.body).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 12)
        .frame(minHeight: 81)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle().fill(BridgePalette.line(scheme)).frame(height: 0.65).padding(.leading, 56)
                .accessibilityHidden(true)
        }
    }

    private func markRead(_ threads: [MessageThread]) {
        for thread in threads {
            if let date = thread.messages.last(where: { $0.incoming })?.date {
                relay.markRead(thread.id, through: date)
            }
        }
        selected.removeAll()
        editing = false
    }
}

struct ConversationView: View {
    let relay: Relay
    let key: String
    let number: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var draft = ""
    @State private var subscription: Int?
    @State private var showError = false
    @State private var showContact = false

    private var canReply: Bool {
        key.range(of: #"^\+?[0-9]{3,20}$"#, options: .regularExpression) != nil
    }

    var body: some View {
        let thread = MessageThread.list(relay.store).first { $0.id == key } ?? MessageThread(id: key, number: number)
        let newest = thread.messages.last(where: { $0.incoming })?.date
        let headings = dateHeadings(thread.messages)

        VStack(spacing: 0) {
            contactHeader(thread)
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(thread.messages) { message in
                        if headings.contains(message.id) {
                            Text(message.date, format: .dateTime.month().day().hour().minute())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 2)
                        }
                        bubble(message)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            if canReply { composer }
        }
        .background { BridgeCanvas() }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showContact) { contactSheet(thread) }
        .onAppear {
            draft = relay.store.drafts?[key] ?? ""
            subscription = relay.store.conversationSIM?[key]
            if let newest { relay.markRead(key, through: newest) }
        }
        .onChange(of: newest) { _, date in if let date { relay.markRead(key, through: date) } }
        .onChange(of: draft) { _, _ in relay.saveDraft(key, body: draft, subscription: subscription) }
        .onChange(of: subscription) { _, _ in relay.saveDraft(key, body: draft, subscription: subscription) }
        .alert("Couldn’t send SMS", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your Android connection, SIM and message length.")
        }
    }

    private func contactHeader(_ thread: MessageThread) -> some View {
        VStack(spacing: -4) {
            BridgeAvatar(name: thread.name(in: relay.store) == number ? "" : thread.name(in: relay.store),
                         data: relay.store.contactPhotos?[key], diameter: 55)
            Button {
                showContact = true
            } label: {
                HStack(spacing: 5) {
                    Text(thread.name(in: relay.store)).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background { BridgeGlass() }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Show contact details")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 66)
        .overlay(alignment: .topLeading) {
            Button("Back", systemImage: "chevron.backward") { dismiss() }
                .labelStyle(.iconOnly)
                .font(.title3.weight(.semibold))
                .frame(width: 44, height: 44)
                .buttonStyle(.plain)
                .background { BridgeGlass() }
                .padding(.leading, 16)
        }
        .padding(.bottom, 14)
        .background {
            LinearGradient(colors: [scheme == .dark ? .black.opacity(0.8) : .white.opacity(0.8), .clear],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        }
    }

    private func bubble(_ message: MessageRow) -> some View {
        VStack(alignment: message.incoming ? .leading : .trailing, spacing: 3) {
            Text(message.body)
                .textSelection(.enabled)
                .font(.body)
                .foregroundStyle(message.incoming ? Color.primary : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background {
                    let shape = UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: message.incoming ? 5 : 18,
                                                       bottomTrailingRadius: message.incoming ? 18 : 5, topTrailingRadius: 18)
                    if message.incoming {
                        shape.fill(BridgePalette.panel(scheme))
                    } else {
                        shape.fill(LinearGradient(colors: [BridgePalette.blue, BridgePalette.violet],
                                                  startPoint: .leading, endPoint: .trailing))
                    }
                }
            if let status = message.status {
                Text(status).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(message.incoming ? .trailing : .leading, 60)
        .frame(maxWidth: .infinity, alignment: message.incoming ? .leading : .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(message.date, format: .dateTime.month().day().hour().minute()))
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                if !relay.sims.isEmpty { SIMPicker(sims: relay.sims, selection: $subscription) }
                Button("Copy number", systemImage: "doc.on.doc") { UIPasteboard.general.string = number }
                if relay.canDial {
                    Button("Call", systemImage: "phone.fill") { _ = relay.dial(number) }
                        .disabled(relay.activeCall != nil || relay.ringingCall != nil || relay.pendingAnswer != nil)
                }
            } label: {
                Image(systemName: "plus")
                    .font(.title3)
                    .frame(width: 40, height: 40)
                    .background { BridgeGlass() }
            }
            .accessibilityLabel("Conversation options")

            HStack(spacing: 8) {
                TextField("Text Message · SMS", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .multilineTextAlignment(draft.isEmpty ? .trailing : .leading)
                    .padding(.vertical, 8)
                if !draft.isEmpty {
                    Button("Send", systemImage: "arrow.up.circle.fill") {
                        if relay.sendSMS(to: key, body: draft, subscription: subscription) {
                            draft = ""
                        } else {
                            showError = true
                        }
                    }
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .disabled(!relay.connected || !relay.canSendSMS || relay.pendingSMS != nil)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background { BridgeGlass() }
        }
        .padding(.horizontal, 12)
        .padding(.top, 7)
        .padding(.bottom, 6)
    }

    private func contactSheet(_ thread: MessageThread) -> some View {
        NavigationStack {
            Form {
                Section {
                    BridgeAvatar(name: thread.name(in: relay.store),
                                 data: relay.store.contactPhotos?[key], diameter: 72)
                        .frame(maxWidth: .infinity)
                    if !number.isEmpty { LabeledContent("Phone number", value: number).textSelection(.enabled) }
                }
                if relay.store.contacts.contains(where: { MessageThread.key($0.number) == key }) {
                    Section {
                        if relay.store.contactPhotos?[key] == nil {
                            Button("Load Android contact photo", systemImage: "person.crop.circle") {
                                relay.requestContactPhoto(key)
                            }
                            .disabled(!relay.connected)
                        }
                        if let result = relay.photoResult { Text(result).font(.footnote) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { BridgeCanvas() }
            .navigationTitle(thread.name(in: relay.store))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { showContact = false } }
            }
        }
    }

    private func dateHeadings(_ messages: [MessageRow]) -> Set<String> {
        var dates = Set<String>()
        var previous: Date?
        for message in messages {
            if previous.map({ message.date.timeIntervalSince($0) >= 1_800 }) ?? true {
                dates.insert(message.id)
            }
            previous = message.date
        }
        return dates
    }
}

struct SIMPicker: View {
    let sims: [SIM]
    @Binding var selection: Int?

    var body: some View {
        Picker("SIM", selection: $selection) {
            Text("Android default").tag(nil as Int?)
            ForEach(sims) { sim in Text(sim.title).tag(Optional(sim.id)) }
            if let selection, !sims.contains(where: { $0.id == selection }) {
                Text("SIM unavailable").tag(Optional(selection))
            }
        }
    }
}
