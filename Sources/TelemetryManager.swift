import SwiftUI
import CoreLocation
import CoreMotion
import MapKit
import AVFoundation
import WidgetKit

enum RideMode: String, CaseIterable, Identifiable {
    case eco = "ECO"
    case sport = "SPORT"
    case race = "RACE"
    var id: String { rawValue }

    var whPerKm: Double {
        switch self {
        case .eco: return 16.0
        case .sport: return 22.0
        case .race: return 31.0
        }
    }

    var currentScale: Double {
        switch self {
        case .eco: return 0.55
        case .sport: return 0.85
        case .race: return 1.15
        }
    }
}

struct TelemetrySample: Identifiable {
    let id = UUID()
    let time: Date
    let speed: Double
    let voltage: Double
    let current: Double
}

final class ScooterTelemetryManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let locationManager = CLLocationManager()
    private let motionManager = CMMotionManager()
    private var tickTimer: Timer?
    private var lastTickDate = Date()
    private var lastLocation: CLLocation?
    private var lastSpeedKmh: Double = 0

    let batteryCapacityWh: Double = 1200.0
    let minVoltage: Double = 48.0
    let maxVoltage: Double = 67.2

    @AppStorage("odo_km") var odoKm: Double = 0
    @AppStorage("app_pin_code") var savedPin: String = "1234"
    @AppStorage("pin_mode_enabled") var pinModeEnabled: Bool = false

    @Published var isLocked = false
    @Published var speedKmh: Double = 0
    @Published var maxSpeedKmh: Double = 0
    @Published var isRecording = false
    @Published var routeCoordinates: [CLLocationCoordinate2D] = []
    @Published var mapPosition: MapCameraPosition = .userLocation(fallback: .automatic)

    @Published var stopDuration: TimeInterval = 0
    @Published var selectedMode: RideMode = .sport
    @Published var isHeadlightOn = false

    let speedTargets = [10, 20, 30, 40, 50, 60, 70]
    @Published var sprintTimes: [Int: TimeInterval] = [:]
    @Published var bestSprintTimes: [Int: TimeInterval] = [:]
    private var sprintStartDate: Date?

    @Published var restVoltage: Double = 65.4
    @Published var liveVoltage: Double = 65.4
    @Published var liveCurrent: Double = 0.0
    @Published var samples: [TelemetrySample] = []

    @Published var pitchDegrees: Double = 0
    private var basePitchDegrees: Double = 0
    @Published var isWheelieActive = false
    @Published var currentWheelieDuration: TimeInterval = 0
    @Published var bestWheelieDuration: TimeInterval = 0
    @Published var wheelieCount = 0
    private var wheelieStartDate: Date?
    private let wheelieThresholdDegrees: Double = 14.0

    var batteryPercent: Int {
        let ratio = (restVoltage - minVoltage) / (maxVoltage - minVoltage)
        return Int(min(100, max(0, (ratio * 100).rounded())))
    }

    var estimatedRangeKm: Double {
        let remainingWh = batteryCapacityWh * (Double(batteryPercent) / 100.0)
        return remainingWh / selectedMode.whPerKm
    }

    var batteryHealthNote: String {
        if restVoltage >= 64.0 { return "Високий заряд — не тримай довго на 100%" }
        if restVoltage >= 54.0 { return "Оптимальний робочий діапазон" }
        return "Низький заряд — можлива просадка під газом"
    }

    override init() {
        super.init()
        isLocked = pinModeEnabled
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .otherNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
        startMotionUpdates()
        syncWidgetSnapshot()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.handleTick()
        }
    }

    func toggleRecording() {
        isRecording.toggle()
        if isRecording {
            routeCoordinates.removeAll()
            stopDuration = 0
            maxSpeedKmh = 0
            resetSprintTimer()
            currentWheelieDuration = 0
            wheelieStartDate = nil
            isWheelieActive = false
            lastTickDate = Date()
            locationManager.allowsBackgroundLocationUpdates = true
        } else {
            locationManager.allowsBackgroundLocationUpdates = false
        }
    }

    func resetSprintTimer() {
        sprintTimes.removeAll()
        sprintStartDate = nil
    }

    func resetBetaOdo() {
        odoKm = 0
        syncWidgetSnapshot()
    }

    func calibrateWheelieZero() {
        basePitchDegrees = pitchDegrees + basePitchDegrees
    }

    func toggleHeadlight() {
        isHeadlightOn.toggle()
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = isHeadlightOn ? .on : .off
            device.unlockForConfiguration()
        } catch {
            isHeadlightOn = false
        }
    }

    private func handleTick() {
        let now = Date()
        let delta = now.timeIntervalSince(lastTickDate)
        lastTickDate = now

        if isRecording && speedKmh < 1.5 {
            stopDuration += delta
        }

        if isWheelieActive, let start = wheelieStartDate {
            currentWheelieDuration = now.timeIntervalSince(start)
            if currentWheelieDuration > bestWheelieDuration {
                bestWheelieDuration = currentWheelieDuration
            }
        }

        let accel = max(0, (speedKmh - lastSpeedKmh) / max(0.1, delta))
        lastSpeedKmh = speedKmh
        let baseCurrent = speedKmh > 1.0 ? (speedKmh * 0.36 + accel * 4.2) * selectedMode.currentScale : 0.0
        liveCurrent = min(42.0, max(0.0, baseCurrent))
        let sag = liveCurrent * 0.095
        liveVoltage = max(minVoltage - 2.0, restVoltage - sag)

        samples.append(TelemetrySample(time: now, speed: speedKmh, voltage: liveVoltage, current: liveCurrent))
        if samples.count > 120 {
            samples.removeFirst(samples.count - 120)
        }
        syncWidgetSnapshot()
    }

    private func syncWidgetSnapshot() {
        let defaults = UserDefaults.standard
        defaults.set(speedKmh, forKey: "widget_speed")
        defaults.set(batteryPercent, forKey: "widget_battery")
        defaults.set(estimatedRangeKm, forKey: "widget_range")
        defaults.set(odoKm, forKey: "widget_odo")
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func startMotionUpdates() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 0.05
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let rawDeg = motion.attitude.pitch * 180.0 / .pi
            let relativeDeg = rawDeg - self.basePitchDegrees
            self.pitchDegrees = relativeDeg

            let wheelieNow = abs(relativeDeg) >= self.wheelieThresholdDegrees && self.speedKmh >= 5.0
            if wheelieNow && !self.isWheelieActive {
                self.isWheelieActive = true
                self.wheelieStartDate = Date()
                if self.isRecording {
                    self.wheelieCount += 1
                }
            } else if !wheelieNow && self.isWheelieActive {
                self.isWheelieActive = false
                self.wheelieStartDate = nil
                self.currentWheelieDuration = 0
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 25 else { return }

        let currentSpeed = max(0, loc.speed * 3.6)
        DispatchQueue.main.async {
            if let prev = self.lastLocation {
                let meters = loc.distance(from: prev)
                if meters > 1.0 && meters < 120.0 {
                    let km = meters / 1000.0
                    self.odoKm += km
                    let usedVolts = (km * self.selectedMode.whPerKm / self.batteryCapacityWh) * (self.maxVoltage - self.minVoltage)
                    self.restVoltage = max(self.minVoltage, self.restVoltage - usedVolts)
                }
            }
            self.lastLocation = loc

            self.speedKmh = currentSpeed
            if currentSpeed > self.maxSpeedKmh {
                self.maxSpeedKmh = currentSpeed
            }

            if currentSpeed >= 1.0 && self.sprintStartDate == nil {
                self.sprintStartDate = loc.timestamp
            }
            if let start = self.sprintStartDate {
                let elapsed = max(0, loc.timestamp.timeIntervalSince(start))
                for target in self.speedTargets where currentSpeed >= Double(target) && self.sprintTimes[target] == nil {
                    self.sprintTimes[target] = elapsed
                    if let best = self.bestSprintTimes[target] {
                        if elapsed < best { self.bestSprintTimes[target] = elapsed }
                    } else {
                        self.bestSprintTimes[target] = elapsed
                    }
                }
            }

            if self.isRecording {
                self.routeCoordinates.append(loc.coordinate)
                self.mapPosition = .region(
                    MKCoordinateRegion(
                        center: loc.coordinate,
                        span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
                    )
                )
            }
        }
    }
}
