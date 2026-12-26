import SwiftUI
import YabStore

// Settings › AI › Hidden from AI: sites no agent and no model is given, in
// any space. The same promise a space makes with Hide from AI
// (SpacePrivacy), for one site everywhere: you keep its history, its
// threads and its tabs, and only AI is kept out.
//
// A site is its registrable domain (AgentRules.site, as Settings › AI ›
// Agents counts them) and every name under it. The list lives in AIUse,
// where the diary's queue and the agents' read it; the gates ask it there.

@MainActor
final class HiddenSites: ObservableObject {
    static let shared = HiddenSites()

    @Published private(set) var sites: [String] = AIUse.hiddenSites

    /// The site to hide for an address or a typed name, "example.org" for
    /// "https://www.example.org/a" and "mail.example.org". Nil for what is
    /// no site, a public suffix alone ("co.uk") included.
    static func site(from text: String) -> String? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let url = URL(string: typed.contains("://") ? typed : "https://" + typed) else { return nil }
        return site(of: url)
    }

    static func site(of url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host(percentEncoded: false) else { return nil }
        let site = Vault.registrable(host)
        guard !site.isEmpty, !site.contains(" "), site.contains(".") || site == "localhost" || site.contains(":"),
              !isSuffix(site) else { return nil }
        return site
    }

    /// A public suffix alone, "co.uk", whose every site it would take. By
    /// macOS's list, or where that can't be asked, by the shape of one: a
    /// country's own second level.
    static func isSuffix(_ site: String, asking known: ((CFString) -> Bool)? = Vault.publicSuffix.map { ask in { ask($0) } }) -> Bool {
        if let known { return known(site as CFString) }
        let labels = site.split(separator: ".")
        return labels.count == 2 && labels[1].count == 2 && Vault.countrySeconds.contains(String(labels[0]))
    }

    /// Whether a site as a setting keeps it is on one hidden from AI: a
    /// host, maybe with a path, or an address pattern ("*example*").
    nonisolated static func names(_ rule: String) -> Bool {
        let sites = AIUse.hiddenSites
        guard !sites.isEmpty else { return false }
        let bare = (rule.range(of: "://").map { String(rule[$0.upperBound...]) } ?? rule).lowercased()
        let host = bare.split(separator: "/", maxSplits: 1).first.map(String.init) ?? bare
        if AIUse.hidesSite(host: host.trimmingCharacters(in: CharacterSet(charactersIn: "*"))) || AIUse.hidesSite(of: URL(string: "http://" + host)) { return true }
        return bare.contains("*") && sites.contains { LinkRoutes.matches(bare, $0) }
    }

    func add(_ site: String) {
        guard !sites.contains(site) else { return }
        save(sites + [site], changed: site)
    }

    func remove(_ site: String) {
        guard sites.contains(site) else { return }
        save(sites.filter { $0 != site }, changed: site)
    }

    /// The page's own site, for its menu and the field's command.
    func toggle(_ url: URL?) {
        guard let site = Self.site(of: url) else { return }
        AIUse.hidesSite(of: url) ? remove(site) : add(site)
    }

    private func save(_ list: [String], changed site: String) {
        sites = list
        AIUse.hiddenSites = list
        // A watched page's row says whether it is still read.
        PageWatches.shared.objectWillChange.send()
        // What agents were told of where you go, without it or with it again.
        AgentHistory.forget()
        Diary.shared.rewriteDayNotes(keptFrom: Diary.Reader(hidden: [], sites: [site]))
    }
}

// What Yab wrote down of a site as it went: kept for the person, and left
// out of what an agent or a model is given.

extension Keep {
    /// A file that came from one: from a page there, or from its address.
    var onHiddenSite: Bool { AIUse.hidesSite(of: page) || AIUse.hidesSite(of: source) || AIUse.hidesSite(host: from) }
}

extension Clips.Clip {
    /// Something copied on one, or a link to one.
    var onHiddenSite: Bool { AIUse.hidesSite(of: page) || kind == .link && AIUse.hidesSite(of: URL(string: text)) }
}

/// Settings › AI's list: the sites, in the table look of the sites kept
/// awake (AwakeSiteSettings), Add Site… in the heading.
/// The search's anchor is on the first row, not the heading: the page finds
/// only a row before it is drawn (FormPiece), and this is AI's last section.
struct HiddenSiteSettings: View {
    @ObservedObject private var hidden = HiddenSites.shared

    var body: some View {
        Section {
            ForEach(hidden.sites, id: \.self) { site in
                HiddenSiteRow(site: site)
                    .settingsAnchor(site == hidden.sites.first ? "ai-hidden-sites" : "ai-hidden-site-" + site)
            }
            if hidden.sites.isEmpty {
                Text("No sites yet").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .settingsAnchor("ai-hidden-sites")
            }
        } header: {
            HStack(spacing: 8) {
                Text("Hidden from AI")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add Site…") { HiddenSiteEditing.shared.open() }
                    .settingsButton()
            }
            .textCase(nil)
        } footer: {
            SettingsNote(hidden.sites.isEmpty
                ? "Agents and models are never given the sites added here, in any space."
                : "Agents and models are never given these sites, in any space.")
        }
    }
}

private struct HiddenSiteRow: View {
    let site: String

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) { // design: the same gap as the sites kept awake, whose table this matches
            HostMark(host: site)
            Text(site).lineLimit(1)
            Spacer(minLength: 4)
            RemoveMinus(label: "Remove \(site)") { HiddenSites.shared.remove(site) }
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .settingsRowHover { hovering = $0 }
        .contextMenu { Button("Remove") { HiddenSites.shared.remove(site) } }
    }
}

/// Add Site…'s card, laid over the whole of the settings as the others are
/// (SettingsCards).
@MainActor
final class HiddenSiteEditing: ObservableObject {
    static let shared = HiddenSiteEditing()

    struct Draft: Identifiable {
        let id = UUID()
    }

    @Published private(set) var draft: Draft?

    func open() { draft = Draft() }
    func close() { draft = nil }
}

struct HiddenSiteCardLayer: View {
    @ObservedObject private var editing = HiddenSiteEditing.shared

    var body: some View {
        ZStack {
            if let draft = editing.draft {
                HiddenSiteCard { editing.close() }
                    .frame(width: 440)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.97).combined(with: .opacity).animation(Motion.arrive),
                        removal: .identity
                    ))
                    .id(draft.id)
            }
        }
    }
}

/// The site to hide, asked as the sites kept awake are (AwakeSiteCard). The
/// line says which site an address is counted as, before it is added.
private struct HiddenSiteCard: View {
    let done: () -> Void

    @State private var text = ""
    @FocusState private var typing: Bool

    private var site: String? { HiddenSites.site(from: text) }
    private var already: Bool { site.map { HiddenSites.shared.sites.contains($0) } ?? false }
    private var valid: Bool { site != nil && !already }

    private var line: String {
        if already, let site { return "\(site) is on the list already." }
        if let site { return "Hides \(site) and every page under it." }
        if !text.trimmingCharacters(in: .whitespaces).isEmpty { return "Type a site, like example.com." }
        return "No agent or model is given its pages, in any space."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: CardFrame.wellGap) {
                let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                shape.fill(Palette.ink.opacity(0.05))
                    .overlay(shape.strokeBorder(Palette.ink.opacity(0.08), lineWidth: 0.5))
                    .overlay { Symbol("plus", size: 16).foregroundStyle(Palette.ink) }
                    .frame(width: CardFrame.well, height: CardFrame.well)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hide a site from AI")
                        .font(CardFrame.title)
                        .foregroundStyle(Palette.ink)
                    Text(line)
                        .font(CardFrame.detail)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundStyle(Palette.ink)
                .focused($typing)
                .modifier(CardField(hint: "example.com", empty: text.isEmpty, typing: typing))
                .onSubmit(save)
                .padding(.top, 12)
            HStack(spacing: 6) {
                Spacer(minLength: 8)
                Button(action: done) {
                    HStack(spacing: 6) {
                        Text("Cancel")
                        KeyGlyphs(keys: "esc", size: CardFrame.words, tint: nil, rest: 0.6)
                    }
                }
                .buttonStyle(.yab(.secondary, CardFrame.button))
                .fixedSize()
                Button(action: save) {
                    HStack(spacing: 6) {
                        Text("Add")
                        KeyGlyphs(keys: "↩", size: CardFrame.words, tint: nil, rest: 0.6)
                    }
                }
                .buttonStyle(.yab(.primary, CardFrame.button))
                .fixedSize()
                .disabled(!valid)
                .allowsHitTesting(valid)
            }
            .padding(.top, CardFrame.buttonGap)
        }
        .cardFrame()
        .onExitCommand(perform: done)
        .onAppear { DispatchQueue.main.async { typing = true } }
    }

    private func save() {
        guard valid, let site else { return }
        HiddenSites.shared.add(site)
        done()
    }
}
