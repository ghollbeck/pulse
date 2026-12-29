import SwiftUI

/// Herzfrequenz des gewählten Tages: 12 oder 24 Stunden, von dort frei zoombar.
struct HeartRateCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("heartRate.windowHours") private var windowHours = 24
    @State private var viewport: ZoomViewport?

    var body: some View {
        SectionCard(model.loc("Herzfrequenz", "Heart rate")) {
            if let viewport {
                ZoomLevelPicker(viewport: viewport, levels: [.halfDay, .day, .week, .month])
                MetricChart(metric: .heartRate, viewport: viewport, height: 200)
            }
        }
        .onAppear { if viewport == nil { place() } }
        .onChange(of: model.selectedDayKey) { place() }
        .onChange(of: model.chartRevision) { place() }
        .onChange(of: viewport?.level) { _, level in
            if level == .halfDay { windowHours = 12 }
            if level == .day { windowHours = 24 }
        }
    }

    private func place() {
        let hours = windowHours == 12 ? 12 : 24
        guard let day = IntradaySeries.window(dayKey: model.selectedDayKey, hours: hours) else { return }
        let next = ChartWindow(start: day.start.timeIntervalSinceReferenceDate, span: day.duration)
        let bounds = ZoomViewport.bounds(from: model.availableKeys.first)
        if let viewport {
            viewport.setBounds(bounds)
            viewport.move(to: next)
        } else {
            viewport = ZoomViewport(span: next.span, end: next.end, bounds: bounds)
        }
    }
}
