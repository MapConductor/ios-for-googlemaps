import CoreGraphics
import CoreLocation
import GoogleMaps
@_spi(MapConductorDriver) import MapConductorCore

@MainActor
final class GoogleMapMarkerRenderer: MarkerOverlayRendererProtocol, MarkerDrawOrderFrameReceiver {
    typealias ActualMarker = GMSMarker

    /// 同じ zIndex の中を何段に分けるか。±(zIndexSpan + 1) × 2^19 ≈ ±1.07e9 で Int32 に収まる。
    /// 緯度で約 0.00034 度（数十 m）ごとに区別できる。
    static let zIndexTieSteps = 1 << 19

    private static let maxConcurrentAnimations = 30
    private static let minAnimationUpdateInterval: CFTimeInterval = 1.0 / 4.0

    weak var mapView: GMSMapView?
    /// 重なり順を出すときの地図の向き（``MarkerDrawOrder``）。回すとコントローラが差し替える。
    private var drawOrderFrame: MarkerDrawOrder.Frame = .northUp
    private let markerManager: MarkerManager<GMSMarker>
    /// The overlay runs of each marker's animations: the latest one shows the marker.
    private let animationRuns = MarkerAnimationRuns()
    private var markerAnimationRunners: [String: MarkerAnimationRunner] = [:]
    private var deferredAnimateAttemptsById: [String: Int] = [:]
    private var lastAnimationUpdateTimeById: [String: CFTimeInterval] = [:]
    private var lastChangeBatchTime: CFTimeInterval = 0
    private var pendingChangeParams: [MarkerOverlayChangeParams<GMSMarker>] = []
    private var pendingChangeTask: Task<Void, Never>?

    var animateStartListener: OnMarkerEventHandler?
    var animateEndListener: OnMarkerEventHandler?

    /// When set, drop/bounce animations run on the screen-space overlay layer
    /// (projection-independent: correct on tilted/rotated/globe views) and the
    /// native marker is hidden for the duration via opacity.
    var animationOverlay: (any MarkerAnimationOverlayHost)?

    init(mapView: GMSMapView?, markerManager: MarkerManager<GMSMarker>) {
        self.mapView = mapView
        self.markerManager = markerManager
    }

    deinit {
        MCLog.marker("GoogleMapMarkerRenderer.deinit")
        pendingChangeTask?.cancel()
        pendingChangeTask = nil
        pendingChangeParams.removeAll()
        markerAnimationRunners.values.forEach { $0.stop() }
        markerAnimationRunners.removeAll()
    }

    func onAdd(data: [MarkerOverlayAddParams]) async -> [GMSMarker?] {
        guard let mapView else { return [] }
        MCLog.marker("GoogleMapMarkerRenderer.onAdd count=\(data.count)")
        return data.map { params in
            let marker = GMSMarker()
            marker.map = mapView
            marker.userData = params.state.id
            apply(state: params.state, bitmapIcon: params.bitmapIcon, to: marker)
            return marker
        }
    }

    func onChange(data: [MarkerOverlayChangeParams<GMSMarker>]) async -> [GMSMarker?] {
        if !data.isEmpty { MCLog.marker("GoogleMapMarkerRenderer.onChange count=\(data.count)") }
        let now = CACurrentMediaTime()
        if now - lastChangeBatchTime < Self.minAnimationUpdateInterval {
            mergePendingChanges(data)
            schedulePendingChanges(after: Self.minAnimationUpdateInterval - (now - lastChangeBatchTime))
            return data.map { $0.prev.marker }
        }
        lastChangeBatchTime = now
        return applyChangeParams(data)
    }

    func onRemove(data: [MarkerEntity<GMSMarker>]) async {
        for entity in data {
            markerAnimationRunners[entity.state.id]?.stop()
            markerAnimationRunners.removeValue(forKey: entity.state.id)
            entity.marker?.map = nil
        }
    }

    func onAnimate(entity: MarkerEntity<GMSMarker>) async {
        guard markerAnimationRunners[entity.state.id] == nil else { return }
        guard let animation = entity.state.getAnimation() else { return }

        switch animation {
        case .Drop:
            await animateMarkerDrop(entity: entity, duration: Settings.Default.markerDropAnimateInterval)
        case .Bounce:
            await animateMarkerBounce(entity: entity, duration: Settings.Default.markerBounceAnimateInterval)
        }
    }

    private func animateMarkerDrop(entity: MarkerEntity<GMSMarker>, duration: CFTimeInterval) async {
        await animateMarker(entity: entity, animation: .Drop, duration: duration)
    }

    private func animateMarkerBounce(entity: MarkerEntity<GMSMarker>, duration: CFTimeInterval) async {
        await animateMarker(entity: entity, animation: .Bounce, duration: duration)
    }

    private func animateMarker(
        entity: MarkerEntity<GMSMarker>,
        animation: MarkerAnimation,
        duration: CFTimeInterval
    ) async {
        guard let mapView, let marker = entity.marker else { return }

        // Preferred path: animate the marker image on the screen-space overlay.
        // Unlike the geo-interpolation fallback below, this needs no projection
        // sanity checks or deferrals, and stays correct on tilted/rotated maps.
        if let overlay = animationOverlay {
            animateStartListener?(entity.state)
            let icon = (entity.state.icon ?? DefaultMarkerIcon()).toBitmapIcon()
            let id = entity.state.id
            animationRuns.play(
                on: overlay,
                state: entity.state,
                icon: icon,
                animation: animation,
                duration: duration,
                hide: { marker.opacity = 0 },
                show: { [weak self] in
                    // The marker registered now: the controller may have replaced it.
                    guard let current = self?.markerManager.getEntity(id)?.marker else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    CATransaction.setAnimationDuration(0)
                    current.opacity = 1
                    CATransaction.commit()
                },
                ended: { [weak self] in self?.animateEndListener?(entity.state) }
            )
            return
        }

        if markerAnimationRunners.count >= Self.maxConcurrentAnimations {
            applyImmediatePosition(for: entity, to: marker)
            return
        }

        let target = CLLocationCoordinate2D(
            latitude: entity.state.position.latitude,
            longitude: entity.state.position.longitude
        )

        // Check if marker target is visible on screen
        let targetPoint = mapView.projection.point(for: target)
        if !mapView.bounds.contains(targetPoint) {
            applyImmediatePosition(for: entity, to: marker)
            return
        }

        MCLog.marker("GoogleMapMarkerRenderer.onAnimate start id=\(entity.state.id) anim=\(animation) bounds=\(String(describing: mapView.bounds))")
        mapView.layoutIfNeeded()
        if mapView.window == nil || mapView.bounds.isEmpty {
            MCLog.marker("GoogleMapMarkerRenderer.onAnimate defer id=\(entity.state.id) reason=windowOrBounds")
            await deferAnimate(entity: entity)
            return
        }

        let startPoint = CGPoint(x: targetPoint.x, y: Self.animationStartY(in: mapView.bounds))
        let startCoord = mapView.projection.coordinate(for: startPoint)
        let startBackPoint = mapView.projection.point(for: startCoord)

        MCLog.marker(
            "GoogleMapMarkerRenderer.onAnimate id=\(entity.state.id) targetPoint=\(String(describing: targetPoint)) startPoint=\(String(describing: startPoint)) startBackPoint=\(String(describing: startBackPoint))"
        )

        if !targetPoint.x.isFinite || !targetPoint.y.isFinite || !startBackPoint.x.isFinite || !startBackPoint.y.isFinite {
            MCLog.marker("GoogleMapMarkerRenderer.onAnimate defer id=\(entity.state.id) reason=nonFiniteProjection")
            await deferAnimate(entity: entity)
            return
        }

        let deltaX = abs(startBackPoint.x - targetPoint.x)
        let deltaY = abs(startBackPoint.y - startPoint.y)
        if deltaX > 4.0 || deltaY > 4.0 {
            MCLog.marker("GoogleMapMarkerRenderer.onAnimate defer id=\(entity.state.id) reason=projectionMismatch dx=\(deltaX) dy=\(deltaY)")
            await deferAnimate(entity: entity)
            return
        }

        if targetPoint.y > 1,
           abs(startCoord.latitude - target.latitude) < 1e-10,
           abs(startCoord.longitude - target.longitude) < 1e-10 {
            MCLog.marker("GoogleMapMarkerRenderer.onAnimate defer id=\(entity.state.id) reason=projectionNotReady")
            await deferAnimate(entity: entity)
            return
        }

        // Prevent implicit animations on map assignment / initial position.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setAnimationDuration(0)
        let oldMap = marker.map
        marker.map = nil
        marker.position = startCoord
        marker.opacity = 1
        marker.map = oldMap
        CATransaction.commit()

        animateStartListener?(entity.state)

        let startGeoPoint = GeoPoint(latitude: startCoord.latitude, longitude: startCoord.longitude, altitude: 0)
        let targetGeoPoint = GeoPoint(latitude: target.latitude, longitude: target.longitude, altitude: 0)
        let pathPoints = animation == .Bounce
            ? bouncePath(for: mapView, target: target)
            : MarkerAnimationRunner.makeLinearPath(start: startGeoPoint, target: targetGeoPoint)

        let runner = MarkerAnimationRunner(
            duration: duration,
            pathPoints: pathPoints,
            onUpdate: { point in
                let now = CACurrentMediaTime()
                let lastUpdate = self.lastAnimationUpdateTimeById[entity.state.id] ?? 0
                if now - lastUpdate < Self.minAnimationUpdateInterval {
                    return
                }
                self.lastAnimationUpdateTimeById[entity.state.id] = now
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                CATransaction.setAnimationDuration(0)
                marker.position = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
                CATransaction.commit()
            },
            onCompletion: { [weak self] in
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                CATransaction.setAnimationDuration(0)
                marker.position = target
                CATransaction.commit()

                entity.state.animate(nil)
                self?.markerAnimationRunners[entity.state.id] = nil
                self?.lastAnimationUpdateTimeById.removeValue(forKey: entity.state.id)
                MCLog.marker("GoogleMapMarkerRenderer.onAnimate end id=\(entity.state.id)")
                self?.animateEndListener?(entity.state)
            }
        )
        markerAnimationRunners[entity.state.id] = runner
        runner.start()
    }

    private func deferAnimate(entity: MarkerEntity<GMSMarker>) async {
        let id = entity.state.id
        let attempts = (deferredAnimateAttemptsById[id] ?? 0) + 1
        deferredAnimateAttemptsById[id] = attempts
        MCLog.marker("GoogleMapMarkerRenderer.deferAnimate id=\(id) attempt=\(attempts)")
        guard attempts <= 20 else {
            deferredAnimateAttemptsById.removeValue(forKey: id)
            MCLog.marker("GoogleMapMarkerRenderer.deferAnimate id=\(id) givingUp")
            if let marker = entity.marker {
                applyImmediatePosition(for: entity, to: marker)
            } else {
                entity.state.animate(nil)
                animateEndListener?(entity.state)
            }
            return
        }
        try? await Task.sleep(nanoseconds: 16_000_000) // ~1 frame
        await onAnimate(entity: entity)
    }


    private func applyImmediatePosition(
        for entity: MarkerEntity<GMSMarker>,
        to marker: GMSMarker
    ) {
        entity.state.animate(nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setAnimationDuration(0)
        marker.opacity = 1
        marker.position = CLLocationCoordinate2D(
            latitude: entity.state.position.latitude,
            longitude: entity.state.position.longitude
        )
        CATransaction.commit()
        animateEndListener?(entity.state)
    }

    private func drawOrder(_ state: MarkerState) -> Int32 {
        Int32(MarkerDrawOrder.integerKey(
            zIndex: state.zIndex,
            position: state.position,
            tieSteps: Self.zIndexTieSteps,
            frame: drawOrderFrame
        ))
    }

    /// 回したら、同じ zIndex の中の順位（画面で下ほど手前）を付け直す。
    func onDrawOrderFrameChanged(_ frame: MarkerDrawOrder.Frame, entities: [MarkerEntity<GMSMarker>]) async {
        drawOrderFrame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entity in entities {
            guard let marker = entity.marker else { continue }
            let order = drawOrder(entity.state)
            if marker.zIndex != order { marker.zIndex = order }
        }
        CATransaction.commit()
    }

    func onPostProcess() async {
        // No-op: Google Maps applies changes directly on each marker.
        _ = markerManager
    }

    func unbind() {
        markerAnimationRunners.values.forEach { $0.stop() }
        markerAnimationRunners.removeAll()
        pendingChangeTask?.cancel()
        pendingChangeTask = nil
        pendingChangeParams.removeAll()
        mapView = nil
    }

    private func apply(state: MarkerState, bitmapIcon: BitmapIcon, to marker: GMSMarker) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setAnimationDuration(0)
        marker.title = nil
        marker.isDraggable = state.draggable
        marker.isTappable = state.clickable
        marker.icon = bitmapIcon.bitmap
        marker.groundAnchor = bitmapIcon.anchor
        // マーカーは zIndex にかかわらず、ほかのオーバーレイとタイルの上に描かれる（GMSMarker は
        // 別の zIndex の組）。帯の位置を足す必要はなく、組の中の並びだけを決めればよい。
        // 同じ値どうしの順は Google が決めない（undefined）ので、画面上の順位まで整数に詰める。
        marker.zIndex = drawOrder(state)
        // Avoid a 1-frame "flash" at the target position when an animation is specified at
        // construction (or during a state update). Keep it hidden until `onAnimate` repositions
        // it to the offscreen start point.
        marker.opacity = (state.getAnimation() != nil && markerAnimationRunners[state.id] == nil) ? 0 : 1
        marker.position = CLLocationCoordinate2D(
            latitude: state.position.latitude,
            longitude: state.position.longitude
        )
        CATransaction.commit()
    }

    private func applyChangeParams(
        _ data: [MarkerOverlayChangeParams<GMSMarker>]
    ) -> [GMSMarker?] {
        data.map { params in
            guard let marker = params.prev.marker else { return nil }
            apply(state: params.current.state, bitmapIcon: params.bitmapIcon, to: marker)
            return marker
        }
    }

    private func mergePendingChanges(_ data: [MarkerOverlayChangeParams<GMSMarker>]) {
        // Multiple markers can each request a change within the same throttle window
        // (e.g. several markers moving on one camera update). Merge by marker id instead
        // of overwriting the whole batch, otherwise only the last-processed marker's
        // change would survive and the others would appear "stuck".
        for params in data {
            if let index = pendingChangeParams.firstIndex(where: { $0.current.state.id == params.current.state.id }) {
                pendingChangeParams[index] = params
            } else {
                pendingChangeParams.append(params)
            }
        }
    }

    private func schedulePendingChanges(after delay: CFTimeInterval) {
        if pendingChangeTask != nil { return }
        pendingChangeTask = Task { [weak self] in
            let delayNanos = UInt64(max(0, delay) * 1_000_000_000)
            if delayNanos > 0 {
                try? await Task.sleep(nanoseconds: delayNanos)
            }
            await self?.flushPendingChanges()
        }
    }

    @MainActor
    private func flushPendingChanges() async {
        pendingChangeTask = nil
        guard !pendingChangeParams.isEmpty else { return }
        lastChangeBatchTime = CACurrentMediaTime()
        _ = applyChangeParams(pendingChangeParams)
        pendingChangeParams.removeAll()
    }

    private func bouncePath(for mapView: GMSMapView, target: CLLocationCoordinate2D) -> [GeoPoint] {
        let projection = mapView.projection
        let targetPoint = projection.point(for: target)
        let startY = Self.animationStartY(in: mapView.bounds)
        let startPoint = CGPoint(x: targetPoint.x, y: startY)
        let distance = targetPoint.y - startY
        var point = targetPoint
        var path: [GeoPoint] = []

        // Start from above the top edge (offscreen), same as Drop.
        path.append(geoPoint(for: startPoint, projection: projection))

        var coefficient: CGFloat = 0.5
        point.y = startY + distance * coefficient

        while coefficient > 0 {
            path.append(geoPoint(for: point, projection: projection))

            point.y = startY + distance
            path.append(geoPoint(for: point, projection: projection))

            coefficient -= 0.15
            point.y = startY + (distance - distance * max(coefficient, 0))
        }
        path.append(GeoPoint(latitude: target.latitude, longitude: target.longitude, altitude: 0))
        return path
    }

    private func geoPoint(for point: CGPoint, projection: GMSProjection) -> GeoPoint {
        let coordinate = projection.coordinate(for: point)
        return GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude, altitude: 0)
    }

    private static func animationStartY(in bounds: CGRect) -> CGFloat {
        -max(32.0, bounds.height * 0.2)
    }
}
