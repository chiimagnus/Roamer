import Foundation
import simd

struct GazeRay: Equatable {
    let originX: Float
    let originY: Float
    let originZ: Float
    let directionX: Float
    let directionY: Float
    let directionZ: Float
}

package struct HeadPose: Codable, Equatable, Sendable {
    package let x: Float
    package let y: Float
    package let z: Float
    package let quaternionX: Float
    package let quaternionY: Float
    package let quaternionZ: Float
    package let quaternionW: Float

    package static let identity = HeadPose(
        x: 0,
        y: 0,
        z: 0,
        quaternionX: 0,
        quaternionY: 0,
        quaternionZ: 0,
        quaternionW: 1
    )

    package static func make(
        x: Double,
        y: Double,
        z: Double,
        yawDegrees: Double,
        pitchDegrees: Double,
        rollDegrees: Double
    ) throws -> HeadPose {
        let values = [x, y, z, yawDegrees, pitchDegrees, rollDegrees]
        guard values.allSatisfy(\.isFinite) else {
            throw RoamerError.message("pose 参数必须是有限数值")
        }

        let position = [Float(x), Float(y), Float(z)]
        guard position.allSatisfy(\.isFinite) else {
            throw RoamerError.message("pose 位置超出 Simulator 可表示范围")
        }

        let degreesToRadians = Double.pi / 180
        let yaw = Quaternion.axisY(angle: yawDegrees * degreesToRadians)
        let pitch = Quaternion.axisX(angle: pitchDegrees * degreesToRadians)
        let roll = Quaternion.axisZ(angle: rollDegrees * degreesToRadians)
        let orientation = yaw * pitch * roll
        let quaternion = [
            Float(orientation.x),
            Float(orientation.y),
            Float(orientation.z),
            Float(orientation.w),
        ]
        guard quaternion.allSatisfy(\.isFinite) else {
            throw RoamerError.message("pose 旋转超出 Simulator 可表示范围")
        }

        return HeadPose(
            x: position[0],
            y: position[1],
            z: position[2],
            quaternionX: quaternion[0],
            quaternionY: quaternion[1],
            quaternionZ: quaternion[2],
            quaternionW: quaternion[3]
        )
    }

    /// The XROS native service publishes the Device Hub camera as a rigid transform.
    static func fromNativeTransform(_ transform: simd_float4x4) throws -> HeadPose {
        let columns = (0..<4).map { transform[$0] }
        let rotation = simd_float3x3(columns: (
            SIMD3(columns[0].x, columns[0].y, columns[0].z),
            SIMD3(columns[1].x, columns[1].y, columns[1].z),
            SIMD3(columns[2].x, columns[2].y, columns[2].z)
        ))
        let orthogonality = simd_transpose(rotation) * rotation
        let tolerance: Float = 0.0001
        guard columns.allSatisfy({ column in (0..<4).allSatisfy { column[$0].isFinite } }),
              abs(columns[0].w) <= tolerance, abs(columns[1].w) <= tolerance,
              abs(columns[2].w) <= tolerance, abs(columns[3].w - 1) <= tolerance,
              abs(simd_determinant(rotation) - 1) <= tolerance,
              (0..<3).allSatisfy({ column in
                  (0..<3).allSatisfy { row in
                      abs(orthogonality[column][row] - (column == row ? 1 : 0)) <= tolerance
                  }
              }) else {
            throw RoamerError.message("XROS native head pose is not a finite rigid transform")
        }
        let quaternion = simd_normalize(simd_quatf(rotation)).vector
        return HeadPose(
            x: columns[3].x, y: columns[3].y, z: columns[3].z,
            quaternionX: quaternion.x, quaternionY: quaternion.y,
            quaternionZ: quaternion.z, quaternionW: quaternion.w
        )
    }

    func gazeRay(for angles: GazeAngles) -> GazeRay {
        let yaw = angles.yaw * .pi / 180
        let pitch = angles.pitch * .pi / 180
        let local = Vector3(
            x: sin(yaw) * cos(pitch),
            y: sin(pitch),
            z: -cos(yaw) * cos(pitch)
        )
        let world = localToWorld(local)

        return GazeRay(
            originX: x,
            originY: y,
            originZ: z,
            directionX: Float(world.x),
            directionY: Float(world.y),
            directionZ: Float(world.z)
        )
    }

    /// Hand trajectories are head-relative; Paloma HID hand positions are world-relative.
    /// Use the same rigid transform as the gaze ray, including translation for points.
    func worldHandPosition(_ local: HandPose) -> HandPose {
        let rotated = localToWorld(Vector3(x: Double(local.x), y: Double(local.y), z: Double(local.z)))
        return HandPose(x: Float(rotated.x + Double(x)), y: Float(rotated.y + Double(y)), z: Float(rotated.z + Double(z)))
    }

    private func localToWorld(_ vector: Vector3) -> Vector3 {
        let orientation = Vector3(
            x: Double(quaternionX),
            y: Double(quaternionY),
            z: Double(quaternionZ)
        )
        let t = orientation.cross(vector) * 2
        return vector + t * Double(quaternionW) + orientation.cross(t)
    }
}

private struct Vector3 {
    let x: Double
    let y: Double
    let z: Double

    static func + (lhs: Vector3, rhs: Vector3) -> Vector3 {
        Vector3(x: lhs.x + rhs.x, y: lhs.y + rhs.y, z: lhs.z + rhs.z)
    }

    static func * (lhs: Vector3, rhs: Double) -> Vector3 {
        Vector3(x: lhs.x * rhs, y: lhs.y * rhs, z: lhs.z * rhs)
    }

    func cross(_ other: Vector3) -> Vector3 {
        Vector3(
            x: y * other.z - z * other.y,
            y: z * other.x - x * other.z,
            z: x * other.y - y * other.x
        )
    }
}

private struct Quaternion {
    let x: Double
    let y: Double
    let z: Double
    let w: Double

    static func axisX(angle: Double) -> Quaternion {
        let half = angle / 2
        return Quaternion(x: sin(half), y: 0, z: 0, w: cos(half))
    }

    static func axisY(angle: Double) -> Quaternion {
        let half = angle / 2
        return Quaternion(x: 0, y: sin(half), z: 0, w: cos(half))
    }

    static func axisZ(angle: Double) -> Quaternion {
        let half = angle / 2
        return Quaternion(x: 0, y: 0, z: sin(half), w: cos(half))
    }

    static func * (lhs: Quaternion, rhs: Quaternion) -> Quaternion {
        Quaternion(
            x: lhs.w * rhs.x + lhs.x * rhs.w + lhs.y * rhs.z - lhs.z * rhs.y,
            y: lhs.w * rhs.y - lhs.x * rhs.z + lhs.y * rhs.w + lhs.z * rhs.x,
            z: lhs.w * rhs.z + lhs.x * rhs.y - lhs.y * rhs.x + lhs.z * rhs.w,
            w: lhs.w * rhs.w - lhs.x * rhs.x - lhs.y * rhs.y - lhs.z * rhs.z
        )
    }
}
