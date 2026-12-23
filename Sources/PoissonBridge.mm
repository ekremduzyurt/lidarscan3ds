#import "PoissonBridge.h"

#include "PreProcessor.h"
#include "Reconstructors.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <exception>
#include <limits>
#include <memory>
#include <vector>

namespace {
using Real = float;
using Point3 = PoissonRecon::Point<Real, 3>;

struct OrientedSample {
    Real p[3];
    Real n[3];
};

struct SampleStream : PoissonRecon::Reconstructor::InputOrientedSampleStream<Real, 3> {
    const std::vector<OrientedSample> &samples;
    Real center[3];
    Real scale;
    size_t cursor = 0;

    SampleStream(const std::vector<OrientedSample> &s, const Real c[3], Real sc)
        : samples(s), scale(sc) {
        center[0] = c[0]; center[1] = c[1]; center[2] = c[2];
    }

    void reset() override { cursor = 0; }

    bool read(Point3 &p, Point3 &n) override {
        if (cursor >= samples.size()) return false;
        const auto &s = samples[cursor++];
        p = Point3((s.p[0] - center[0]) * scale + 0.5f,
                   (s.p[1] - center[1]) * scale + 0.5f,
                   (s.p[2] - center[2]) * scale + 0.5f);
        n = Point3(s.n[0], s.n[1], s.n[2]);
        return true;
    }
};

struct VertexStream : PoissonRecon::Reconstructor::OutputLevelSetVertexStream<Real, 3> {
    std::vector<Real> &coordinates;
    explicit VertexStream(std::vector<Real> &v) : coordinates(v) {}
    size_t size() const override { return coordinates.size() / 3; }
    size_t write(const Point3 &p, const Point3 &, const Real &) override {
        coordinates.push_back(p[0]); coordinates.push_back(p[1]); coordinates.push_back(p[2]);
        return size() - 1;
    }
};

struct FaceStream : PoissonRecon::Reconstructor::OutputFaceStream<2> {
    std::vector<uint32_t> &indices;
    explicit FaceStream(std::vector<uint32_t> &i) : indices(i) {}
    size_t size() const override { return indices.size() / 3; }
    size_t write(const std::vector<PoissonRecon::node_index_type> &polygon) override {
        if (polygon.size() < 3) return size();
        const size_t before = size();
        for (size_t i = 1; i + 1 < polygon.size(); ++i) {
            const auto a = polygon[0], b = polygon[i], c = polygon[i + 1];
            if (a < 0 || b < 0 || c < 0 ||
                a > std::numeric_limits<uint32_t>::max() ||
                b > std::numeric_limits<uint32_t>::max() ||
                c > std::numeric_limits<uint32_t>::max()) continue;
            indices.push_back(static_cast<uint32_t>(a));
            indices.push_back(static_cast<uint32_t>(b));
            indices.push_back(static_cast<uint32_t>(c));
        }
        return size() == before ? before : size() - 1;
    }
};
}

@implementation PoissonBridge

+ (NSData *)reconstructSamples:(NSData *)data depth:(NSInteger)requestedDepth {
    constexpr size_t floatsPerSample = 6;
    const size_t floatCount = data.length / sizeof(Real);
    const size_t count = floatCount / floatsPerSample;
    if (count < 128 || count > 300000 || data.length % (sizeof(Real) * floatsPerSample) != 0) return nil;

    const Real *raw = static_cast<const Real *>(data.bytes);
    std::vector<OrientedSample> samples;
    samples.reserve(count);
    Real minimum[3] = {INFINITY, INFINITY, INFINITY};
    Real maximum[3] = {-INFINITY, -INFINITY, -INFINITY};
    for (size_t i = 0; i < count; ++i) {
        OrientedSample s{};
        Real norm2 = 0;
        bool valid = true;
        for (int d = 0; d < 3; ++d) {
            s.p[d] = raw[i * floatsPerSample + d];
            s.n[d] = raw[i * floatsPerSample + 3 + d];
            valid = valid && std::isfinite(s.p[d]) && std::isfinite(s.n[d]);
            norm2 += s.n[d] * s.n[d];
        }
        if (!valid || norm2 < 1e-10f) continue;
        const Real invNorm = 1.0f / std::sqrt(norm2);
        for (int d = 0; d < 3; ++d) {
            s.n[d] *= invNorm;
            minimum[d] = std::min(minimum[d], s.p[d]);
            maximum[d] = std::max(maximum[d], s.p[d]);
        }
        samples.push_back(s);
    }
    if (samples.size() < 128) return nil;

    Real center[3];
    Real maxExtent = 0;
    for (int d = 0; d < 3; ++d) {
        center[d] = 0.5f * (minimum[d] + maximum[d]);
        maxExtent = std::max(maxExtent, maximum[d] - minimum[d]);
    }
    if (!std::isfinite(maxExtent) || maxExtent < 1e-4f) return nil;
    const Real scale = 0.94f / maxExtent;

    using ReconType = PoissonRecon::Reconstructor::Poisson;
    constexpr unsigned int Dim = 3;
    static const unsigned int FEMSig = PoissonRecon::FEMDegreeAndBType<
        ReconType::DefaultFEMDegree, ReconType::DefaultFEMBoundary>::Signature;
    using FEMSigs = PoissonRecon::IsotropicUIntPack<Dim, FEMSig>;
    using Implicit = typename ReconType::template Implicit<Real, Dim, FEMSigs>;
    using Solver = typename ReconType::template Solver<Real, Dim, FEMSigs>;

    try {
        typename ReconType::template SolutionParameters<Real> params;
        params.verbose = false;
        params.depth = static_cast<unsigned int>(std::max<NSInteger>(7, std::min<NSInteger>(9, requestedDepth)));
        SampleStream stream(samples, center, scale);
        std::unique_ptr<Implicit> implicit(Solver::Solve(stream, params));
        if (!implicit) return nil;

        std::vector<Real> vertices;
        std::vector<uint32_t> triangles;
        VertexStream vertexStream(vertices);
        FaceStream faceStream(triangles);
        PoissonRecon::Reconstructor::LevelSetExtractionParameters extraction;
        extraction.linearFit = false;
        extraction.verbose = false;
        implicit->extractLevelSet(vertexStream, faceStream, extraction);

        const size_t vertexCount = vertices.size() / 3;
        const size_t triangleCount = triangles.size() / 3;
        if (vertexCount < 30 || triangleCount < 30 ||
            vertexCount > std::numeric_limits<uint32_t>::max() ||
            triangleCount > std::numeric_limits<uint32_t>::max()) return nil;

        const size_t byteCount = 8 + vertexCount * 3 * sizeof(Real) + triangleCount * 3 * sizeof(uint32_t);
        NSMutableData *output = [NSMutableData dataWithLength:byteCount];
        auto *dst = static_cast<uint8_t *>(output.mutableBytes);
        const uint32_t nv = static_cast<uint32_t>(vertexCount);
        const uint32_t nt = static_cast<uint32_t>(triangleCount);
        std::memcpy(dst, &nv, sizeof(nv));
        std::memcpy(dst + 4, &nt, sizeof(nt));
        Real *outVertices = reinterpret_cast<Real *>(dst + 8);
        for (size_t i = 0; i < vertexCount; ++i) {
            for (int d = 0; d < 3; ++d) outVertices[i * 3 + d] = (vertices[i * 3 + d] - 0.5f) / scale + center[d];
        }
        std::memcpy(dst + 8 + vertexCount * 3 * sizeof(Real), triangles.data(), triangles.size() * sizeof(uint32_t));
        return output;
    } catch (const std::exception &) {
        return nil;
    } catch (...) {
        return nil;
    }
}

@end
