import SwiftUI
import SwiftData
import Photos

struct PhotoMenuSheet: View {
    let photo: DumpPhoto           // the DumpPhoto model
    let isDumpContext: Bool
    var isDuplicate: Bool = false
    var onRecycle: (() -> Void)? = nil   // dump photos only
    var onToggleStar: () -> Void = {}
    var onLightbox: () -> Void = {}
    var onCrop: () -> Void = {}
    var onSaveToPhotos: () -> Void = {}
    var onDismissDuplicate: () -> Void = {}
    var onRescan: () -> Void = {}
    var onRemove: () -> Void = {}     // remove from dump OR delete from pool
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    private let gold = Color(red: 200/255, green: 169/255, blue: 110/255)

    var body: some View {
        ZStack {
            Color(white: 0.08).ignoresSafeArea()
            VStack(spacing: 0) {
                // Handle
                Capsule()
                    .fill(Color.white.opacity(0.2))
                    .frame(width: 36, height: 4)
                    .padding(.top, 12)
                    .padding(.bottom, 16)

                // Items
                if isDumpContext, let onRecycle {
                    menuItem(icon: "arrow.triangle.2.circlepath", label: "♻️ Recycle", tint: .white) {
                        onRecycle(); dismiss()
                    }
                    Divider().background(Color.white.opacity(0.07))
                }
                menuItem(icon: photo.starred ? "star.slash" : "star", label: photo.starred ? "Unfavorite" : "Favorite", tint: .white) {
                    onToggleStar(); dismiss()
                }
                Divider().background(Color.white.opacity(0.07))
                menuItem(icon: "arrow.up.left.and.arrow.down.right", label: "Lightbox", tint: .white) {
                    onLightbox(); dismiss()
                }
                Divider().background(Color.white.opacity(0.07))
                menuItem(icon: "crop", label: "Crop", tint: .white) {
                    onCrop(); dismiss()
                }
                Divider().background(Color.white.opacity(0.07))
                menuItem(icon: "square.and.arrow.down", label: "Save to Photos", tint: .white) {
                    onSaveToPhotos(); dismiss()
                }
                if isDuplicate {
                    Divider().background(Color.white.opacity(0.07))
                    menuItem(icon: "checkmark.circle", label: "Not a duplicate", tint: .white) {
                        onDismissDuplicate(); dismiss()
                    }
                }
                Divider().background(Color.white.opacity(0.07))
                menuItem(icon: "sparkles", label: "Rescan AI Labels", tint: .white) {
                    onRescan(); dismiss()
                }
                Divider().background(Color.white.opacity(0.07))
                // Destructive
                Button {
                    // Removing from a dump keeps the photo; deleting it asks first.
                    guard isDumpContext else { confirmDelete = true; return }
                    HapticManager.shared.playRemove()
                    onRemove(); dismiss()
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: isDumpContext ? "minus.circle" : "trash")
                            .font(.system(size: 15))
                            .foregroundColor(.red)
                            .frame(width: 22)
                        Text(isDumpContext ? "Remove from Dump" : "Delete Photo")
                            .font(.system(size: 15))
                            .foregroundColor(.red)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
                Spacer()
            }
        }
        .presentationDetents([.height((isDuplicate ? 378 : 330) + (isDumpContext && onRecycle != nil ? 50 : 0))])
        .presentationDragIndicator(.hidden)
        .preferredColorScheme(.dark)
        .alert("Delete this photo?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                HapticManager.shared.playRemove()
                dismiss(); onRemove()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes it from Dumpstr and can't be undone. Your Photos library is not touched.")
        }
    }

    private func menuItem(icon: String, label: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundColor(tint)
                    .frame(width: 22)
                Text(label)
                    .font(.system(size: 15))
                    .foregroundColor(.white)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }
}
