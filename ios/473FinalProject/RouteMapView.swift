import MapKit
import SwiftUI

/// A map with a run's route drawn on it. SwiftUI's Map can't draw lines
/// before iOS 17, so this wraps MKMapView.
struct RouteMapView: UIViewRepresentable {
    /// One line per segment; pauses leave a gap.
    var segments: [[CLLocationCoordinate2D]]
    /// Live mode: show the user's position and follow it. Otherwise the map
    /// zooms to fit the route.
    var followsUser = false

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.showsUserLocation = followsUser
        if followsUser {
            map.setUserTrackingMode(.follow, animated: false)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        let pointCount = segments.reduce(0) { $0 + $1.count }
        guard pointCount != coordinator.drawnPointCount || segments.count != coordinator.drawnSegmentCount
        else { return }
        coordinator.drawnPointCount = pointCount
        coordinator.drawnSegmentCount = segments.count

        map.removeOverlays(map.overlays)
        let lines = segments.filter { $0.count >= 2 }.map { MKPolyline(coordinates: $0, count: $0.count) }
        map.addOverlays(lines)

        map.removeAnnotations(map.annotations.filter { !($0 is MKUserLocation) })
        if !followsUser, let first = segments.first(where: { !$0.isEmpty })?.first,
           let last = segments.last(where: { !$0.isEmpty })?.last {
            map.addAnnotations([
                RouteEndpoint(coordinate: first, kind: .start),
                RouteEndpoint(coordinate: last, kind: .finish),
            ])
        }

        guard !followsUser else { return }
        let first = segments.first(where: { !$0.isEmpty })?.first
        // Wait a turn so the map has its size before zooming to fit.
        DispatchQueue.main.async {
            if !lines.isEmpty {
                let rect = lines.dropFirst().reduce(lines[0].boundingMapRect) { $0.union($1.boundingMapRect) }
                map.setVisibleMapRect(
                    rect, edgePadding: UIEdgeInsets(top: 40, left: 40, bottom: 40, right: 40), animated: false
                )
            } else if let first {
                map.setRegion(
                    MKCoordinateRegion(center: first, latitudinalMeters: 400, longitudinalMeters: 400),
                    animated: false
                )
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var drawnPointCount = -1
        var drawnSegmentCount = -1

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = .systemIndigo
            renderer.lineWidth = 5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let endpoint = annotation as? RouteEndpoint else { return nil }
            let view = MKMarkerAnnotationView(annotation: endpoint, reuseIdentifier: "endpoint")
            view.markerTintColor = endpoint.kind == .start ? .systemGreen : .systemRed
            view.glyphImage = UIImage(systemName: endpoint.kind == .start ? "play.fill" : "flag.checkered")
            view.displayPriority = .required
            return view
        }
    }
}

private final class RouteEndpoint: NSObject, MKAnnotation {
    enum Kind { case start, finish }

    let coordinate: CLLocationCoordinate2D
    let kind: Kind

    init(coordinate: CLLocationCoordinate2D, kind: Kind) {
        self.coordinate = coordinate
        self.kind = kind
    }
}
