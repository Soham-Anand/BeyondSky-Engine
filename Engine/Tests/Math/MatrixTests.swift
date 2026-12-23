import Foundation
import Testing
@testable import BeyondSky

/// Projects a view-space point and returns normalised device coordinates.
private func project(_ matrix: Mat4, _ point: Vec3) -> Vec3 {
    let clip = matrix * Vec4(point.x, point.y, point.z, 1)
    return Vec3(clip.x / clip.w, clip.y / clip.w, clip.z / clip.w)
}

@Suite("Projection matrices")
struct ProjectionTests {
    @Test func perspectiveMapsNearToZeroAndFarToOne() {
        let matrix = Mat4.perspective(fieldOfViewY: 1.0, aspect: 1.5, near: 0.5, far: 200)
        #expect(approxEqual(project(matrix, Vec3(0, 0, -0.5)).z, 0, tolerance: 1e-4))
        #expect(approxEqual(project(matrix, Vec3(0, 0, -200)).z, 1, tolerance: 1e-4))
    }

    @Test func depthIncreasesWithDistance() {
        let matrix = Mat4.perspective(fieldOfViewY: 1.0, aspect: 1, near: 0.1, far: 1000)
        var previous: Float = -1
        for distance: Float in [0.2, 1, 5, 20, 100, 500, 999] {
            let depth = project(matrix, Vec3(0, 0, -distance)).z
            #expect(depth > previous)
            #expect(depth >= 0 && depth <= 1)
            previous = depth
        }
    }

    @Test func theEdgeOfTheViewLandsOnTheEdgeOfTheScreen() {
        let fov: Float = 1.2
        let aspect: Float = 2
        let matrix = Mat4.perspective(fieldOfViewY: fov, aspect: aspect, near: 0.1, far: 100)
        let distance: Float = 10
        let top = project(matrix, Vec3(0, tan(fov / 2) * distance, -distance))
        let right = project(matrix, Vec3(tan(fov / 2) * distance * aspect, 0, -distance))
        #expect(approxEqual(top.y, 1, tolerance: 1e-4))
        #expect(approxEqual(right.x, 1, tolerance: 1e-4))
    }

    @Test func pointsBehindTheCameraAreClipped() {
        let matrix = Mat4.perspective(fieldOfViewY: 1.0, aspect: 1, near: 0.1, far: 100)
        let clip = matrix * Vec4(0, 0, 5, 1) // behind the camera
        #expect(clip.w < 0)
    }

    @Test func orthographicMapsNearToZeroAndFarToOne() {
        let matrix = Mat4.orthographic(left: -10, right: 10, bottom: -5, top: 5, near: 1, far: 50)
        #expect(approxEqual(project(matrix, Vec3(0, 0, -1)).z, 0, tolerance: 1e-4))
        #expect(approxEqual(project(matrix, Vec3(0, 0, -50)).z, 1, tolerance: 1e-4))
        #expect(approxEqual(project(matrix, Vec3(10, 5, -20)).x, 1, tolerance: 1e-4))
        #expect(approxEqual(project(matrix, Vec3(10, 5, -20)).y, 1, tolerance: 1e-4))
    }

    @Test func aCameraSeesWhatItLooksAt() {
        let camera = Camera(position: Vec3(0, 0, 10), target: .zero, aspect: 1.6)
        let centre = project(camera.viewProjection, .zero)
        #expect(approxEqual(centre.x, 0, tolerance: 1e-4))
        #expect(approxEqual(centre.y, 0, tolerance: 1e-4))
        #expect(centre.z > 0 && centre.z < 1)

        // Something to the camera's right ends up on the right of the screen.
        #expect(project(camera.viewProjection, Vec3(2, 0, 0)).x > 0)
        // Something above ends up at the top.
        #expect(project(camera.viewProjection, Vec3(0, 2, 0)).y > 0)
    }

    @Test func theViewMatrixPutsTheTargetStraightAhead() {
        let eye = Vec3(3, 4, 5)
        let target = Vec3(-2, 1, -7)
        let view = Mat4.lookAt(eye: eye, target: target)
        let local = view.transformPoint(target)
        #expect(approxEqual(local.x, 0, tolerance: 1e-4))
        #expect(approxEqual(local.y, 0, tolerance: 1e-4))
        #expect(approxEqual(local.z, -Vec3.distance(eye, target), tolerance: 1e-4))
    }

    @Test func theInverseUndoesTheProjection() throws {
        let camera = Camera(position: Vec3(10, 20, 30), target: .zero, aspect: 1.5)
        let inverse = try #require(camera.viewProjection.inverse)
        let world = Vec3(1, 2, -3)
        let ndc = project(camera.viewProjection, world)
        let back = project(inverse, ndc)
        #expect(Vec3.distance(back, world) < 1e-2)
    }
}
