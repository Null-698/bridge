import SwiftUI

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
    @State private var query = ""

    var body: some View {
        let threads = MessageThread.list(relay.store).filter {
            query.isEmpty || $0.name(in: relay.store).localizedCaseInsensitiveContains(query)
                || $0.number.localizedCaseInsensitiveContains(query)
        }
        List(threads) { thread in
            NavigationLink {
                ConversationView(relay: relay, key: thread.id, number: thread.number)
            } label: {
                VStack(alignment: .leading) {
                    let unread = thread.unread(in: relay.store)
                    HStack {
                        Text(thread.name(in: relay.store)).font(.headline)
                        Spacer()
                        if unread > 0 { Text("\(unread) unread").font(.caption).foregroundStyle(.tint) }
                    }
                    if let draft = relay.store.drafts?[thread.id] {
                        Text("Draft: \(draft)").lineLimit(1)
                    } else if let last = thread.messages.last {
                        Text(last.body).lineLimit(1).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .overlay {
            if threads.isEmpty { ContentUnavailableView("No messages", systemImage: "message") }
        }
        .searchable(text: $query, prompt: "Name or number")
        .navigationTitle("SMS conversations")
    }
}

struct ConversationView: View {
    let relay: Relay
    let key: String
    let number: String
    @State private var draft = ""
    @State private var subscription: Int?
    @State private var showError = false

    var body: some View {
        let thread = MessageThread.list(relay.store).first { $0.id == key } ?? MessageThread(id: key, number: number)
        let newest = thread.messages.last(where: { $0.incoming })?.date
        List {
            if relay.store.contacts.contains(where: { MessageThread.key($0.number) == key }) {
                Section {
                    if let data = relay.store.contactPhotos?[key], let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 52, height: 52).clipShape(Circle())
                            .accessibilityLabel("Contact photo")
                    } else if relay.connected {
                        Button("Load Android contact photo", systemImage: "person.crop.circle") { relay.requestContactPhoto(key) }
                        if let result = relay.photoResult { Text(result).font(.footnote) }
                    }
                }
            }
            ForEach(thread.messages) { message in
                VStack(alignment: .leading, spacing: 3) {
                    Text(message.body).textSelection(.enabled)
                    HStack {
                        Text(message.incoming ? "Received" : (message.status ?? "Sent"))
                        Text(message.date, format: .dateTime.month().day().hour().minute())
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: message.incoming ? .leading : .trailing)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if key.range(of: #"^\+?[0-9]{3,20}$"#, options: .regularExpression) != nil {
                VStack {
                    if !relay.sims.isEmpty { SIMPicker(sims: relay.sims, selection: $subscription) }
                    HStack {
                        TextField("Message", text: $draft, axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.roundedBorder)
                        Button("Send", systemImage: "arrow.up.circle.fill") {
                            if relay.sendSMS(to: key, body: draft, subscription: subscription) {
                                draft = ""
                            } else {
                                showError = true
                            }
                        }
                        .labelStyle(.iconOnly)
                        .font(.title2)
                        .disabled(draft.isEmpty || !relay.connected || !relay.canSendSMS || relay.pendingSMS != nil)
                    }
                }
                .padding()
                .background(.regularMaterial)
            }
        }
        .navigationTitle(thread.name(in: relay.store))
        .navigationBarTitleDisplayMode(.inline)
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
