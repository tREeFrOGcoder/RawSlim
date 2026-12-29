import RawSlimCore
import SwiftUI
import UIKit

struct ContentView: View {
    let runner: Runner
    @State private var asksBeforeDeleting = false

    var body: some View {
        NavigationStack {
            List {
                switch runner.phase {
                case .needsAccess: access
                case .scanning: scanning
                case .ready, .converting, .deleting:
                    if runner.photos.isEmpty, runner.entries.isEmpty { nothingToDo } else {
                        summary
                        convert
                        deleteOriginals
                        if !runner.failures.isEmpty { problems }
                    }
                }
                about
            }
            .navigationTitle("RawSlim")
        }
    }

    // MARK: - Before the start

    private var access: some View {
        Section {
            Text("RawSlim needs full access to your photos to put each copy next to its original and into the same albums. Everything stays on this iPhone.")
            Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
        }
    }

    private var scanning: some View {
        Section {
            ProgressView(value: Double(runner.scanned), total: Double(max(runner.scanTotal, 1))) { Text("Looking for RAW photos…") }
        }
    }

    private var nothingToDo: some View {
        Section {
            ContentUnavailableView("No RAW photos", systemImage: "camera.aperture",
                                   description: Text("Photos taken with RAW turned on in the Camera app show up here, and so do DNG files from other apps and cameras."))
        } footer: { hiddenPhotosNote }
    }

    // MARK: - Work

    private var summary: some View {
        let converted = runner.converted
        return Section {
            row("RAW photos", count: runner.photos.count, bytes: runner.photos.reduce(0) { $0 + $1.bytes })
            row("Converted and checked", count: converted.count, bytes: converted.reduce(0) { $0 + $1.copyBytes })
            if let notice = runner.notice { text(for: notice).foregroundStyle(.orange) }
        } footer: { hiddenPhotosNote }
    }

    @ViewBuilder private var hiddenPhotosNote: some View {
        if !runner.foundHiddenPhotos {
            Text("Hidden photos are not included. To include them, turn off Use Face ID in Settings → Apps → Photos → Albums and come back. You can turn it on again when you are done.")
        }
    }

    private var convert: some View {
        let waiting = runner.waiting.count
        return Section {
            if runner.phase == .converting {
                ProgressView(value: Double(runner.queueDone), total: Double(max(runner.queueTotal, 1))) {
                    Text("\(runner.queueDone) of \(runner.queueTotal)").monospacedDigit()
                }
                Button("Pause", action: runner.pause)
            } else {
                Button("Try 20 photos first", action: runner.startTrial)
                Button(waiting == 0 ? "Convert all photos" : "Convert all ^[\(waiting) photo](inflect: true)", action: runner.startAll)
            }
        } header: { Text("1. Convert") } footer: {
            Text("Your originals stay untouched. Keep the app open and the iPhone plugged in; you can pause and continue at any time.")
        }
        .disabled(runner.phase == .deleting || (runner.phase == .ready && waiting == 0))
    }

    private var deleteOriginals: some View {
        let ready = runner.deletable
        return Section {
            Button(ready.isEmpty ? "Delete checked originals" : "Delete ^[\(ready.count) checked original](inflect: true)", role: .destructive) { asksBeforeDeleting = true }
                .confirmationDialog("Are the RAW files backed up?", isPresented: $asksBeforeDeleting, titleVisibility: .visible) {
                    Button("Yes, delete the originals", role: .destructive, action: runner.deleteOriginals)
                } message: {
                    Text("The converted copies stay. The RAW files go to Recently Deleted and are gone for good after 30 days or once you empty it, or at once if your iCloud storage is full. With iCloud Photos this happens on all your devices. Titles added on a Mac are lost. In a Shared Library everyone else loses the photo: the copy is only in your own library.")
                }
        } header: { Text("2. Free the space") } footer: {
            if ready.isEmpty { Text("Only photos that passed every check can be deleted.") } else {
                Text("Frees \(size(ready.reduce(0) { $0 + $1.originalBytes })) once you empty Recently Deleted in Photos. Only photos that passed every check are included.")
            }
        }
        .disabled(runner.phase != .ready || ready.isEmpty)
    }

    private var problems: some View {
        let byReason = Dictionary(grouping: runner.failures) { $0.reason ?? .unlike }
        return Section {
            if !runner.badCopies.isEmpty {
                Button("Remove ^[\(runner.badCopies.count) copy](inflect: true) that failed the check", action: runner.discardBadCopies).disabled(runner.phase != .ready)
            }
            ForEach(Journal.Reason.allCases.filter { byReason[$0] != nil }, id: \.self) { reason in
                let entries = byReason[reason] ?? []
                DisclosureGroup {
                    ForEach(entries, id: \.originalID) { LabeledContent($0.filename, value: details(of: $0, reason)) }
                } label: {
                    HStack {   // LabeledContent moves the number below a text of several lines
                        VStack(alignment: .leading, spacing: 2) {
                            title(of: reason)
                            advice(for: reason)?.font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(entries.count.formatted()).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if reason == .stoppedTheApp { Button("Try these photos again", action: runner.tryAgain).disabled(runner.phase != .ready) }
            }
        } header: { Text("Not converted") } footer: { Text("These originals are kept.") }
    }

    /// The App Store asks for the privacy policy to be easy to find in the app.
    private var about: some View {
        Section {
            Link("Privacy Policy", destination: URL(string: "https://github.com/tREeFrOGcoder/RawSlim/blob/main/PRIVACY.md")!)
            Link("Help and Source Code", destination: URL(string: "https://github.com/tREeFrOGcoder/RawSlim")!)
        } footer: {
            Text("RawSlim \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") is open source.")
        }
    }

    // MARK: - Pieces

    private func row(_ title: LocalizedStringKey, count: Int, bytes: Int64) -> some View {
        LabeledContent(title) { Text("\(count.formatted()) · \(size(bytes))").monospacedDigit() }
    }

    private func title(of reason: Journal.Reason) -> Text {
        switch reason {
        case .inCloud: Text("Original is in iCloud")
        case .smallPicture: Text("No large picture in the RAW file")
        case .stoppedTheApp: Text("RawSlim quit while converting")
        case .changed: Text("Changed after converting")
        case .unlike: Text("Copy differs from the original")
        case .other: Text("Could not be converted")
        }
    }

    private func advice(for reason: Journal.Reason) -> Text? {
        switch reason {
        case .inCloud: Text("To include these, choose Download and Keep Originals in Settings → Apps → Photos and wait until they have arrived. The iPhone needs room for all of them.")
        case .stoppedTheApp: Text("It happened twice, so RawSlim leaves these photos alone until you try them again.")
        case .smallPicture: Text("The copy could not look the way the camera meant it. This is common with drones, other phones and other camera apps.")
        case .changed: Text("Remove the copies and convert again, so that they include the change. Anything you changed on a copy is lost with it.")
        case .unlike: Text("Remove the copies and convert again. Anything you changed on a copy is lost with it.")
        case .other: nil
        }
    }

    private func details(of entry: Journal.Entry, _ reason: Journal.Reason) -> String {
        switch reason {
        case .inCloud, .smallPicture, .changed, .stoppedTheApp: ""
        case .unlike: entry.problems.map { String(localized: String.LocalizationValue($0)) }.formatted(.list(type: .and, width: .narrow))
        case .other: entry.problems.joined(separator: ", ")
        }
    }

    private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }

    private func text(for notice: Runner.Notice) -> Text {
        switch notice {
        case .lowSpace: Text("Stopped: less than 1.5 GB free. Delete checked originals, empty Recently Deleted, then continue.")
        case .trialReady(0, _): Text("None of these photos are converted yet. The reasons are listed below. If there are none, try again.")
        case .trialReady(let done, let total) where done < total:
            Text("Converted \(done) of \(total). Open the album “\(Runner.trialAlbum)” in Photos and swipe: each original is followed by its copy.")
        case .trialReady: Text("Done. Open the album “\(Runner.trialAlbum)” in Photos and swipe: each original is followed by its copy.")
        case .deleted(let count): Text("^[\(count) photo](inflect: true) moved to Recently Deleted.")
        case .failed(let reason): Text("Something went wrong: \(reason)")
        }
    }
}
