//
//  JourneyMapView.swift
//  HK Way
//
//  Created by Ken on 11/8/2026.
//

import SwiftUI
import SwiftData
import MapKit

struct JourneyMapView: View {

    @Environment(\.transitLanguage)
    private var transitLanguage

    @Environment(\.openURL)
    private var openURL

    @Environment(\.modelContext)
    private var modelContext

    @AppStorage(MapAppPreference.storageKey)
    private var selectedMapApp =
        MapAppPreference.appleMaps.rawValue

    let journey: JourneyEntity
    var highlightedStopID: String?
    var onSelectStop: ((JourneyStopEntity) -> Void)?

    init(
        journey: JourneyEntity,
        highlightedStopID: String? = nil,
        onSelectStop: ((JourneyStopEntity) -> Void)? = nil
    ) {
        self.journey = journey
        self.highlightedStopID = highlightedStopID
        self.onSelectStop = onSelectStop
    }

    private struct MapJourneyShape {
        let journeyID: String
        let coordinates: [CLLocationCoordinate2D]
    }

    @State private var mapShape: MapJourneyShape?

    @State
    private var operatorStopCoordinates:
        [Int: CLLocationCoordinate2D] = [:]

    @State
    private var cameraPosition: MapCameraPosition = .automatic

    private var orderedStops: [JourneyStopEntity] {
        journey.journeyStops.sorted {
            $0.sequence < $1.sequence
        }
    }

    private var coordinates: [CLLocationCoordinate2D] {
        orderedStops.compactMap { journeyStop in
            stopCoordinate(for: journeyStop)
        }
    }

    // MARK: - Circular Journey

    private var isCircularJourney: Bool {
        guard
            let firstStop = orderedStops.first?.stop,
            let lastStop = orderedStops.last?.stop
        else {
            return false
        }

        return firstStop.id == lastStop.id
    }

    // MARK: - Map Position

    private var mapPosition: MapCameraPosition {
        guard !coordinates.isEmpty else {
            return .automatic
        }

        let latitudes = coordinates.map(\.latitude)
        let longitudes = coordinates.map(\.longitude)

        guard
            let minLatitude = latitudes.min(),
            let maxLatitude = latitudes.max(),
            let minLongitude = longitudes.min(),
            let maxLongitude = longitudes.max()
        else {
            return .automatic
        }

        let center = CLLocationCoordinate2D(
            latitude: (minLatitude + maxLatitude) / 2,
            longitude: (minLongitude + maxLongitude) / 2
        )

        let latitudeDelta = max(
            (maxLatitude - minLatitude) * 1.4,
            0.005
        )

        let longitudeDelta = max(
            (maxLongitude - minLongitude) * 1.4,
            0.005
        )

        return .region(
            MKCoordinateRegion(
                center: center,
                span: MKCoordinateSpan(
                    latitudeDelta: latitudeDelta,
                    longitudeDelta: longitudeDelta
                )
            )
        )
    }

    private var initialMapPosition: MapCameraPosition {
        guard let highlightedStopID,
              let highlightedStop = orderedStops.first(where: {
                  $0.id == highlightedStopID
              }),
              let coordinate = stopCoordinate(for: highlightedStop) else {
            return mapPosition
        }

        return .region(focusedRegion(around: coordinate))
    }

    // MARK: - Body

    var body: some View {
        Map(
            position: $cameraPosition,
            interactionModes: [
                .pan,
                .zoom,
                .rotate
            ]
        ) {

            // MARK: Journey Path

            if let mapShape, mapShape.journeyID == journey.id {
                MapPolyline(
                    coordinates: mapShape.coordinates
                )
                .stroke(
                    .blue,
                    lineWidth: 4
                )
            }

            // MARK: Stop Markers

            ForEach(
                Array(orderedStops.enumerated()),
                id: \.element.id
            ) { index, journeyStop in

                if let stop = journeyStop.stop {

                    let coordinate = stopCoordinate(
                        for: journeyStop
                    ) ?? CLLocationCoordinate2D(
                        latitude: stop.latitude,
                        longitude: stop.longitude
                    )

                    let isFirst =
                        index == 0

                    let isLast =
                        index == orderedStops.count - 1

                    // Circular journey:
                    //
                    // The first and last JourneyStopEntity
                    // represent the same physical stop.
                    //
                    // Draw the annotation only for the first
                    // occurrence so we don't get two markers
                    // on top of each other.

                    if isCircularJourney && isFirst {

                        Annotation(
                            "Start / End",
                            coordinate: coordinate
                        ) {
                            stopAnnotationButton(for: journeyStop) {
                                CircularEndpointAnnotation(
                                    stopCode: journeyStop.publicStopCode,
                                    isHighlighted: journeyStop.id == highlightedStopID
                                )
                            }
                        }

                    } else if isCircularJourney && isLast {

                        // Intentionally don't draw another
                        // annotation at the same physical stop.

                    } else if isFirst {

                        Annotation(
                            "Start",
                            coordinate: coordinate
                        ) {
                            stopAnnotationButton(for: journeyStop) {
                                EndpointAnnotation(
                                    title: "Start",
                                    sequence: journeyStop.sequence,
                                    stopCode: journeyStop.publicStopCode,
                                    systemImage: "play.circle.fill",
                                    isHighlighted: journeyStop.id == highlightedStopID
                                )
                            }
                        }

                    } else if isLast {

                        Annotation(
                            "End",
                            coordinate: coordinate
                        ) {
                            stopAnnotationButton(for: journeyStop) {
                                EndpointAnnotation(
                                    title: "End",
                                    sequence: journeyStop.sequence,
                                    stopCode: journeyStop.publicStopCode,
                                    systemImage: "flag.circle.fill",
                                    isHighlighted: journeyStop.id == highlightedStopID
                                )
                            }
                        }

                    } else {

                        Annotation(
                            "\(journeyStop.sequence). \(stop.displayName(for: transitLanguage))",
                            coordinate: coordinate
                        ) {
                            stopAnnotationButton(for: journeyStop) {
                                IntermediateStopAnnotation(
                                    sequence: journeyStop.sequence,
                                    stopCode: journeyStop.publicStopCode,
                                    isHighlighted: journeyStop.id == highlightedStopID
                                )
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(
            journey.route?.number ?? "Journey Map"
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            SidebarMenuToolbarItem()
            ToolbarItem(placement: .topBarTrailing) {
                if let externalMapURL {
                    Button {
                        openExternalMap(
                            externalMapURL
                        )
                    } label: {
                        Image(
                            systemName: "arrow.up.right.square"
                        )
                    }
                    .accessibilityLabel(
                        "Open in \(mapApp.displayName)"
                    )
                }
            }
        }
        .task(id: journey.id) {
            cameraPosition = initialMapPosition
            mapShape = nil
            operatorStopCoordinates = [:]
            loadOperatorStopCoordinates()

            if let highlightedStopID,
               let highlightedStop = orderedStops.first(where: {
                   $0.id == highlightedStopID
               }),
               let coordinate = stopCoordinate(for: highlightedStop) {
                cameraPosition = .region(focusedRegion(around: coordinate))
            }

            let journeyID = journey.id
            // The shape belongs to this exact journey, including direction and service variant.
            // Stop coordinates are for markers only.
            guard let shape = try? await JourneyShapeStore.shared.shape(for: journeyID),
                  !Task.isCancelled else { return }
            let path = shape.coordinates.map {
                CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
            }
            guard let first = path.first,
                  path.allSatisfy({ CLLocationCoordinate2DIsValid($0) && ($0.latitude != 0 || $0.longitude != 0) }),
                  path.contains(where: { $0.latitude != first.latitude || $0.longitude != first.longitude })
            else { return }
            mapShape = MapJourneyShape(journeyID: journeyID, coordinates: path)
        }
        .onChange(of: highlightedStopID) { _, newStopID in
            guard let newStopID,
                  let highlightedStop = orderedStops.first(where: {
                      $0.id == newStopID
                  }),
                  let coordinate = stopCoordinate(for: highlightedStop) else {
                return
            }

            withAnimation(.easeInOut(duration: 0.35)) {
                cameraPosition = .region(focusedRegion(around: coordinate))
            }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private func stopAnnotationButton<Content: View>(
        for journeyStop: JourneyStopEntity,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button {
            focusMap(on: journeyStop)
            onSelectStop?(journeyStop)
        } label: {
            content()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            journeyStop.stop?.displayName(for: transitLanguage)
                ?? "Stop \(journeyStop.sequence)"
        )
        .accessibilityHint(
            onSelectStop == nil
                ? "Focus map on this stop"
                : "Show ETA for this stop"
        )
    }

    private func focusMap(on journeyStop: JourneyStopEntity) {
        guard let coordinate = stopCoordinate(for: journeyStop) else { return }
        withAnimation(.easeInOut(duration: 0.35)) {
            cameraPosition = .region(
                focusedRegion(around: coordinate)
            )
        }
    }

    private func focusedRegion(
        around coordinate: CLLocationCoordinate2D
    ) -> MKCoordinateRegion {
        let diameter: CLLocationDistance = 280
        let latitudeDelta = diameter / 111_132
        let longitudeScale = max(
            cos(coordinate.latitude * .pi / 180),
            0.01
        )
        let longitudeDelta = diameter / (111_320 * longitudeScale)

        return MKCoordinateRegion(
            // R3.1 dedicated full-screen map: center on the stop (no stop-sheet clearance).
            center: coordinate,
            span: MKCoordinateSpan(
                latitudeDelta: latitudeDelta,
                longitudeDelta: longitudeDelta
            )
        )
    }

    private func stopCoordinate(
        for journeyStop: JourneyStopEntity
    ) -> CLLocationCoordinate2D? {
        if let coordinate = operatorStopCoordinates[
            journeyStop.sequence
        ] {
            return coordinate
        }

        guard let stop = journeyStop.stop else {
            return nil
        }

        return CLLocationCoordinate2D(
            latitude: stop.latitude,
            longitude: stop.longitude
        )
    }

    private func loadOperatorStopCoordinates() {
        let journeyId = journey.id
        let descriptor = FetchDescriptor<
            OperatorStopReferenceEntity
        >(
            predicate: #Predicate {
                $0.journeyId == journeyId
            }
        )

        guard let references = try? modelContext.fetch(
            descriptor
        ) else {
            operatorStopCoordinates = [:]
            return
        }

        operatorStopCoordinates = references.reduce(
            into: [:]
        ) { result, reference in
            guard
                result[reference.sequence] == nil,
                let latitude = reference.operatorLatitude,
                let longitude = reference.operatorLongitude
            else {
                return
            }

            result[reference.sequence] = CLLocationCoordinate2D(
                latitude: latitude,
                longitude: longitude
            )
        }
    }

    // MARK: - External Map

    private var externalMapURL: URL? {
        guard
            let origin = orderedStops.first?.stop,
            let destination = orderedStops.last?.stop
        else {
            return nil
        }

        if isCircularJourney {
            return mapURL(
                for: origin,
                using: mapApp
            )
        }

        return directionsURL(
            from: origin,
            to: destination,
            using: mapApp
        )
    }

    private var mapApp: MapAppPreference {
        MapAppPreference(rawValue: selectedMapApp)
            ?? .appleMaps
    }

    private func openExternalMap(
        _ url: URL
    ) {
        openURL(url)
    }

    private func directionsURL(
        from origin: StopEntity,
        to destination: StopEntity,
        using mapApp: MapAppPreference
    ) -> URL? {
        var components = URLComponents()
        components.scheme = "https"

        switch mapApp {
        case .appleMaps:
            components.host = "maps.apple.com"
            components.path = "/"
            components.queryItems = [
                URLQueryItem(
                    name: "saddr",
                    value: coordinateText(for: origin)
                ),
                URLQueryItem(
                    name: "daddr",
                    value: coordinateText(for: destination)
                ),
                URLQueryItem(name: "dirflg", value: "r")
            ]

        case .googleMaps:
            components.host = "www.google.com"
            components.path = "/maps/dir/"
            components.queryItems = [
                URLQueryItem(name: "api", value: "1"),
                URLQueryItem(
                    name: "origin",
                    value: coordinateText(for: origin)
                ),
                URLQueryItem(
                    name: "destination",
                    value: coordinateText(for: destination)
                ),
                URLQueryItem(name: "travelmode", value: "transit")
            ]
        }

        return components.url
    }

    private func mapURL(
        for stop: StopEntity,
        using mapApp: MapAppPreference
    ) -> URL? {
        var components = URLComponents()
        components.scheme = "https"

        switch mapApp {
        case .appleMaps:
            components.host = "maps.apple.com"
            components.path = "/"
            components.queryItems = [
                URLQueryItem(
                    name: "ll",
                    value: coordinateText(for: stop)
                ),
                URLQueryItem(
                    name: "q",
                    value: stop.displayName(
                        for: transitLanguage
                    )
                )
            ]

        case .googleMaps:
            components.host = "www.google.com"
            components.path = "/maps/search/"
            components.queryItems = [
                URLQueryItem(name: "api", value: "1"),
                URLQueryItem(
                    name: "query",
                    value: coordinateText(for: stop)
                )
            ]
        }

        return components.url
    }

    private func coordinateText(
        for stop: StopEntity
    ) -> String {
        "\(stop.latitude),\(stop.longitude)"
    }
}


// MARK: - Stop Annotation

private struct IntermediateStopAnnotation: View {
    let sequence: Int
    let stopCode: String?
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text("\(sequence)")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(isHighlighted ? Color.red : Color.blue, in: Circle())
                .overlay {
                    Circle().stroke(.white, lineWidth: 2)
                }

            if let stopCode, !stopCode.isEmpty {
                StopCodeAnnotationLabel(code: stopCode)
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
    }
}


// MARK: - Endpoint Annotation

private struct EndpointAnnotation: View {

    let title: LocalizedStringKey
    let sequence: Int
    let stopCode: String?
    let systemImage: String
    let isHighlighted: Bool

    var body: some View {
        VStack(spacing: 2) {

            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(isHighlighted ? Color.red : Color.accentColor)

            Text(title)
                .font(.caption2)
                .fontWeight(.semibold)

            Text("\(sequence)")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if let stopCode, !stopCode.isEmpty {
                StopCodeAnnotationLabel(code: stopCode)
            }
        }
    }
}


// MARK: - Circular Endpoint Annotation

private struct CircularEndpointAnnotation: View {

    let stopCode: String?
    let isHighlighted: Bool

    var body: some View {
        VStack(spacing: 2) {

            Image(
                systemName: "arrow.trianglehead.2.clockwise.circle.fill"
            )
            .font(.title2)
            .foregroundStyle(isHighlighted ? Color.red : Color.accentColor)

            Text("Start / End")
                .font(.caption2)
                .fontWeight(.semibold)

            if let stopCode, !stopCode.isEmpty {
                StopCodeAnnotationLabel(code: stopCode)
            }
        }
    }
}

private struct StopCodeAnnotationLabel: View {
    let code: String

    var body: some View {
        Text(verbatim: code)
            .font(.caption2.bold())
            .foregroundStyle(.primary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule().stroke(Color.primary.opacity(0.18), lineWidth: 0.5)
            }
    }
}
