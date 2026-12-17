import SwiftUI

struct MessagesView: View {
    let model: ChatModel
    @Bindable var room: Room
    @State private var confirmRetry = false
    @State private var visible = Set<Int>()

    var body: some View {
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
                .onScrollGeometryChange(for: CGSize.self) { $0.containerSize } action: { _, _ in
                    if let id = room.position { proxy.scrollTo(id, anchor: .bottom) }
                }
        }
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("refresh", systemImage: "arrow.clockwise") {
                Task {
                    await model.load(room)
                    if room.error == nil { room.position = room.messages.last?.id }
                }
            }
            .disabled(room.loading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let error = room.error, !room.failedPage {
                    RetryView(error: error) { Task { await model.load(room) } }
                }
                editor
            }
            .background(.bar)
        }
        .alert("retryTitle", isPresented: $confirmRetry) {
            Button("retry") { Task { await model.send(room, retry: true) } }
            Button("cancel", role: .cancel) {}
        } message: {
            Text("retryWarning")
        }
    }

    private var history: some View {
        ScrollView {
            VStack(spacing: 12) {
                if room.loading {
                    ProgressView("loading")
                } else if let error = room.error, room.failedPage {
                    RetryView(error: error) { Task { await model.load(room, older: true) } }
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
                    if let text = room.draft.pending {
                        pending(text).id(-1)
                    }
                }
            }
            .padding(.horizontal)
        }
        .onScrollPhaseChange { old, phase in
            if phase == .idle && (old == .interacting || old == .decelerating), let last = visible.max() {
                room.position = last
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

    private func pending(_ text: String) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(text)
            if room.sending {
                ProgressView("sending")
            } else {
                Text("unconfirmed").foregroundStyle(.red)
                if let error = room.sendError { Text(error.title).font(.caption) }
                Button("retry") { confirmRetry = true }
                Button("edit") { room.editPending() }
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var editor: some View {
        HStack(alignment: .bottom) {
            TextField("message", text: $room.draft.text, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
            Button("send", systemImage: "arrow.up.circle.fill") {
                Task { await model.send(room) }
            }
            .labelStyle(.iconOnly)
            .font(.title)
            .disabled(room.draft.pending != nil || room.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(8)
    }
}
