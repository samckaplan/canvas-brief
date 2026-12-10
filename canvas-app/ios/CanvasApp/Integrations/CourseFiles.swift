import Foundation
import Observation
import SwiftUI
#if os(macOS)
import AppKit
#endif
#if canImport(QuickLook)
import QuickLook
#endif

/// Index of file names under one user-picked folder, matched to assignments by course code + title words
/// (canvas-brief's docmatch.py, minus content reading). Names only; nothing is read or uploaded.
@MainActor @Observable
final class CourseFiles {
    static let shared = CourseFiles()
    private static let key = "courseFilesBookmark"
    private static let cap = 20_000
    private static let stop: Set<String> = ["the", "and", "for", "with", "your", "this", "that", "from", "copy", "new", "untitled",
        "part", "final", "project", "unit", "quiz", "test", "exam", "essay", "assignment", "work", "worksheet", "activity", "doc",
        "document", "file", "pdf", "draft", "chapter", "lesson", "homework", "notes", "review", "guide", "study", "practice", "page", "sheet"]

    struct Entry { let url: URL; let name: String; let hay: String }
    private(set) var entries: [Entry] = []
    private(set) var folderName: String?
    private(set) var indexing = false
    private var matches: [String: [URL]] = [:]
    private var scoped: URL?

    var hasFolder: Bool { UserDefaults.standard.data(forKey: Self.key) != nil }

    func setFolder(_ url: URL) {
        #if os(macOS)
        let opts: URL.BookmarkCreationOptions = .withSecurityScope
        #else
        let opts: URL.BookmarkCreationOptions = []
        #endif
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        UserDefaults.standard.set(try? url.bookmarkData(options: opts, includingResourceValuesForKeys: nil, relativeTo: nil), forKey: Self.key)
        Task { await refresh() }
    }

    func clear() {
        scoped?.stopAccessingSecurityScopedResource(); scoped = nil
        UserDefaults.standard.removeObject(forKey: Self.key)
        entries = []; matches = [:]; folderName = nil
    }

    func refresh() async {
        guard !indexing, let data = UserDefaults.standard.data(forKey: Self.key) else { return }
        #if os(macOS)
        let opts: URL.BookmarkResolutionOptions = .withSecurityScope
        #else
        let opts: URL.BookmarkResolutionOptions = []
        #endif
        var stale = false
        guard let root = try? URL(resolvingBookmarkData: data, options: opts, relativeTo: nil, bookmarkDataIsStale: &stale) else { return }
        // Held open for the session so tapping a chip can open files later.
        if scoped != root { scoped?.stopAccessingSecurityScopedResource(); _ = root.startAccessingSecurityScopedResource(); scoped = root }
        indexing = true
        defer { indexing = false }
        let found = await Task.detached { Self.scan(root) }.value
        entries = found; matches = [:]; folderName = root.lastPathComponent
    }

    nonisolated private static func scan(_ root: URL) -> [Entry] {
        var out: [Entry] = []
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let rel = String(url.path.dropFirst(root.path.count))
            out.append(Entry(url: url, name: url.lastPathComponent, hay: rel.lowercased()))
            if out.count >= cap { break }
        }
        return out
    }

    private static func words(_ s: String) -> [String] {
        Array(Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 && !stop.contains($0) })).prefix(12).map { $0 }
    }

    /// Up to 3 files whose path holds the course code (spaces ignored, "BIO 201" ~ "bio201") and at least one title word.
    func match(title: String, course: String) -> [Entry] {
        let key = course + "|" + title
        if let urls = matches[key] { return entries.filter { urls.contains($0.url) } }
        let code = course.lowercased().filter { $0.isLetter || $0.isNumber }
        let ws = Self.words(title)
        var scored: [(Int, Entry)] = []
        if !ws.isEmpty {
            for e in entries {
                let flat = e.hay.filter { $0.isLetter || $0.isNumber }
                if !code.isEmpty, !flat.contains(code) { continue }
                let toks = Set(e.hay.split { !$0.isLetter && !$0.isNumber }.map(String.init))
                let hits = ws.filter(toks.contains).count
                if hits >= (code.isEmpty ? 2 : 1) { scored.append((hits, e)) }
            }
        }
        let top = scored.sorted { $0.0 > $1.0 }.prefix(3).map(\.1)
        matches[key] = top.map(\.url)
        return Array(top)
    }

    func search(_ q: String) -> [Entry] {
        let ws = q.lowercased().split(separator: " ").map(String.init)
        return ws.isEmpty ? [] : Array(entries.filter { e in ws.allSatisfy { e.hay.contains($0) } }.prefix(20))
    }
}

/// Up to 3 "DOC" chips under an assignment; tap opens the file.
struct DocChips: View {
    let title: String
    let course: String
    #if !os(macOS)
    @State private var preview: URL?
    #endif

    var body: some View {
        let files = CourseFiles.shared.match(title: title, course: course)
        if !files.isEmpty {
            HStack(spacing: 6) {
                ForEach(files, id: \.url) { f in
                    Button { open(f.url) } label: {
                        HStack(spacing: 4) {
                            Text("DOC").font(.system(size: 9, weight: .bold))
                            Text(f.name).lineLimit(1)
                        }
                        .font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.borderless)
                }
            }
            #if !os(macOS)
            .quickLookPreview($preview)
            #endif
        }
    }

    private func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        preview = url
        #endif
    }
}
