import Foundation
import simd

/// Fuses the depth maps into a sparse TSDF volume, then extracts a smooth surface
/// with the bundled PoissonRecon C++ solver. The ARKit mesh remains the fallback.
enum TSDFPoissonReconstructor {
    private struct VoxelKey: Hashable {
        let x: Int64
        let y: Int64
        let z: Int64

        func offset(_ dx: Int64, _ dy: Int64, _ dz: Int64) -> VoxelKey {
            VoxelKey(x: x + dx, y: y + dy, z: z + dz)
        }
    }

    private struct Voxel {
        var tsdf: Float
        var weight: Float
    }

    private struct Sample {
        let position: SIMD3<Float>
        let normal: SIMD3<Float>
    }

    private struct Bounds {
        var min: SIMD3<Float>
        var max: SIMD3<Float>

        var extent: SIMD3<Float> { max - min }

        func contains(_ p: SIMD3<Float>, padding: Float) -> Bool {
            p.x >= min.x - padding && p.x <= max.x + padding &&
            p.y >= min.y - padding && p.y <= max.y + padding &&
            p.z >= min.z - padding && p.z <= max.z + padding
        }
    }

    private static let maxVoxels = 520_000
    private static let maxOrientedSamples = 60_000

    static func reconstruct(_ fallback: MergedMesh, frames: [KeyFrame], mode: ScanMode) -> MergedMesh {
        guard fallback.vertices.count >= 30,
              fallback.triangles.count >= (mode == .object ? 30 : 150),
              !frames.isEmpty,
              let scanBounds = bounds(of: fallback) else { return fallback }

        let extent = scanBounds.extent
        let largestExtent = max(extent.x, max(extent.y, extent.z))
        guard largestExtent.isFinite, largestExtent > 0.08 else { return fallback }

        let voxelSize: Float
        if mode == .object {
            voxelSize = max(0.008, min(0.025, largestExtent / 128))
        } else {
            voxelSize = max(0.025, min(0.060, largestExtent / 128))
        }
        let truncation = voxelSize * 2
        let clipPadding = max(0.18, voxelSize * 5)
        var volume: [VoxelKey: Voxel] = [:]
        volume.reserveCapacity(min(maxVoxels, max(40_000, frames.count * 3_000)))

        let frameCount = min(frames.count, 72)
        let pixelStep = 3
        for frameNumber in 0..<frameCount {
            let frameIndex = frameCount == 1 ? 0 : frameNumber * (frames.count - 1) / (frameCount - 1)
            let frame = frames[frameIndex]
            guard frame.dw > 2, frame.dh > 2,
                  frame.depth.count >= frame.dw * frame.dh,
                  frame.fx.isFinite, frame.fy.isFinite, frame.fx > 0, frame.fy > 0,
                  frame.w > 0, frame.h > 0 else { continue }

            // KeyFrame.view stores world-to-camera; its inverse returns depth samples to world space.
            let cameraToWorld = simd_inverse(frame.view)
            for y in stride(from: 1, to: frame.dh - 1, by: pixelStep) {
                for x in stride(from: 1, to: frame.dw - 1, by: pixelStep) {
                    let measuredDepth = frame.depth[y * frame.dw + x]
                    guard measuredDepth.isFinite, measuredDepth >= 0.15, measuredDepth <= 8 else { continue }

                    let imageX = (Float(x) + 0.5) * frame.w / Float(frame.dw)
                    let imageY = (Float(y) + 0.5) * frame.h / Float(frame.dh)
                    let rayX = (imageX - frame.cx) / frame.fx
                    let rayY = -(imageY - frame.cy) / frame.fy

                    let surfaceCamera = SIMD4<Float>(rayX * measuredDepth, rayY * measuredDepth, -measuredDepth, 1)
                    let surfaceWorld4 = cameraToWorld * surfaceCamera
                    let surfaceWorld = SIMD3<Float>(surfaceWorld4.x, surfaceWorld4.y, surfaceWorld4.z)
                    guard scanBounds.contains(surfaceWorld, padding: clipPadding) else { continue }

                    // Five samples around each measured surface update the truncated signed distance.
                    for offset in -2...2 {
                        let sampleDepth = measuredDepth + Float(offset) * voxelSize
                        guard sampleDepth > 0.05 else { continue }
                        let cameraPoint = SIMD4<Float>(rayX * sampleDepth, rayY * sampleDepth, -sampleDepth, 1)
                        let world4 = cameraToWorld * cameraPoint
                        let world = SIMD3<Float>(world4.x, world4.y, world4.z)
                        guard scanBounds.contains(world, padding: clipPadding),
                              let key = voxelKey(world, size: voxelSize) else { continue }

                        let value = max(-1, min(1, (measuredDepth - sampleDepth) / truncation))
                        if var old = volume[key] {
                            let alpha = 1 / min(old.weight + 1, 12)
                            old.tsdf += (value - old.tsdf) * alpha
                            old.weight = min(old.weight + 1, 12)
                            volume[key] = old
                        } else if volume.count < maxVoxels {
                            volume[key] = Voxel(tsdf: value, weight: 1)
                        }
                    }
                }
            }
        }

        let samples = orientedSurfaceSamples(volume, voxelSize: voxelSize)
        guard samples.count >= 128 else { return fallback }

        var packed = [Float]()
        packed.reserveCapacity(samples.count * 6)
        for sample in samples {
            packed.append(sample.position.x); packed.append(sample.position.y); packed.append(sample.position.z)
            packed.append(sample.normal.x); packed.append(sample.normal.y); packed.append(sample.normal.z)
        }
        let sampleData = packed.withUnsafeBytes { Data($0) }
        let solverDepth = mode == .object && largestExtent < 1.5 && samples.count < 40_000 ? 9 : 8
        guard let nativeData = PoissonBridge.reconstructSamples(sampleData as NSData, depth: solverDepth) else { return fallback }
        let output = nativeData as Data
        guard let mesh = decode(output, mode: mode), let resultBounds = bounds(of: mesh) else { return fallback }

        let outputPadding: Float = mode == .object ? 0.35 : 0.65
        guard scanBounds.contains(resultBounds.min, padding: outputPadding),
              scanBounds.contains(resultBounds.max, padding: outputPadding) else { return fallback }
        return mesh
    }

    private static func bounds(of mesh: MergedMesh) -> Bounds? {
        guard let first = mesh.vertices.first,
              first.x.isFinite, first.y.isFinite, first.z.isFinite else { return nil }
        var low = first, high = first
        for p in mesh.vertices.dropFirst() where p.x.isFinite && p.y.isFinite && p.z.isFinite {
            low = simd_min(low, p)
            high = simd_max(high, p)
        }
        return Bounds(min: low, max: high)
    }

    private static func voxelKey(_ p: SIMD3<Float>, size: Float) -> VoxelKey? {
        let x = floor(p.x / size), y = floor(p.y / size), z = floor(p.z / size)
        let limit = Float(Int64.max / 4)
        guard x.isFinite, y.isFinite, z.isFinite,
              abs(x) < limit, abs(y) < limit, abs(z) < limit else { return nil }
        return VoxelKey(x: Int64(x), y: Int64(y), z: Int64(z))
    }

    private static func value(_ key: VoxelKey, _ volume: [VoxelKey: Voxel]) -> Float? {
        guard let voxel = volume[key], voxel.weight > 0 else { return nil }
        return voxel.tsdf
    }

    private static func gradient(_ key: VoxelKey, _ volume: [VoxelKey: Voxel]) -> SIMD3<Float>? {
        guard let center = value(key, volume) else { return nil }
        func component(_ minus: Float?, _ plus: Float?) -> Float? {
            if let minus, let plus { return (plus - minus) * 0.5 }
            if let plus { return plus - center }
            if let minus { return center - minus }
            return nil
        }
        guard let dx = component(value(key.offset(-1, 0, 0), volume), value(key.offset(1, 0, 0), volume)),
              let dy = component(value(key.offset(0, -1, 0), volume), value(key.offset(0, 1, 0), volume)),
              let dz = component(value(key.offset(0, 0, -1), volume), value(key.offset(0, 0, 1), volume)) else { return nil }
        let g = SIMD3<Float>(dx, dy, dz)
        let length = simd_length(g)
        guard length.isFinite, length > 1e-5 else { return nil }
        return g / length
    }

    private static func orientedSurfaceSamples(_ volume: [VoxelKey: Voxel], voxelSize: Float) -> [Sample] {
        var samples: [Sample] = []
        samples.reserveCapacity(min(maxOrientedSamples, volume.count / 3))
        let axes: [(Int64, Int64, Int64, SIMD3<Float>)] = [
            (1, 0, 0, SIMD3<Float>(1, 0, 0)),
            (0, 1, 0, SIMD3<Float>(0, 1, 0)),
            (0, 0, 1, SIMD3<Float>(0, 0, 1))
        ]

        outer: for (key, a) in volume where a.weight > 0 {
            for (dx, dy, dz, axis) in axes {
                let nextKey = key.offset(dx, dy, dz)
                guard let b = volume[nextKey], b.weight > 0,
                      (a.tsdf > 0 && b.tsdf <= 0) || (a.tsdf < 0 && b.tsdf >= 0) else { continue }
                let denominator = a.tsdf - b.tsdf
                guard abs(denominator) > 1e-6 else { continue }
                let t = max(0, min(1, a.tsdf / denominator))
                let p0 = SIMD3<Float>(Float(key.x) + 0.5, Float(key.y) + 0.5, Float(key.z) + 0.5)
                let p1 = SIMD3<Float>(Float(nextKey.x) + 0.5, Float(nextKey.y) + 0.5, Float(nextKey.z) + 0.5)
                let position = (p0 + (p1 - p0) * t) * voxelSize

                let g0 = gradient(key, volume)
                let g1 = gradient(nextKey, volume)
                var normal = (g0 ?? SIMD3<Float>(repeating: 0)) + (g1 ?? SIMD3<Float>(repeating: 0))
                if simd_length_squared(normal) < 1e-8 {
                    normal = axis * (b.tsdf - a.tsdf)
                }
                let length = simd_length(normal)
                guard length.isFinite, length > 1e-6 else { continue }
                samples.append(Sample(position: position, normal: normal / length))
                if samples.count >= maxOrientedSamples { break outer }
            }
        }
        return samples
    }

    private static func decode(_ data: Data, mode: ScanMode) -> MergedMesh? {
        guard data.count >= 8 else { return nil }
        return data.withUnsafeBytes { raw -> MergedMesh? in
            let vertexCount = Int(raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            let triangleCount = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            let minimum = mode == .object ? 30 : 150
            guard vertexCount >= 30, triangleCount >= minimum,
                  vertexCount <= 1_500_000, triangleCount <= 3_000_000 else { return nil }
            let vertexBytes = vertexCount.multipliedReportingOverflow(by: 12)
            let triangleBytes = triangleCount.multipliedReportingOverflow(by: 12)
            guard !vertexBytes.overflow, !triangleBytes.overflow,
                  data.count >= 8 + vertexBytes.partialValue + triangleBytes.partialValue else { return nil }

            var mesh = MergedMesh()
            mesh.vertices.reserveCapacity(vertexCount)
            mesh.colors = [SIMD3<UInt8>](repeating: SIMD3<UInt8>(150, 150, 150), count: vertexCount)
            mesh.triangles.reserveCapacity(triangleCount)
            mesh.faceClass = [UInt8](repeating: 0, count: triangleCount)
            for i in 0..<vertexCount {
                let offset = 8 + i * 12
                let p = SIMD3<Float>(raw.loadUnaligned(fromByteOffset: offset, as: Float.self),
                                     raw.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                                     raw.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
                guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return nil }
                mesh.vertices.append(p)
            }
            let indexOffset = 8 + vertexBytes.partialValue
            for i in 0..<triangleCount {
                let offset = indexOffset + i * 12
                let a = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                let b = raw.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
                let c = raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self)
                guard Int(a) < vertexCount, Int(b) < vertexCount, Int(c) < vertexCount,
                      a != b, b != c, c != a else { continue }
                mesh.triangles.append(SIMD3<UInt32>(a, b, c))
            }
            return mesh.triangles.count >= minimum ? mesh : nil
        }
    }
}
