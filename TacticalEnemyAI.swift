import Foundation
import SceneKit

enum EnemyAIState {
    case patrol
    case alertSearch
    case seekCover
    case pursueStairs
    case engage
}

final class TacticalEnemyAgent {
    let node: SCNNode
    var state: EnemyAIState = .patrol
    var patrolOrigin: SCNVector3
    var patrolAxisX: Bool
    var patrolDir: CGFloat = 1.0

    var targetPosition: SCNVector3?
    var alertTimer: TimeInterval = 0
    var coverHoldTimer: TimeInterval = 0
    var lastKnownPlayerPos: SCNVector3?

    init(node: SCNNode, spawnPos: SCNVector3, patrolAxisX: Bool) {
        self.node = node
        self.patrolOrigin = spawnPos
        self.patrolAxisX = patrolAxisX
    }
}

final class TacticalEnemyAIManager {
    private(set) var agents: [TacticalEnemyAgent] = []

    func reset() {
        agents.removeAll()
    }

    func registerEnemy(_ node: SCNNode, at pos: SCNVector3, patrolAxisX: Bool) {
        node.removeAllActions()
        let agent = TacticalEnemyAgent(node: node, spawnPos: pos, patrolAxisX: patrolAxisX)
        agents.append(agent)
    }

    func removeEnemy(_ node: SCNNode) {
        agents.removeAll { $0.node === node }
    }

    /// Alerts all hostiles within hearing range when the player fires a weapon
    func notifyGunshot(at shotPos: SCNVector3, isSniper: Bool, wallColliders: [WallCollider]) {
        let hearingRadius: CGFloat = isSniper ? 44.0 : 28.0
        for agent in agents {
            let ep = agent.node.position
            let dist = hypot(ep.x - shotPos.x, ep.z - shotPos.z)
            guard dist <= hearingRadius else { continue }

            agent.lastKnownPlayerPos = shotPos
            agent.alertTimer = 9.0

            // Face toward the gunfire immediately
            let angleToShot = atan2(shotPos.x - ep.x, shotPos.z - ep.z)
            agent.node.eulerAngles.y = angleToShot

            // Seek nearby crate cover if under fire and on the same floor
            if abs(ep.y - shotPos.y) < 2.2,
               let coverPos = findNearestCover(near: ep, threatPos: shotPos, wallColliders: wallColliders) {
                agent.targetPosition = coverPos
                agent.coverHoldTimer = 2.6
                agent.state = .seekCover
            } else {
                agent.targetPosition = shotPos
                agent.state = .alertSearch
            }
        }
    }

    func update(
        dt: CGFloat,
        playerPos: SCNVector3,
        playerEyeHeight: CGFloat,
        stunnedIDs: Set<ObjectIdentifier>,
        wallColliders: [WallCollider],
        walkableSurfaces: [WalkableSurface],
        stairs: [RadarStair]
    ) {
        let playerFeetY = playerPos.y - playerEyeHeight
        let playerFloor = floorLevel(for: playerFeetY)

        for agent in agents {
            let id = ObjectIdentifier(agent.node)
            if stunnedIDs.contains(id) { continue }

            var pos = agent.node.position
            let enemyFloor = floorLevel(for: pos.y)
            let enemyEye = SCNVector3(pos.x, pos.y + 1.45, pos.z)
            let distToPlayer = hypot(playerPos.x - pos.x, playerPos.z - pos.z)

            let hasLineOfSight = distToPlayer < 26.0 && !wallColliders.contains {
                $0.intersectsSegment(from: enemyEye, to: playerPos)
            }

            if hasLineOfSight {
                agent.lastKnownPlayerPos = playerPos
                agent.alertTimer = 8.0
                if agent.coverHoldTimer <= 0 {
                    agent.state = .engage
                }
            } else if agent.alertTimer > 0 {
                agent.alertTimer -= TimeInterval(dt)
                if enemyFloor != playerFloor, let lastPos = agent.lastKnownPlayerPos {
                    if let stairWaypoint = findStairWaypoint(
                        from: pos,
                        currentFloor: enemyFloor,
                        targetFloor: playerFloor,
                        targetPos: lastPos,
                        stairs: stairs
                    ) {
                        agent.targetPosition = stairWaypoint
                        agent.state = .pursueStairs
                    }
                } else if agent.state == .engage {
                    agent.targetPosition = agent.lastKnownPlayerPos
                    agent.state = .alertSearch
                }
            } else {
                agent.state = .patrol
            }

            var moveSpeed: CGFloat = 2.1
            var desiredTarget: SCNVector3?

            switch agent.state {
            case .patrol:
                moveSpeed = 1.6
                let offset: CGFloat = 1.8 * agent.patrolDir
                let goal = SCNVector3(
                    agent.patrolOrigin.x + (agent.patrolAxisX ? offset : 0),
                    pos.y,
                    agent.patrolOrigin.z + (agent.patrolAxisX ? 0 : offset)
                )
                if hypot(goal.x - pos.x, goal.z - pos.z) < 0.25 {
                    agent.patrolDir *= -1.0
                }
                desiredTarget = goal

            case .seekCover:
                moveSpeed = 3.5
                if let cover = agent.targetPosition {
                    if hypot(cover.x - pos.x, cover.z - pos.z) < 0.45 {
                        agent.coverHoldTimer -= TimeInterval(dt)
                        // Peek & face threat from behind cover
                        if let threat = agent.lastKnownPlayerPos {
                            agent.node.eulerAngles.y = atan2(threat.x - pos.x, threat.z - pos.z)
                        }
                        if agent.coverHoldTimer <= 0 {
                            agent.state = .alertSearch
                        }
                    } else {
                        desiredTarget = cover
                    }
                }

            case .pursueStairs, .alertSearch:
                moveSpeed = 3.1
                desiredTarget = agent.targetPosition ?? agent.lastKnownPlayerPos

            case .engage:
                // Face player and strafe slightly while firing
                agent.node.eulerAngles.y = atan2(playerPos.x - pos.x, playerPos.z - pos.z)
                moveSpeed = 1.4
                let strafeAngle = atan2(playerPos.z - pos.z, playerPos.x - pos.x) + (.pi / 2) * agent.patrolDir
                desiredTarget = SCNVector3(
                    pos.x + cos(strafeAngle) * 1.2,
                    pos.y,
                    pos.z + sin(strafeAngle) * 1.2
                )
            }

            if let target = desiredTarget {
                let dx = target.x - pos.x
                let dz = target.z - pos.z
                let dist = hypot(dx, dz)
                if dist > 0.15 {
                    let step = min(dist, moveSpeed * dt)
                    let nx = pos.x + (dx / dist) * step
                    let nz = pos.z + (dz / dist) * step

                    if !wallColliders.contains(where: { $0.blocksPlayer(x: nx, z: pos.z, feetY: pos.y, radius: 0.38) }) {
                        pos.x = nx
                    } else if agent.state == .patrol {
                        agent.patrolDir *= -1.0
                    }

                    if !wallColliders.contains(where: { $0.blocksPlayer(x: pos.x, z: nz, feetY: pos.y, radius: 0.38) }) {
                        pos.z = nz
                    } else if agent.state == .patrol {
                        agent.patrolDir *= -1.0
                    }

                    if agent.state != .engage {
                        agent.node.eulerAngles.y = atan2(dx, dz)
                    }
                }
            }

            // Snap enemy smoothly to floors & staircases
            var floorY: CGFloat = 0.0
            for surface in walkableSurfaces {
                if let elev = surface.elevationAt(x: pos.x, z: pos.z), elev <= pos.y + 0.75, elev > floorY {
                    floorY = elev
                }
            }
            pos.y += (floorY - pos.y) * 0.35
            agent.node.position = pos
        }
    }

    private func floorLevel(for y: CGFloat) -> Int {
        if y >= 6.4 { return 3 }
        if y >= 2.6 { return 2 }
        return 1
    }

    private func findNearestCover(
        near enemyPos: SCNVector3,
        threatPos: SCNVector3,
        wallColliders: [WallCollider]
    ) -> SCNVector3? {
        // Cover crates are waist/chest-high boxes (~1.0m to 2.0m tall)
        let crates = wallColliders.filter {
            let h = $0.maxY - $0.minY
            return h >= 0.9 && h <= 2.1 && abs($0.minY - enemyPos.y) < 0.5
        }

        var bestSpot: SCNVector3?
        var bestDist: CGFloat = 11.0

        for crate in crates {
            let cx = (crate.minX + crate.maxX) * 0.5
            let cz = (crate.minZ + crate.maxZ) * 0.5
            let vx = cx - threatPos.x
            let vz = cz - threatPos.z
            let vLen = max(0.01, hypot(vx, vz))

            // Stand 0.85m behind the crate relative to the gunfire direction
            let coverX = cx + (vx / vLen) * 0.85
            let coverZ = cz + (vz / vLen) * 0.85

            let blocked = wallColliders.contains {
                $0.blocksPlayer(x: coverX, z: coverZ, feetY: enemyPos.y, radius: 0.4)
            }
            guard !blocked else { continue }

            let d = hypot(coverX - enemyPos.x, coverZ - enemyPos.z)
            if d < bestDist {
                bestDist = d
                bestSpot = SCNVector3(coverX, enemyPos.y, coverZ)
            }
        }
        return bestSpot
    }

    private func findStairWaypoint(
        from enemyPos: SCNVector3,
        currentFloor: Int,
        targetFloor: Int,
        targetPos: SCNVector3,
        stairs: [RadarStair]
    ) -> SCNVector3? {
        let goingUp = targetFloor > currentFloor
        let desiredStairFloor = goingUp ? currentFloor : (currentFloor - 1)
        let matchingStairs = stairs.filter { $0.floorLevel == desiredStairFloor }

        guard let nearestStair = matchingStairs.min(by: {
            let d1 = hypot($0.startPoint.x - enemyPos.x, $0.startPoint.y - enemyPos.z)
            let d2 = hypot($1.startPoint.x - enemyPos.x, $1.startPoint.y - enemyPos.z)
            return d1 < d2
        }) else {
            return targetPos
        }

        let entryPt = goingUp ? nearestStair.startPoint : nearestStair.endPoint
        let exitPt  = goingUp ? nearestStair.endPoint   : nearestStair.startPoint

        let distToEntry = hypot(entryPt.x - enemyPos.x, entryPt.y - enemyPos.z)
        if distToEntry > 1.1 {
            return SCNVector3(entryPt.x, enemyPos.y, entryPt.y)
        } else {
            return SCNVector3(exitPt.x, enemyPos.y, exitPt.y)
        }
    }
}
