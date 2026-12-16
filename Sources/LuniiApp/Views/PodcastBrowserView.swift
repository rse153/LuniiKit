import LuniiKit
import SwiftUI

/// Browses podcast catalogs (Radio France for children, Apple Podcasts) to turn episodes into stories.
struct PodcastBrowserView: View {
    @Environment(AppModel.self) private var model

    enum Source: String, CaseIterable, Identifiable {
        case radioFrance = "Radio France jeunesse", apple = "Top Apple Podcasts", search = "Rechercher", mine = "Mes podcasts"
        var id: String { rawValue }
    }

    @State private var source: Source = .radioFrance
    @State private var station = "Tout"
    @State private var term = ""
    @State private var loading = false
    @State private var failure: String?
    @State private var picked: PodcastShow?
    @State private var updating: StoryProject?

    private var shows: [PodcastShow] {
        let all = model.podcastShows[source == .search ? "search:" + term : source.rawValue] ?? []
        // The window's search field (toolbar) filters the cards.
        // (In "Rechercher", that field is the query itself: results are not filtered again.)
        let filter = source == .search ? "" : model.filter.trimmingCharacters(in: .whitespaces)
        return all.filter { (station == "Tout" || source != .radioFrance || $0.group == station)
            && (filter.isEmpty || $0.title.localizedStandardContains(filter) || ($0.author ?? "").localizedStandardContains(filter)) }
    }

    private var stations: [String] {
        var seen: [String] = []
        for s in model.podcastShows[Source.radioFrance.rawValue] ?? [] where !seen.contains(s.group ?? "") { seen.append(s.group ?? "") }
        return ["Tout"] + seen
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Source", selection: $source) {
                    ForEach(Source.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if source == .search {
                    Label("Tape dans la recherche en haut à droite, puis Entrée", systemImage: "arrow.up.right")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                } else if source != .mine {
                    Button { Task { await load(force: true) } } label: { Image(systemName: "arrow.clockwise") }.help("Recharger")
                }
                Button("Ajouter par lien…") { picked = PodcastShow(title: "", link: URL(string: "about:blank")!) }
            }
            .padding(10)
            if source == .radioFrance && stations.count > 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(stations, id: \.self) { s in Chip(title: s, on: station == s) { station = s } }
                    }
                    .padding(.horizontal, 10)
                }
                .padding(.bottom, 8)
            }
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: source) {
            if source == .search, term.isEmpty, !model.filter.isEmpty { term = model.filter }
            await load(force: false)
        }
        .onChange(of: model.searchSubmitted) { _, _ in
            // Enter in the toolbar search: in "Rechercher", look the term up in Apple Podcasts' directory.
            guard source == .search else { return }
            term = model.filter.trimmingCharacters(in: .whitespaces)
            Task { await load(force: true) }
        }
        .sheet(item: $picked) { show in
            if show.link.scheme == "about" {
                PodcastSheet(project: nil)
            } else {
                PodcastSheet(project: nil, link: show.link, title: show.title)
            }
        }
        .sheet(item: $updating) { PodcastSheet(project: $0) }
    }

    @ViewBuilder private var content: some View {
        if source == .mine {
            let mine = model.projects.filter { $0.podcastFeed != nil }
            if mine.isEmpty {
                ContentUnavailableView("Aucun podcast suivi", systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text("Les histoires créées depuis un podcast apparaissent ici, pour y ajouter les nouveaux épisodes."))
            } else {
                List(mine) { p in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(p.title).font(.headline)
                            Text("\(p.allEpisodes.count) épisode(s)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Ouvrir l'histoire") {
                            model.selectedProjectID = p.id
                            model.showingPodcasts = false
                            model.showingCreator = true
                        }
                        Button("Nouveaux épisodes…") { updating = p }.buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 4)
                }
            }
        } else if loading && shows.isEmpty {
            ProgressView("Chargement du catalogue…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let failure, shows.isEmpty {
            ContentUnavailableView {
                Label("Catalogue indisponible", systemImage: "wifi.exclamationmark")
            } description: { Text(failure) } actions: {
                Button("Réessayer") { Task { await load(force: true) } }
            }
        } else if shows.isEmpty {
            ContentUnavailableView(source == .search ? "Cherche un podcast" : "Aucun podcast", systemImage: "magnifyingglass",
                                   description: Text(source == .search ? "Tape un nom ou un sujet dans la recherche en haut à droite (« histoires du soir », « contes », « dinosaures »…), puis Entrée." : "Rien ne correspond à « \(model.filter) »."))
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 16)], spacing: 18) {
                    ForEach(shows) { show in
                        PodcastCard(show: show).onTapGesture { picked = show }
                    }
                }
                .padding(16)
            }
        }
    }

    private func load(force: Bool) async {
        let key = source == .search ? "search:" + term : source.rawValue
        guard source != .mine, force || model.podcastShows[key] == nil else { return }
        if source == .search && term.trimmingCharacters(in: .whitespaces).isEmpty { return }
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
    @Environment(AppModel.self) private var model
    let show: PodcastShow
    @State private var hovering = false

    var body: some View {
        let image = show.imageURL ?? model.podcastImages[show.id]
        VStack(alignment: .leading, spacing: 6) {
            // A fixed square that the picture fills and is cropped to.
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
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(hovering ? Color.accentColor : .clear, lineWidth: 3))
            Text(show.title).font(.callout.weight(.semibold)).lineLimit(2, reservesSpace: true)
            if let a = show.author ?? show.group { Text(a).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help("Choisir des épisodes de « \(show.title) »")
        .task {
            // Radio France cards have no picture in the catalog page: read it from the podcast's page.
            guard show.imageURL == nil, model.podcastImages[show.id] == nil,
                  show.link.host?.hasSuffix("radiofrance.fr") == true,
                  let url = await RadioFrance.image(of: show.link) else { return }
            model.podcastImages[show.id] = url
        }
    }
}
