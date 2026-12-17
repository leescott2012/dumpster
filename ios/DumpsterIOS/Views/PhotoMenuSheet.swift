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
    @State private var showFind = false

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
                menuItem(icon: "crop", label: "Crop & Filters", tint: .white) {
                    onCrop(); dismiss()
                }
                Divider().background(Color.white.opacity(0.07))
                menuItem(icon: "square.and.arrow.down", label: "Save to Photos", tint: .white) {
                    onSaveToPhotos(); dismiss()
                }
                Divider().background(Color.white.opacity(0.07))
                menuItem(icon: "magnifyingglass", label: "Find in Photos", tint: .white) {
                    showFind = true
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
        .presentationDetents([.height((isDuplicate ? 428 : 380) + (isDumpContext && onRecycle != nil ? 50 : 0))])
        .presentationDragIndicator(.hidden)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showFind) { FindOriginalSheet(photo: photo, accent: gold) }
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

/// "Find in Photos" (port of web FindOriginalSheet.tsx). iOS offers no way to open one
/// specific photo in the Photos app, so show when/where it was taken and open Photos.
/// Reads only metadata saved at import: no photo-library permission needed.
private struct FindOriginalSheet: View {
    let photo: DumpPhoto
    let accent: Color
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var copied: String?

    private var taken: Date? { photo.localTakenAt }

    /// YYYY-MM-DD, for the Google Photos search link and the copy button.
    private var isoDay: String? {
        taken.map { date in
            let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Find in Photos")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                Text("To use the original full-resolution file, open it from your device's photo library:")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.6))

                VStack(alignment: .leading, spacing: 12) {
                    if let taken {
                        field("TAKEN", taken.formatted(.dateTime.weekday(.abbreviated).month(.wide).day().year().hour().minute()))
                    }
                    if let lat = photo.lat, let lng = photo.lng {
                        let coords = String(format: "%.4f°, %.4f°", lat, lng)
                        field("LOCATION", photo.placeName.flatMap { $0.isEmpty ? nil : "\($0)\n\(coords)" } ?? coords)
                    }
                    if taken == nil && photo.lat == nil {
                        Text("This photo has no embedded date or location (likely a screenshot or edited image), so we can't pinpoint it. Try sorting your library around when you uploaded it.")
                            .font(.system(size: 13))
                            .foregroundColor(.white.opacity(0.55))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
                .padding(.bottom, 6)

                action("Open Apple Photos", primary: true) { open("photos-redirect://") }
                action(isoDay == nil ? "Open Google Photos" : "Search Google Photos by date") {
                    open("https://photos.google.com/" + (isoDay.map { "search/\($0)" } ?? ""))
                }
                if let isoDay {
                    action(copied ?? "Copy date to search") {
                        UIPasteboard.general.string = isoDay
                        copied = "Copied \(isoDay) — search it in Photos"
                    }
                }
                if let lat = photo.lat, let lng = photo.lng {
                    action("View location on map") { open("https://maps.apple.com/?ll=\(lat),\(lng)") }
                }
                Button("Close") { dismiss() }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .padding(20)
        }
        .background(Color(white: 0.06).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { openURL(url) }
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .bold))
                .tracking(1)
                .foregroundColor(.white.opacity(0.5))
            Text(value)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
        }
    }

    private func action(_ title: String, primary: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(primary ? .black : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(RoundedRectangle(cornerRadius: 12).fill(primary ? accent : Color.white.opacity(0.08)))
        }
    }
}
