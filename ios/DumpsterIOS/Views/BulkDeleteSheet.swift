import SwiftUI
import SwiftData

/// Removes photos from the library and from any dump that holds them, then deletes
/// Dumpstr's own copies. The Photos library is never touched.
@MainActor
func deletePoolPhotos(_ photos: [DumpPhoto], from dumps: [PhotoDump], context: ModelContext) {
    let ids = Set(photos.map(\.id))
    let paths = photos.map(\.localPath) + photos.compactMap(\.originalPath)
    for dump in dumps where dump.photoIDs.contains(where: ids.contains) {
        dump.photoIDs.removeAll(where: ids.contains)
    }
    photos.forEach(context.delete)
    // Files go only once the records are really gone.
    guard (try? context.save()) != nil else { return }
    paths.forEach(PhotoStorageManager.shared.deleteImage(relativePath:))
}

/// "Select to Delete": pick many pool photos, confirm, delete (mirrors web PhotoPool delete mode).
struct BulkDeleteSheet: View {
    let photos: [DumpPhoto]
    let dumps: [PhotoDump]

    @EnvironmentObject var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var confirm = false

    private var noun: String { "photo\(selected.count == 1 ? "" : "s")" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("DELETE PHOTOS")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(2.5)
                    .foregroundColor(.red)
                Text("Tap photos to select for deletion")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)
                Text("\(selected.count) selected · Tap to select/deselect · Confirm to delete permanently")
                    .font(.system(size: 13)).italic()
                    .foregroundColor(.white.opacity(0.55))
                HStack {
                    Button("Cancel") { dismiss() }
                    Spacer()
                    Button(selected.count == photos.count ? "Select None" : "Select All") {
                        selected = selected.count == photos.count ? [] : Set(photos.map(\.id))
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.7))
                .padding(.vertical, 8)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(photos) { tile($0) }
                }
            }
            .padding(16)
        }
        .background(Color(white: 0.06).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if !selected.isEmpty {
                Button { confirm = true } label: {
                    Label("Delete (\(selected.count))", systemImage: "trash")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 13)
                        .background(Color.red)
                        .clipShape(Capsule())
                }
                .padding(.bottom, 8)
            }
        }
        .preferredColorScheme(.dark)
        .alert("Delete \(selected.count) \(noun)?", isPresented: $confirm) {
            Button("Delete", role: .destructive) {
                let doomed = photos.filter { selected.contains($0.id) }
                let message = "Deleted \(selected.count) \(noun)"
                HapticManager.shared.playRemove()
                dismiss()
                deletePoolPhotos(doomed, from: dumps, context: modelContext)
                appState.showStatus(message, duration: 3)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes them from Dumpstr and can't be undone. Your Photos library is not touched.")
        }
    }

    private func tile(_ photo: DumpPhoto) -> some View {
        let on = selected.contains(photo.id)
        return Button {
            HapticManager.shared.playTick()
            if on { selected.remove(photo.id) } else { selected.insert(photo.id) }
        } label: {
            Color.white.opacity(0.08)
                .aspectRatio(4.0 / 5.0, contentMode: .fit)
                .overlay {
                    if let img = PhotoStorageManager.shared.thumbnail(relativePath: photo.localPath, maxPixel: 400) {
                        Image(uiImage: img).resizable().scaledToFill()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.red, lineWidth: on ? 3 : 0))
                .overlay(alignment: .topTrailing) {
                    if on {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.white, .red)
                            .padding(6)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(photo.labels.first ?? "Photo")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
