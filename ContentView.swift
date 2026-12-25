import SwiftUI
import SceneKit
import AVFoundation
import Combine
import simd

// MARK: - Weapon Loadout Definitions
enum TacticalWeapon: String, CaseIterable {
    case carbine = "M4 CARBINE"
    case sniper = "M24A3 SNIPER"

    var maxAmmo: Int { self == .carbine ? 30 : 5 }
    var fireCooldown: TimeInterval { self == .carbine ? 0.16 : 0.82 }
    var shortLabel: String { self == .carbine ? "[1] CARBINE" : "[2] SNIPER AP" }
}

// MARK: - AVFoundation Procedural Tactical Sound Engine
final class TacticalAudioEngine {
    private let engine = AVAudioEngine()
    private var sfxPlayers: [AVAudioPlayerNode] = []
    private let heartbeatPlayer = AVAudioPlayerNode()
    private let tinnitusPlayer = AVAudioPlayerNode()
    private var nextPlayerIndex = 0
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!

    private var playerShotBuffers: [AVAudioPCMBuffer] = []
    private var sniperShotBuffer: AVAudioPCMBuffer?
    private var weaponSwitchBuffer: AVAudioPCMBuffer?
    private var enemyShotBuffer: AVAudioPCMBuffer?
    private var dryFireBuffer: AVAudioPCMBuffer?
    private var reloadBuffer: AVAudioPCMBuffer?
    private var rescueChimeBuffer: AVAudioPCMBuffer?
    private var extractionBeaconBuffer: AVAudioPCMBuffer?
    private var medkitPickupBuffer: AVAudioPCMBuffer?
    private var resupplyPickupBuffer: AVAudioPCMBuffer?
    private var heartbeatBuffer: AVAudioPCMBuffer?
    private var footstepBuffers: [AVAudioPCMBuffer] = []
    private var grenadeThrowBuffer: AVAudioPCMBuffer?
    private var grenadeBounceBuffer: AVAudioPCMBuffer?
    private var flashbangBlastBuffer: AVAudioPCMBuffer?
    private var tinnitusRingBuffer: AVAudioPCMBuffer?

    private var heartbeatTimer: Timer?
    private var currentHeartbeatInterval: TimeInterval = 0
    private var isLowHealthActive = false

    var isMuted: Bool = false {
        didSet {
            engine.mainMixerNode.outputVolume = isMuted ? 0.0 : 1.0
            if isMuted { stopHeartbeat(); tinnitusPlayer.stop() }
        }
    }

    init() {
        for _ in 0..<8 {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            sfxPlayers.append(node)
        }
        engine.attach(heartbeatPlayer)
        engine.connect(heartbeatPlayer, to: engine.mainMixerNode, format: format)
        engine.attach(tinnitusPlayer)
        engine.connect(tinnitusPlayer, to: engine.mainMixerNode, format: format)
        try? engine.start()

        playerShotBuffers = [0.97, 1.0, 1.03].compactMap { makeGunshot(dur: 0.50, gain: 0.85, bright: 1.0, pitch: $0) }
        sniperShotBuffer = makeGunshot(dur: 1.05, gain: 0.96, bright: 1.15, pitch: 0.72)
        weaponSwitchBuffer = makeClick(dur: 0.18, freq: 1450)
        enemyShotBuffer = makeGunshot(dur: 0.55, gain: 0.44, bright: 0.45, pitch: 0.88)
        dryFireBuffer = makeClick(dur: 0.06, freq: 2400)
        reloadBuffer = makeClick(dur: 0.34, freq: 1850)
        rescueChimeBuffer = makeChime(freqs: [523.25, 659.25, 783.99, 987.77])
        extractionBeaconBuffer = makeChime(freqs: [587.33, 783.99, 987.77, 1174.66])
        medkitPickupBuffer = makeChime(freqs: [659.25, 1108.73])
        resupplyPickupBuffer = makeClick(dur: 0.32, freq: 1380)
        heartbeatBuffer = makeHeartbeat()
        footstepBuffers = [0.94, 1.06].compactMap { makeClick(dur: 0.11, freq: 92 * $0) }
        grenadeThrowBuffer = makeClick(dur: 0.24, freq: 3100)
        grenadeBounceBuffer = makeClick(dur: 0.14, freq: 1180)
        flashbangBlastBuffer = makeGunshot(dur: 0.90, gain: 0.95, bright: 1.25, pitch: 0.65)
        tinnitusRingBuffer = makeTinnitus()
    }

    deinit { stopHeartbeat(); tinnitusPlayer.stop(); engine.stop() }

    private func play(_ buf: AVAudioPCMBuffer?, vol: Float) {
        guard !isMuted, let buf = buf else { return }
        if !engine.isRunning { try? engine.start() }
        let p = sfxPlayers[nextPlayerIndex]
        nextPlayerIndex = (nextPlayerIndex + 1) % sfxPlayers.count
        p.stop(); p.volume = vol
        p.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
        p.play()
    }

    func playGunshot() { play(playerShotBuffers.randomElement(), vol: 0.95) }
    func playSniperShot() { play(sniperShotBuffer, vol: 1.0) }
    func playWeaponSwitch() { play(weaponSwitchBuffer, vol: 0.78) }
    func playEnemyGunshot() { play(enemyShotBuffer, vol: 0.72) }
    func playDryFire() { play(dryFireBuffer, vol: 0.75) }
    func playReload() { play(reloadBuffer, vol: 0.85) }
    func playRescueChime() { play(rescueChimeBuffer, vol: 0.90) }
    func playExtractionActivated() { play(extractionBeaconBuffer, vol: 0.95) }
    func playMedkitPickup() { play(medkitPickupBuffer, vol: 0.88) }
    func playResupplyPickup() { play(resupplyPickupBuffer, vol: 0.88) }
    func playFootstep() { play(footstepBuffers.randomElement(), vol: 0.32) }
    func playGrenadeThrow() { play(grenadeThrowBuffer, vol: 0.85) }
    func playGrenadeBounce(volume: Float) { play(grenadeBounceBuffer, vol: max(0.15, min(0.85, volume))) }

    func playFlashbangDetonation(blindIntensity: Double) {
        guard !isMuted else { return }
        play(flashbangBlastBuffer, vol: 1.0)
        if blindIntensity > 0.12, let ring = tinnitusRingBuffer {
            if !engine.isRunning { try? engine.start() }
            tinnitusPlayer.stop()
            tinnitusPlayer.volume = Float(min(0.85, 0.25 + blindIntensity * 0.65))
            tinnitusPlayer.scheduleBuffer(ring, at: nil, options: .interrupts, completionHandler: nil)
            tinnitusPlayer.play()
        }
    }

    func updateHeartbeat(health: Int, isMissionActive: Bool) {
        guard !isMuted, isMissionActive, health > 0, health <= 45 else { stopHeartbeat(); return }
        let danger = Double(45 - health) / 35.0
        let interval = max(0.44, 0.78 - danger * 0.34)
        let vol = Float(min(1.0, 0.55 + danger * 0.45))
        if !isLowHealthActive || abs(interval - currentHeartbeatInterval) > 0.05 {
            isLowHealthActive = true
            currentHeartbeatInterval = interval
            heartbeatTimer?.invalidate()
            triggerBeat(vol: vol)
            heartbeatTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                self?.triggerBeat(vol: vol)
            }
        }
    }

    func stopHeartbeat() {
        isLowHealthActive = false; currentHeartbeatInterval = 0
        heartbeatTimer?.invalidate(); heartbeatTimer = nil; heartbeatPlayer.stop()
    }

    private func triggerBeat(vol: Float) {
        guard !isMuted, let b = heartbeatBuffer else { return }
        if !engine.isRunning { try? engine.start() }
        heartbeatPlayer.volume = vol
        heartbeatPlayer.scheduleBuffer(b, at: nil, options: .interrupts, completionHandler: nil)
        if !heartbeatPlayer.isPlaying { heartbeatPlayer.play() }
    }

    private func makeGunshot(dur: Double, gain: Float, bright: Float, pitch: Double) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate, frames = Int(sr * dur)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let ch = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        var lp: Float = 0, phase = 0.0
        for i in 0..<frames {
            let t = Double(i) / sr, n = Float.random(in: -1...1)
            phase += (2.0 * .pi * (42.0 + 113.0 * exp(-t * 48.0)) * pitch) / sr
            lp += 0.25 * (n - lp)
            let s = tanh((n * Float(exp(-t * 240.0)) * bright + Float(sin(phase)) * Float(exp(-t * 22.0)) + lp * Float(exp(-t * 11.5))) * 1.5) * gain
            ch[0][i] = s; ch[1][i] = s * 0.97
        }
        return buf
    }

    private func makeClick(dur: Double, freq: Double) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate, frames = Int(sr * dur)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let ch = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            let t = Double(i) / sr
            let s = (Float(sin(2.0 * .pi * freq * t)) * 0.5 + Float.random(in: -0.4...0.4)) * Float(exp(-t * 75.0)) * 0.65
            ch[0][i] = s; ch[1][i] = s
        }
        return buf
    }

    private func makeChime(freqs: [Double]) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate, frames = Int(sr * 1.1)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let ch = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            let t = Double(i) / sr
            var sum: Float = 0
            for (idx, f) in freqs.enumerated() where t >= Double(idx) * 0.11 {
                let lt = t - Double(idx) * 0.11
                sum += Float(sin(2.0 * .pi * f * lt)) * Float(exp(-lt * 4.5)) * 0.24
            }
            ch[0][i] = sum; ch[1][i] = sum
        }
        return buf
    }

    private func makeTinnitus() -> AVAudioPCMBuffer? {
        let sr = format.sampleRate, frames = Int(sr * 3.2)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let ch = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            let t = Double(i) / sr
            let env = Float(min(1.0, t / 0.04)) * Float(exp(-max(0.0, t - 0.35) * 1.05)) * 0.22
            ch[0][i] = Float(sin(2.0 * .pi * 3440.0 * t)) * env
            ch[1][i] = Float(sin(2.0 * .pi * 3462.0 * t)) * env
        }
        return buf
    }

    private func makeHeartbeat() -> AVAudioPCMBuffer? {
        let sr = format.sampleRate, frames = Int(sr * 0.55)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let ch = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            let t = Double(i) / sr
            var s: Float = 0
            if t < 0.15 { s += Float(sin(2.0 * .pi * 52.0 * t)) * Float(exp(-t * 24.0)) * 0.85 }
            if t >= 0.23 && t < 0.36 { let t2 = t - 0.23; s += Float(sin(2.0 * .pi * 64.0 * t2)) * Float(exp(-t2 * 30.0)) * 0.62 }
            ch[0][i] = s; ch[1][i] = s
        }
        return buf
    }
}

// MARK: - 3D Architecture, Vehicles, Pickups, Grenades & Radar Models
struct WallCollider {
    let minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat, minZ: CGFloat, maxZ: CGFloat

    func blocksPlayer(x: CGFloat, z: CGFloat, feetY: CGFloat, radius: CGFloat = 0.42) -> Bool {
        guard maxY > (feetY + 0.38) && minY < (feetY + 1.65) else { return false }
        return x > (minX - radius) && x < (maxX + radius) && z > (minZ - radius) && z < (maxZ + radius)
    }

    func containsSphere(center: SCNVector3, radius: CGFloat) -> Bool {
        center.x > (minX - radius) && center.x < (maxX + radius) &&
        center.y > (minY - radius) && center.y < (maxY + radius) &&
        center.z > (minZ - radius) && center.z < (maxZ + radius)
    }

    func intersectsSegment(from p1: SCNVector3, to p2: SCNVector3) -> Bool {
        var tMin: CGFloat = 0.0, tMax: CGFloat = 1.0
        for (o, d, bMin, bMax) in [(p1.x, p2.x - p1.x, minX, maxX), (p1.y, p2.y - p1.y, minY, maxY), (p1.z, p2.z - p1.z, minZ, maxZ)] {
            if abs(d) < 1e-6 { if o < bMin || o > bMax { return false } }
            else {
                let inv = 1.0 / d
                var t1 = (bMin - o) * inv, t2 = (bMax - o) * inv
                if t1 > t2 { swap(&t1, &t2) }
                tMin = max(tMin, t1); tMax = min(tMax, t2)
                if tMin > tMax { return false }
            }
        }
        return true
    }

    func rayInterval(from origin: SCNVector3, direction dir: SCNVector3, maxDistance: CGFloat) -> (entry: CGFloat, exit: CGFloat)? {
        var tMin: CGFloat = 0.0, tMax: CGFloat = maxDistance
        for (o, d, bMin, bMax) in [(origin.x, dir.x, minX, maxX), (origin.y, dir.y, minY, maxY), (origin.z, dir.z, minZ, maxZ)] {
            if abs(d) < 1e-6 { if o < bMin || o > bMax { return nil } }
            else {
                let inv = 1.0 / d
                var t1 = (bMin - o) * inv, t2 = (bMax - o) * inv
                if t1 > t2 { swap(&t1, &t2) }
                tMin = max(tMin, t1); tMax = min(tMax, t2)
                if tMin > tMax { return nil }
            }
        }
        return tMin > 0.05 ? (entry: tMin, exit: tMax) : nil
    }
}

struct WalkableSurface {
    let minX: CGFloat, maxX: CGFloat, minZ: CGFloat, maxZ: CGFloat
    let startPoint: CGPoint, endPoint: CGPoint, startY: CGFloat, endY: CGFloat, isRamp: Bool

    func elevationAt(x: CGFloat, z: CGFloat) -> CGFloat? {
        guard x >= minX && x <= maxX && z >= minZ && z <= maxZ else { return nil }
        guard isRamp else { return startY }
        let dx = endPoint.x - startPoint.x, dz = endPoint.y - startPoint.y
        let lenSq = dx * dx + dz * dz
        guard lenSq > 1e-5 else { return startY }
        let t = max(0.0, min(1.0, ((x - startPoint.x) * dx + (z - startPoint.y) * dz) / lenSq))
        return startY + (endY - startY) * t
    }
}

enum VehicleKind: String {
    case car = "CAR"
    case bike = "BIKE"
}

final class DrivableVehicle {
    let kind: VehicleKind
    let rootNode: SCNNode
    let wheels: [SCNNode]
    var position: SCNVector3
    var yaw: CGFloat
    var speed: CGFloat = 0

    init(kind: VehicleKind, rootNode: SCNNode, wheels: [SCNNode], position: SCNVector3, yaw: CGFloat = 0) {
        self.kind = kind
        self.rootNode = rootNode
        self.wheels = wheels
        self.position = position
        self.yaw = yaw
    }
}

enum PickupType { case medkit, flashbangBox }
struct PickupItem { let node: SCNNode; let position: SCNVector3; let floor: Int; let type: PickupType }

final class ActiveFlashbang {
    let node: SCNNode
    var position: SCNVector3, velocity: SCNVector3, angularVelocity: SCNVector3
    var fuseRemaining: TimeInterval = 2.0
    init(node: SCNNode, position: SCNVector3, velocity: SCNVector3, angularVelocity: SCNVector3) {
        self.node = node; self.position = position; self.velocity = velocity; self.angularVelocity = angularVelocity
    }
}

struct RadarStair: Identifiable {
    let id = UUID()
    let minX: CGFloat, maxX: CGFloat, minZ: CGFloat, maxZ: CGFloat
    let startPoint: CGPoint, endPoint: CGPoint, floorLevel: Int
}
struct RadarEntity: Identifiable { let id = UUID(); let x: CGFloat; let z: CGFloat; let floor: Int; var isStunned: Bool = false }
struct RadarPickup: Identifiable { let id = UUID(); let x: CGFloat; let z: CGFloat; let floor: Int; let type: PickupType }
struct RadarMapLayout { var walls: [WallCollider] = []; var stairs: [RadarStair] = []; var helipadX: CGFloat = 0; var helipadZ: CGFloat = -23 }
struct RadarTelemetry {
    var playerX: CGFloat = 0, playerZ: CGFloat = 27, playerYaw: CGFloat = 0
    var hostiles: [RadarEntity] = [], hostages: [RadarEntity] = [], pickups: [RadarPickup] = []
    var isExtractionActive: Bool = false
}

// MARK: - Game State & Loadout Telemetry
final class GameState: ObservableObject {
    @Published var health: Int = 100
    @Published var equippedWeapon: TacticalWeapon = .carbine
    @Published var carbineAmmo: Int = 30
    @Published var sniperAmmo: Int = 5
    @Published var flashbangs: Int = 3
    let maxFlashbangs: Int = 4

    @Published var rescuedCount: Int = 0
    @Published var totalHostages: Int = 4
    @Published var enemiesRemaining: Int = 10
    @Published var totalEnemies: Int = 10
    @Published var currentFloor: Int = 1
    @Published var isExtractionActive: Bool = false
    @Published var drivingVehicleLabel: String? = nil
    @Published var radioMessage: String = "COMMAND: Single-shot fire active. Walk roads, visit houses & trees, or drive Car/Bike [E]!"
    @Published var missionStatus: String? = nil
    @Published var resetTrigger: UUID = UUID()
    @Published var isAudioMuted: Bool = false { didSet { audio.isMuted = isAudioMuted } }
    @Published var isAimingDownSights: Bool = false
    @Published var isHighPowerSniperZoom: Bool = false
    @Published var isSniperScopeVisible: Bool = false
    @Published var rangefinderMeters: CGFloat = 0.0
    @Published var rangefinderHasTarget: Bool = false
    @Published var invertTrackpadY: Bool = false

    @Published var radarLayout = RadarMapLayout()
    @Published var radar = RadarTelemetry()
    @Published var isWideRadarZoom: Bool = false

    let audio = TacticalAudioEngine()

    var activeAmmo: Int {
        get { equippedWeapon == .carbine ? carbineAmmo : sniperAmmo }
        set { if equippedWeapon == .carbine { carbineAmmo = newValue } else { sniperAmmo = newValue } }
    }
    var activeMaxAmmo: Int { equippedWeapon.maxAmmo }
    var sniperZoomLabel: String { isHighPowerSniperZoom ? "8.0X" : "4.4X" }
    var floorDisplayText: String { currentFloor == 3 ? "ROOF" : "Floor \(currentFloor)" }
    var floorShortBadge: String { currentFloor == 3 ? "RF" : "F\(currentFloor)" }

    func startNewRandomMission() {
        health = 100; equippedWeapon = .carbine; carbineAmmo = 30; sniperAmmo = 5; flashbangs = 3
        rescuedCount = 0; totalHostages = 4; enemiesRemaining = 10; totalEnemies = 10; currentFloor = 1
        isExtractionActive = false; drivingVehicleLabel = nil; missionStatus = nil
        isAimingDownSights = false; isHighPowerSniperZoom = false; isSniperScopeVisible = false
        radioMessage = "SQUAD LEAD: New town & compound generated. Walk the roads or hop in a Car/Bike [E]!"
        audio.stopHeartbeat()
        resetTrigger = UUID()
    }
}

// MARK: - Sniper Scope Optical Overlay
struct SniperScopeOverlayView: View {
    let magnificationLabel: String, rangeMeters: CGFloat, hasTargetLock: Bool, ammoCount: Int, isRooftop: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let center = CGPoint(x: w / 2, y: h / 2)
            let r = min(w, h) * 0.43
            let retColor = hasTargetLock ? Color.red : Color.cyan

            ZStack {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: geo.size))
                    p.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                }
                .fill(Color(red: 0.05, green: 0.14, blue: 0.24).opacity(0.92), style: FillStyle(eoFill: true))

                Circle().stroke(Color.cyan.opacity(0.65), lineWidth: 3).frame(width: r * 2, height: r * 2)

                Canvas { ctx, _ in
                    var lines = Path()
                    lines.move(to: CGPoint(x: center.x - r * 0.92, y: center.y))
                    lines.addLine(to: CGPoint(x: center.x + r * 0.92, y: center.y))
                    lines.move(to: CGPoint(x: center.x, y: center.y - r * 0.92))
                    lines.addLine(to: CGPoint(x: center.x, y: center.y + r * 0.92))
                    ctx.stroke(lines, with: .color(retColor.opacity(0.75)), lineWidth: 1.1)

                    let spacing = r * 0.14
                    for step in -5...5 where step != 0 {
                        let off = CGFloat(step) * spacing
                        let dotR: CGFloat = (abs(step) % 2 == 0) ? 2.6 : 1.7
                        ctx.fill(Path(ellipseIn: CGRect(x: center.x + off - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2)), with: .color(retColor))
                        ctx.fill(Path(ellipseIn: CGRect(x: center.x - dotR, y: center.y + off - dotR, width: dotR * 2, height: dotR * 2)), with: .color(retColor))
                    }
                }

                VStack {
                    HStack(spacing: 12) {
                        Text("ZOOM \(magnificationLabel) [Z]")
                        Text("AP PENETRATION: ACTIVE").foregroundColor(.cyan)
                    }
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.top, max(24, center.y - r * 0.72))

                    Spacer()

                    HStack(spacing: 16) {
                        Text(String(format: "DIST: %.1fM", rangeMeters)).foregroundColor(hasTargetLock ? .red : .cyan)
                        Text(hasTargetLock ? "TARGET LOCK" : (isRooftop ? "ROOF OVERWATCH" : "CLEAR")).foregroundColor(hasTargetLock ? .red : .green)
                        Text("AP MAG: \(ammoCount)/5").foregroundColor(ammoCount > 1 ? .white : .orange)
                    }
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color(red: 0.08, green: 0.18, blue: 0.30).opacity(0.85)).cornerRadius(6)
                    .padding(.bottom, max(24, center.y - r * 0.74))
                }
            }
        }
        .ignoresSafeArea().allowsHitTesting(false)
    }
}

// MARK: - Live Top-Down Tactical Mini-Map HUD
struct TacticalMiniMapView: View {
    let layout: RadarMapLayout, telemetry: RadarTelemetry, currentFloor: Int, floorBadge: String, isWideZoom: Bool
    let onToggleZoom: () -> Void
    private var scanRadiusMeters: CGFloat { isWideZoom ? 38.0 : 23.0 }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let mapR = min(size.width, size.height) / 2
                    let scale = mapR / scanRadiusMeters
                    let circleRect = CGRect(x: center.x - mapR, y: center.y - mapR, width: mapR * 2, height: mapR * 2)
                    context.clip(to: Path(ellipseIn: circleRect))
                    context.fill(Path(ellipseIn: circleRect), with: .color(Color(red: 0.08, green: 0.20, blue: 0.30).opacity(0.88)))

                    for rf in [0.5, 1.0] {
                        let r = mapR * rf
                        context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(Color.cyan.opacity(0.26)), lineWidth: 1)
                    }

                    context.drawLayer { wCtx in
                        wCtx.translateBy(x: center.x, y: center.y)
                        wCtx.rotate(by: .radians(Double(telemetry.playerYaw)))
                        wCtx.translateBy(x: -telemetry.playerX * scale, y: -telemetry.playerZ * scale)

                        let padR = 4.0 * scale
                        let padRect = CGRect(x: layout.helipadX * scale - padR, y: layout.helipadZ * scale - padR, width: padR * 2, height: padR * 2)
                        let padColor = telemetry.isExtractionActive ? Color.green : Color.teal
                        wCtx.fill(Path(ellipseIn: padRect), with: .color(padColor.opacity(telemetry.isExtractionActive ? 0.36 : 0.20)))
                        wCtx.stroke(Path(ellipseIn: padRect), with: .color(padColor.opacity(telemetry.isExtractionActive ? 0.95 : 0.55)), lineWidth: 1.6)

                        for stair in layout.stairs {
                            let rel = (stair.floorLevel == currentFloor) || (stair.floorLevel + 1 == currentFloor)
                            let rect = CGRect(x: stair.minX * scale, y: stair.minZ * scale, width: (stair.maxX - stair.minX) * scale, height: (stair.maxZ - stair.minZ) * scale)
                            wCtx.fill(Path(rect), with: .color(Color.orange.opacity(rel ? 0.38 : 0.14)))
                        }

                        let eyeY: CGFloat = currentFloor == 3 ? 8.7 : (currentFloor == 2 ? 5.1 : 1.5)
                        for wall in layout.walls where (wall.maxY - wall.minY) >= 0.4 {
                            let rect = CGRect(x: wall.minX * scale, y: wall.minZ * scale, width: max(1.8, (wall.maxX - wall.minX) * scale), height: max(1.8, (wall.maxZ - wall.minZ) * scale))
                            if wall.minY <= eyeY && wall.maxY >= eyeY {
                                wCtx.fill(Path(rect), with: .color(Color.white.opacity(0.86)))
                            }
                        }

                        for p in telemetry.pickups {
                            let r = CGRect(x: p.x * scale - 2.6, y: p.z * scale - 2.6, width: 5.2, height: 5.2)
                            wCtx.fill(Path(ellipseIn: r), with: .color((p.type == .medkit ? Color.green : Color.cyan).opacity(p.floor == currentFloor ? 0.95 : 0.40)))
                        }
                        for h in telemetry.hostages {
                            let r: CGFloat = h.floor == currentFloor ? 4.5 : 3.2
                            wCtx.fill(Path(ellipseIn: CGRect(x: h.x * scale - r, y: h.z * scale - r, width: r * 2, height: r * 2)), with: .color(Color.yellow.opacity(h.floor == currentFloor ? 0.95 : 0.50)))
                        }
                        for e in telemetry.hostiles where hypot(e.x - telemetry.playerX, e.z - telemetry.playerZ) <= 28.0 {
                            let r: CGFloat = e.floor == currentFloor ? 4.6 : 3.4
                            wCtx.fill(Path(ellipseIn: CGRect(x: e.x * scale - r, y: e.z * scale - r, width: r * 2, height: r * 2)), with: .color((e.isStunned ? Color.cyan : Color.red).opacity(e.floor == currentFloor ? 0.98 : 0.55)))
                        }
                    }

                    var chev = Path()
                    chev.move(to: CGPoint(x: center.x, y: center.y - 6.5))
                    chev.addLine(to: CGPoint(x: center.x - 4.5, y: center.y + 4.5))
                    chev.addLine(to: CGPoint(x: center.x, y: center.y + 2.0))
                    chev.addLine(to: CGPoint(x: center.x + 4.5, y: center.y + 4.5))
                    chev.closeSubpath()
                    context.fill(chev, with: .color(.cyan))
                }
                .frame(width: 176, height: 176)
                .overlay(Circle().stroke(telemetry.isExtractionActive ? Color.green.opacity(0.85) : Color.cyan.opacity(0.55), lineWidth: 2))

                VStack {
                    HStack {
                        Text(floorBadge).font(.system(size: 10, weight: .black, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(currentFloor == 3 ? Color.orange : Color.cyan).foregroundColor(.black).cornerRadius(6)
                        Spacer()
                        Text(isWideZoom ? "38M" : "23M").font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color(red: 0.08, green: 0.18, blue: 0.28).opacity(0.88)).foregroundColor(.white).cornerRadius(6)
                    }
                    Spacer()
                }.frame(width: 176, height: 176)
            }
            .onTapGesture { onToggleZoom() }
        }
    }
}

// MARK: - Main HUD & 3D Viewport
struct ContentView: View {
    @StateObject private var game = GameState()

    var body: some View {
        ZStack {
            TacticalSceneView(game: game).ignoresSafeArea()

            if game.missionStatus == nil && game.isSniperScopeVisible {
                SniperScopeOverlayView(
                    magnificationLabel: game.sniperZoomLabel,
                    rangeMeters: game.rangefinderMeters,
                    hasTargetLock: game.rangefinderHasTarget,
                    ammoCount: game.sniperAmmo,
                    isRooftop: game.currentFloor == 3
                )
            }

            if game.missionStatus == nil && !game.isSniperScopeVisible {
                Circle()
                    .stroke((game.equippedWeapon == .sniper ? Color.cyan : Color.white).opacity(game.isAimingDownSights ? 0.55 : 0.90), lineWidth: 1.8)
                    .frame(width: game.isAimingDownSights ? 8 : 14, height: game.isAimingDownSights ? 8 : 14)
                    .allowsHitTesting(false)
            }

            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Label("\(game.health) HP", systemImage: "heart.fill").foregroundColor(game.health > 45 ? .green : .red)

                    Button {
                        game.equippedWeapon = (game.equippedWeapon == .carbine) ? .sniper : .carbine
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: game.equippedWeapon == .sniper ? "scope" : "bolt.fill")
                            Text("\(game.equippedWeapon.shortLabel) \(game.activeAmmo)/\(game.activeMaxAmmo)")
                        }.foregroundColor(game.equippedWeapon == .sniper ? .cyan : .white)
                    }.buttonStyle(.bordered)

                    Label("Flash: \(game.flashbangs)/\(game.maxFlashbangs)", systemImage: "burst.fill").foregroundColor(game.flashbangs > 0 ? .cyan : .gray)
                    Label(game.isExtractionActive ? "EXTRACT: HELIPAD" : "Hostages: \(game.rescuedCount)/\(game.totalHostages)",
                          systemImage: game.isExtractionActive ? "helicopter.fill" : "figure.stand")
                        .foregroundColor(game.isExtractionActive ? .green : .yellow)
                    Label("Targets: \(game.enemiesRemaining)", systemImage: "person.fill.xmark").foregroundColor(.red)
                    Label(game.drivingVehicleLabel ?? game.floorDisplayText, systemImage: game.drivingVehicleLabel != nil ? "car.fill" : "stairs")
                        .foregroundColor(game.drivingVehicleLabel != nil ? .green : (game.currentFloor == 3 ? .orange : .cyan))

                    Spacer()

                    Button { game.invertTrackpadY.toggle() } label: {
                        Image(systemName: "arrow.up.arrow.down").foregroundColor(game.invertTrackpadY ? .cyan : .white)
                    }.buttonStyle(.bordered)

                    Button { game.isAudioMuted.toggle() } label: {
                        Image(systemName: game.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }.buttonStyle(.bordered)

                    Button("New Random Map") { game.startNewRandomMission() }.buttonStyle(.borderedProminent)
                }
                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                .padding(11).background(Color(red: 0.09, green: 0.20, blue: 0.32).opacity(0.86)).cornerRadius(12)
                .padding(.horizontal, 16).padding(.top, 12)

                if game.missionStatus == nil && !game.isSniperScopeVisible {
                    HStack {
                        Spacer()
                        TacticalMiniMapView(
                            layout: game.radarLayout, telemetry: game.radar, currentFloor: game.currentFloor,
                            floorBadge: game.floorShortBadge, isWideZoom: game.isWideRadarZoom,
                            onToggleZoom: { game.isWideRadarZoom.toggle() }
                        ).padding(.trailing, 18)
                    }
                }

                Spacer()

                VStack(spacing: 6) {
                    Text(game.radioMessage).font(.system(size: 14.5, weight: .semibold, design: .rounded)).foregroundColor(.white)
                    Text("WASD: Move/Drive  •  E: Mount/Exit Car & Bike  •  Tap/Space (Single Shot): Fire  •  1/2: Weapon  •  F: Scope (Z: 8x)  •  G: Flash  •  R: Reload")
                        .font(.caption).foregroundColor(.cyan.opacity(0.88))
                }
                .padding(11).frame(maxWidth: 1020)
                .background(Color(red: 0.09, green: 0.18, blue: 0.28).opacity(0.86))
                .cornerRadius(12).padding(.bottom, 16)
            }

            if let status = game.missionStatus {
                VStack(spacing: 16) {
                    Text(status).font(.largeTitle.bold()).foregroundColor(status.contains("ACCOMPLISHED") ? .green : .orange)
                    Text("Civilians Extracted: \(game.rescuedCount)/\(game.totalHostages)  •  Targets Neutralized: \(game.totalEnemies - game.enemiesRemaining)/\(game.totalEnemies)")
                        .font(.title3).foregroundColor(.white)
                    Button("Deploy to Next Random Map") { game.startNewRandomMission() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
                .padding(32)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.10, green: 0.22, blue: 0.38), Color(red: 0.22, green: 0.12, blue: 0.32)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .cornerRadius(18)
            }
        }
        .frame(minWidth: 1080, minHeight: 650)
    }
}

// MARK: - Multi-Touch Trackpad SCNView Subclass (Single-Tap Fire Only)
final class TacticalSCNView: SCNView {
    var onSingleTapFire: (() -> Void)?
    var onTwoFingerTapADS: (() -> Void)?
    private var activeTouchIDs: Set<ObjectIdentifier> = []
    private var touchStartTime: TimeInterval = 0
    private var initialTouchPos: NSPoint?
    private var maxTouchCount: Int = 0
    private var maxTouchTravel: CGFloat = 0
    private var singleTapFiredThisGesture: Bool = false

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect, options: [String: Any]? = nil) {
        super.init(frame: frameRect, options: options)
        allowedTouchTypes = [.indirect]; wantsRestingTouches = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        allowedTouchTypes = [.indirect]; wantsRestingTouches = false
    }

    override func touchesBegan(with event: NSEvent) {
        let began = event.touches(matching: .began, in: self)
        let active = event.touches(matching: .touching, in: self)
        if activeTouchIDs.isEmpty {
            touchStartTime = ProcessInfo.processInfo.systemUptime
            maxTouchCount = active.count; maxTouchTravel = 0
            singleTapFiredThisGesture = false
            initialTouchPos = began.first?.normalizedPosition ?? active.first?.normalizedPosition
        } else {
            maxTouchCount = max(maxTouchCount, active.count)
        }
        for t in began { activeTouchIDs.insert(ObjectIdentifier(t.identity)) }
    }

    override func touchesMoved(with event: NSEvent) {
        let active = event.touches(matching: .touching, in: self)
        maxTouchCount = max(maxTouchCount, active.count)
        if let start = initialTouchPos, let cur = active.first?.normalizedPosition {
            maxTouchTravel = max(maxTouchTravel, hypot(cur.x - start.x, cur.y - start.y))
        }
    }

    override func touchesEnded(with event: NSEvent) {
        for t in event.touches(matching: .ended, in: self) { activeTouchIDs.remove(ObjectIdentifier(t.identity)) }
        if event.touches(matching: .touching, in: self).isEmpty {
            let dur = ProcessInfo.processInfo.systemUptime - touchStartTime
            if !singleTapFiredThisGesture, event.locationInWindow.y <= (bounds.height - 68.0) {
                if maxTouchCount == 1 && dur < 0.25 && maxTouchTravel < 0.045 {
                    singleTapFiredThisGesture = true
                    onSingleTapFire?()
                } else if maxTouchCount == 2 && dur < 0.28 && maxTouchTravel < 0.055 {
                    onTwoFingerTapADS?()
                }
            }
            activeTouchIDs.removeAll(); initialTouchPos = nil; maxTouchCount = 0; maxTouchTravel = 0; singleTapFiredThisGesture = false
        }
    }

    override func touchesCancelled(with event: NSEvent) {
        activeTouchIDs.removeAll(); initialTouchPos = nil; maxTouchCount = 0; maxTouchTravel = 0; singleTapFiredThisGesture = false
    }
}

// MARK: - SceneKit 3D Engine & Tactical AI Integration
struct TacticalSceneView: NSViewRepresentable {
    @ObservedObject var game: GameState

    func makeCoordinator() -> Coordinator { Coordinator(game: game) }

    func makeNSView(context: Context) -> TacticalSCNView {
        let scnView = TacticalSCNView(frame: .zero)
        scnView.scene = context.coordinator.scene
        scnView.pointOfView = context.coordinator.cameraNode
        scnView.backgroundColor = NSColor(red: 0.68, green: 0.84, blue: 0.96, alpha: 1.0)
        scnView.antialiasingMode = .multisampling4X
        scnView.onSingleTapFire = { [weak c = context.coordinator] in c?.fireWeapon() }
        scnView.onTwoFingerTapADS = { [weak game] in game?.isAimingDownSights.toggle() }

        context.coordinator.setupInputMonitors(for: scnView)
        context.coordinator.buildRandomMap()
        context.coordinator.startGameLoop()
        DispatchQueue.main.async { scnView.window?.makeFirstResponder(scnView) }
        return scnView
    }

    func updateNSView(_ nsView: TacticalSCNView, context: Context) {
        if context.coordinator.lastResetID != game.resetTrigger {
            context.coordinator.lastResetID = game.resetTrigger
            context.coordinator.buildRandomMap()
        }
        context.coordinator.syncWeaponSelectionIfNeeded()
    }

    final class Coordinator {
        let game: GameState
        let scene = SCNScene()
        let cameraNode = SCNNode()
        var lastResetID: UUID

        private let enemyAI = TacticalEnemyAIManager()

        private let carbineRootNode = SCNNode()
        private let carbineMuzzleNode = SCNNode()
        private let carbineFlashRoot = SCNNode()
        private let carbineLight = SCNLight()
        private var carbineMagazineNode = SCNNode()

        private let sniperRootNode = SCNNode()
        private let sniperMuzzleNode = SCNNode()
        private let sniperFlashRoot = SCNNode()
        private let sniperLight = SCNLight()
        private var sniperMagazineNode = SCNNode()
        private var sniperBoltNode = SCNNode()

        private var lastSyncedWeapon: TacticalWeapon = .carbine
        private let helipadPosition = SCNVector3(0.0, 0.0, -23.0)
        private var helipadBeaconRoot: SCNNode?

        private var rifleRecoilOffset: CGFloat = 0, rifleRecoilPitch: CGFloat = 0
        private var rifleReloadTilt: CGFloat = 0, rifleThrowDip: CGFloat = 0, weaponSwapDip: CGFloat = 0
        private var rifleBobPhase: CGFloat = 0, adsBlend: CGFloat = 0
        private var muzzleFlashToken = 0, isReloading = false

        private let eyeHeight: CGFloat = 1.7
        private var playerPos = SCNVector3(0, 1.7, 27)
        private var verticalVelocity: CGFloat = 0
        private var yaw: CGFloat = 0, pitch: CGFloat = 0, targetYaw: CGFloat = 0, targetPitch: CGFloat = 0
        private var pressedKeys: Set<UInt16> = []
        private var spaceKeyConsumed: Bool = false

        private var vehicles: [DrivableVehicle] = []
        private var activeVehicle: DrivableVehicle?

        private var enemies: [SCNNode] = []
        private var stunnedEnemies: [ObjectIdentifier: TimeInterval] = [:]
        private var hostages: [SCNNode] = []
        private var pickups: [PickupItem] = []
        private var activeFlashbangs: [ActiveFlashbang] = []
        private var wallColliders: [WallCollider] = []
        private var walkableSurfaces: [WalkableSurface] = []
        private var radarStairs: [RadarStair] = []

        private var timer: Timer?
        private var monitors: [Any] = []
        private var enemyFireCooldown: TimeInterval = 0, footstepCooldown: TimeInterval = 0
        private var fullCapacityHintCooldown: TimeInterval = 0, lastFireTimestamp: TimeInterval = 0

        init(game: GameState) {
            self.game = game
            self.lastResetID = game.resetTrigger
            setupEnvironment()
            buildWeapons()
            sniperRootNode.isHidden = true
        }

        deinit {
            timer?.invalidate()
            game.audio.stopHeartbeat()
            monitors.forEach { NSEvent.removeMonitor($0) }
        }

        private func setupEnvironment() {
            scene.fogStartDistance = 45
            scene.fogEndDistance = 145
            scene.fogColor = NSColor(red: 0.72, green: 0.86, blue: 0.96, alpha: 1.0)
            let cam = SCNCamera(); cam.zNear = 0.05; cam.zFar = 200; cam.fieldOfView = 70
            cameraNode.camera = cam; scene.rootNode.addChildNode(cameraNode)

            let sun = SCNLight(); sun.type = .directional
            sun.color = NSColor(red: 1.0, green: 0.96, blue: 0.88, alpha: 1.0)
            sun.intensity = 1350
            let sunNode = SCNNode(); sunNode.light = sun; sunNode.eulerAngles = SCNVector3(-0.62, 0.45, 0); scene.rootNode.addChildNode(sunNode)

            let amb = SCNLight(); amb.type = .ambient
            amb.color = NSColor(red: 0.78, green: 0.86, blue: 0.95, alpha: 1.0)
            amb.intensity = 720
            let ambNode = SCNNode(); ambNode.light = amb; scene.rootNode.addChildNode(ambNode)
        }

        func switchWeapon(to weapon: TacticalWeapon) {
            guard game.missionStatus == nil, !isReloading else { return }
            if game.equippedWeapon != weapon { game.equippedWeapon = weapon }
            syncWeaponSelectionIfNeeded()
        }

        func syncWeaponSelectionIfNeeded() {
            let current = game.equippedWeapon
            guard current != lastSyncedWeapon else { return }
            lastSyncedWeapon = current
            carbineRootNode.isHidden = (current != .carbine)
            sniperRootNode.isHidden = (current != .sniper)
            if current == .carbine { game.isHighPowerSniperZoom = false; game.isSniperScopeVisible = false }
            weaponSwapDip = 1.0
            game.audio.playWeaponSwitch()
            game.radioMessage = current == .sniper
                ? "EQUIPPED: M24A3 AP Sniper Rifle (Single-Shot)—pierces cover. Scope in for 4.4x / 8.0x!"
                : "EQUIPPED: M4 Tactical Carbine (Single-Shot per tap/Space)—accurate close-quarters shots."
        }

        private func buildWeapons() {
            func mat(_ c: NSColor, m: CGFloat = 0.78, r: CGFloat = 0.32) -> SCNMaterial {
                let mt = SCNMaterial(); mt.lightingModel = .physicallyBased
                mt.diffuse.contents = c; mt.metalness.contents = m; mt.roughness.contents = r; return mt
            }
            let dark = mat(NSColor(white: 0.14, alpha: 1)), trim = mat(NSColor(white: 0.30, alpha: 1))
            let tan = mat(NSColor(red: 0.85, green: 0.62, blue: 0.24, alpha: 1), m: 0.15, r: 0.55)
            let olive = mat(NSColor(red: 0.18, green: 0.62, blue: 0.48, alpha: 1), m: 0.25, r: 0.52)

            let rec = SCNNode(geometry: SCNBox(width: 0.048, height: 0.072, length: 0.23, chamferRadius: 0.008)); rec.geometry?.materials = [dark]; rec.position = SCNVector3(0, 0, -0.02); carbineRootNode.addChildNode(rec)
            let hg = SCNNode(geometry: SCNBox(width: 0.044, height: 0.052, length: 0.24, chamferRadius: 0.008)); hg.geometry?.materials = [dark]; hg.position = SCNVector3(0, 0.006, -0.25); carbineRootNode.addChildNode(hg)
            let bar = SCNNode(geometry: SCNCylinder(radius: 0.0095, height: 0.21)); bar.geometry?.materials = [trim]; bar.eulerAngles.x = .pi / 2; bar.position = SCNVector3(0, 0.012, -0.44); carbineRootNode.addChildNode(bar)
            carbineMagazineNode = SCNNode(geometry: SCNBox(width: 0.032, height: 0.135, length: 0.056, chamferRadius: 0.005)); carbineMagazineNode.geometry?.materials = [tan]; carbineMagazineNode.position = SCNVector3(0, -0.088, -0.065); carbineRootNode.addChildNode(carbineMagazineNode)
            carbineMuzzleNode.position = SCNVector3(0, 0.012, -0.58); carbineRootNode.addChildNode(carbineMuzzleNode)

            let fMat = SCNMaterial(); fMat.lightingModel = .constant; fMat.diffuse.contents = NSColor.systemYellow; fMat.emission.contents = NSColor.orange; fMat.blendMode = .add
            let star = SCNNode(geometry: SCNPlane(width: 0.18, height: 0.18)); star.geometry?.materials = [fMat]; carbineFlashRoot.addChildNode(star)
            carbineFlashRoot.isHidden = true; carbineMuzzleNode.addChildNode(carbineFlashRoot)
            carbineLight.type = .omni; carbineLight.color = NSColor.orange; carbineLight.intensity = 0; carbineMuzzleNode.light = carbineLight
            carbineRootNode.position = SCNVector3(0.21, -0.19, -0.34); cameraNode.addChildNode(carbineRootNode)

            let ch = SCNNode(geometry: SCNBox(width: 0.052, height: 0.068, length: 0.44, chamferRadius: 0.008)); ch.geometry?.materials = [olive]; ch.position = SCNVector3(0, -0.004, -0.14); sniperRootNode.addChildNode(ch)
            let sBar = SCNNode(geometry: SCNCylinder(radius: 0.013, height: 0.46)); sBar.geometry?.materials = [dark]; sBar.eulerAngles.x = .pi / 2; sBar.position = SCNVector3(0, 0.014, -0.56); sniperRootNode.addChildNode(sBar)
            let tube = SCNNode(geometry: SCNCylinder(radius: 0.018, height: 0.28)); tube.geometry?.materials = [dark]; tube.eulerAngles.x = .pi / 2; tube.position = SCNVector3(0, 0.068, -0.08); sniperRootNode.addChildNode(tube)
            sniperBoltNode = SCNNode(geometry: SCNCylinder(radius: 0.006, height: 0.045)); sniperBoltNode.geometry?.materials = [trim]; sniperBoltNode.eulerAngles.z = .pi / 3; sniperBoltNode.position = SCNVector3(0.034, 0.016, 0.02); sniperRootNode.addChildNode(sniperBoltNode)
            sniperMagazineNode = SCNNode(geometry: SCNBox(width: 0.034, height: 0.085, length: 0.072, chamferRadius: 0.004)); sniperMagazineNode.geometry?.materials = [dark]; sniperMagazineNode.position = SCNVector3(0, -0.068, -0.07); sniperRootNode.addChildNode(sniperMagazineNode)
            sniperMuzzleNode.position = SCNVector3(0, 0.014, -0.84); sniperRootNode.addChildNode(sniperMuzzleNode)

            let sMat = SCNMaterial(); sMat.lightingModel = .constant; sMat.diffuse.contents = NSColor.cyan; sMat.emission.contents = NSColor.cyan; sMat.blendMode = .add
            let sStar = SCNNode(geometry: SCNPlane(width: 0.22, height: 0.22)); sStar.geometry?.materials = [sMat]; sniperFlashRoot.addChildNode(sStar)
            sniperFlashRoot.isHidden = true; sniperMuzzleNode.addChildNode(sniperFlashRoot)
            sniperLight.type = .omni; sniperLight.color = NSColor.cyan; sniperLight.intensity = 0; sniperMuzzleNode.light = sniperLight
            sniperRootNode.position = SCNVector3(0.22, -0.20, -0.34); cameraNode.addChildNode(sniperRootNode)
        }

        private func triggerMuzzleFlash(isSniper: Bool) {
            muzzleFlashToken += 1
            let token = muzzleFlashToken
            let flash = isSniper ? sniperFlashRoot : carbineFlashRoot
            let light = isSniper ? sniperLight : carbineLight
            flash.isHidden = false; light.intensity = isSniper ? 2400 : 1700
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { [weak self] in
                guard let self = self, self.muzzleFlashToken == token else { return }
                flash.isHidden = true; light.intensity = 0
            }
        }

        private func spawnBulletTracer(from start: SCNVector3, to end: SCNVector3, color: NSColor, isAP: Bool = false) {
            let dx = end.x - start.x, dy = end.y - start.y, dz = end.z - start.z
            let dist = sqrt(dx * dx + dy * dy + dz * dz)
            guard dist > 0.15 else { return }
            let mat = SCNMaterial(); mat.lightingModel = .constant; mat.diffuse.contents = NSColor.white; mat.emission.contents = color; mat.blendMode = .add
            let beamLen = min(dist, isAP ? 18.0 : 9.5)
            let geo = SCNCylinder(radius: isAP ? 0.022 : 0.014, height: beamLen); geo.materials = [mat]
            let node = SCNNode(geometry: geo); node.name = "mapElement"
            node.position = SCNVector3((start.x + end.x) * 0.5, (start.y + end.y) * 0.5, (start.z + end.z) * 0.5)
            node.simdOrientation = simd_quatf(from: simd_float3(0, 1, 0), to: simd_normalize(simd_float3(Float(dx / dist), Float(dy / dist), Float(dz / dist))))
            scene.rootNode.addChildNode(node)
            node.runAction(SCNAction.sequence([SCNAction.fadeOut(duration: 0.09), SCNAction.removeFromParentNode()]))
        }

        private func updateRifleAnimation(isMoving: Bool) {
            let isSniper = (game.equippedWeapon == .sniper)
            let targetADS: CGFloat = (game.isAimingDownSights && !isReloading && activeVehicle == nil) ? 1.0 : 0.0
            adsBlend += (targetADS - adsBlend) * 0.22

            let scopedFOV: Double = isSniper ? (game.isHighPowerSniperZoom ? 9.0 : 16.0) : 56.0
            cameraNode.camera?.fieldOfView = 70.0 - Double(adsBlend) * (70.0 - scopedFOV)

            let showScope = isSniper && adsBlend > 0.72 && !isReloading && game.missionStatus == nil && activeVehicle == nil
            if game.isSniperScopeVisible != showScope { game.isSniperScopeVisible = showScope }
            sniperRootNode.isHidden = (!isSniper || showScope)
            carbineRootNode.isHidden = isSniper

            rifleBobPhase += isMoving ? 0.16 : 0.032
            let bob = (isMoving ? 0.011 : 0.002) * (1.0 - adsBlend * 0.78)
            rifleRecoilOffset *= 0.76; rifleRecoilPitch *= 0.78; rifleThrowDip *= 0.84; weaponSwapDip *= 0.82

            let active = isSniper ? sniperRootNode : carbineRootNode
            let hip = SCNVector3(0.21, -0.19, -0.34), ads = SCNVector3(0.0, -0.07, -0.22)
            active.position = SCNVector3(
                hip.x + (ads.x - hip.x) * adsBlend + cos(rifleBobPhase * 0.5) * bob,
                hip.y + (ads.y - hip.y) * adsBlend - abs(sin(rifleBobPhase)) * bob - rifleReloadTilt * 0.08 - weaponSwapDip * 0.12,
                hip.z + (ads.z - hip.z) * adsBlend + rifleRecoilOffset
            )
            active.eulerAngles = SCNVector3(rifleRecoilPitch - rifleReloadTilt * 0.45 - weaponSwapDip * 0.35, 0, rifleReloadTilt * 0.55)
        }

        // MARK: - Flashbang Grenades
        private func throwFlashbang() {
            guard game.missionStatus == nil, !isReloading else { return }
            guard game.flashbangs > 0 else {
                game.audio.playDryFire()
                game.radioMessage = "YOU: Out of flashbangs—search houses for cyan ordnance boxes!"
                return
            }
            game.flashbangs -= 1; game.isAimingDownSights = false; game.isSniperScopeVisible = false
            game.audio.playGrenadeThrow(); rifleThrowDip = 1.0
            game.radioMessage = "YOU: Flashbang out!"

            let fwd = SCNVector3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
            let spawn = SCNVector3(playerPos.x + fwd.x * 0.65, playerPos.y - 0.10 + fwd.y * 0.45, playerPos.z + fwd.z * 0.65)
            let vel = SCNVector3(fwd.x * 14.5, fwd.y * 14.5 + 3.8, fwd.z * 14.5)

            let mesh = SCNNode(geometry: SCNCylinder(radius: 0.042, height: 0.145))
            mesh.geometry?.firstMaterial?.diffuse.contents = NSColor.cyan
            mesh.name = "mapElement"; mesh.position = spawn
            scene.rootNode.addChildNode(mesh)
            activeFlashbangs.append(ActiveFlashbang(node: mesh, position: spawn, velocity: vel, angularVelocity: SCNVector3(8, 3, 7)))
        }

        private func updateFlashbangPhysics(dt: CGFloat) {
            for idx in activeFlashbangs.indices.reversed() {
                let g = activeFlashbangs[idx]
                g.fuseRemaining -= TimeInterval(dt)
                if g.fuseRemaining <= 0 {
                    activeFlashbangs.remove(at: idx)
                    detonateFlashbang(g)
                    continue
                }
                g.velocity.y += -19.5 * dt
                let nx = max(-32.0, min(32.0, g.position.x + g.velocity.x * dt))
                if wallColliders.contains(where: { $0.containsSphere(center: SCNVector3(nx, g.position.y, g.position.z), radius: 0.09) }) { g.velocity.x *= -0.52 }
                else { g.position.x = nx }

                let nz = max(-32.0, min(32.0, g.position.z + g.velocity.z * dt))
                if wallColliders.contains(where: { $0.containsSphere(center: SCNVector3(g.position.x, g.position.y, nz), radius: 0.09) }) { g.velocity.z *= -0.52 }
                else { g.position.z = nz }

                var floorY: CGFloat = 0
                for s in walkableSurfaces { if let e = s.elevationAt(x: g.position.x, z: g.position.z), e <= g.position.y + 0.25, e > floorY { floorY = e } }
                let ny = g.position.y + g.velocity.y * dt
                if ny <= floorY + 0.09 {
                    if abs(g.velocity.y) > 1.5 { game.audio.playGrenadeBounce(volume: Float(abs(g.velocity.y) / 11.0)) }
                    g.position.y = floorY + 0.09; g.velocity.y = abs(g.velocity.y) * 0.45; g.velocity.x *= 0.72; g.velocity.z *= 0.72
                } else { g.position.y = ny }
                g.node.position = g.position
            }
        }

        private func detonateFlashbang(_ g: ActiveFlashbang) {
            let det = SCNVector3(g.position.x, g.position.y + 0.12, g.position.z)
            g.node.removeFromParentNode()
            game.audio.playFlashbangDetonation(blindIntensity: 0.3)

            var stunnedCount = 0
            for enemy in enemies {
                let ep = enemy.position
                let eye = SCNVector3(ep.x, ep.y + 1.45, ep.z)
                let dist = sqrt(pow(eye.x - det.x, 2) + pow(eye.y - det.y, 2) + pow(eye.z - det.z, 2))
                if dist < 14.5 && !wallColliders.contains(where: { $0.intersectsSegment(from: det, to: eye) }) {
                    stunnedEnemies[ObjectIdentifier(enemy)] = 5.5
                    enemy.eulerAngles.x = 0.24
                    enemy.childNode(withName: "visor", recursively: true)?.geometry?.firstMaterial?.emission.contents = NSColor.cyan
                    stunnedCount += 1
                }
            }
            if stunnedCount > 0 {
                game.radioMessage = "FLASH OUT! \(stunnedCount) target\(stunnedCount > 1 ? "s" : "") stunned!"
            }
        }

        // MARK: - Vehicle Mount / Dismount
        private func toggleVehicleMount() {
            guard game.missionStatus == nil else { return }
            if let v = activeVehicle {
                activeVehicle = nil
                game.drivingVehicleLabel = nil
                let exitX = v.position.x + cos(v.yaw) * 2.1
                let exitZ = v.position.z - sin(v.yaw) * 2.1
                playerPos = SCNVector3(exitX, v.position.y + eyeHeight, exitZ)
                game.radioMessage = "DISMOUNTED: Back on foot."
                return
            }

            let feetY = playerPos.y - eyeHeight
            if let nearest = vehicles.first(where: {
                hypot($0.position.x - playerPos.x, $0.position.z - playerPos.z) < 3.4 && abs($0.position.y - feetY) < 1.5
            }) {
                activeVehicle = nearest
                game.isAimingDownSights = false
                game.isSniperScopeVisible = false
                game.drivingVehicleLabel = nearest.kind.rawValue
                yaw = nearest.yaw; targetYaw = nearest.yaw
                game.radioMessage = "MOUNTED \(nearest.kind.rawValue): Use WASD to drive & steer, E to exit."
            }
        }

        // MARK: - Procedural Town, Roads, Houses, Trees & Vehicles
        func buildRandomMap() {
            scene.rootNode.childNodes.filter { $0.name == "mapElement" }.forEach { $0.removeFromParentNode() }
            enemies.removeAll(); stunnedEnemies.removeAll(); hostages.removeAll(); pickups.removeAll()
            activeFlashbangs.removeAll(); wallColliders.removeAll(); walkableSurfaces.removeAll(); radarStairs.removeAll()
            vehicles.removeAll(); activeVehicle = nil; game.drivingVehicleLabel = nil
            enemyAI.reset(); helipadBeaconRoot = nil

            playerPos = SCNVector3(0, eyeHeight, 27); verticalVelocity = 0
            yaw = 0; pitch = 0; targetYaw = 0; targetPitch = 0; isReloading = false
            updateCameraTransform()

            let floor = SCNFloor()
            floor.reflectivity = 0.08
            floor.firstMaterial?.diffuse.contents = NSColor(red: 0.44, green: 0.68, blue: 0.34, alpha: 1.0)
            let floorNode = SCNNode(geometry: floor); floorNode.name = "mapElement"; scene.rootNode.addChildNode(floorNode)

            // Walking & driving road network (North-South boulevard + East-West avenue)
            let roadMat = SCNMaterial()
            roadMat.diffuse.contents = NSColor(red: 0.27, green: 0.29, blue: 0.33, alpha: 1.0)
            let nsRoad = SCNNode(geometry: SCNBox(width: 6.4, height: 0.04, length: 64.0, chamferRadius: 0))
            nsRoad.geometry?.materials = [roadMat]; nsRoad.name = "mapElement"; nsRoad.position = SCNVector3(0, 0.02, 0)
            scene.rootNode.addChildNode(nsRoad)

            let ewRoad = SCNNode(geometry: SCNBox(width: 64.0, height: 0.04, length: 6.4, chamferRadius: 0))
            ewRoad.geometry?.materials = [roadMat]; ewRoad.name = "mapElement"; ewRoad.position = SCNVector3(0, 0.02, 2.0)
            scene.rootNode.addChildNode(ewRoad)

            // Road center dashed lane markings
            let lineMat = SCNMaterial()
            lineMat.diffuse.contents = NSColor(red: 0.96, green: 0.84, blue: 0.28, alpha: 1.0)
            for zMark in stride(from: -28.0, through: 28.0, by: 4.5) where abs(zMark - 2.0) > 3.5 {
                let dash = SCNNode(geometry: SCNBox(width: 0.18, height: 0.05, length: 2.0, chamferRadius: 0))
                dash.geometry?.materials = [lineMat]; dash.name = "mapElement"; dash.position = SCNVector3(0, 0.025, zMark)
                scene.rootNode.addChildNode(dash)
            }
            for xMark in stride(from: -28.0, through: 28.0, by: 4.5) where abs(xMark) > 3.5 {
                let dash = SCNNode(geometry: SCNBox(width: 2.0, height: 0.05, length: 0.18, chamferRadius: 0))
                dash.geometry?.materials = [lineMat]; dash.name = "mapElement"; dash.position = SCNVector3(xMark, 0.025, 2.0)
                scene.rootNode.addChildNode(dash)
            }

            let b: CGFloat = 33.0
            let perimColor = NSColor(red: 0.28, green: 0.48, blue: 0.66, alpha: 1.0)
            addBox(-b, b, 0, 4, -b - 0.5, -b, perimColor, true)
            addBox(-b, b, 0, 4, b, b + 0.5, perimColor, true)
            addBox(-b - 0.5, -b, 0, 4, -b, b, perimColor, true)
            addBox(b, b + 0.5, 0, 4, -b, b, perimColor, true)

            buildHelipad(at: helipadPosition)

            // 4 multi-story tactical buildings + 4 additional residential houses along the roads
            let sectors: [(CGFloat, CGFloat)] = [
                (CGFloat.random(in: -18.5 ... -14.0), CGFloat.random(in: -18.5 ... -14.0)),
                (CGFloat.random(in:  14.0 ...  18.5), CGFloat.random(in: -18.5 ... -14.0)),
                (CGFloat.random(in: -18.5 ... -14.0), CGFloat.random(in:   9.0 ...  13.5)),
                (CGFloat.random(in:  14.0 ...  18.5), CGFloat.random(in:   9.0 ...  13.5))
            ]

            var spots: [(pos: SCNVector3, floor: Int)] = []
            var itemSpots: [(pos: SCNVector3, floor: Int)] = []
            for (i, c) in sectors.enumerated() {
                let res = buildBuilding(cx: c.0, cz: c.1, rot: Int.random(in: 0...3), tint: CGFloat(i) * 0.03)
                spots.append(contentsOf: res.entities)
                itemSpots.append(contentsOf: res.pickups)
            }

            let extraHouses: [(x: CGFloat, z: CGFloat, w: CGFloat, d: CGFloat, h: CGFloat, wall: NSColor, roof: NSColor)] = [
                (-9.5, 19.5, 6.2, 5.4, 3.2, NSColor(red: 0.94, green: 0.84, blue: 0.68, alpha: 1), NSColor(red: 0.78, green: 0.28, blue: 0.22, alpha: 1)),
                ( 9.5, 19.5, 6.2, 5.4, 3.2, NSColor(red: 0.82, green: 0.90, blue: 0.95, alpha: 1), NSColor(red: 0.24, green: 0.44, blue: 0.68, alpha: 1)),
                (-9.5, -9.5, 6.4, 5.6, 3.4, NSColor(red: 0.95, green: 0.78, blue: 0.65, alpha: 1), NSColor(red: 0.68, green: 0.26, blue: 0.24, alpha: 1)),
                ( 9.5, -9.5, 6.4, 5.6, 3.4, NSColor(red: 0.90, green: 0.94, blue: 0.80, alpha: 1), NSColor(red: 0.20, green: 0.55, blue: 0.36, alpha: 1))
            ]
            for house in extraHouses {
                buildHouse(at: SCNVector3(house.x, 0, house.z), width: house.w, depth: house.d, height: house.h, wallColor: house.wall, roofColor: house.roof)
            }

            // Trees lining the roads and compound
            let treeCoords: [(CGFloat, CGFloat, CGFloat)] = [
                (-4.6, 23.0, 1.05), (4.6, 22.0, 0.95), (-4.6, 11.0, 1.15), (4.6, 9.5, 1.0),
                (-4.6, -6.5, 1.10), (4.6, -7.0, 1.05), (-4.6, -17.0, 1.2), (4.6, -16.5, 1.0),
                (-11.0, 6.2, 0.95), (11.0, 6.2, 1.10), (-24.0, 6.2, 1.15), (24.0, 6.2, 1.05)
            ]
            for (tx, tz, sc) in treeCoords {
                spawnTree(at: SCNVector3(tx, 0, tz), scale: sc)
            }

            // Spawn drivable Car and Bike along the main road
            spawnCar(at: SCNVector3(1.6, 0, 15.0), yaw: 0)
            spawnBike(at: SCNVector3(-1.6, 0, 8.5), yaw: 0.15)

            // Courtyard cover crates
            let yardCrateColor = NSColor(red: 0.88, green: 0.54, blue: 0.16, alpha: 1.0)
            for (cx, cz, w, d) in [(-5.8, 15.0, 2.4, 0.7), (5.8, 13.0, 0.7, 2.4), (-5.8, -3.0, 2.4, 0.7), (5.8, -4.5, 2.4, 0.7)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                addBox(cx - w/2, cx + w/2, 0, 1.35, cz - d/2, cz + d/2, yardCrateColor, true)
            }

            for (idx, s) in itemSpots.shuffled().prefix(8).enumerated() {
                spawnPickup(type: idx % 2 == 0 ? .medkit : .flashbangBox, at: s.pos)
            }

            let chosenHostages = Array(spots.filter { $0.floor == 2 }.shuffled().prefix(2)) + Array(spots.filter { $0.floor == 1 }.shuffled().prefix(2))
            for h in chosenHostages { spawnHostage(at: h.pos) }

            let used = Set(chosenHostages.map { "\(Int($0.pos.x))_\(Int($0.pos.y))_\(Int($0.pos.z))" })
            for e in spots.filter({ $0.floor <= 2 && !used.contains("\(Int($0.pos.x))_\(Int($0.pos.y))_\(Int($0.pos.z))") }).shuffled().prefix(5) {
                spawnEnemy(at: e.pos, axisX: e.floor == 2)
            }
            for r in spots.filter({ $0.floor == 3 }).shuffled().prefix(2) {
                spawnEnemy(at: r.pos, axisX: true)
            }
            for (i, p) in [SCNVector3(-6.8, 0, 12.5), SCNVector3(6.8, 0, -2), SCNVector3(-5.5, 0, -14)].enumerated() {
                spawnEnemy(at: p, axisX: i % 2 == 0)
            }

            game.radarLayout = RadarMapLayout(walls: wallColliders, stairs: radarStairs, helipadX: helipadPosition.x, helipadZ: helipadPosition.z)
            publishRadarTelemetry()
        }

        private func buildHouse(at pos: SCNVector3, width: CGFloat, depth: CGFloat, height: CGFloat, wallColor: NSColor, roofColor: NSColor) {
            let doorW: CGFloat = 1.3
            let sideW = max(0.6, (width - doorW) * 0.5)
            // Front wall with doorway opening
            addBox(pos.x - width/2, pos.x - width/2 + sideW, 0, height, pos.z + depth/2 - 0.35, pos.z + depth/2, wallColor, true)
            addBox(pos.x + width/2 - sideW, pos.x + width/2, 0, height, pos.z + depth/2 - 0.35, pos.z + depth/2, wallColor, true)
            addBox(pos.x - width/2 + sideW, pos.x + width/2 - sideW, 2.3, height, pos.z + depth/2 - 0.35, pos.z + depth/2, wallColor, true)
            // Back, left, and right walls
            addBox(pos.x - width/2, pos.x + width/2, 0, height, pos.z - depth/2, pos.z - depth/2 + 0.35, wallColor, true)
            addBox(pos.x - width/2, pos.x - width/2 + 0.35, 0, height, pos.z - depth/2, pos.z + depth/2, wallColor, true)
            addBox(pos.x + width/2 - 0.35, pos.x + width/2, 0, height, pos.z - depth/2, pos.z + depth/2, wallColor, true)

            // Pitched roof block
            let roof = SCNNode(geometry: SCNBox(width: width + 0.6, height: 0.75, length: depth + 0.6, chamferRadius: 0.12))
            roof.geometry?.firstMaterial?.diffuse.contents = roofColor
            roof.name = "mapElement"
            roof.position = SCNVector3(pos.x, height + 0.35, pos.z)
            scene.rootNode.addChildNode(roof)
        }

        private func spawnTree(at pos: SCNVector3, scale: CGFloat) {
            let root = SCNNode(); root.name = "mapElement"; root.position = pos
            let trunk = SCNNode(geometry: SCNCylinder(radius: 0.22 * scale, height: 2.2 * scale))
            trunk.geometry?.firstMaterial?.diffuse.contents = NSColor(red: 0.42, green: 0.25, blue: 0.13, alpha: 1.0)
            trunk.position.y = 1.1 * scale; root.addChildNode(trunk)

            let canopy1 = SCNNode(geometry: SCNSphere(radius: 1.35 * scale))
            canopy1.geometry?.firstMaterial?.diffuse.contents = NSColor(red: 0.16, green: 0.56, blue: 0.22, alpha: 1.0)
            canopy1.position.y = 2.65 * scale; root.addChildNode(canopy1)

            let canopy2 = SCNNode(geometry: SCNSphere(radius: 0.95 * scale))
            canopy2.geometry?.firstMaterial?.diffuse.contents = NSColor(red: 0.24, green: 0.66, blue: 0.26, alpha: 1.0)
            canopy2.position = SCNVector3(0.45 * scale, 3.25 * scale, 0.25 * scale); root.addChildNode(canopy2)

            scene.rootNode.addChildNode(root)
            let r = 0.32 * scale
            wallColliders.append(WallCollider(minX: pos.x - r, maxX: pos.x + r, minY: 0, maxY: 2.2 * scale, minZ: pos.z - r, maxZ: pos.z + r))
        }

        private func spawnCar(at pos: SCNVector3, yaw: CGFloat) {
            let root = SCNNode(); root.name = "mapElement"; root.position = pos; root.eulerAngles.y = yaw

            let body = SCNNode(geometry: SCNBox(width: 1.85, height: 0.68, length: 3.8, chamferRadius: 0.08))
            body.geometry?.firstMaterial?.diffuse.contents = NSColor(red: 0.16, green: 0.48, blue: 0.86, alpha: 1.0)
            body.position.y = 0.62; root.addChildNode(body)

            let cabin = SCNNode(geometry: SCNBox(width: 1.55, height: 0.58, length: 1.9, chamferRadius: 0.08))
            cabin.geometry?.firstMaterial?.diffuse.contents = NSColor(red: 0.85, green: 0.92, blue: 0.98, alpha: 1.0)
            cabin.position = SCNVector3(0, 1.22, -0.15); root.addChildNode(cabin)

            var wheels: [SCNNode] = []
            for (wx, wz) in [(-0.95, 1.15), (0.95, 1.15), (-0.95, -1.15), (0.95, -1.15)] as [(CGFloat, CGFloat)] {
                let w = SCNNode(geometry: SCNCylinder(radius: 0.38, height: 0.28))
                w.geometry?.firstMaterial?.diffuse.contents = NSColor(white: 0.12, alpha: 1.0)
                w.eulerAngles.z = .pi / 2; w.position = SCNVector3(wx, 0.38, wz)
                root.addChildNode(w); wheels.append(w)
            }

            scene.rootNode.addChildNode(root)
            vehicles.append(DrivableVehicle(kind: .car, rootNode: root, wheels: wheels, position: pos, yaw: yaw))
        }

        private func spawnBike(at pos: SCNVector3, yaw: CGFloat) {
            let root = SCNNode(); root.name = "mapElement"; root.position = pos; root.eulerAngles.y = yaw

            let frame = SCNNode(geometry: SCNBox(width: 0.42, height: 0.48, length: 1.55, chamferRadius: 0.06))
            frame.geometry?.firstMaterial?.diffuse.contents = NSColor(red: 0.92, green: 0.48, blue: 0.10, alpha: 1.0)
            frame.position.y = 0.66; root.addChildNode(frame)

            let bar = SCNNode(geometry: SCNBox(width: 0.86, height: 0.07, length: 0.07, chamferRadius: 0.02))
            bar.geometry?.firstMaterial?.diffuse.contents = NSColor(white: 0.82, alpha: 1.0)
            bar.position = SCNVector3(0, 1.05, 0.45); root.addChildNode(bar)

            var wheels: [SCNNode] = []
            for wz in [-0.62, 0.64] as [CGFloat] {
                let w = SCNNode(geometry: SCNCylinder(radius: 0.34, height: 0.16))
                w.geometry?.firstMaterial?.diffuse.contents = NSColor(white: 0.12, alpha: 1.0)
                w.eulerAngles.z = .pi / 2; w.position = SCNVector3(0, 0.34, wz)
                root.addChildNode(w); wheels.append(w)
            }

            scene.rootNode.addChildNode(root)
            vehicles.append(DrivableVehicle(kind: .bike, rootNode: root, wheels: wheels, position: pos, yaw: yaw))
        }

        private func buildHelipad(at center: SCNVector3) {
            let root = SCNNode(); root.name = "mapElement"; root.position = center
            let pad = SCNNode(geometry: SCNCylinder(radius: 4.3, height: 0.14))
            pad.geometry?.firstMaterial?.diffuse.contents = NSColor(red: 0.22, green: 0.62, blue: 0.78, alpha: 1.0)
            pad.position.y = 0.07; root.addChildNode(pad)
            let beacon = SCNNode(); beacon.isHidden = true
            let mat = SCNMaterial(); mat.lightingModel = .constant; mat.diffuse.contents = NSColor.systemGreen; mat.emission.contents = NSColor.green; mat.blendMode = .add
            let ring = SCNNode(geometry: SCNTorus(ringRadius: 4.05, pipeRadius: 0.085)); ring.geometry?.materials = [mat]; ring.position.y = 0.20; beacon.addChildNode(ring)
            root.addChildNode(beacon); scene.rootNode.addChildNode(root); helipadBeaconRoot = beacon
        }

        private func buildBuilding(cx: CGFloat, cz: CGFloat, rot: Int, tint: CGFloat) -> (entities: [(pos: SCNVector3, floor: Int)], pickups: [(pos: SCNVector3, floor: Int)]) {
            let fH: CGFloat = 3.6, rY: CGFloat = 7.2
            let extC = NSColor(red: 0.92, green: 0.76 - tint, blue: 0.42, alpha: 1.0)
            let intC = NSColor(red: 0.96, green: 0.93, blue: 0.85, alpha: 1.0)
            let slabC = NSColor(red: 0.25, green: 0.56, blue: 0.78, alpha: 1.0)
            let stairC = NSColor(red: 0.86, green: 0.36, blue: 0.24, alpha: 1.0)
            let crateC = NSColor(red: 0.18, green: 0.68, blue: 0.52, alpha: 1.0)

            func wp(_ lx: CGFloat, _ lz: CGFloat) -> CGPoint {
                switch rot % 4 {
                case 1: return CGPoint(x: cx + lz, y: cz - lx)
                case 2: return CGPoint(x: cx - lx, y: cz - lz)
                case 3: return CGPoint(x: cx - lz, y: cz + lx)
                default: return CGPoint(x: cx + lx, y: cz + lz)
                }
            }
            func lBox(_ x1: CGFloat, _ x2: CGFloat, _ y1: CGFloat, _ y2: CGFloat, _ z1: CGFloat, _ z2: CGFloat, _ c: NSColor, col: Bool = true) {
                let p1 = wp(x1, z1), p2 = wp(x2, z2)
                addBox(min(p1.x, p2.x), max(p1.x, p2.x), y1, y2, min(p1.y, p2.y), max(p1.y, p2.y), c, col)
            }
            func lWalk(_ x1: CGFloat, _ x2: CGFloat, _ z1: CGFloat, _ z2: CGFloat, s: CGPoint, e: CGPoint, sy: CGFloat, ey: CGFloat, ramp: Bool, fl: Int = 1) {
                let p1 = wp(x1, z1), p2 = wp(x2, z2), ws = wp(s.x, s.y), we = wp(e.x, e.y)
                walkableSurfaces.append(WalkableSurface(minX: min(p1.x, p2.x), maxX: max(p1.x, p2.x), minZ: min(p1.y, p2.y), maxZ: max(p1.y, p2.y), startPoint: ws, endPoint: we, startY: sy, endY: ey, isRamp: ramp))
                if ramp { radarStairs.append(RadarStair(minX: min(p1.x, p2.x), maxX: max(p1.x, p2.x), minZ: min(p1.y, p2.y), maxZ: max(p1.y, p2.y), startPoint: ws, endPoint: we, floorLevel: fl)) }
            }

            lBox(-5.5, -3.0, 0, fH, 5.1, 5.5, extC); lBox(-0.6, 5.5, 0, fH, 5.1, 5.5, extC); lBox(-3.0, -0.6, 2.6, fH, 5.1, 5.5, extC)
            lBox(-5.5, -2.9, 0, fH, -5.5, -5.1, extC); lBox(-0.7, 5.5, 0, fH, -5.5, -5.1, extC); lBox(-2.9, -0.7, 2.6, fH, -5.5, -5.1, extC)
            lBox(-5.5, -5.1, 0, fH, -5.1, 5.1, extC); lBox(5.1, 5.5, 0, fH, -5.1, 5.1, extC)
            lBox(1.0, 1.4, 0, fH, -5.1, 1.3, intC); lBox(1.0, 1.4, 0, fH, 3.5, 5.1, intC)
            lBox(-3.9, -2.5, 0, 1.15, 1.4, 2.7, crateC); lBox(-0.45, 0.85, 0, 1.25, -3.9, -2.5, crateC)

            for s in 0..<14 {
                let yt = CGFloat(s + 1) * (fH / 14.0)
                let szMax = 2.6 - CGFloat(s) * (4.8 / 14.0)
                lBox(2.65, 5.05, max(0, yt - 0.35), yt, szMax - 0.36, szMax, stairC, col: false)
            }
            lWalk(2.55, 5.1, -2.3, 2.75, s: CGPoint(x: 3.8, y: 2.6), e: CGPoint(x: 3.8, y: -2.2), sy: 0, ey: fH, ramp: true, fl: 1)

            lBox(-5.5, 2.5, 3.42, fH, -5.5, 5.5, slabC); lWalk(-5.1, 2.5, -5.1, 5.1, s: .zero, e: .zero, sy: fH, ey: fH, ramp: false)
            lBox(2.5, 5.5, 3.42, fH, -5.5, -2.2, slabC); lWalk(2.5, 5.1, -5.1, -2.15, s: .zero, e: .zero, sy: fH, ey: fH, ramp: false)
            lBox(2.5, 5.5, 3.42, fH, 2.8, 5.5, slabC); lWalk(2.5, 5.1, 2.8, 5.1, s: .zero, e: .zero, sy: fH, ey: fH, ramp: false)
            lBox(-5.5, 5.5, fH, rY, 5.1, 5.5, extC); lBox(-5.5, 5.5, fH, rY, -5.5, -5.1, extC)
            lBox(-5.5, -5.1, fH, rY, -5.1, 5.1, extC); lBox(5.1, 5.5, fH, rY, -5.1, 5.1, extC)
            lBox(1.0, 1.4, fH, rY, -2.3, 5.1, intC)
            lBox(-0.45, 0.85, fH, fH + 1.15, 2.6, 4.0, crateC)

            for s in 0..<14 {
                let yt = fH + CGFloat(s + 1) * (fH / 14.0)
                let szMax = 2.2 - CGFloat(s) * (4.6 / 14.0)
                lBox(-5.05, -3.20, max(fH, yt - 0.35), yt, szMax - 0.35, szMax, stairC, col: false)
            }
            lWalk(-5.1, -3.15, -2.5, 2.35, s: CGPoint(x: -4.1, y: 2.2), e: CGPoint(x: -4.1, y: -2.4), sy: fH, ey: rY, ramp: true, fl: 2)

            lBox(-5.7, -5.1, rY - 0.18, rY + 0.08, -5.7, 5.7, slabC)
            lBox(-5.1, -3.1, rY - 0.18, rY + 0.08, -5.7, -2.5, slabC)
            lBox(-5.1, -3.1, rY - 0.18, rY + 0.08, 2.3, 5.7, slabC)
            lBox(-3.1, 5.7, rY - 0.18, rY + 0.08, -5.7, 5.7, slabC)
            lWalk(-5.1, 5.1, -5.1, -2.5, s: .zero, e: .zero, sy: rY, ey: rY, ramp: false)
            lWalk(-5.1, 5.1, 2.3, 5.1, s: .zero, e: .zero, sy: rY, ey: rY, ramp: false)
            lWalk(-3.1, 5.1, -2.5, 2.3, s: .zero, e: .zero, sy: rY, ey: rY, ramp: false)
            lBox(2.4, 3.8, rY, rY + 1.12, -1.2, 0.2, crateC)

            let g1 = wp(-2.2, -1.5), g2 = wp(3.4, -3.3), u1 = wp(-1.6, 0.4), u2 = wp(3.6, -3.6), rf = wp(0.4, -1.6)
            let p1 = wp(-4.1, -3.8), p2 = wp(-3.8, 3.7)
            return (
                entities: [(SCNVector3(g1.x, 0, g1.y), 1), (SCNVector3(g2.x, 0, g2.y), 1), (SCNVector3(u1.x, fH, u1.y), 2), (SCNVector3(u2.x, fH, u2.y), 2), (SCNVector3(rf.x, rY, rf.y), 3)],
                pickups: [(SCNVector3(p1.x, 0, p1.y), 1), (SCNVector3(p2.x, fH, p2.y), 2)]
            )
        }

        private func addBox(_ x1: CGFloat, _ x2: CGFloat, _ y1: CGFloat, _ y2: CGFloat, _ z1: CGFloat, _ z2: CGFloat, _ c: NSColor, _ col: Bool) {
            let w = x2 - x1, h = y2 - y1, d = z2 - z1
            guard w > 0.01 && h > 0.01 && d > 0.01 else { return }
            let box = SCNBox(width: w, height: h, length: d, chamferRadius: 0.02); box.firstMaterial?.diffuse.contents = c
            let n = SCNNode(geometry: box); n.name = "mapElement"; n.position = SCNVector3((x1 + x2) * 0.5, (y1 + y2) * 0.5, (z1 + z2) * 0.5)
            scene.rootNode.addChildNode(n)
            if col { wallColliders.append(WallCollider(minX: x1, maxX: x2, minY: y1, maxY: y2, minZ: z1, maxZ: z2)) }
        }

        private func spawnPickup(type: PickupType, at pos: SCNVector3) {
            let root = SCNNode(); root.name = "mapElement"; root.position = pos
            let item = SCNNode(geometry: SCNBox(width: 0.46, height: 0.24, length: 0.32, chamferRadius: 0.03))
            item.geometry?.firstMaterial?.diffuse.contents = (type == .medkit) ? NSColor.systemGreen : NSColor.cyan
            item.position.y = 0.35; root.addChildNode(item)
            scene.rootNode.addChildNode(root)
            pickups.append(PickupItem(node: root, position: pos, floor: floorLevelForY(pos.y), type: type))
        }

        private func floorLevelForY(_ y: CGFloat) -> Int { y >= 6.4 ? 3 : (y >= 2.6 ? 2 : 1) }

        private func spawnHostage(at pos: SCNVector3) {
            let h = makeHumanBody(
                skin: NSColor(red: 0.90, green: 0.72, blue: 0.58, alpha: 1.0),
                shirt: NSColor(red: 0.20, green: 0.62, blue: 0.92, alpha: 1.0),
                pants: NSColor(red: 0.22, green: 0.28, blue: 0.38, alpha: 1.0),
                visor: .yellow
            )
            h.name = "mapElement"; h.position = pos
            scene.rootNode.addChildNode(h); hostages.append(h)
        }

        private func spawnEnemy(at pos: SCNVector3, axisX: Bool) {
            let e = makeHumanBody(
                skin: NSColor(red: 0.84, green: 0.66, blue: 0.52, alpha: 1.0),
                shirt: NSColor(red: 0.74, green: 0.18, blue: 0.18, alpha: 1.0),
                pants: NSColor(red: 0.16, green: 0.17, blue: 0.20, alpha: 1.0),
                visor: .orange
            )
            e.name = "mapElement"; e.position = pos
            scene.rootNode.addChildNode(e)
            enemies.append(e)
            enemyAI.registerEnemy(e, at: pos, patrolAxisX: axisX)
        }

        private func makeHumanBody(skin: NSColor, shirt: NSColor, pants: NSColor, visor: NSColor) -> SCNNode {
            let root = SCNNode()

            // Torso
            let torso = SCNNode(geometry: SCNBox(width: 0.52, height: 0.68, length: 0.28, chamferRadius: 0.05))
            torso.geometry?.firstMaterial?.diffuse.contents = shirt
            torso.position.y = 1.16; root.addChildNode(torso)

            // Head & goggles/visor
            let head = SCNNode(geometry: SCNSphere(radius: 0.20))
            head.geometry?.firstMaterial?.diffuse.contents = skin
            head.position.y = 1.72; root.addChildNode(head)

            let v = SCNNode(geometry: SCNBox(width: 0.28, height: 0.07, length: 0.10, chamferRadius: 0.02))
            v.name = "visor"
            v.geometry?.firstMaterial?.diffuse.contents = visor
            v.geometry?.firstMaterial?.emission.contents = visor
            v.position = SCNVector3(0, 1.74, 0.16); root.addChildNode(v)

            // Left & right arms
            for side in [-1.0, 1.0] as [CGFloat] {
                let arm = SCNNode(geometry: SCNCapsule(capRadius: 0.075, height: 0.58))
                arm.geometry?.firstMaterial?.diffuse.contents = shirt
                arm.position = SCNVector3(side * 0.35, 1.14, 0.05)
                arm.eulerAngles.x = 0.22
                root.addChildNode(arm)

                let hand = SCNNode(geometry: SCNSphere(radius: 0.075))
                hand.geometry?.firstMaterial?.diffuse.contents = skin
                hand.position = SCNVector3(side * 0.35, 0.82, 0.13)
                root.addChildNode(hand)

                // Left & right legs
                let leg = SCNNode(geometry: SCNCapsule(capRadius: 0.09, height: 0.74))
                leg.geometry?.firstMaterial?.diffuse.contents = pants
                leg.position = SCNVector3(side * 0.14, 0.43, 0)
                root.addChildNode(leg)
            }
            return root
        }

        // MARK: - Input Monitors (Single-Shot Firing Only)
        func setupInputMonitors(for view: TacticalSCNView) {
            if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
                guard let self = self else { return e }
                let wasDown = self.pressedKeys.contains(e.keyCode)
                self.pressedKeys.insert(e.keyCode)
                if e.keyCode == 18 { self.switchWeapon(to: .carbine) }
                if e.keyCode == 19 { self.switchWeapon(to: .sniper) }
                if e.keyCode == 49, !wasDown, !self.spaceKeyConsumed {
                    self.spaceKeyConsumed = true
                    self.fireWeapon()
                }
                if e.keyCode == 14, !wasDown { self.toggleVehicleMount() }
                if e.keyCode == 36, !wasDown { self.toggleVehicleMount() }
                if e.keyCode == 15 { self.reloadWeapon() }
                if e.keyCode == 5  { self.throwFlashbang() }
                if e.keyCode == 46 { self.game.isWideRadarZoom.toggle() }
                if e.keyCode == 3  { self.game.isAimingDownSights.toggle() }
                if e.keyCode == 6, self.game.equippedWeapon == .sniper { self.game.isHighPowerSniperZoom.toggle() }
                if e.keyCode == 9  { self.game.invertTrackpadY.toggle() }
                return nil
            }) { monitors.append(m) }

            if let m = NSEvent.addLocalMonitorForEvents(matching: .keyUp, handler: { [weak self] e in
                self?.pressedKeys.remove(e.keyCode)
                if e.keyCode == 49 { self?.spaceKeyConsumed = false }
                return e
            }) { monitors.append(m) }

            if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in
                guard let self = self, self.game.missionStatus == nil, e.hasPreciseScrollingDeltas, e.momentumPhase == [] else { return e }
                let fov = CGFloat(self.cameraNode.camera?.fieldOfView ?? 70.0)
                let sens: CGFloat = 0.0072 * max(0.14, fov / 70.0)
                let vDir: CGFloat = (e.isDirectionInvertedFromDevice ? -1.0 : 1.0) * (self.game.invertTrackpadY ? -1.0 : 1.0)
                self.targetYaw -= e.scrollingDeltaX * sens
                self.targetPitch = max(-0.84, min(0.84, self.targetPitch + e.scrollingDeltaY * sens * vDir))
                return nil
            }) { monitors.append(m) }

            if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .rightMouseDown, .rightMouseUp], handler: { [weak self] e in
                guard let self = self else { return e }
                switch e.type {
                case .leftMouseDown:
                    if e.locationInWindow.y <= (view.bounds.height - 68.0) { self.fireWeapon() }
                case .leftMouseDragged:
                    let fov = CGFloat(self.cameraNode.camera?.fieldOfView ?? 70.0)
                    let sens: CGFloat = 0.006 * max(0.14, fov / 70.0)
                    self.targetYaw -= e.deltaX * sens; self.targetPitch = max(-0.84, min(0.84, self.targetPitch - e.deltaY * sens))
                case .rightMouseDown: self.game.isAimingDownSights = true
                case .rightMouseUp: self.game.isAimingDownSights = false
                default: break
                }
                return e
            }) { monitors.append(m) }
        }

        private func reloadWeapon() {
            let maxCap = game.activeMaxAmmo
            guard game.missionStatus == nil, !isReloading, game.activeAmmo < maxCap else { return }
            isReloading = true; game.isAimingDownSights = false; game.isSniperScopeVisible = false
            game.audio.playReload(); rifleReloadTilt = 1.0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.44) { [weak self] in
                guard let self = self else { return }
                self.game.activeAmmo = maxCap; self.rifleReloadTilt = 0.0; self.isReloading = false
            }
        }

        func fireWeapon() {
            guard game.missionStatus == nil, !isReloading, activeVehicle == nil else { return }
            let weapon = game.equippedWeapon
            let now = ProcessInfo.processInfo.systemUptime
            guard (now - lastFireTimestamp) >= weapon.fireCooldown else { return }
            lastFireTimestamp = now

            guard game.activeAmmo > 0 else {
                game.audio.playDryFire(); game.radioMessage = "CLICK! \(weapon.rawValue) empty—press R to reload!"; return
            }

            game.activeAmmo -= 1
            let isSniper = (weapon == .sniper)
            if isSniper { game.audio.playSniperShot() } else { game.audio.playGunshot() }

            enemyAI.notifyGunshot(
                at: SCNVector3(playerPos.x, playerPos.y - eyeHeight, playerPos.z),
                isSniper: isSniper,
                wallColliders: wallColliders
            )

            rifleRecoilOffset = isSniper ? 0.085 : 0.045
            rifleRecoilPitch = isSniper ? 0.11 : 0.065
            triggerMuzzleFlash(isSniper: isSniper)

            let kick: CGFloat = isSniper ? 0.038 : 0.018
            targetPitch = min(0.84, targetPitch + kick); pitch = min(0.84, pitch + kick)
            updateCameraTransform()

            let fwd = SCNVector3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
            var maxDist: CGFloat = isSniper ? 96.0 : 72.0

            if !isSniper {
                for w in wallColliders { if let hit = w.rayInterval(from: playerPos, direction: fwd, maxDistance: maxDist) { maxDist = hit.entry } }
            }

            var hitIndices: [Int] = []
            let tol: CGFloat = isSniper ? (game.isAimingDownSights ? 0.992 : 0.976) : (game.isAimingDownSights ? 0.978 : 0.965)

            for (idx, enemy) in enemies.enumerated() {
                let tc = SCNVector3(enemy.position.x, enemy.position.y + 1.15, enemy.position.z)
                let dx = tc.x - playerPos.x, dy = tc.y - playerPos.y, dz = tc.z - playerPos.z
                let dist = sqrt(dx * dx + dy * dy + dz * dz)
                guard dist > 0.1 && dist < maxDist else { continue }
                let dot = (dx * fwd.x + dy * fwd.y + dz * fwd.z) / dist
                guard dot > tol else { continue }

                let barriers = wallColliders.filter { $0.intersectsSegment(from: playerPos, to: tc) }.count
                if (isSniper && barriers <= 1) || (!isSniper && barriers == 0) {
                    hitIndices.append(idx)
                    if !isSniper { maxDist = dist }
                }
            }

            let muzzle = (isSniper ? sniperMuzzleNode : carbineMuzzleNode).convertPosition(SCNVector3Zero, to: scene.rootNode)
            let impact = SCNVector3(playerPos.x + fwd.x * maxDist, playerPos.y + fwd.y * maxDist, playerPos.z + fwd.z * maxDist)
            spawnBulletTracer(from: muzzle, to: impact, color: isSniper ? .cyan : .systemOrange, isAP: isSniper)

            if !hitIndices.isEmpty {
                for idx in hitIndices.sorted(by: >) {
                    let dead = enemies.remove(at: idx)
                    stunnedEnemies.removeValue(forKey: ObjectIdentifier(dead))
                    enemyAI.removeEnemy(dead)
                    dead.removeFromParentNode()
                }
                game.enemiesRemaining = enemies.count
                game.radioMessage = enemies.isEmpty
                    ? "SQUAD LEAD: All targets neutralized! Rescue remaining civilians."
                    : "COMMS: Target down. \(enemies.count) remaining."
            }
        }

        // MARK: - 60 FPS Simulation Loop
        func startGameLoop() {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        }

        private func tick() {
            guard game.missionStatus == nil else { return }
            let dt: TimeInterval = 1.0 / 60.0

            yaw += (targetYaw - yaw) * 0.45
            pitch += (targetPitch - pitch) * 0.45
            if fullCapacityHintCooldown > 0 { fullCapacityHintCooldown = max(0, fullCapacityHintCooldown - dt) }

            for (id, rem) in stunnedEnemies {
                if rem - dt <= 0 {
                    stunnedEnemies.removeValue(forKey: id)
                    if let e = enemies.first(where: { ObjectIdentifier($0) == id }) {
                        e.eulerAngles.x = 0
                        e.childNode(withName: "visor", recursively: true)?.geometry?.firstMaterial?.emission.contents = NSColor.orange
                    }
                } else { stunnedEnemies[id] = rem - dt }
            }

            updateFlashbangPhysics(dt: CGFloat(dt))

            enemyAI.update(
                dt: CGFloat(dt),
                playerPos: playerPos,
                playerEyeHeight: eyeHeight,
                stunnedIDs: Set(stunnedEnemies.keys),
                wallColliders: wallColliders,
                walkableSurfaces: walkableSurfaces,
                stairs: radarStairs
            )

            let moving: Bool
            if let v = activeVehicle {
                let accel: CGFloat = (v.kind == .bike) ? 0.032 : 0.024
                let maxSpd: CGFloat = (v.kind == .bike) ? 0.56 : 0.46
                if pressedKeys.contains(13) || pressedKeys.contains(126) { v.speed = min(maxSpd, v.speed + accel) }
                else if pressedKeys.contains(1) || pressedKeys.contains(125) { v.speed = max(-maxSpd * 0.5, v.speed - accel) }
                else { v.speed *= 0.94 }

                let steerFactor: CGFloat = (v.speed >= -0.02 ? 1.0 : -1.0) * min(1.0, abs(v.speed) / 0.14)
                let turnRate: CGFloat = (v.kind == .bike) ? 0.048 : 0.034
                if pressedKeys.contains(0) || pressedKeys.contains(123) { v.yaw += turnRate * steerFactor }
                if pressedKeys.contains(2) || pressedKeys.contains(124) { v.yaw -= turnRate * steerFactor }

                let vx = -sin(v.yaw) * v.speed
                let vz = -cos(v.yaw) * v.speed
                let nx = max(-31.0, min(31.0, v.position.x + vx))
                let nz = max(-31.0, min(31.0, v.position.z + vz))

                if !wallColliders.contains(where: { $0.blocksPlayer(x: nx, z: nz, feetY: v.position.y, radius: 0.75) }) {
                    v.position.x = nx; v.position.z = nz
                } else {
                    v.speed *= -0.25
                }

                v.rootNode.position = v.position
                v.rootNode.eulerAngles.y = v.yaw
                for w in v.wheels { w.eulerAngles.x -= v.speed * 2.4 }

                yaw = v.yaw; targetYaw = v.yaw
                let seatHeight: CGFloat = (v.kind == .bike) ? 1.55 : 1.85
                playerPos = SCNVector3(v.position.x + sin(v.yaw) * 0.25, v.position.y + seatHeight, v.position.z + cos(v.yaw) * 0.25)
                moving = abs(v.speed) > 0.03
            } else {
                let speed: CGFloat = game.isAimingDownSights ? 0.13 : 0.21
                var mx: CGFloat = 0, mz: CGFloat = 0
                if pressedKeys.contains(13) || pressedKeys.contains(126) { mx -= sin(yaw); mz -= cos(yaw) }
                if pressedKeys.contains(1)  || pressedKeys.contains(125) { mx += sin(yaw); mz += cos(yaw) }
                if pressedKeys.contains(0)  || pressedKeys.contains(123) { mx -= cos(yaw); mz += sin(yaw) }
                if pressedKeys.contains(2)  || pressedKeys.contains(124) { mx += cos(yaw); mz -= sin(yaw) }

                moving = (mx != 0 || mz != 0)
                if moving { let l = hypot(mx, mz); mx /= l; mz /= l }

                let feetY = playerPos.y - eyeHeight
                let cx = max(-31.5, min(31.5, playerPos.x + mx * speed))
                if !wallColliders.contains(where: { $0.blocksPlayer(x: cx, z: playerPos.z, feetY: feetY) }) { playerPos.x = cx }
                let cz = max(-31.5, min(31.5, playerPos.z + mz * speed))
                if !wallColliders.contains(where: { $0.blocksPlayer(x: playerPos.x, z: cz, feetY: feetY) }) { playerPos.z = cz }

                var floorY: CGFloat = 0
                for s in walkableSurfaces { if let e = s.elevationAt(x: playerPos.x, z: playerPos.z), e <= feetY + 0.65, e > floorY { floorY = e } }
                let targetEyeY = floorY + eyeHeight
                if playerPos.y > targetEyeY + 0.12 {
                    verticalVelocity -= 0.022
                    playerPos.y = max(targetEyeY, playerPos.y + verticalVelocity)
                    if playerPos.y <= targetEyeY { verticalVelocity = 0 }
                } else { verticalVelocity = 0; playerPos.y += (targetEyeY - playerPos.y) * 0.35 }

                if moving {
                    footstepCooldown += dt
                    if footstepCooldown >= 0.40 { footstepCooldown = 0; game.audio.playFootstep() }
                }
            }

            game.currentFloor = floorLevelForY(playerPos.y - eyeHeight)
            updateRifleAnimation(isMoving: moving)
            updateCameraTransform()
            checkPickups(feetY: playerPos.y - eyeHeight)
            publishRadarTelemetry()

            for (idx, h) in hostages.enumerated().reversed() {
                if hypot(h.position.x - playerPos.x, h.position.z - playerPos.z) < 2.6 && abs(h.position.y - (playerPos.y - eyeHeight)) < 1.4 {
                    h.removeFromParentNode(); hostages.remove(at: idx); game.rescuedCount += 1; game.audio.playRescueChime()
                    if game.rescuedCount == game.totalHostages {
                        game.isExtractionActive = true; helipadBeaconRoot?.isHidden = false; game.audio.playExtractionActivated()
                        game.radioMessage = "EXTRACTION HOT: All 4 hostages rescued! Head to the glowing North Helipad!"
                    } else {
                        game.radioMessage = "CIVILIAN RESCUED! (\(game.totalHostages - game.rescuedCount) remaining)"
                    }
                }
            }

            if game.isExtractionActive && hypot(playerPos.x - helipadPosition.x, playerPos.z - helipadPosition.z) <= 4.1 && (playerPos.y - eyeHeight) < 1.2 {
                game.isSniperScopeVisible = false; game.missionStatus = "MISSION ACCOMPLISHED — TEAM EXTRACTED"; game.audio.stopHeartbeat(); return
            }

            enemyFireCooldown += dt
            if enemyFireCooldown >= 1.5 && !enemies.isEmpty {
                enemyFireCooldown = 0
                if let shooter = enemies.first(where: { e in
                    guard stunnedEnemies[ObjectIdentifier(e)] == nil else { return false }
                    let eye = SCNVector3(e.position.x, e.position.y + 1.45, e.position.z)
                    let dist = sqrt(pow(eye.x - playerPos.x, 2) + pow(eye.y - playerPos.y, 2) + pow(eye.z - playerPos.z, 2))
                    return dist < 26.0 && !wallColliders.contains(where: { $0.intersectsSegment(from: eye, to: playerPos) })
                }) {
                    spawnBulletTracer(
                        from: SCNVector3(shooter.position.x, shooter.position.y + 1.32, shooter.position.z),
                        to: SCNVector3(playerPos.x + CGFloat.random(in: -0.35...0.35), playerPos.y - 0.25, playerPos.z + CGFloat.random(in: -0.35...0.35)),
                        color: .systemRed
                    )
                    game.audio.playEnemyGunshot()
                    game.health = max(0, game.health - 12)
                    game.audio.updateHeartbeat(health: game.health, isMissionActive: true)
                    if game.health == 0 { game.isSniperScopeVisible = false; game.missionStatus = "MISSION FAILED — OPERATOR DOWN"; game.audio.stopHeartbeat() }
                }
            }
        }

        private func checkPickups(feetY: CGFloat) {
            for (idx, item) in pickups.enumerated().reversed() {
                guard hypot(item.position.x - playerPos.x, item.position.z - playerPos.z) < 2.1 && abs(item.position.y - feetY) < 1.4 else { continue }
                if item.type == .medkit && game.health < 100 {
                    game.health = min(100, game.health + 35); item.node.removeFromParentNode(); pickups.remove(at: idx)
                    game.audio.playMedkitPickup()
                } else if item.type == .flashbangBox && game.flashbangs < game.maxFlashbangs {
                    game.flashbangs = min(game.maxFlashbangs, game.flashbangs + 2); item.node.removeFromParentNode(); pickups.remove(at: idx)
                    game.audio.playResupplyPickup()
                }
            }
        }

        private func publishRadarTelemetry() {
            game.radar = RadarTelemetry(
                playerX: playerPos.x, playerZ: playerPos.z, playerYaw: yaw,
                hostiles: enemies.map { RadarEntity(x: $0.position.x, z: $0.position.z, floor: floorLevelForY($0.position.y), isStunned: stunnedEnemies[ObjectIdentifier($0)] != nil) },
                hostages: hostages.map { RadarEntity(x: $0.position.x, z: $0.position.z, floor: floorLevelForY($0.position.y)) },
                pickups: pickups.map { RadarPickup(x: $0.position.x, z: $0.position.z, floor: $0.floor, type: $0.type) },
                isExtractionActive: game.isExtractionActive
            )
        }

        private func updateCameraTransform() {
            cameraNode.position = playerPos
            cameraNode.eulerAngles = SCNVector3(pitch, yaw, 0)
        }
    }
}
