import SwiftUI

@main
struct LuniiPhoneApp: App {
    @State private var model = PhoneModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.reconnect() }
                }
        }
    }
}

struct RootView: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            NavigationStack {
                if model.device != nil {
                    StoriesView()
                } else {
                    WelcomeView()
                }
            }
            .tabItem { Label("Ma Lunii", systemImage: "moon.stars") }
            .tag(PhoneTab.device)
            LibraryTab()
                .tabItem { Label("Bibliothèque", systemImage: "books.vertical") }
                .tag(PhoneTab.library)
            CreatorTab()
                .tabItem { Label("Créations", systemImage: "wand.and.stars") }
                .tag(PhoneTab.creations)
            PodcastsTab()
                .tabItem { Label("Podcasts", systemImage: "antenna.radiowaves.left.and.right") }
                .tag(PhoneTab.podcasts)
        }
        .overlay {
            if let job = model.job { JobOverlay(job: job) }
            else if let title = model.previewLoading { LoadingOverlay(text: "Ouverture de « \(title) »…") }
        }
        .alert("Oups", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: {
            Text(model.alert ?? "")
        }
        .alert("C'est fait", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
        .fullScreenCover(item: $model.simulator) { source in
            SimulatorScreen(source: source)
        }
    }
}

/// First screen: how to reach the Lunii from the iPhone.
struct WelcomeView: View {
    @Environment(PhoneModel.self) private var model
    @State private var picking = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "moon.stars.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)
                    .padding(.top, 32)
                Text("Gère les histoires de ta Lunii")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                if let problem = model.connectionProblem {
                    Label(problem, systemImage: "cable.connector.slash")
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    Button("Réessayer") { model.reconnect() }
                        .buttonStyle(.borderedProminent)
                }

                VStack(alignment: .leading, spacing: 14) {
                    Step(number: 1, text: "Branche ta Lunii (ou ta Flam) sur l'iPhone avec un câble USB-C, comme pour un ordinateur.")
                    Step(number: 2, text: "Touche « Choisir ma Lunii » et ouvre-la dans la liste des emplacements (elle s'appelle souvent LUNII ou NO NAME).")
                    Step(number: 3, text: "Reste à la racine de la carte (là où il y a le fichier .md) et touche « Ouvrir ».")
                }
                .padding()
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))

                Button {
                    picking = true
                } label: {
                    Label("Choisir ma Lunii", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                if model.hasSavedDevice, model.connectionProblem != nil {
                    Button("Oublier cette Lunii", role: .destructive) { model.forget() }
                        .font(.footnote)
                }
            }
            .padding(24)
        }
        .navigationTitle("Lunii")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): model.choose(folder: url)
            case .failure(let error): model.alert = error.localizedDescription
            }
        }
    }

    private struct Step: View {
        let number: Int
        let text: String
        var body: some View {
            HStack(alignment: .top, spacing: 12) {
                Text("\(number)")
                    .font(.headline)
                    .frame(width: 28, height: 28)
                    .background(.tint.opacity(0.15), in: Circle())
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct JobOverlay: View {
    @Environment(PhoneModel.self) private var model
    let job: PhoneJob

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 14) {
                Text(job.title).font(.headline).multilineTextAlignment(.center)
                if let f = job.fraction {
                    ProgressView(value: f)
                } else {
                    ProgressView()
                }
                if job.count > 1 { Text("Pack \(job.index + 1) sur \(job.count)").font(.caption) }
                Text(job.detail.isEmpty ? " " : job.detail)
                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                Text(model.device != nil ? "Garde l'app ouverte et la Lunii branchée." : "Garde l'app ouverte.").font(.footnote).foregroundStyle(.secondary)
                Button("Annuler", role: .cancel) { model.cancelJob() }
            }
            .padding(24)
            .frame(maxWidth: 340)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .padding()
        }
    }
}

struct LoadingOverlay: View {
    let text: String
    var body: some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                Text(text).multilineTextAlignment(.center)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .padding()
        }
    }
}
