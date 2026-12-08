import XCTest
import simd
@testable import RoamerCore

final class HeadPoseTests: XCTestCase {
    func testNativePosePreservesAllSixDegreesOfFreedom() throws {
        let quaternion = simd_quatf(angle: 0.7, axis: simd_normalize(SIMD3<Float>(0.2, -0.5, 0.8)))
        var transform = simd_float4x4(quaternion)
        transform.columns.3 = SIMD4(-0.683427, 0.006607, 0.776844, 1)
        let pose = try HeadPose.fromNativeTransform(transform)
        XCTAssertEqual(pose.x, transform.columns.3.x)
        XCTAssertEqual(pose.y, transform.columns.3.y)
        XCTAssertEqual(pose.z, transform.columns.3.z)
        let recovered = simd_quatf(ix: pose.quaternionX, iy: pose.quaternionY, iz: pose.quaternionZ, r: pose.quaternionW)
        XCTAssertEqual(abs(simd_dot(recovered.vector, quaternion.vector)), 1, accuracy: 0.0001)
        let ray = pose.gazeRay(for: GazeAngles(yaw: 0, pitch: 0))
        let expectedDirection = quaternion.act(SIMD3<Float>(0, 0, -1))
        XCTAssertEqual(ray.directionX, expectedDirection.x, accuracy: 0.0001)
        XCTAssertEqual(ray.directionY, expectedDirection.y, accuracy: 0.0001)
        XCTAssertEqual(ray.directionZ, expectedDirection.z, accuracy: 0.0001)
    }

    func testNativePoseRejectsInvalidMatricesWithoutGuessing() {
        var invalid = [simd_float4x4()]
        for value: Float in [.nan, .infinity] {
            var matrix = matrix_identity_float4x4
            matrix.columns.3.x = value
            invalid.append(matrix)
        }
        var reflection = matrix_identity_float4x4
        reflection.columns.0.x = -1
        invalid.append(reflection)
        var scaled = matrix_identity_float4x4
        scaled.columns.1.y = 2
        invalid.append(scaled)
        var nonAffine = matrix_identity_float4x4
        nonAffine.columns.2.w = 1
        invalid.append(nonAffine)
        for matrix in invalid {
            XCTAssertThrowsError(try HeadPose.fromNativeTransform(matrix))
        }
    }

    func testIdentityPose() throws {
        let pose = try HeadPose.make(
            x: 0,
            y: 0,
            z: 0,
            yawDegrees: 0,
            pitchDegrees: 0,
            rollDegrees: 0
        )

        XCTAssertEqual(pose.x, 0)
        XCTAssertEqual(pose.y, 0)
        XCTAssertEqual(pose.z, 0)
        XCTAssertEqual(pose.quaternionX, 0, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionY, 0, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionZ, 0, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionW, 1, accuracy: 0.0001)
    }

    func testYawUsesYAxis() throws {
        let pose = try HeadPose.make(
            x: 0,
            y: 0,
            z: 0,
            yawDegrees: 90,
            pitchDegrees: 0,
            rollDegrees: 0
        )
        let halfRoot = Float(sqrt(0.5))

        XCTAssertEqual(pose.quaternionX, 0, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionY, halfRoot, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionZ, 0, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionW, halfRoot, accuracy: 0.0001)
    }

    func testPitchUsesXAxis() throws {
        let pose = try HeadPose.make(
            x: 0,
            y: 0,
            z: 0,
            yawDegrees: 0,
            pitchDegrees: 90,
            rollDegrees: 0
        )
        let halfRoot = Float(sqrt(0.5))

        XCTAssertEqual(pose.quaternionX, halfRoot, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionY, 0, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionZ, 0, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionW, halfRoot, accuracy: 0.0001)
    }

    func testRollUsesZAxis() throws {
        let pose = try HeadPose.make(
            x: 0,
            y: 0,
            z: 0,
            yawDegrees: 0,
            pitchDegrees: 0,
            rollDegrees: 90
        )
        let halfRoot = Float(sqrt(0.5))

        XCTAssertEqual(pose.quaternionX, 0, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionY, 0, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionZ, halfRoot, accuracy: 0.0001)
        XCTAssertEqual(pose.quaternionW, halfRoot, accuracy: 0.0001)
    }

    func testTranslationIsPreserved() throws {
        let pose = try HeadPose.make(
            x: 0.1,
            y: -0.2,
            z: 0.3,
            yawDegrees: 0,
            pitchDegrees: 0,
            rollDegrees: 0
        )

        XCTAssertEqual(pose.x, 0.1, accuracy: 0.0001)
        XCTAssertEqual(pose.y, -0.2, accuracy: 0.0001)
        XCTAssertEqual(pose.z, 0.3, accuracy: 0.0001)
    }

    func testIdentityPoseKeepsCenterGazeForward() {
        let ray = HeadPose.identity.gazeRay(
            for: GazeAngles(yaw: 0, pitch: 0)
        )

        XCTAssertEqual(ray.originX, 0, accuracy: 0.0001)
        XCTAssertEqual(ray.originY, 0, accuracy: 0.0001)
        XCTAssertEqual(ray.originZ, 0, accuracy: 0.0001)
        XCTAssertEqual(ray.directionX, 0, accuracy: 0.0001)
        XCTAssertEqual(ray.directionY, 0, accuracy: 0.0001)
        XCTAssertEqual(ray.directionZ, -1, accuracy: 0.0001)
    }

    func testYawAndTranslationTransformCenterGazeToWorldSpace() throws {
        let pose = try HeadPose.make(
            x: 0.1,
            y: -0.2,
            z: 0.3,
            yawDegrees: 90,
            pitchDegrees: 0,
            rollDegrees: 0
        )
        let ray = pose.gazeRay(for: GazeAngles(yaw: 0, pitch: 0))

        XCTAssertEqual(ray.originX, 0.1, accuracy: 0.0001)
        XCTAssertEqual(ray.originY, -0.2, accuracy: 0.0001)
        XCTAssertEqual(ray.originZ, 0.3, accuracy: 0.0001)
        XCTAssertEqual(ray.directionX, -1, accuracy: 0.0001)
        XCTAssertEqual(ray.directionY, 0, accuracy: 0.0001)
        XCTAssertEqual(ray.directionZ, 0, accuracy: 0.0001)
    }

    func testRejectsNonFiniteValues() {
        XCTAssertThrowsError(
            try HeadPose.make(
                x: .infinity,
                y: 0,
                z: 0,
                yawDegrees: 0,
                pitchDegrees: 0,
                rollDegrees: 0
            )
        )
    }

    func testRejectsPositionOutsideFloatRange() {
        XCTAssertThrowsError(
            try HeadPose.make(
                x: .greatestFiniteMagnitude,
                y: 0,
                z: 0,
                yawDegrees: 0,
                pitchDegrees: 0,
                rollDegrees: 0
            )
        )
    }
}
