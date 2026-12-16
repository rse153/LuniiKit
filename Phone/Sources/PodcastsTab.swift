import LuniiKit
import SwiftUI

/// Podcast catalogs (Radio France for children, Apple Podcasts) to turn episodes into stories.
struct PodcastsTab: View {
    @Environment(PhoneModel.self) private var model

    enum Source: String, CaseIterable, Identifiable {
        case radioFrance = "Radio France", apple = "Top Apple", search = "Rechercher", mine = "Mes podcasts"
        var id: String { rawValue }
    }

    @State private var source: Source = .radioFrance
    @State private var station = "Tout"
    @State private var text = ""
    @State private var term = ""
    @State private var loading = false
    @State private var failure: String?
    @State private var picked: PodcastShow?
    @State private var updating: StoryProject?
    @State private var byLink = false

    private var key: String { source == .search ? "search:" + term : source.rawValue }

    private var shows: [PodcastShow] {
        let all = model.podcastShows[key] ?? []
        let filter = source == .search ? "" : text.trimmingCharacters(in: .whitespaces)
        return all.filter { (station == "Tout" || source != .radioFrance || $0.group == station)
            && (filter.isEmpty || $0.title.localizedStandardContains(filter) || ($0.author ?? "").localizedStandardContains(filter)) }
    }

    private var stations: [String] {
        var seen: [String] = []
        for s in model.podcastShows[Source.radioFrance.rawValue] ?? [] where !seen.contains(s.group ?? "") { seen.append(s.group ?? "") }
        return ["Tout"] + seen
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Source", selection: $source) {
                        ForEach(Source.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if source == .radioFrance, stations.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(stations, id: \.self) { s in
                                    Button { station = s } label: { Pill(text: s, icon: "dot.radiowaves.left.and.right", on: station == s) }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    content
                }
                .padding(.horizontal)
            }
            .navigationTitle("Podcasts")
            .searchable(text: $text, prompt: source == .search ? "Nom ou sujet, puis Rechercher" : "Filtrer")
            .onSubmit(of: .search) {
                guard source == .search else { return }
                term = text.trimmingCharacters(in: .whitespaces)
                Task { await load(force: true) }
            }
            .refreshable { await load(force: true) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { byLink = true } label: { Image(systemName: "link") }
                        .accessibilityLabel("Ajouter par lien")
                }
            }
            .task(id: source) { await load(force: false) }
            .sheet(item: $picked) { PodcastSheet(link: $0.link, title: $0.title) }
            .sheet(item: $updating) { PodcastSheet(project: $0) }
            .sheet(isPresented: $byLink) { PodcastSheet() }
        }
    }

    @ViewBuilder private var content: some View {
        if source == .mine {
            let mine = model.projects.filter { $0.podcastFeed != nil }
            if mine.isEmpty {
                ContentUnavailableView("Aucun podcast suivi", systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text("Les histoires créées depuis un podcast apparaissent ici, pour y ajouter les nouveaux épisodes."))
            }
            ForEach(mine) { p in
                HStack(spacing: 12) {
                    Cover(image: model.projectCover(p))
                    VStack(alignment: .leading) {
                        Text(p.title).lineLimit(2)
                        Text("\(p.allEpisodes.count) épisodes").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Nouveaux…") { updating = p }.buttonStyle(.bordered)
                }
                Divider()
            }
        } else if loading {
            ProgressView("Chargement…").frame(maxWidth: .infinity).padding(.top, 60)
        } else if let failure {
            ContentUnavailableView {
                Label("Catalogue indisponible", systemImage: "wifi.exclamationmark")
            } description: {
                Text(failure)
            } actions: {
                Button("Réessayer") { Task { await load(force: true) } }
            }
        } else if shows.isEmpty {
            ContentUnavailableView(source == .search ? "Cherche un podcast" : "Aucun podcast", systemImage: "magnifyingglass",
                                   description: Text(source == .search ? "Tape un nom ou un sujet (« histoires du soir », « contes », « dinosaures »…) dans la recherche, puis Rechercher." : ""))
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 16) {
                ForEach(shows) { show in
                    Button { picked = show } label: { PodcastCard(show: show) }.buttonStyle(.plain)
                }
            }
            if source == .apple || source == .search {
                Text("Pour un usage personnel : les épisodes restent à leurs auteurs.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func load(force: Bool) async {
        guard source != .mine, force || model.podcastShows[key] == nil else { return }
        if source == .search && term.isEmpty { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            switch source {
            case .radioFrance: model.podcastShows[key] = try await PodcastDirectory.radioFranceKids()
            case .apple: model.podcastShows[key] = try await PodcastDirectory.appleKidsChart()
            case .search: model.podcastShows[key] = try await PodcastDirectory.search(term)
            case .mine: break
            }
        } catch {
            failure = error.localizedDescription
        }
    }
}

struct PodcastCard: View {
    @Environment(PhoneModel.self) private var model
    let show: PodcastShow

    var body: some View {
        let image = show.imageURL ?? model.podcastImages[show.id]
        VStack(alignment: .leading, spacing: 6) {
            Color.secondary.opacity(0.15)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    AsyncImage(url: image) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right").font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(show.title).font(.callout.weight(.semibold)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            if let a = show.author ?? show.group { Text(a).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .contentShape(Rectangle())
        .task {
            guard show.imageURL == nil, model.podcastImages[show.id] == nil,
                  show.link.host?.hasSuffix("radiofrance.fr") == true,
                  let url = await RadioFrance.image(of: show.link) else { return }
            model.podcastImages[show.id] = url
        }
    }
}

/// Imports a podcast's episodes into a new story or an existing one (only episodes it doesn't have yet).
struct PodcastSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var project: StoryProject?
    var link: URL?
    var title: String?

    @State private var address = ""
    @State private var feed: PodcastFeed?
    @State private var feedURL: URL?
    @State private var chosen = Set<String>()
    @State private var loading = false
    @State private var failure: String?
    @State private var destination: UUID?

    private var target: StoryProject? { project ?? model.projects.first { $0.id == destination } }
    private var known: Set<String> { Set(target?.allEpisodes.compactMap(\.source) ?? []) }
    private var items: [PodcastFeed.Item] { (feed?.items ?? []).filter { !known.contains($0.guid) } }
    private var preview: MediaPreview { MediaPreview.shared }

    var body: some View {
        NavigationStack {
            List {
                if project == nil && link == nil {
                    Section {
                        TextField("Page radiofrance.fr, Apple Podcasts ou flux RSS", text: $address)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit { load() }
                        Button("Charger") { load() }.disabled(address.isEmpty || loading)
                    } footer: {
                        Text("Colle le lien d'un podcast (bouton Partager › Copier le lien dans l'app Podcasts ou Radio France).")
                    }
                }
                if loading { HStack { ProgressView(); Text("Lecture du podcast…") } }
                if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let feed {
                    Section {
                        if !feed.description.isEmpty {
                            Text(StoryCatalog.stripHTML(feed.description)).font(.callout).foregroundStyle(.secondary).lineLimit(4)
                        }
                        if project == nil {
                            Picker("Ajouter à", selection: $destination) {
                                Text("Une nouvelle histoire").tag(UUID?.none)
                                ForEach(model.projects) { Text($0.title).tag(Optional($0.id)) }
                            }
                            .onChange(of: destination) { _, _ in resetChoice() }
                        }
                        if feed.isSerial { Label("Série : épisodes dans l'ordre", systemImage: "list.number").font(.callout) }
                    }
                    Section {
                        if items.isEmpty { Text(known.isEmpty ? "Aucun épisode." : "Aucun nouvel épisode : l'histoire les a déjà tous.").foregroundStyle(.secondary) }
                        ForEach(items) { item in
                            HStack(spacing: 10) {
                                Image(systemName: chosen.contains(item.guid) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(chosen.contains(item.guid) ? Color.accentColor : .secondary)
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(feed.isSerial ? feed.menuTitle(item) : item.title).lineLimit(2)
                                    HStack(spacing: 6) {
                                        if item.isPromo { Text("annonce").padding(.horizontal, 5).background(.orange.opacity(0.25), in: Capsule()) }
                                        if let d = item.duration { Text(d.storyDuration) }
                                        if let date = item.date { Text(date, format: .dateTime.day().month(.abbreviated).year()) }
                                    }
                                    .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    if preview.playing == item.guid { preview.stop() } else { preview.stream(item.audioURL, key: item.guid) }
                                } label: {
                                    Image(systemName: preview.playing == item.guid ? "stop.circle" : "play.circle").font(.title2)
                                }
                                .buttonStyle(.borderless)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { if chosen.contains(item.guid) { chosen.remove(item.guid) } else { chosen.insert(item.guid) } }
                        }
                    } header: {
                        HStack {
                            Text("\(chosen.count) sur \(items.count) épisode(s)")
                            Spacer()
                            Button("Tout") { chosen = Set(items.map(\.guid)) }
                            Button("Aucun") { chosen = [] }
                        }
                    } footer: {
                        Text("Pour un usage personnel : les épisodes restent à leurs auteurs. ▶︎ écoute un aperçu sans télécharger.")
                    }
                }
            }
            .navigationTitle(project?.title ?? title ?? "Podcast")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { preview.stop(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(target == nil ? "Créer" : "Ajouter") {
                        guard let feed, let feedURL else { return }
                        preview.stop()
                        model.importPodcast(feed, from: feedURL, items: items.filter { chosen.contains($0.guid) }, into: target)
                        dismiss()
                    }
                    .bold()
                    .disabled(feed == nil || chosen.isEmpty || model.creatorBusy != nil)
                }
            }
            .task {
                if let url = project?.podcastFeed ?? link { await fetch(url) }
            }
        }
    }

    private func load() {
        do { let url = try CreatorTools.podcastLink(address); Task { await fetch(url) } } catch { failure = error.localizedDescription }
    }

    private func fetch(_ url: URL) async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let (f, keep) = try await PodcastFeed.load(url)
            feed = f
            feedURL = keep
            if project == nil { destination = model.projects.first { $0.podcastFeed == keep }?.id }
            resetChoice()
        } catch {
            failure = error.localizedDescription
        }
    }

    /// A series: from its first episode (up to 30). Otherwise: the 10 latest. Trailers left out.
    private func resetChoice() {
        guard let feed else { return }
        chosen = Set(items.filter { !$0.isPromo }.prefix(feed.isSerial ? 30 : 10).map(\.guid))
    }
}
