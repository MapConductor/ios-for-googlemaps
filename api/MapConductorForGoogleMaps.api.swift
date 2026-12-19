import Combine
import CoreGraphics
import CoreLocation
import Foundation
import GoogleMaps
import MapConductorCore
import QuartzCore
import Swift
import SwiftUI
import UIKit
import _Concurrency
import _StringProcessing
import _SwiftConcurrencyShims
public protocol GoogleMapDesignTypeProtocol : MapConductorFoundation::MapDesignTypeProtocol where Self.Identifier == GoogleMaps::GMSMapViewType {
}
public typealias GoogleMapDesignType = any MapConductorForGoogleMaps::GoogleMapDesignTypeProtocol
public struct GoogleMapDesign : MapConductorForGoogleMaps::GoogleMapDesignTypeProtocol, Swift::Hashable {
  public let id: GoogleMaps::GMSMapViewType
  public let attributionRules: [MapConductorFoundation::AttributionRule]
  public init(id: GoogleMaps::GMSMapViewType, attributionRules: [MapConductorFoundation::AttributionRule] = [])
  public func getValue() -> GoogleMaps::GMSMapViewType
  public static let Normal: MapConductorForGoogleMaps::GoogleMapDesign
  public static let Satellite: MapConductorForGoogleMaps::GoogleMapDesign
  public static let Hybrid: MapConductorForGoogleMaps::GoogleMapDesign
  public static let Terrain: MapConductorForGoogleMaps::GoogleMapDesign
  public static let None: MapConductorForGoogleMaps::GoogleMapDesign
  public static func Create(id: GoogleMaps::GMSMapViewType) -> MapConductorForGoogleMaps::GoogleMapDesign
  public static func toMapDesignType(id: GoogleMaps::GMSMapViewType) -> MapConductorForGoogleMaps::GoogleMapDesignType
  public static func == (a: MapConductorForGoogleMaps::GoogleMapDesign, b: MapConductorForGoogleMaps::GoogleMapDesign) -> Swift::Bool
  public typealias Identifier = GoogleMaps::GMSMapViewType
  public func hash(into hasher: inout Swift::Hasher)
  public var hashValue: Swift::Int {
    get
  }
}
public typealias GoogleMapActualMarker = GoogleMaps::GMSMarker
public typealias GoogleMapActualCircle = GoogleMaps::GMSCircle
public typealias GoogleMapActualPolyline = GoogleMaps::GMSPolyline
public typealias GoogleMapActualPolygon = GoogleMaps::GMSPolygon
public typealias GoogleMapActualGroundImage = GoogleMaps::GMSGroundOverlay
public typealias GoogleMapActualRasterLayer = GoogleMaps::GMSURLTileLayer
@_Concurrency::MainActor @preconcurrency public struct GoogleMapView : SwiftUICore::View {
  @_Concurrency::MainActor @preconcurrency public init(state: MapConductorForGoogleMaps::GoogleMapViewState, cameraRestriction: MapConductorFoundation::CameraRestriction? = nil, onMapLoaded: MapConductorFoundation::OnMapLoadedHandler<MapConductorForGoogleMaps::GoogleMapViewState>? = nil, onMapClick: MapConductorFoundation::OnMapEventHandler? = nil, onMapLongClick: MapConductorFoundation::OnMapEventHandler? = nil, onCameraMoveStart: MapConductorFoundation::OnCameraMoveHandler? = nil, onCameraMove: MapConductorFoundation::OnCameraMoveHandler? = nil, onCameraMoveEnd: MapConductorFoundation::OnCameraMoveHandler? = nil, sdkInitialize: (() -> Swift::Void)? = nil, style: (any MapConductorFoundation::MapViewStyle)? = nil, onStyleDiagnostics: (([Swift::String]) -> Swift::Void)? = nil, @MapConductorSwiftUI::MapViewContentBuilder content: @escaping () -> MapConductorSwiftUI::MapViewContent = { MapViewContent() })
  @_Concurrency::MainActor @preconcurrency public var body: some SwiftUICore::View {
    get
  }
  public typealias Body = @_opaqueReturnTypeOf("$s25MapConductorForGoogleMaps0dA4ViewV4bodyQrvp", 0) __
}
final public class GoogleMapViewState : MapConductorFoundation::MapViewState<MapConductorForGoogleMaps::GoogleMapDesignType> {
  final public var mapViewHolder: MapConductorForGoogleMaps::GoogleMapViewHolder? {
    get
  }
  override final public var mapDesignType: MapConductorForGoogleMaps::GoogleMapDesignType {
    get
    set
  }
  public init(id: Swift::String, mapDesignType: MapConductorForGoogleMaps::GoogleMapDesignType = GoogleMapDesign.Normal, cameraPosition: MapConductorFoundation::MapCameraPosition = .Default, uiSettings: MapConductorFoundation::MapUISettings = MapUISettings())
  convenience public init(mapDesignType: MapConductorForGoogleMaps::GoogleMapDesignType = GoogleMapDesign.Normal, cameraPosition: MapConductorFoundation::MapCameraPosition = .Default, uiSettings: MapConductorFoundation::MapUISettings = MapUISettings())
  override final public func getMapViewHolder() -> MapConductorFoundation::AnyMapViewHolder?
  @objc deinit
}
extension MapConductorFoundation::MapCameraPosition {
  final public func toCameraPosition() -> GoogleMaps::GMSCameraPosition
}
extension GoogleMaps::GMSCameraPosition {
  public func toMapCameraPosition(logicalTiltHint: Swift::Double? = nil, visibleRegion: MapConductorFoundation::VisibleRegion? = nil) -> MapConductorFoundation::MapCameraPosition
}
public class GoogleMapsZoomAltitudeConverter : MapConductorFoundation::WebMercatorZoomAltitudeConverter {
  public init(zoom0Altitude: Swift::Double = AbstractZoomAltitudeConverter.defaultZoom0Altitude)
  @objc deinit
}
@_hasMissingDesignatedInitializers final public class GoogleMapViewHolder : MapConductorFoundation::MapViewHolderProtocol {
  final public let mapView: GoogleMaps::GMSMapView
  final public let map: GoogleMaps::GMSMapView
  final public func toScreenOffset(position: any MapConductorFoundation::GeoPointProtocol) -> CoreFoundation::CGPoint?
  final public func fromScreenOffsetSync(offset: CoreFoundation::CGPoint) -> MapConductorFoundation::GeoPoint?
  public typealias ActualMap = GoogleMaps::GMSMapView
  public typealias ActualMapView = GoogleMaps::GMSMapView
  @objc deinit
}
extension MapConductorForGoogleMaps::GoogleMapView : Swift::Sendable {}
