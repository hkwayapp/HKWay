//
//  JourneyStopListView.swift
//  HK Way
//
//  Created by Ken on 11/8/2026.
//d

import SwiftUI
import SwiftData
import CoreLocation
import MapKit

struct JourneyDetailView: View {
    var highlightsNearestETAOnAppear = false
    var onSelectStop: ((JourneyStopEntity) -> Void)?
    var allowsInlineRouteAd = false

    @State private var displayedJourney: JourneyEntity
    @State private var selectedETAStopID: String?
    /// R3.1: MapKit host mounts only after the user opens the dedicated map.
    @State private var showsJourneyMap = false

    @Environment(AppLocationManager.self)
    private var locationManager

    @Environment(\.transitLanguage)
    private var transitLanguage

    init(
        journey: JourneyEntity,
        highlightsNearestETAOnAppear: Bool = false,
        onSelectStop: ((JourneyStopEntity) -> Void)? = nil,
        allowsInlineRouteAd: Bool = false
    ) {
        self.highlightsNearestETAOnAppear = highlightsNearestETAOnAppear
        self.onSelectStop = onSelectStop
        self.allowsInlineRouteAd = allowsInlineRouteAd
        _displayedJourney = State(initialValue: journey)
    }

    var body: some View {
        // R3.1 Map on Demand: full-screen stop list first; JourneyMapView is not constructed
        // until `showsJourneyMap` becomes true (lazy MapKit).
        JourneyStopListView(
            journey: displayedJourney,
            highlightsNearestETAOnAppear: highlightsNearestETAOnAppear,
            selectedETAStopID: selectedETAStopID,
            onSelectStop: onSelectStop,
            allowsInlineRouteAd: allowsInlineRouteAd,
            onJourneyChange: { newJourney in
                displayedJourney = newJourney
            }
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showsJourneyMap = true
                } label: {
                    Image(systemName: "map")
                }
                .accessibilityLabel(Text(verbatim: journeyMapAccessibilityLabel))
            }
        }
        .navigationDestination(isPresented: $showsJourneyMap) {
            JourneyMapView(
                journey: displayedJourney,
                highlightedStopID: mapHighlightStopID
            ) { journeyStop in
                selectedETAStopID = journeyStop.id
            }
        }
        .onAppear {
            #if DEBUG
            print("[HKWay AdEligibility] JourneyDetailView appeared eligibility=\(allowsInlineRouteAd)")
            #endif
        }
    }

    private var mapHighlightStopID: String? {
        selectedETAStopID ?? nearestMapStop?.id
    }

    private var journeyMapAccessibilityLabel: String {
        switch transitLanguage {
        case .english:
            return "Journey Map"
        case .traditionalChinese:
            return "行程地圖"
        case .simplifiedChinese:
            return "行程地图"
        }
    }

    private var nearestMapStop: JourneyStopEntity? {
        guard let location = locationManager.location else { return nil }
        return displayedJourney.journeyStops
            .filter { $0.stop != nil && $0.stopPickDrop != "1" }
            .min { lhs, rhs in
                mapDistance(from: location, to: lhs) < mapDistance(from: location, to: rhs)
            }
    }

    private func mapDistance(
        from location: CLLocation,
        to journeyStop: JourneyStopEntity
    ) -> CLLocationDistance {
        guard let stop = journeyStop.stop else { return .greatestFiniteMagnitude }
        return location.distance(
            from: CLLocation(latitude: stop.latitude, longitude: stop.longitude)
        )
    }
}

/// Lets the navigation transition complete before constructing the relationship-heavy
/// stop list. This keeps route-card taps responsive on large imported datasets.
struct DeferredJourneyStopListView: View {
    let journey: JourneyEntity
    var highlightsNearestETAOnAppear = false
    var onSelectStop: ((JourneyStopEntity) -> Void)?
    var allowsInlineRouteAd = false

    @State private var showsJourney = false

    var body: some View {
        Group {
            if showsJourney {
                JourneyDetailView(
                    journey: journey,
                    highlightsNearestETAOnAppear: highlightsNearestETAOnAppear,
                    onSelectStop: onSelectStop,
                    allowsInlineRouteAd: allowsInlineRouteAd
                )
            } else {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            showsJourney = true
        }
        .onAppear {
            #if DEBUG
            print("[HKWay AdEligibility] DeferredJourneyStopListView appeared eligibility=\(allowsInlineRouteAd)")
            #endif
        }
    }
}

struct JourneyStopListView: View {

    private let initialJourney: JourneyEntity
    var highlightsNearestETAOnAppear = false
    var selectedETAStopID: String?
    var onSelectStop: ((JourneyStopEntity) -> Void)?
    var allowsInlineRouteAd = false
    var onJourneyChange: ((JourneyEntity) -> Void)?

    @State
    private var selectedJourney: JourneyEntity?

    init(
        journey: JourneyEntity,
        highlightsNearestETAOnAppear: Bool = false,
        selectedETAStopID: String? = nil,
        onSelectStop: ((JourneyStopEntity) -> Void)? = nil,
        allowsInlineRouteAd: Bool = false,
        onJourneyChange: ((JourneyEntity) -> Void)? = nil
    ) {
        initialJourney = journey
        self.highlightsNearestETAOnAppear = highlightsNearestETAOnAppear
        self.selectedETAStopID = selectedETAStopID
        self.onSelectStop = onSelectStop
        self.allowsInlineRouteAd = allowsInlineRouteAd
        self.onJourneyChange = onJourneyChange
    }

    private var journey: JourneyEntity {
        selectedJourney ?? initialJourney
    }

    @Environment(\.modelContext)
    private var modelContext

    @Environment(\.transitLanguage)
    private var transitLanguage

    @Environment(\.locale)
    private var locale

    @Environment(\.accessibilityReduceMotion)
    private var accessibilityReduceMotion

    private func boardingFareText(
        for journeyStop: JourneyStopEntity
    ) -> String? {
        guard journeyStop.stopPickDrop != "1" else {
            return nil
        }

        guard let fare = journey.boardingFareCents(
            at: journeyStop.sequence
        ), fare > 0 else {
            return nil
        }

        return String(
            format: "$%.2f",
            Double(fare) / 100
        )
    }

    @State
    private var etaResults:
        [String: RouteETAResult] = [:]

    @State
    private var loadingStopIds:
        Set<String> = []

    @State
    private var unavailableStopIds:
        Set<String> = []

    @State
    private var failedStopIds:
        Set<String> = []

    @State
    private var isNearestETAHighlighted = false

    @State
    private var didApplyInitialETAHighlight = false

    @State
    private var showsWatchJourneySetup = false

    @State
    private var liveActivityStatusMessage: String?

    @State
    private var reverseJourney: JourneyEntity?

    // RD-I3: collapsible local stop search (modern operators only).
    @State
    private var isStopSearchExpanded = false

    @State
    private var stopSearchQuery = ""

    // RD-I4: manual stop selection (occurrence id) — same source of truth as map-driven selectedETAStopID.
    @State
    private var manuallySelectedStopID: String?

    @AppStorage("favoriteStopIds")
    private var favoriteStopIdsValue = ""

    @State
    private var showsFavoriteStopLimit = false

    @State
    private var quickAddContext: HomePlannerQuickAddContext?

    @State
    private var quickAddSuccessBanner: HomePlannerQuickAddSuccessContent?

    @State
    private var mapPreviewStop: StopEntity?

    @Environment(\.colorScheme)
    private var colorScheme

    @Environment(PurchaseManager.self)
    private var purchaseManager

    private let nearestETAAnchor = "nearest-stop-eta"

    @Environment(AppLocationManager.self)
    private var locationManager

    private var orderedStops:
        [JourneyStopEntity] {

        journey.journeyStops.sorted {
            $0.sequence < $1.sequence
        }
    }

    private var operatorIds: [String] {
        Array(
            Set(
                journey.route?.operators.flatMap {
                    $0.id.split(separator: "+")
                        .map(String.init)
                } ?? []
            )
        )
        .sorted()
    }

    private var nearestJourneyStop:
        JourneyStopEntity? {

        guard let userLocation =
            locationManager.location
        else {
            return nil
        }

        return orderedStops
            .filter {
                $0.stop != nil && $0.stopPickDrop != "1"
            }
            .min { lhs, rhs in
                distance(from: userLocation, to: lhs) <
                    distance(from: userLocation, to: rhs)
            }
    }

    /// RD-I4: prefer manual selection, then map/parent selection, then nearest.
    private var activeSelectedStopID: String? {
        manuallySelectedStopID ?? selectedETAStopID
    }

    private var displayedETAStop: JourneyStopEntity? {
        if let activeSelectedStopID,
           let selected = orderedStops.first(where: { $0.id == activeSelectedStopID }) {
            return selected
        }
        return nearestJourneyStop
    }

    private var favoriteStopIds: Set<String> {
        Set(
            favoriteStopIdsValue
                .split(separator: "\n")
                .map(String.init)
        )
    }

    private var isMoreThanOneKilometerAway: Bool {
        guard
            let userLocation = locationManager.location,
            let nearestJourneyStop
        else {
            return false
        }

        return distance(
            from: userLocation,
            to: nearestJourneyStop
        ) > 1_000
    }

    private var navigationTitleText: String {
        guard let routeNumber = journey.route?.number else {
            switch transitLanguage {
            case .english:
                return "Journey"
            case .traditionalChinese:
                return "行程"
            case .simplifiedChinese:
                return "行程"
            }
        }

        switch transitLanguage {
        case .english:
            return "Route \(routeNumber)"
        case .traditionalChinese:
            return "路線\(routeNumber)"
        case .simplifiedChinese:
            return "路线\(routeNumber)"
        }
    }

    private var journeyListSectionSpacing: ListSectionSpacing {
        allowsInlineRouteAd ? .compact : .default
    }

    /// RD-I1 Phase 1: modern header for KMB / LWB / CTB / NLB only (shared pipeline with GMB).
    /// Reused by RD-I2 / RD-I3 for the same operator isolation.
    private var usesModernRouteHeader: Bool {
        let ids = Set(operatorIds)
        guard !ids.isEmpty else { return false }
        let allowed: Set<String> = ["KMB", "LWB", "CTB", "NLB"]
        return ids.isSubset(of: allowed)
    }

    /// RD-I3: stops shown in the list (full route or local search filter). Never mutates route data.
    private var displayedStops: [JourneyStopEntity] {
        guard usesModernRouteHeader else { return orderedStops }
        let query = stopSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return orderedStops }
        return orderedStops.filter { stopMatchesLocalSearch($0, query: query) }
    }

    private var trimmedStopSearchQuery: String {
        stopSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isLocalStopSearchActive: Bool {
        usesModernRouteHeader && !trimmedStopSearchQuery.isEmpty
    }

    private var modernSelectedStopRowFill: Color {
        switch colorScheme {
        case .dark:
            Color(red: 0.18, green: 0.19, blue: 0.23)
        default:
            // Approved Light reference #EDF2F7 (Home Planner Grid cardFill).
            Color(red: 237 / 255, green: 242 / 255, blue: 247 / 255)
        }
    }

    private var stopSearchPlaceholder: String {
        switch transitLanguage {
        case .english: "Search stop name"
        case .traditionalChinese: "搜尋車站名稱"
        case .simplifiedChinese: "搜寻车站名称"
        }
    }

    private var stopDetailsAccessibilityLabel: String {
        switch transitLanguage {
        case .english: "Stop details"
        case .traditionalChinese: "車站詳情"
        case .simplifiedChinese: "车站详情"
        }
    }

    private var selectStopAccessibilityHint: String {
        switch transitLanguage {
        case .english: "Selects this stop for the ETA dashboard"
        case .traditionalChinese: "選擇此站以更新到站時間"
        case .simplifiedChinese: "选择此站以更新到站时间"
        }
    }

    private var addToHomePlannerLabel: String {
        switch transitLanguage {
        case .english: "Add to My Journeys"
        case .traditionalChinese: "加入我的行程"
        case .simplifiedChinese: "添加至我的行程"
        }
    }

    private var viewOnMapLabel: String {
        switch transitLanguage {
        case .english: "View on Map"
        case .traditionalChinese: "在地圖上檢視"
        case .simplifiedChinese: "在地图上查看"
        }
    }

    private var stopSearchAccessibilityLabel: String {
        switch transitLanguage {
        case .english: "Search stops on this route"
        case .traditionalChinese: "搜尋本路線車站"
        case .simplifiedChinese: "搜寻本路线车站"
        }
    }

    private var collapseStopSearchAccessibilityLabel: String {
        switch transitLanguage {
        case .english: "Close stop search"
        case .traditionalChinese: "關閉車站搜尋"
        case .simplifiedChinese: "关闭车站搜寻"
        }
    }

    private var noMatchingStopsText: String {
        switch transitLanguage {
        case .english: "No stops match your search"
        case .traditionalChinese: "找不到符合搜尋條件嘅車站"
        case .simplifiedChinese: "找不到符合搜寻条件的车站"
        }
    }

    private func stopMatchesLocalSearch(
        _ journeyStop: JourneyStopEntity,
        query: String
    ) -> Bool {
        guard let stop = journeyStop.stop else { return false }
        let needle = UniversalSearchIndex.normalize(query)
        guard !needle.isEmpty else { return true }
        let fields = [
            stop.nameEnglish,
            stop.nameTraditional,
            stop.nameSimplified,
            stop.displayName(for: transitLanguage)
        ]
        return fields.contains { field in
            let haystack = UniversalSearchIndex.normalize(field)
            // Chinese substring + case-insensitive English via normalize folding.
            return haystack.contains(needle) || field.localizedStandardContains(query)
        }
    }

    /// Filtered timeline: connect only when neighboring visible stops are consecutive on the route.
    private func timelineAdjacency(
        for journeyStop: JourneyStopEntity,
        in stops: [JourneyStopEntity]
    ) -> (isFirst: Bool, isLast: Bool) {
        guard let index = stops.firstIndex(where: { $0.id == journeyStop.id }) else {
            return (true, true)
        }
        let connectsUp: Bool = {
            guard index > 0,
                  let prev = orderedStops.firstIndex(where: { $0.id == stops[index - 1].id }),
                  let curr = orderedStops.firstIndex(where: { $0.id == journeyStop.id })
            else { return false }
            return curr == prev + 1
        }()
        let connectsDown: Bool = {
            guard index + 1 < stops.count,
                  let curr = orderedStops.firstIndex(where: { $0.id == journeyStop.id }),
                  let next = orderedStops.firstIndex(where: { $0.id == stops[index + 1].id })
            else { return false }
            return next == curr + 1
        }()
        return (!connectsUp, !connectsDown)
    }

    private func collapseStopSearch() {
        isStopSearchExpanded = false
        stopSearchQuery = ""
    }

    @ViewBuilder
    private var classicStopsSectionHeader: some View {
        Text("Stops: \(orderedStops.count)")
    }

    /// RD-I3.2-A/B/C: compact stop-count + search as a normal list row (~44 pt),
    /// not a List section header (header chrome was the excess height + gray icon tint).
    /// RD-I4.1-A: Return-to-ETA control removed; search stays right-aligned.
    private var modernStopCountSearchRow: some View {
        HStack(alignment: .center, spacing: 4) {
            Text("Stops: \(orderedStops.count)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                if isStopSearchExpanded {
                    collapseStopSearch()
                } else {
                    isStopSearchExpanded = true
                }
            } label: {
                Image(systemName: isStopSearchExpanded ? "xmark.circle.fill" : "magnifyingglass")
                    .font(.body.weight(.semibold))
                    // RD-I3.2-C: escape List header secondary tint — monochrome primary color.
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(Color.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(Color.primary)
            .accessibilityLabel(
                isStopSearchExpanded
                    ? collapseStopSearchAccessibilityLabel
                    : stopSearchAccessibilityLabel
            )
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
    }

    private var modernStopSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(
                text: $stopSearchQuery,
                prompt: Text(verbatim: stopSearchPlaceholder)
            ) {
                Text(verbatim: stopSearchPlaceholder)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)

            if !trimmedStopSearchQuery.isEmpty {
                Button {
                    stopSearchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func stopListRowBackground(isSelected: Bool) -> some View {
        if usesModernRouteHeader {
            // RD-I3.1-A/B: rectangular full-width highlight; outer card supplies rounding.
            // Same base opacity for selected/unselected to avoid page-background gaps.
            Group {
                if isSelected {
                    modernSelectedStopRowFill
                } else {
                    Color(uiColor: .systemBackground).opacity(0.92)
                }
            }
        } else {
            Color(uiColor: .systemBackground).opacity(0.92)
        }
    }

    private var distanceWarningCopy: String {
        // Preserve existing catalog key / localization used by the classic warning row.
        transitLanguage.localized(
            String.LocalizationValue("You are over 1 km away from this route")
        )
    }

    private var journeyAlertAccessibilityLabel: String {
        switch transitLanguage {
        case .english: "Set Journey Alert"
        case .traditionalChinese: "設定行程提示"
        case .simplifiedChinese: "设置行程提醒"
        }
    }

    /// RD-I1.1 visible header label for the existing bell / journey-alert (Transit Reminder) action.
    private var transitReminderHeaderLabel: String {
        switch transitLanguage {
        case .english: "Transit Reminder"
        case .traditionalChinese: "行程提醒"
        case .simplifiedChinese: "行程提醒"
        }
    }

    private var reverseDirectionAccessibilityLabel: String {
        // Prefer catalog key when present; keep TC/SC aligned with RD-I1.1 UAT copy.
        switch transitLanguage {
        case .english:
            transitLanguage.localized(String.LocalizationValue("Reverse Direction"))
        case .traditionalChinese: "轉換方向"
        case .simplifiedChinese: "转换方向"
        }
    }

    private var switchDirectionHeaderLabel: String {
        reverseDirectionAccessibilityLabel
    }

    private func findReverseJourney(
        for journey: JourneyEntity
    ) -> JourneyEntity? {
        let stops = journey.journeyStops.sorted { $0.sequence < $1.sequence }

        guard let route = journey.route,
              let currentOrigin = stops.first?.stop?.nameEnglish,
              let currentDestination = stops.last?.stop?.nameEnglish,
              normalizedEndpoint(currentOrigin) != normalizedEndpoint(currentDestination)
        else { return nil }

        let currentOperatorIds = operatorIds(for: route)
        let routeNumber = route.number
        let descriptor = FetchDescriptor<RouteEntity>(
            predicate: #Predicate { $0.number == routeNumber }
        )
        let matchingRoutes = (try? modelContext.fetch(descriptor)) ?? []
        return matchingRoutes
            .filter {
                $0.number.caseInsensitiveCompare(route.number) == .orderedSame
                    && !currentOperatorIds.isDisjoint(with: operatorIds(for: $0))
            }
            .flatMap(\.journeys)
            .filter { candidate in
                guard candidate.id != journey.id else { return false }
                let stops = candidate.journeyStops.sorted { $0.sequence < $1.sequence }
                guard let origin = stops.first?.stop?.nameEnglish,
                      let destination = stops.last?.stop?.nameEnglish else {
                    return false
                }
                return normalizedEndpoint(origin) == normalizedEndpoint(currentDestination)
                    && normalizedEndpoint(destination) == normalizedEndpoint(currentOrigin)
            }
            .max { $0.journeyStops.count < $1.journeyStops.count }
    }

    var body: some View {

        ScrollViewReader { scrollProxy in
            List {

            // MARK: - Journey Summary

            Section {
                if usesModernRouteHeader {
                    CustomRouteBannerView(
                        routeNumber: journey.route?.number,
                        origin: orderedStops.first?
                            .stop?
                            .displayName(for: transitLanguage)
                            ?? String(
                                localized: "Origin unavailable",
                                locale: locale
                            ),
                        destination: orderedStops.last?
                            .stop?
                            .displayName(for: transitLanguage)
                            ?? String(
                                localized: "Destination unavailable",
                                locale: locale
                            ),
                        usesModernLayout: true,
                        operatorIds: operatorIds,
                        distanceWarningText: isMoreThanOneKilometerAway
                            ? distanceWarningCopy
                            : nil
                    ) {
                        modernHeaderActions
                    }
                } else {
                    CustomRouteBannerView(
                        routeNumber: journey.route?.number,
                        origin: orderedStops.first?
                            .stop?
                            .displayName(for: transitLanguage)
                            ?? String(
                                localized: "Origin unavailable",
                                locale: locale
                            ),
                        destination: orderedStops.last?
                            .stop?
                            .displayName(for: transitLanguage)
                            ?? String(
                                localized: "Destination unavailable",
                                locale: locale
                            )
                    )
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(
                EdgeInsets(
                    // RD-I1.1: tighten nav→header and header→ETA gaps without negative offsets.
                    top: usesModernRouteHeader ? 2 : 0,
                    leading: 0,
                    bottom: usesModernRouteHeader ? 2 : 0,
                    trailing: 0
                )
            )

            // MARK: - Nearest Stop

            // RD-I1: distance warning lives inside the modern header card for eligible operators.
            if isMoreThanOneKilometerAway, !usesModernRouteHeader {
                Section {
                    Label(
                        "You are over 1 km away from this route",
                        systemImage: "location.slash.fill"
                    )
                    .font(.headline)
                    .foregroundStyle(.orange)
                }
                .listRowBackground(
                    Color(uiColor: .systemBackground)
                        .opacity(0.92)
                )
            }

            if activeSelectedStopID != nil || !isMoreThanOneKilometerAway {
                Section {
                Button {
                    scrollToNearestStop(
                        using: scrollProxy
                    )
                } label: {
                    CustomCurrentStopETAView(
                        stopName: displayedETAStop?
                            .stop?
                            .displayName(for: transitLanguage),
                        stopCode: nil,
                        showsStopName: false,
                        // RD-I2: Option C dashboard for KMB / LWB / CTB / NLB only.
                        usesModernDashboard: usesModernRouteHeader,
                        stopHeadingKey: usesModernRouteHeader
                            ? LocalizedStringKey(
                                activeSelectedStopID == nil ? "Nearest Stop" : "Selected Stop"
                            )
                            : nil,
                        isOriginStop: displayedETAStop?.isJourneyOriginStop ?? false,
                        etaResult: displayedETAStop.flatMap {
                            etaResults[$0.id]
                        },
                        isLoading: displayedETAStop.map {
                            loadingStopIds.contains($0.id) && !failedStopIds.contains($0.id)
                        } ?? false,
                        isUnavailable: displayedETAStop.map {
                            unavailableStopIds.contains($0.id)
                        } ?? false,
                        didFail: displayedETAStop.map {
                            failedStopIds.contains($0.id)
                        } ?? false
                    )
                    .frame(
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(displayedETAStop == nil)
                .id(nearestETAAnchor)
                .task(id: displayedETAStop?.id) {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }

                    guard let displayedETAStop else {
                        return
                    }

                    await loadETA(
                        for: displayedETAStop
                    )

                    guard
                        highlightsNearestETAOnAppear,
                        !didApplyInitialETAHighlight
                    else {
                        return
                    }

                    didApplyInitialETAHighlight = true

                    if accessibilityReduceMotion {
                        scrollProxy.scrollTo(
                            nearestETAAnchor,
                            anchor: .center
                        )
                    } else {
                        withAnimation(.easeInOut(duration: 0.45)) {
                            scrollProxy.scrollTo(
                                nearestETAAnchor,
                                anchor: .center
                            )
                        }
                    }

                    isNearestETAHighlighted = true

                    try? await Task.sleep(for: .seconds(1.2))
                    isNearestETAHighlighted = false
                }
            } header: {
                // RD-I2: modern ETA card integrates the selected-stop heading; hide redundant
                // external section header for eligible operators only. GMB / classic unchanged.
                if usesModernRouteHeader {
                    EmptyView()
                } else {
                    Button {
                        scrollToNearestStop(
                            using: scrollProxy
                        )
                    } label: {
                        Group {
                            if let stopName = displayedETAStop?
                                .stop?
                                .displayName(for: transitLanguage) {
                                HStack(spacing: 0) {
                                    Text(activeSelectedStopID == nil ? "Nearest Stop" : "Selected Stop")
                                    Text(
                                        verbatim: transitLanguage == .english
                                            ? ": "
                                            : "："
                                    )
                                    Text(verbatim: stopName)
                                }
                            } else {
                                Text(activeSelectedStopID == nil ? "Nearest Stop" : "Selected Stop")
                            }
                        }
                        .frame(
                            maxWidth: .infinity,
                            alignment: .leading
                        )
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(displayedETAStop == nil)
                }
            }
            .listRowBackground(
                RoundedRectangle(cornerRadius: 18)
                    .fill(
                        Color(uiColor: .systemBackground)
                            .opacity(0.92)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(
                                Color.accentColor,
                                lineWidth: isNearestETAHighlighted
                                    ? 3
                                    : 0
                            )
                    }
            )
                .animation(
                    accessibilityReduceMotion
                        ? nil
                        : .easeInOut(duration: 0.2),
                    value: isNearestETAHighlighted
                )
            }

            // MARK: - Stops

            Section {
                // RD-I3.2-A/B: stop-count + search live inside the card as the first row
                // (avoids List section-header padding that inflated ETA→list gap).
                if usesModernRouteHeader {
                    modernStopCountSearchRow
                        .listRowInsets(
                            EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 12)
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(
                            Color(uiColor: .systemBackground).opacity(0.92)
                        )
                }

                if usesModernRouteHeader, isStopSearchExpanded {
                    modernStopSearchField
                        .listRowInsets(
                            EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16)
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(
                            Color(uiColor: .systemBackground).opacity(0.92)
                        )
                }

                if usesModernRouteHeader,
                   isLocalStopSearchActive,
                   displayedStops.isEmpty {
                    Text(verbatim: noMatchingStopsText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                        .listRowInsets(
                            EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(
                            Color(uiColor: .systemBackground).opacity(0.92)
                        )
                }

                ForEach(
                    Array(displayedStops.enumerated()),
                    id: \.element.id
                ) { index, journeyStop in
                    let adjacency = usesModernRouteHeader
                        ? timelineAdjacency(for: journeyStop, in: displayedStops)
                        : (isFirst: index == 0, isLast: index == displayedStops.count - 1)
                    let isSelectedOccurrence =
                        journeyStop.id == displayedETAStop?.id
                    // Classic nearest highlight preserved for GMB / non-modern.
                    let classicNearestHighlight =
                        journeyStop.id == nearestJourneyStop?.id
                        && !isMoreThanOneKilometerAway
                    let rowHighlight = usesModernRouteHeader
                        ? isSelectedOccurrence
                        : classicNearestHighlight

                    if let stop = journeyStop.stop {
                        let hasTuenMaInterchange =
                            FeederBusInterchange.hasTuenMaBadge(
                                stopID: stop.id,
                                operatorIDs: operatorIds
                            )
                        // Continuity for Tuen Ma feeder: only when next visible stop is consecutive.
                        let continuesTimelineAfter =
                            !adjacency.isLast
                            || (!usesModernRouteHeader && index != orderedStops.count - 1)

                        VStack(alignment: .leading, spacing: 0) {
                            if usesModernRouteHeader, onSelectStop == nil {
                                // RD-I4: main content selects; trailing chevron opens StopDetailView.
                                HStack(alignment: .center, spacing: 0) {
                                    Button {
                                        selectModernStopOccurrence(journeyStop)
                                    } label: {
                                        StopRowView(
                                            journeyStop: journeyStop,
                                            isFirst: adjacency.isFirst,
                                            isLast: adjacency.isLast,
                                            stop: stop,
                                            boardingFareText: boardingFareText(for: journeyStop),
                                            operatorIds: operatorIds,
                                            isHighlighted: rowHighlight,
                                            usesModernLayout: true,
                                            isSelectedStop: isSelectedOccurrence,
                                            etaResult: etaResults[journeyStop.id],
                                            isLoadingETA: loadingStopIds.contains(journeyStop.id)
                                                && !failedStopIds.contains(journeyStop.id),
                                            isETAUnavailable: unavailableStopIds.contains(journeyStop.id),
                                            didETAFail: failedStopIds.contains(journeyStop.id)
                                        )
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(stop.displayName(for: transitLanguage))
                                    .accessibilityHint(Text(verbatim: selectStopAccessibilityHint))

                                    NavigationLink {
                                        StopDetailView(
                                            stop: stop,
                                            journey: journey,
                                            journeyStop: journeyStop
                                        )
                                    } label: {
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .navigationLinkIndicatorVisibility(.hidden)
                                    .accessibilityLabel(Text(verbatim: stopDetailsAccessibilityLabel))
                                }
                                .contextMenu {
                                    modernStopContextMenu(journeyStop: journeyStop, stop: stop)
                                }
                                .task {
                                    try? await Task.sleep(for: .milliseconds(350))
                                    guard !Task.isCancelled else { return }
                                    if journeyStop.stopPickDrop != "1" {
                                        await loadETA(for: journeyStop)
                                    }
                                }
                            } else {
                                NavigationLink {
                                    StopDetailView(
                                        stop: stop,
                                        journey: journey,
                                        journeyStop: journeyStop
                                    )
                                } label: {
                                    StopRowView(
                                        journeyStop: journeyStop,
                                        isFirst: adjacency.isFirst,
                                        isLast: adjacency.isLast,
                                        stop: stop,
                                        boardingFareText: boardingFareText(for: journeyStop),
                                        operatorIds: operatorIds,
                                        isHighlighted: rowHighlight,
                                        usesModernLayout: usesModernRouteHeader,
                                        isSelectedStop: usesModernRouteHeader && isSelectedOccurrence,
                                        etaResult: etaResults[journeyStop.id],
                                        isLoadingETA: loadingStopIds.contains(journeyStop.id)
                                            && !failedStopIds.contains(journeyStop.id),
                                        isETAUnavailable: unavailableStopIds.contains(journeyStop.id),
                                        didETAFail: failedStopIds.contains(journeyStop.id)
                                    )
                                    .task {
                                        try? await Task.sleep(for: .milliseconds(350))
                                        guard !Task.isCancelled else { return }
                                        if journeyStop.stopPickDrop != "1" {
                                            await loadETA(for: journeyStop)
                                        }
                                    }
                                }
                                .allowsHitTesting(onSelectStop == nil)
                                .overlay {
                                    if let onSelectStop {
                                        Button {
                                            onSelectStop(journeyStop)
                                        } label: {
                                            Color.clear
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(
                                            stop.displayName(for: transitLanguage)
                                        )
                                    }
                                }
                            }
                            if hasTuenMaInterchange {
                                FeederBusInterchangeLink(stopID: stop.id)
                                    .padding(.leading, 44)
                                    .padding(.bottom, 8)
                            }
                        }
                        .background(alignment: .leading) {
                            if hasTuenMaInterchange && continuesTimelineAfter {
                                JourneyStopLineContinuation(operatorIds: operatorIds)
                            }
                        }
                        .id(journeyStop.id)
                        .listRowInsets(
                            EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(stopListRowBackground(isSelected: rowHighlight && usesModernRouteHeader))
                        .accessibilityAddTraits(
                            usesModernRouteHeader && isSelectedOccurrence ? .isSelected : []
                        )
                    } else {
                        HStack(alignment: .top, spacing: 12) {
                            CustomStopLineView(
                                sequence: journeyStop.sequence,
                                isFirst: adjacency.isFirst,
                                isLast: adjacency.isLast,
                                operatorIds: operatorIds,
                                isHighlighted: rowHighlight,
                                highlightedMarkerColor: usesModernRouteHeader ? nil : .red,
                                showsConnector: false
                            )

                            Text("Stop unavailable")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 14)
                        }
                        .background(alignment: .leading) {
                            JourneyRouteTimelineConnector(
                                isFirst: adjacency.isFirst,
                                isLast: adjacency.isLast,
                                operatorIds: operatorIds
                            )
                        }
                        .id(journeyStop.id)
                        .listRowInsets(
                            EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(stopListRowBackground(isSelected: rowHighlight && usesModernRouteHeader))
                    }
                }
            } header: {
                // Modern: no section header (count/search are in-card rows). Classic/GMB unchanged.
                if usesModernRouteHeader {
                    EmptyView()
                } else {
                    classicStopsSectionHeader
                }
            }
            // RD-I3.1-B: opaque continuous section chrome (no clear gaps / page bleed-through).
            // Per-row backgrounds stay rectangular; List supplies outer section rounding.
            .listRowBackground(
                Color(uiColor: .systemBackground).opacity(0.92)
            )
        }
        .listRowSpacing(0)
        // RD-I3.2-B: modern inter-section spacing 4→2 to tighten ETA→stop-card gap further
        // after removing section-header chrome. Classic/GMB retain typed ListSectionSpacing.
        .modifier(
            ModernAwareListSectionSpacing(
                isModern: usesModernRouteHeader,
                classicSpacing: journeyListSectionSpacing
            )
        )
        .scrollContentBackground(.hidden)
        .busRouteBackground(for: journey.route)
        .contentMargins(
            .top,
            0,
            for: .scrollContent
        )
        .contentMargins(
            .bottom,
            UIDevice.current.userInterfaceIdiom == .pad ? 0 : 64,
            for: .scrollContent
        )
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(
            .inline
        )
        .onAppear {
            #if DEBUG
            print("[HKWay AdEligibility] JourneyStopListView appeared eligibility=\(allowsInlineRouteAd)")
            #endif
        }
        .onChange(of: journey.id) { _, _ in
            // Prevent stale search results across route / direction changes.
            collapseStopSearch()
            manuallySelectedStopID = nil
        }
        .onChange(of: selectedETAStopID) { _, newValue in
            // Map / parent selection updates the shared selected-stop identity.
            if let newValue {
                manuallySelectedStopID = newValue
            }
        }
        .toolbar {
            SidebarMenuToolbarItem()
            ToolbarItemGroup(placement: .topBarTrailing) {
                // RD-I1.1: eligible operators host direction + Transit Reminder + WaitingAction in header.
                if !usesModernRouteHeader, let reverseJourney {
                    Button {
                        switchDirection(to: reverseJourney)
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                    }
                    .accessibilityLabel(reverseDirectionAccessibilityLabel)
                }

                // Bell / Transit Reminder stays in nav only for classic (e.g. GMB) presentation.
                if !usesModernRouteHeader, journey.route != nil {
                    Button {
                        showsWatchJourneySetup = true
                    } label: {
                        Image(systemName: "bell")
                    }
                    .accessibilityLabel(journeyAlertAccessibilityLabel)
                }
            }
        }
        .sheet(isPresented: $showsWatchJourneySetup) {
            if let route = journey.route {
                WatchJourneySetupView(
                    route: route,
                    journeys: [journey],
                    language: transitLanguage,
                    userLocation: locationManager.location
                ) { snapshot, originSequence, destinationSequence in
                    JourneyAlertManager.shared.start(
                        snapshot: snapshot,
                        originSequence: originSequence,
                        destinationSequence: destinationSequence,
                        language: transitLanguage
                    )
                    liveActivityStatusMessage = JourneyAlertManager.shared.liveActivityStatusMessage
                    WatchSyncManager.shared.startJourney(
                        snapshot,
                        originSequence: originSequence,
                        destinationSequence: destinationSequence
                    )
                }
            }
        }
        .sheet(item: $quickAddContext) { context in
            HomePlannerQuickAddSheet(context: context) { success in
                presentQuickAddSuccess(success)
            }
        }
        .sheet(item: $mapPreviewStop) { stop in
            modernStopMapSheet(stop: stop)
        }
        .overlay(alignment: .bottom) {
            if let quickAddSuccessBanner {
                HomePlannerQuickAddSuccessBanner(
                    content: quickAddSuccessBanner,
                    language: transitLanguage
                )
                .padding(.horizontal, 16)
                // Sit above the existing floating bottom chrome (~64 pt content margin).
                .padding(.bottom, UIDevice.current.userInterfaceIdiom == .pad ? 16 : 72)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .alert(
            "Favorite Bus Stop Limit Reached",
            isPresented: $showsFavoriteStopLimit
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Free allows up to 5 favorite bus stops. Remove one before adding another, or upgrade to Full for unlimited favorites.")
        }
        .alert(
            "Live Activity Unavailable",
            isPresented: Binding(
                get: { liveActivityStatusMessage != nil },
                set: { if !$0 { liveActivityStatusMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { liveActivityStatusMessage = nil }
        } message: {
            Text(liveActivityStatusMessage ?? "")
        }
        .task {
            locationManager.requestLocation(requestPermission: true)
        }
        .task(id: journey.id) {
            reverseJourney = nil

            // Let the navigation transition finish before traversing the
            // SwiftData relationships needed to find the opposite journey.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }

            reverseJourney = findReverseJourney(for: journey)
        }
        }
    }

    private func operatorIds(for route: RouteEntity) -> Set<String> {
        Set(route.operators.flatMap {
            $0.id.split(separator: "+").map(String.init)
        })
    }

    private func normalizedEndpoint(_ name: String) -> String {
        name
            .replacingOccurrences(
                of: "(CIRCULAR)",
                with: "",
                options: .caseInsensitive
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private func switchDirection(to newJourney: JourneyEntity) {
        etaResults = [:]
        loadingStopIds = []
        unavailableStopIds = []
        failedStopIds = []
        isNearestETAHighlighted = false
        didApplyInitialETAHighlight = false
        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.25)) {
            selectedJourney = newJourney
            onJourneyChange?(newJourney)
        }
        locationManager.requestLocation(force: true, requestPermission: true)
    }

    /// RD-I1.2: balanced icon+label columns with subtle separators; theme accent on direction.
    @ViewBuilder
    private var modernHeaderActions: some View {
        let showsDirection = reverseJourney != nil
        let showsReminder = journey.route != nil
        let showsWaiting = journey.route != nil

        HStack(alignment: .center, spacing: 0) {
            if showsDirection, let reverseJourney {
                Button {
                    switchDirection(to: reverseJourney)
                } label: {
                    Label(switchDirectionHeaderLabel, systemImage: "arrow.left.arrow.right")
                        .labelStyle(RouteHeaderVerticalActionLabelStyle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(reverseDirectionAccessibilityLabel)
                .frame(maxWidth: .infinity)
            }

            if showsDirection, showsReminder || showsWaiting {
                RouteHeaderActionSeparator()
            }

            if showsReminder {
                Button {
                    showsWatchJourneySetup = true
                } label: {
                    Label(transitReminderHeaderLabel, systemImage: "bell")
                        .labelStyle(RouteHeaderVerticalActionLabelStyle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel(journeyAlertAccessibilityLabel)
                .frame(maxWidth: .infinity)
            }

            if showsReminder, showsWaiting {
                RouteHeaderActionSeparator()
            }

            if showsWaiting, let route = journey.route {
                // WaitingAction keeps its own .tint(.blue) / dynamic labels.
                WaitingAction(source: .route(route.id, journey.id))
                    .labelStyle(RouteHeaderVerticalActionLabelStyle())
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func scrollToNearestStop(
        using scrollProxy: ScrollViewProxy
    ) {
        guard let displayedETAStop else {
            return
        }

        if accessibilityReduceMotion {
            scrollProxy.scrollTo(
                displayedETAStop.id,
                anchor: .center
            )
        } else {
            withAnimation {
                scrollProxy.scrollTo(
                    displayedETAStop.id,
                    anchor: .center
                )
            }
        }
    }

    /// RD-I4: select occurrence only — no scroll jump, no navigation.
    private func selectModernStopOccurrence(_ journeyStop: JourneyStopEntity) {
        if manuallySelectedStopID == journeyStop.id {
            return
        }
        manuallySelectedStopID = journeyStop.id
        guard journeyStop.stopPickDrop != "1" else { return }
        Task {
            await loadETA(for: journeyStop)
        }
    }

    @ViewBuilder
    private func modernStopContextMenu(
        journeyStop: JourneyStopEntity,
        stop: StopEntity
    ) -> some View {
        Button {
            beginQuickAddToMyJourneys(journeyStop: journeyStop, stop: stop)
        } label: {
            Label(addToHomePlannerLabel, systemImage: "calendar.badge.plus")
        }

        Button {
            toggleFavoriteStop(stopID: stop.id)
        } label: {
            Label(
                favoriteStopIds.contains(stop.id) ? "Remove from Favorites" : "Add to Favorites",
                systemImage: favoriteStopIds.contains(stop.id) ? "bookmark.fill" : "bookmark"
            )
        }

        if journey.route != nil {
            Button {
                showsWatchJourneySetup = true
            } label: {
                Label(transitReminderHeaderLabel, systemImage: "bell")
            }
        }

        // Preserve established availability: only offer map when corrected coords exist.
        let corrected = StopCoordinateCorrection.values(
            stopID: stop.id,
            latitude: stop.latitude,
            longitude: stop.longitude
        )
        if corrected.latitude != 0 || corrected.longitude != 0 {
            Button {
                mapPreviewStop = stop
            } label: {
                Label(viewOnMapLabel, systemImage: "map")
            }
        }
    }

    /// RD-I4.1-B1: capture the long-pressed occurrence — not the selected ETA stop.
    private func beginQuickAddToMyJourneys(journeyStop: JourneyStopEntity, stop: StopEntity) {
        guard let route = journey.route else { return }
        quickAddContext = HomePlannerQuickAddContext(
            route: route,
            journey: journey,
            journeyStop: journeyStop,
            stop: stop,
            allowedOperatorIDs: Set(operatorIds).intersection(
                HomePlannerBusETAIdentityBuilder.modernBusOperatorIDs
            )
        )
    }

    private func presentQuickAddSuccess(_ content: HomePlannerQuickAddSuccessContent) {
        if accessibilityReduceMotion {
            quickAddSuccessBanner = content
        } else {
            withAnimation(.easeInOut(duration: 0.25)) {
                quickAddSuccessBanner = content
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            if accessibilityReduceMotion {
                quickAddSuccessBanner = nil
            } else {
                withAnimation(.easeInOut(duration: 0.25)) {
                    quickAddSuccessBanner = nil
                }
            }
        }
    }

    private func toggleFavoriteStop(stopID: String) {
        var ids = favoriteStopIds
        if ids.contains(stopID) {
            ids.remove(stopID)
        } else {
            let policy = AppAccessPolicy(tier: purchaseManager.accessTier)
            guard policy.allowsAddition(
                to: .favoriteBusStops,
                existingCount: ids.count,
                isAlreadySaved: false
            ) else {
                showsFavoriteStopLimit = true
                return
            }
            ids.insert(stopID)
        }
        favoriteStopIdsValue = ids.sorted().joined(separator: "\n")
    }

    private func modernStopMapSheet(stop: StopEntity) -> some View {
        let corrected = StopCoordinateCorrection.values(
            stopID: stop.id,
            latitude: stop.latitude,
            longitude: stop.longitude
        )
        let coordinate = CLLocationCoordinate2D(
            latitude: corrected.latitude,
            longitude: corrected.longitude
        )
        return NavigationStack {
            Map(
                initialPosition: .region(
                    MKCoordinateRegion(
                        center: coordinate,
                        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
                    )
                ),
                interactionModes: [.pan, .zoom]
            ) {
                Marker(stop.displayName(for: transitLanguage), coordinate: coordinate)
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(stop.displayName(for: transitLanguage))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { mapPreviewStop = nil }
                }
            }
        }
    }

    private func distance(
        from userLocation: CLLocation,
        to journeyStop: JourneyStopEntity
    ) -> CLLocationDistance {
        guard let stop = journeyStop.stop else {
            return .greatestFiniteMagnitude
        }

        return userLocation.distance(
            from: CLLocation(
                latitude: stop.latitude,
                longitude: stop.longitude
            )
        )
    }

    // MARK: - Stop ETA

    @MainActor
    private func loadETA(
        for journeyStop:
            JourneyStopEntity
    ) async {

        let stopId = journeyStop.id
        let requestedJourney = journey

        guard etaResults[stopId] == nil,
              !unavailableStopIds.contains(stopId),
              loadingStopIds.insert(stopId).inserted else {
            return
        }

        defer {
            if journey.id == requestedJourney.id {
                loadingStopIds.remove(stopId)
            }
        }

        // Give a failed visible row one retry at the existing ETA refresh cadence.
        for attempt in 0...1 {
            guard !Task.isCancelled, journey.id == requestedJourney.id else { return }

            do {
                let result = try await RouteETAResolver().resolve(
                    journey: requestedJourney,
                    journeyStop: journeyStop,
                    modelContext: modelContext
                )
                guard !Task.isCancelled, journey.id == requestedJourney.id else { return }

                failedStopIds.remove(stopId)
                if let result {
                    etaResults[stopId] = result
                } else {
                    unavailableStopIds.insert(stopId)
                }
                return
            } catch {
                guard !Task.isCancelled, journey.id == requestedJourney.id else { return }
                failedStopIds.insert(stopId)
                if attempt == 0 {
                    do {
                        try await Task.sleep(for: ETARefreshCoordinator.refreshInterval)
                    } catch {
                        return
                    }
                }
            }
        }
    }

}

private struct JourneyStopLineContinuation: View {
    let operatorIds: [String]

    var body: some View {
        JourneyRouteTimelineConnector(
            isFirst: false,
            isLast: false,
            operatorIds: operatorIds
        )
    }
}

/// RD-I3.1-D / RD-I3.2-B: CGFloat spacing for modern; preserve typed ListSectionSpacing for classic/GMB.
private struct ModernAwareListSectionSpacing: ViewModifier {
    let isModern: Bool
    let classicSpacing: ListSectionSpacing

    @ViewBuilder
    func body(content: Content) -> some View {
        if isModern {
            // Was 4 after I3.1; I3.2 tightens to 2 once stop-count leaves the section header.
            content.listSectionSpacing(2)
        } else {
            content.listSectionSpacing(classicSpacing)
        }
    }
}


// MARK: - Stop Row

private struct StopRowView: View {

    @Environment(\.transitLanguage)
    private var transitLanguage

    @Environment(\.locale)
    private var locale

    let journeyStop:
        JourneyStopEntity

    let isFirst: Bool

    let isLast: Bool

    let stop:
        StopEntity

    let boardingFareText: String?

    let operatorIds: [String]

    let isHighlighted: Bool

    /// RD-I3: opt-in modern stop-row presentation (KMB / LWB / CTB / NLB). Classic/GMB unchanged.
    var usesModernLayout: Bool = false

    /// Selected occurrence highlight (modern only). Distinct from classic nearest-stop red marker.
    var isSelectedStop: Bool = false

    let etaResult:
        RouteETAResult?

    let isLoadingETA: Bool

    let isETAUnavailable: Bool

    let didETAFail: Bool

    var body: some View {

        // Overlay the separator so CustomStopLineView's vertical connector
        // spans the full row height and stays continuous across variable ETA/
        // remark heights (divider no longer inserts a gap between rows).
        HStack(
            alignment: .center,
            spacing: 12
        ) {

            CustomStopLineView(
                sequence:
                    journeyStop.sequence,
                isFirst: isFirst,
                isLast: isLast,
                operatorIds: operatorIds,
                isHighlighted: isHighlighted,
                markerLabel: nil,
                // Modern selected node uses operator color (nil); classic nearest keeps red.
                highlightedMarkerColor: usesModernLayout ? nil : .red,
                showsConnector: false
            )

            VStack(
                alignment: .leading,
                spacing: 2
            ) {

                Text(stop.displayName(for: transitLanguage))
                    .font(stopNameFont)
                    .fontWeight(stopNameWeight)
                    .multilineTextAlignment(.leading)

                if let boardingFareText {
                    Text(boardingFareText)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(.secondary)
                }

                if let stopRoleText {
                    Text(stopRoleText)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(
                            journeyStop.stopPickDrop == "1"
                                ? Color.secondary
                                : Color.accentColor
                        )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // MARK: ETA

            Group {
                if journeyStop.stopPickDrop == "1" {
                    EmptyView()
                } else if isLoadingETA {
                    ProgressView()
                        .controlSize(.small)

                } else if isETAUnavailable {

                    Text("Unavailable")
                        .font(.caption)
                        .foregroundStyle(
                            .secondary
                        )

                } else if didETAFail {

                    Text(verbatim: transitLanguage.newsText(
                        "Temporarily unavailable",
                        "暫未能取得",
                        "暂未能获取"
                    ))
                        .font(.caption)
                        .foregroundStyle(
                            .secondary
                        )

                } else {

                    TimelineView(
                        .periodic(
                            from: .now,
                            by: 1
                        )
                    ) { context in

                        let records = etaResult?.etaRecords ?? []
                        let upcoming = TransitETA.upcoming(in: records, at: context.date, limit: 3)
                        let arrivals = upcoming.compactMap(\.estimatedArrival)
                        let hasNotices = records.contains {
                            $0.estimatedArrival == nil && $0.serviceRemarkText(for: transitLanguage) != nil
                        }

                        VStack(alignment: .trailing, spacing: 2) {
                        if !arrivals.isEmpty {
                            ETAStackView(
                                values: arrivals.map {
                                    etaText(
                                        for: $0,
                                        relativeTo: context.date
                                    )
                                },
                                remarks: upcoming.map { $0.serviceRemarkText(for: transitLanguage) }
                            )

                        } else if etaResult != nil && !hasNotices {

                            Text("No ETA")
                                .font(.caption)
                                .foregroundStyle(
                                    .secondary
                                )
                        }
                        ETAServiceNoticeRows(records: records, language: transitLanguage)
                        }
                    }
                }
            }
            .frame(alignment: .trailing)
        }
        .padding(.vertical, usesModernLayout ? 7 : 8)
        .background(alignment: .leading) {
            JourneyRouteTimelineConnector(
                isFirst: isFirst,
                isLast: isLast,
                operatorIds: operatorIds
            )
        }
        .overlay(alignment: .bottom) {
            if !isLast {
                Divider()
                    .opacity(usesModernLayout ? 0.28 : 0.35)
                    .padding(.leading, 44)
            }
        }
    }

    private var stopNameFont: Font {
        if usesModernLayout {
            return .body
        }
        return isHighlighted ? .title3 : .body
    }

    private var stopNameWeight: Font.Weight {
        if usesModernLayout {
            return isSelectedStop ? .semibold : .regular
        }
        return isHighlighted ? .bold : .regular
    }

    private var stopRoleText: String? {
        switch journeyStop.stopPickDrop {
        case "1":
            switch transitLanguage {
            case .english: "Alighting only"
            case .traditionalChinese: "只供落客"
            case .simplifiedChinese: "只供下客"
            }
        case "2":
            switch transitLanguage {
            case .english: "Boarding only"
            case .traditionalChinese: "只供上客"
            case .simplifiedChinese: "只供上客"
            }
        default:
            nil
        }
    }

    // MARK: - ETA Text

    private func etaText(
        for arrival: Date,
        relativeTo date: Date
    ) -> String {

        let seconds =
            max(
                0,
                Int(
                    arrival
                        .timeIntervalSince(
                            date
                        )
                )
            )

        let minutes =
            seconds / 60

        if minutes == 0 {
            return BusETAImminentCopy.text(
                isOriginStop: journeyStop.isJourneyOriginStop,
                language: transitLanguage
            )
        }

        switch transitLanguage {
        case .english:
            return "\(minutes) min"
        case .traditionalChinese:
            return "\(minutes) 分鐘"
        case .simplifiedChinese:
            return "\(minutes) 分钟"
        }
    }
}
