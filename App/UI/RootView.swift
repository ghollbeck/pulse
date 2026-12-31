import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if model.onboarded {
                MainTabs()
            } else {
                OnboardingView()
            }
        }
        .background(AppearanceApplier(appearance: model.appearance))
        .tint(Theme.teal)
        .sheet(isPresented: Binding(
            get: { model.journalPromptDay != nil },
            set: { if !$0 { model.journalPromptDay = nil } }
        )) {
            if let dayKey = model.journalPromptDay {
                JournalPromptSheet(dayKey: dayKey)
            }
        }
    }
}

/// Höchstens fünf Tabs, sonst versteckt iOS den Rest hinter „Mehr“.
/// Einstellungen liegen deshalb hinter dem Zahnrad auf Heute, die
/// Gesundheitswerte im Tab Trends.
struct MainTabs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            DashboardView()
                .tabItem { Label(model.loc("Heute", "Today"), systemImage: "gauge.with.needle") }
            TrackMapView()
                .tabItem { Label(model.loc("Karte", "Map"), systemImage: "map.fill") }
            NavigationStack { TrainingView().coachEntry() }
                .tabItem { Label("Fitness", systemImage: "dumbbell.fill") }
            DietView()
                .tabItem { Label(model.loc("Ernährung", "Diet"), systemImage: "fork.knife") }
            TrendsTab()
                .tabItem { Label("Trends", systemImage: "chart.xyaxis.line") }
        }
        .toolbarBackground(Theme.bar, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }
}
