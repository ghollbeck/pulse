import SwiftUI

/// Herzfrequenz des gewählten Tages: 12 Stunden oder die Woche, von dort frei zoombar.
struct HeartRateCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("heartRate.windowHours") private var windowHours = 12
    @State private var viewport: ZoomViewport?

    var body: some View {
        SectionCard(model.loc("Herzfrequenz", "Heart rate")) {
            if let viewport {
                MetricChart(metric: .heartRate, viewport: viewport, height: 200)
            }
        } accessory: {
            if let viewport { ZoomLevelPicker(viewport: viewport, compact: true) }
        }
        .onAppear { if viewport == nil { place() } }
        .onChange(of: model.selectedDayKey) { place() }
        .onChange(of: model.chartRevision) { place() }
        .onChange(of: viewport?.level) { _, level in
            if level == .halfDay { windowHours = 12 }
            if level == .week { windowHours = 168 }
        }
    }

    private func place() {
        // Frühere Versionen merkten sich hier 24 Stunden.
        let isWeek = windowHours == 168
        guard let day = IntradaySeries.window(dayKey: model.selectedDayKey, hours: 12),
              let midnight = DayKey.date(from: DayKey.addDays(model.selectedDayKey, 1)) else { return }
        let end = (isWeek ? midnight : day.end).timeIntervalSinceReferenceDate
        let span = isWeek ? ChartLevel.week.span : day.duration
        let next = ChartWindow(start: end - span, span: span)
        let bounds = ZoomViewport.bounds(from: model.availableKeys.first)
        if let viewport {
            viewport.setBounds(bounds)
            viewport.move(to: next)
        } else {
            viewport = ZoomViewport(span: next.span, end: next.end, bounds: bounds)
        }
    }
}
