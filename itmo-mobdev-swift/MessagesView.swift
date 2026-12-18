import SwiftUI

struct MessagesView: View {
    let model: ChatModel
    @Bindable var room: Room
    @State private var retryID: UUID?
    @State private var editing: Outgoing?
    @State private var editedText = ""
    @State private var visible = Set<Int>()
    @State private var reachedEnd = false

    private var conversation: some View {
        ScrollViewReader { proxy in
            history
                .task(id: room.position) {
                    guard let id = room.position, id != visible.max() else { return }
                    await Task.yield()
                    if !Task.isCancelled { proxy.scrollTo(id, anchor: .bottom) }
                }
                .onChange(of: room.messages.first?.id) { old, new in
                    if let old, let new, new < old { proxy.scrollTo(old, anchor: .top) }
                }
                .onChange(of: room.messages.last?.id) {
                    if room.atBottom { proxy.scrollTo(-1, anchor: .bottom) }
                }
                .onChange(of: room.queue) {
                    if room.atBottom { proxy.scrollTo(-1, anchor: .bottom) }
                }
                .onScrollGeometryChange(for: CGSize.self) { $0.containerSize } action: { _, _ in
                    if let id = room.position { proxy.scrollTo(id, anchor: .bottom) }
                }
                .overlay(alignment: .bottom) {
                    if !room.atBottom && room.saved.unread > 0 {
                        Button("newMessages", systemImage: "arrow.down") {
                            room.atBottom = true
                            room.position = -1
                            proxy.scrollTo(-1, anchor: .bottom)
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(6)
                    }
                }
        }
    }

    var body: some View {
        conversation
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button {
                model.toggleMute(room)
            } label: {
                Image(systemName: room.saved.muted ? "bell.slash.fill" : "bell")
            }
            .accessibilityLabel(room.saved.muted ? LocalizedStringKey("unmute") : "mute")
            Button("refresh", systemImage: "arrow.clockwise") {
                Task { await model.load(room) }
            }
            .disabled(room.loading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let error = room.error, !room.failedPage {
                    RetryView(error: error, cached: room.loaded) { Task { await model.load(room) } }
                }
                editor
            }
            .background(.bar)
        }
        .alert("retryTitle", isPresented: Binding(get: { retryID != nil }, set: { if !$0 { retryID = nil } }),
               presenting: retryID) { id in
            Button("retry") { model.retry(room, id: id) }
            Button("cancel", role: .cancel) {}
        } message: { _ in
            Text("retryWarning")
        }
        .sheet(item: $editing) { item in
            NavigationStack {
                TextEditor(text: $editedText)
                    .accessibilityLabel("message")
                    .padding()
                    .navigationTitle("editQueued")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("cancel") { editing = nil }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("save") {
                                model.edit(room, id: item.id, text: editedText)
                                editing = nil
                            }
                            .disabled(editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
        }
        .onChange(of: editing?.id) {
            room.editing = editing?.id
            if editing == nil { Task { await model.drain(room) } }
        }
        .onDisappear { room.editing = nil }
        .onChange(of: room.saved.unread) { readIfVisible() }
        .onChange(of: model.active) { readIfVisible() }
        .onChange(of: model.photo?.id) { readIfVisible() }
    }

    private func readIfVisible() {
        if reachedEnd { model.markRead(room) }
    }

    private var history: some View {
        ScrollView {
            VStack(spacing: 12) {
                if room.loading && (!room.loaded || room.failedPage) {
                    ProgressView("loading")
                } else if let error = room.error, room.failedPage {
                    RetryView(error: error, cached: room.loaded) { Task { await model.load(room, older: true) } }
                } else if !room.loaded && room.error != nil {
                    Text("notLoaded").foregroundStyle(.secondary)
                } else if room.loaded && room.messages.isEmpty {
                    Text("noMessages").foregroundStyle(.secondary)
                } else if room.more && room.loaded {
                    Button("older") { Task { await model.load(room, older: true) } }
                }
                LazyVStack(spacing: 12) {
                    ForEach(room.messages) { message in
                        bubble(message).id(message.id)
                            .onScrollVisibilityChange(threshold: 0.4) { shown in
                                if shown { visible.insert(message.id) }
                                else { visible.remove(message.id) }
                            }
                            .onDisappear { visible.remove(message.id) }
                    }
                    ForEach(room.queue) { item in pending(item) }
                }
                Color.clear.frame(height: 1).id(-1)
                    .onScrollVisibilityChange { shown in
                        reachedEnd = shown
                        if shown {
                            room.atBottom = true
                            room.position = -1
                            model.markRead(room)
                        }
                    }
            }
            .padding(.horizontal)
        }
        .onScrollPhaseChange { old, phase in
            if phase == .interacting { room.atBottom = false }
            if phase == .idle && (old == .interacting || old == .decelerating) {
                room.atBottom = reachedEnd
                room.position = reachedEnd ? -1 : visible.max()
                readIfVisible()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.load(room) }
    }

    private func bubble(_ message: Message) -> some View {
        let mine = message.from == model.account?.name
        return VStack(alignment: .leading, spacing: 4) {
            Text(message.from).font(.caption.bold()).foregroundStyle(.secondary)
            if let text = message.data.Text?.text {
                Text(text).textSelection(.enabled)
            }
            if let link = message.data.Image?.link, let photo = model.thumbnails[link] {
                PhotoView(model: model, photo: photo, full: false)
                    .frame(width: 180, height: 140)
            }
            if mine { Text("sent").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(10)
        .background(mine ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    private func pending(_ item: Outgoing) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(item.text)
            switch item.status {
            case .queued:
                Text("queued").font(.caption).foregroundStyle(.secondary)
                Button("editQueued") {
                    editedText = item.text
                    editing = item
                }
                Button("cancel", role: .destructive) { model.remove(room, id: item.id) }
            case .sending:
                ProgressView("sending")
            case .unconfirmed, .rejected:
                Text(item.status == .rejected ? LocalizedStringKey("rejected") : "unconfirmed").foregroundStyle(.red)
                Button("retry") {
                    if item.status == .unconfirmed { retryID = item.id }
                    else { model.retry(room, id: item.id) }
                }
                Button("edit") { model.remove(room, id: item.id, toEditor: true) }
                Button("remove", role: .destructive) { model.remove(room, id: item.id) }
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var editor: some View {
        HStack(alignment: .bottom) {
            TextField("message", text: Binding(get: { room.saved.draft }, set: { value in
                room.saved.draft = value
                model.save(room)
            }), axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
            Button("send", systemImage: "arrow.up.circle.fill") {
                model.enqueue(room)
            }
            .labelStyle(.iconOnly)
            .font(.title)
            .disabled(room.saved.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(8)
    }
}
