import SwiftUI

struct PhotoView: View {
    let model: ChatModel
    let photo: Photo
    let full: Bool

    var body: some View {
        if let data = photo.data, let image = UIImage(data: data) {
            let picture = Image(uiImage: image).resizable().scaledToFit()
            if full {
                picture.accessibilityLabel("picture")
            } else {
                Button { model.showImage(photo.id) } label: { picture }
                    .accessibilityLabel("openImage")
            }
        } else if photo.error != nil || photo.data != nil {
            if full && photo.error == .network {
                Text("originalOffline").multilineTextAlignment(.center)
            }
            RetryView(error: photo.error ?? .server) {
                Task { await model.loadImage(photo, full: full) }
            }
        } else {
            ProgressView("loading")
        }
    }
}

struct ImageView: View {
    let model: ChatModel
    let photo: Photo
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @GestureState private var scale: CGFloat = 1

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let factor = min(5, max(1, zoom * scale))
                ScrollView([.horizontal, .vertical]) {
                    PhotoView(model: model, photo: photo, full: true)
                        .frame(width: geo.size.width * factor, height: geo.size.height * factor)
                }
                .simultaneousGesture(MagnifyGesture()
                    .updating($scale) { value, state, _ in state = value.magnification }
                    .onEnded { value in zoom = min(5, max(1, zoom * value.magnification)) }
                )
            }
            .navigationTitle("picture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("close", systemImage: "xmark") { dismiss() }
            }
        }
    }
}
