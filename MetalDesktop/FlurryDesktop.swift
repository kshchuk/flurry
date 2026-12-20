// FlurryDesktop: a faithful Metal port of Calum Robinson's Flurry (2002),
// run as a live desktop background.
//
// Simulation, colours and the procedural smoke texture follow the original
// C code line by line (as kept in xscreensaver: hacks/glx/flurry*.c).
// Only the drawing moved from OpenGL to Metal, plus three changes for a
// wallpaper that runs all day:
//   * frame-rate cap (default 30 fps; original aimed at ~50),
//   * render at 1x points instead of Retina pixels (smoke is soft anyway),
//   * pause while the desktop is fully covered; paused time is skipped.
// The original's frame-rate estimate (frames / time-since-seed) is replaced
// by a measured average, so the physics stays right after pauses.
//
// Original licence:
// Copyright (c) 2002, Calum Robinson. All rights reserved.
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
// * Redistributions of source code must retain the above copyright notice,
//   this list of conditions and the following disclaimer.
// * Redistributions in binary form must reproduce the above copyright notice,
//   this list of conditions and the following disclaimer in the documentation
//   and/or other materials provided with the distribution.
// * Neither the name of the author nor the names of its contributors may be
//   used to endorse or promote products derived from this software without
//   specific prior written permission.
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
// ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
// POSSIBILITY OF SUCH DAMAGE.
//
// Options (as command-line defaults): -fps 30  -scale 1  -preset classic
// Presets: classic, water, fire, psychedelic, rgb, binary, insane, random
import AppKit
import MetalKit
import simd

// MARK: - Constants (flurry.h, flurry-smoke.c)

private let numSmokeParticles = 3600
private let gravity: Float = 1_500_000
private let incohesion: Float = 0.07
private let colorIncoherence: Float = 0.15
private let streamSpeed: Float = 450
private let fieldCoherence: Float = 0
private let fieldSpeed: Float = 12
private let seraphDistance: Double = 2000
private let streamSize: Float = 25000
private let fieldRange: Float = 1000
private let streamBias: Float = 7
private let bigMystery = 1800.0
private let maxAngles = 16384.0

private enum ColorMode: Int {
    case red = 0, magenta, blue, cyan, green, yellow, slowCyclic, cyclic, tiedye, rainbow, white, multi, dark
}

// MARK: - Random (stands in for xscreensaver's frand)

private struct RNG {
    var s: UInt64
    mutating func next() -> Float {           // [0, 1)
        s ^= s << 13; s ^= s >> 7; s ^= s << 17
        return Float(s >> 40) / Float(1 << 24)
    }
    mutating func frand(_ x: Float) -> Float { next() * x }
    mutating func randFlt(_ lo: Float, _ hi: Float) -> Float { lo + frand(hi - lo) }
    mutating func randBell(_ scale: Float) -> Float { scale * -(frand(0.5) + frand(0.5) + frand(0.5)) }
    mutating func bits() -> Int { Int(truncatingIfNeeded: s >> 33) & 0x7fff_ffff }
}

private func fastDistance2D(_ x: Float, _ y: Float) -> Float {
    let x = abs(x), y = abs(y)
    let mn = min(x, y)
    return x + y - mn * 0.5 - mn * 0.25 + mn * 0.0625
}

// MARK: - One flurry (flurry.c / -star.c / -spark.c / -smoke.c)

private struct Particle {
    var pos = SIMD3<Float>(repeating: 0)
    var old = SIMD3<Float>(repeating: 0)
    var delta = SIMD3<Float>(repeating: 0)
    var color = SIMD4<Float>(repeating: 0)
    var time: Float = 0
    var dead = true
    var anim: Int = 0
}

struct Vertex {                    // layout matches the shader
    var pos: SIMD2<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<Float>
}

private final class Flurry {
    let numStreams: Int
    let colorMode: ColorMode
    let streamExpansion: Float
    let briteFactor: Float
    let seed: Double

    var fTime = 0.0, fOldTime = 0.0, fDeltaTime = 0.0
    var drag: Float = 0

    // star
    var starPos = SIMD3<Float>(repeating: 0)
    var starMystery: Float
    var starRotSpeed: Float

    // sparks
    var sparkPos: [SIMD3<Float>]
    var sparkColor: [SIMD3<Float>]
    let sparkMystery: [Int]

    // smoke
    var p = [Particle](repeating: Particle(), count: numSmokeParticles)
    var nextParticle = 0
    var lastParticleTime = 0.25
    var firstTime = true
    var smokeOld: SIMD3<Float>

    init(streams: Int, color: ColorMode, thickness: Float, speed: Float, bf: Float, clock: Double, rng: inout RNG) {
        numStreams = streams
        colorMode = color
        streamExpansion = thickness
        briteFactor = bf
        seed = Double(rng.randFlt(0, 300))
        fTime = clock + seed
        fDeltaTime = fTime - fOldTime
        smokeOld = SIMD3(rng.randFlt(-100, 100), rng.randFlt(-100, 100), rng.randFlt(-100, 100))
        starPos = SIMD3(rng.randFlt(-10000, 10000), rng.randFlt(-10000, 10000), rng.randFlt(-10000, 10000))
        _ = rng.randFlt(0.4, 0.9)                     // InitStar's rotSpeed, overwritten below
        starMystery = rng.randFlt(0, 10)
        starRotSpeed = speed
        sparkPos = (0..<streams).map { _ in SIMD3(rng.randFlt(-100, 100), rng.randFlt(-100, 100), rng.randFlt(-100, 100)) }
        sparkColor = Array(repeating: SIMD3(1, 1, 1), count: streams)
        sparkMystery = (0..<streams).map { 1800 * ($0 + 1) / 13 }
        for i in 0..<streams { updateSpark(i, rng: &rng) }
    }

    func advance(clock: Double) {
        fOldTime = fTime
        fTime = clock + seed
        fDeltaTime = fTime - fOldTime
        drag = Float(pow(0.9965, fDeltaTime * 85.0))
    }

    // flurry-star.c
    func updateStar() {
        let rps = Float(2.0 * .pi * 12.0 / maxAngles) * starRotSpeed
        let thisAngle = fTime * Double(rps)
        var cf = Float(cos(7.0 * fTime * Double(rps)) + cos(3.0 * fTime * Double(rps)) + cos(13.0 * fTime * Double(rps)))
        cf /= 6.0
        cf += 0.75
        let pr = 2.0 * .pi * Double(starMystery) / bigMystery
        let x = 250.0 * Double(cf) * cos(11.0 * (pr + 3.0 * thisAngle))
        let y = 250.0 * Double(cf) * sin(12.0 * (pr + 4.0 * thisAngle))
        let z = 250.0 * cos(23.0 * (pr + 12.0 * thisAngle))
        let r = Flurry.rotate(x, y, z, thisAngle: thisAngle, mystery: Double(starMystery))
        starPos = SIMD3(Float(r.0), Float(r.1), Float(r.2))
    }

    private static func rotate(_ x: Double, _ y: Double, _ z: Double, thisAngle: Double, mystery: Double) -> (Double, Double, Double) {
        var rotation = thisAngle * 0.501 + 5.01 * mystery / bigMystery
        var cr = cos(rotation), sr = sin(rotation)
        let x1 = x * cr - y * sr, y1 = y * cr + x * sr, z1 = z
        let x2 = x1 * cr - z1 * sr, y2 = y1, z2 = z1 * cr + x1 * sr
        let x3 = x2, y3 = y2 * cr - z2 * sr, z3 = z2 * cr + y2 * sr + seraphDistance
        rotation = thisAngle * 2.501 + 85.01 * mystery / bigMystery
        cr = cos(rotation); sr = sin(rotation)
        return (x3 * cr - y3 * sr, y3 * cr + x3 * sr, z3)
    }

    // flurry-spark.c
    func updateSpark(_ i: Int, rng: inout RNG) {
        let rps = Float(2.0 * .pi * Double(fieldSpeed) / maxAngles)
        let thisAngle = fTime * Double(rps)
        var cycleTime: Float = 20
        switch colorMode {
        case .rainbow: cycleTime = 1.5
        case .tiedye: cycleTime = 4.5
        case .cyclic: cycleTime = 20
        case .slowCyclic: cycleTime = 120
        default: break
        }
        let colorRot = Float(2.0 * .pi / Double(cycleTime))
        let greenShift = cycleTime / 3, blueShift = cycleTime * 2 / 3
        var base: SIMD3<Float>
        switch colorMode {
        case .white: base = SIMD3(repeating: 0.1875)
        case .multi: base = SIMD3(repeating: 0.0625)
        case .dark: base = SIMD3(repeating: 0)
        default:
            let colorTime: Float = colorMode.rawValue < ColorMode.slowCyclic.rawValue
                ? Float(colorMode.rawValue) / 6 * cycleTime
                : Float(fTime + seed)
            base = SIMD3(0.109375 * (cos(colorTime * colorRot) + 1),
                         0.109375 * (cos((colorTime + greenShift) * colorRot) + 1),
                         0.109375 * (cos((colorTime + blueShift) * colorRot) + 1))
        }
        var cf = Float(cos(7.0 * fTime * Double(rps)) + cos(3.0 * fTime * Double(rps)) + cos(13.0 * fTime * Double(rps)))
        cf /= 6.0
        cf += 2.0
        let pr = 2.0 * .pi * Double(sparkMystery[i]) / bigMystery
        sparkColor[i] = SIMD3(
            base.x + 0.0625 * (0.5 + Float(cos(15.0 * (pr + 3.0 * thisAngle))) + Float(sin(7.0 * (pr + thisAngle)))),
            base.y + 0.0625 * (0.5 + Float(sin(pr + thisAngle))),
            base.z + 0.0625 * (0.5 + Float(cos(37.0 * (pr + thisAngle)))))
        let x = Double(fieldRange * cf) * cos(11.0 * (pr + 3.0 * thisAngle))
        let y = Double(fieldRange * cf) * sin(12.0 * (pr + 4.0 * thisAngle))
        let z = Double(fieldRange) * cos(23.0 * (pr + 12.0 * thisAngle))
        let r = Flurry.rotate(x, y, z, thisAngle: thisAngle, mystery: Double(sparkMystery[i]))
        sparkPos[i] = SIMD3(Float(r.0) + rng.randBell(5 * fieldCoherence),
                            Float(r.1) + rng.randBell(5 * fieldCoherence),
                            Float(r.2) + rng.randBell(5 * fieldCoherence))
    }

    // flurry-smoke.c: UpdateSmoke_ScalarBase
    func updateSmoke(frameRate: Double, rng: inout RNG) {
        let star = starPos
        if !firstTime {
            if fTime - lastParticleTime >= 1.0 / 121.0 {
                let base = (smokeOld - star) * 5.0
                for i in 0..<numStreams {
                    var q = Particle()
                    q.delta = base
                    q.pos = star
                    q.old = star
                    let coherence = max(0, 1 + rng.randBell(0.25 * incohesion))
                    let d = q.pos - sparkPos[i]
                    let mag = streamSpeed * coherence / sqrt(simd_length_squared(d))
                    q.delta -= d * mag
                    let c = sparkColor[i]
                    q.color = SIMD4(c.x * (1 + rng.randBell(colorIncoherence)),
                                    c.y * (1 + rng.randBell(colorIncoherence)),
                                    c.z * (1 + rng.randBell(colorIncoherence)),
                                    0.85 * (1 + rng.randBell(0.5 * colorIncoherence)))
                    q.time = Float(fTime)
                    q.dead = false
                    q.anim = rng.bits() & 63
                    p[nextParticle] = q
                    nextParticle += 1
                    if nextParticle >= numSmokeParticles { nextParticle = 0 }
                }
                lastParticleTime = fTime
            }
        } else {
            lastParticleTime = fTime
            firstTime = false
        }
        smokeOld = star

        let frameRateModifier = Float(42.5 / frameRate)
        let dt = Float(fDeltaTime)
        let n = numStreams
        let sparks = sparkPos
        let drag = self.drag
        p.withUnsafeMutableBufferPointer { ps in
            for idx in 0..<numSmokeParticles where !ps[idx].dead {
                var delta = ps[idx].delta
                let pos = ps[idx].pos
                for j in 0..<n {
                    let d = pos - sparks[j]
                    let r2 = simd_length_squared(d)
                    var f = (gravity / r2) * frameRateModifier
                    if idx % n == j { f *= 1 + streamBias }
                    delta -= d * (f / sqrt(r2))
                }
                delta *= drag
                if simd_length_squared(delta) >= 25_000_000 {
                    ps[idx].dead = true
                    continue
                }
                ps[idx].delta = delta
                ps[idx].old = pos
                ps[idx].pos = pos + delta * dt
            }
        }
    }

    // flurry-smoke.c: DrawSmoke_Scalar. Writes quads (4 vertices each), returns count.
    func drawSmoke(into out: UnsafeMutablePointer<Vertex>, capacity: Int, width W: Float, height H: Float, brightness: Float) -> Int {
        let screenRatio = W / 1024
        let h2 = H * 0.5, w2 = W * 0.5
        let width = (streamSize + 2.5 * streamExpansion) * screenRatio
        var quads = 0
        let now = Float(fTime)
        p.withUnsafeMutableBufferPointer { ps in
            for i in 0..<numSmokeParticles where !ps[i].dead && quads < capacity {
                let thisWidth = (streamSize + (now - ps[i].time) * streamExpansion) * screenRatio
                if thisWidth >= width { ps[i].dead = true; continue }
                let z = ps[i].pos.z
                let sx = ps[i].pos.x * W / z + w2
                let sy = ps[i].pos.y * W / z + h2
                let oldz = ps[i].old.z
                if sx > W + 50 || sx < -50 || sy > H + 50 || sy < -50 || z < 25 || oldz < 25 { continue }
                let w = max(1, thisWidth / z)
                let osx = ps[i].old.x * W / oldz + w2
                let osy = ps[i].old.y * W / oldz + h2
                let dx = sx - osx, dy = sy - osy
                let d = fastDistance2D(dx, dy)
                let sm: Float = d != 0 ? w / d : 0
                let ow = max(1, thisWidth / oldz)
                let os: Float = d != 0 ? ow / d : 0
                let m = 1 + sm
                let dxs = dx * sm, dys = dy * sm
                let dxos = dx * os, dyos = dy * os
                let dxm = dx * m, dym = dy * m
                ps[i].anim += 1
                if ps[i].anim >= 64 { ps[i].anim = 0 }
                let u0 = Float(ps[i].anim & 7) * 0.125, v0 = Float(ps[i].anim >> 3) * 0.125
                let u1 = u0 + 0.125, v1 = v0 + 0.125
                let cm = (1.375 - thisWidth / width) * brightness
                let c = ps[i].color * cm
                let o = out + quads * 4
                o[0] = Vertex(pos: SIMD2(sx + dxm - dys, sy + dym + dxs), uv: SIMD2(u0, v0), color: c)
                o[1] = Vertex(pos: SIMD2(sx + dxm + dys, sy + dym - dxs), uv: SIMD2(u0, v1), color: c)
                o[2] = Vertex(pos: SIMD2(osx - dxm + dyos, osy - dym - dxos), uv: SIMD2(u1, v1), color: c)
                o[3] = Vertex(pos: SIMD2(osx - dxm - dyos, osy - dym + dxos), uv: SIMD2(u1, v0), color: c)
                quads += 1
            }
        }
        return quads
    }

    func step(clock: Double, frameRate: Double, rng: inout RNG) {
        advance(clock: clock)
        updateStar()
        for i in 0..<numStreams { updateSpark(i, rng: &rng) }
        updateSmoke(frameRate: frameRate, rng: &rng)
    }
}

// MARK: - Presets (flurry.c: init_flurry)

private func makePreset(_ name: String, clock: Double, rng: inout RNG) -> [Flurry] {
    let names = ["water", "fire", "psychedelic", "rgb", "binary", "classic"]
    var preset = name
    if preset == "random" { preset = names[rng.bits() % names.count] }
    func f(_ s: Int, _ c: ColorMode, _ t: Float, _ sp: Float, _ bf: Float) -> Flurry {
        Flurry(streams: s, color: c, thickness: t, speed: sp, bf: bf, clock: clock, rng: &rng)
    }
    switch preset {
    case "water": return (0..<9).map { _ in f(1, .blue, 100, 2, 2) }
    case "fire": return [f(12, .slowCyclic, 10000, 0.2, 1)]
    case "psychedelic": return [f(10, .rainbow, 200, 2, 1)]
    case "rgb": return [f(3, .red, 100, 0.8, 1), f(3, .green, 100, 0.8, 1), f(3, .blue, 100, 0.8, 1)]
    case "binary": return [f(16, .tiedye, 1000, 0.5, 1), f(16, .tiedye, 1000, 1.5, 1)]
    case "insane": return [f(64, .tiedye, 1000, 0.5, 0.5)]
    default: return [f(5, .tiedye, 10000, 1, 1)]          // classic
    }
}

// MARK: - Texture (flurry-texture.c)

private func makeSmokeAtlas(rng: inout RNG) -> [UInt8] {
    var small = [[UInt8]](repeating: [UInt8](repeating: 0, count: 32), count: 32)
    var big = [UInt8](repeating: 0, count: 256 * 256)
    var firstTime = true

    func smooth() {
        var filter = small
        for i in 1..<31 {
            for j in 1..<31 {
                var t = Float(small[i][j]) * 4
                t += Float(small[i - 1][j]) + Float(small[i + 1][j]) + Float(small[i][j - 1]) + Float(small[i][j + 1])
                filter[i][j] = UInt8(t / 8)
            }
        }
        for i in 1..<31 { for j in 1..<31 { small[i][j] = filter[i][j] } }
    }
    func speckle() {
        for i in 2..<30 {
            for j in 2..<30 {
                var speck = 1
                while speck <= 32 && rng.bits() % 2 == 1 {
                    small[i][j] = UInt8(min(255, Int(small[i][j]) + speck)); speck += speck
                }
                speck = 1
                while speck <= 32 && rng.bits() % 2 == 1 {
                    small[i][j] = UInt8(max(0, Int(small[i][j]) - speck)); speck += speck
                }
            }
        }
    }
    func disc(_ i: Int, _ j: Int) -> Float {
        let r = Float(sqrt(Double((i * 2 - 31) * (i * 2 - 31) + (j * 2 - 31) * (j * 2 - 31))) / 2)
        return r > 15 ? 0 : 255 * cos(r * .pi / 31)
    }
    func makeSmall() {
        if firstTime {
            firstTime = false
            for i in 0..<32 { for j in 0..<32 { small[i][j] = UInt8(disc(i, j)) } }
        } else {
            for i in 0..<32 {
                for j in 0..<32 {
                    let t = disc(i, j)
                    small[i][j] = UInt8(min(255, (t + Float(small[i][j]) + Float(small[i][j])) / 3))
                }
            }
        }
        speckle(); smooth(); smooth()
    }
    func copy(_ k: Int, _ l: Int) {
        for i in 0..<32 { for j in 0..<32 { big[(i + k) * 256 + j + l] = small[i][j] } }
    }
    for i in 0..<8 {
        for j in 0..<8 {
            if i == 7 && j == 7 {
                for a in 0..<32 { for b in 0..<32 { small[a][b] = UInt8(min(255, (Int(small[a][b]) + Int(big[a * 256 + b])) / 2)) } }
            } else {
                makeSmall()
            }
            copy(i * 32, j * 32)
        }
    }
    return big
}

// MARK: - Metal

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct V { float2 pos; float2 uv; float4 color; };
struct VOut { float4 position [[position]]; float2 uv; float4 color; };

vertex VOut svert(const device V* vs [[buffer(0)]], constant float2& viewport [[buffer(1)]], uint vid [[vertex_id]]) {
    V v = vs[vid];
    VOut o;
    o.position = float4(v.pos / viewport * 2.0 - 1.0, 0.0, 1.0);
    o.uv = v.uv;
    o.color = v.color;
    return o;
}
// GL_MODULATE with a LUMINANCE_ALPHA texture, then glBlendFunc(SRC_ALPHA, ONE)
fragment float4 sfrag(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(min_filter::linear, mag_filter::linear, mip_filter::nearest, address::repeat);
    float t = tex.sample(s, in.uv).r;
    return float4(in.color.rgb * t, in.color.a * t);
}
vertex float4 qvert(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    return float4(p * 2.0 - 1.0, 0.0, 1.0);
}
// the black glRectd that fades the previous frames
fragment float4 fadefrag(constant float& alpha [[buffer(0)]]) { return float4(0.0, 0.0, 0.0, alpha); }
"""

private struct Settings {
    static let fps: Int = {
        let v = UserDefaults.standard.integer(forKey: "fps"); return v > 0 ? min(v, 60) : 30
    }()
    static let scale: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "scale"); return v > 0 ? CGFloat(min(v, 2)) : 1
    }()
    static let preset = UserDefaults.standard.string(forKey: "preset") ?? "classic"
}

final class Renderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let smokePSO: MTLRenderPipelineState
    private let fadePSO: MTLRenderPipelineState
    private let texture: MTLTexture
    private let indices: MTLBuffer
    private var vbufs: [MTLBuffer] = []
    private let quadCapacity: Int
    private var frame = 0
    private let inFlight = DispatchSemaphore(value: 3)
    private var accum: MTLTexture?
    private var needsClear = true

    private var rng = RNG(s: UInt64(Date().timeIntervalSince1970 * 1000) | 1)
    private var flurries: [Flurry] = []
    private var clock = 0.0                 // seconds of animation (paused time skipped)
    private var last = 0.0
    private var frameRate: Double
    private var size = SIMD2<Float>(1, 1)

    init?(view: MTKView) {
        guard let device = view.device, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let lib = try device.makeLibrary(source: shaderSource, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "svert")
            d.fragmentFunction = lib.makeFunction(name: "sfrag")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            d.colorAttachments[0].isBlendingEnabled = true
            d.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            d.colorAttachments[0].destinationRGBBlendFactor = .one
            d.colorAttachments[0].sourceAlphaBlendFactor = .zero
            d.colorAttachments[0].destinationAlphaBlendFactor = .one
            smokePSO = try device.makeRenderPipelineState(descriptor: d)
            d.vertexFunction = lib.makeFunction(name: "qvert")
            d.fragmentFunction = lib.makeFunction(name: "fadefrag")
            d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            fadePSO = try device.makeRenderPipelineState(descriptor: d)
        } catch {
            NSLog("FlurryDesktop: shader setup failed: \(error)")
            return nil
        }
        assert(MemoryLayout<Vertex>.stride == 32)
        frameRate = Double(Settings.fps)

        flurries = makePreset(Settings.preset, clock: 0, rng: &rng)
        quadCapacity = numSmokeParticles * flurries.count
        for _ in 0..<3 {
            vbufs.append(device.makeBuffer(length: MemoryLayout<Vertex>.stride * 4 * quadCapacity, options: .storageModeShared)!)
        }
        var idx = [UInt32](); idx.reserveCapacity(quadCapacity * 6)
        for q in 0..<UInt32(quadCapacity) { let b = q * 4; idx += [b, b + 1, b + 2, b, b + 2, b + 3] }
        indices = device.makeBuffer(bytes: idx, length: idx.count * 4, options: .storageModeShared)!

        // 256x256 atlas of 64 smoke frames, mipmapped like gluBuild2DMipmaps
        let pixels = makeSmokeAtlas(rng: &rng)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 256, height: 256, mipmapped: true)
        td.usage = .shaderRead
        texture = device.makeTexture(descriptor: td)!
        texture.replace(region: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0, withBytes: pixels, bytesPerRow: 256)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange newSize: CGSize) {
        size = SIMD2(Float(max(newSize.width, 1)), Float(max(newSize.height, 1)))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                         width: Int(size.x), height: Int(size.y), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        accum = device.makeTexture(descriptor: d)
        needsClear = true
    }

    func draw(in view: MTKView) {
        inFlight.wait()
        let now = CACurrentMediaTime()
        var dt = last == 0 ? 0 : now - last
        last = now
        if dt > 0.25 { dt = 1.0 / Double(Settings.fps) }    // resumed after a pause: skip the gap
        clock += dt
        if dt > 0 { frameRate = frameRate * 0.95 + (1 / dt) * 0.05 }

        guard let accum, let drawable = view.currentDrawable, let cb = queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }

        // draw_flurry: fade alpha and brightness come from the frame time
        let alpha = needsClear ? 1 : min(0.2, Float(5 * dt))
        let brite = Float(pow(dt, 0.75) * 10)

        let vb = vbufs[frame % vbufs.count]
        frame += 1
        let out = vb.contents().bindMemory(to: Vertex.self, capacity: quadCapacity * 4)
        var quads = 0
        for f in flurries {
            f.step(clock: clock, frameRate: frameRate, rng: &rng)
            quads += f.drawSmoke(into: out + quads * 4, capacity: quadCapacity - quads,
                                 width: size.x, height: size.y, brightness: brite * f.briteFactor)
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = accum
        pass.colorAttachments[0].loadAction = needsClear ? .clear : .load
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        needsClear = false
        if let enc = cb.makeRenderCommandEncoder(descriptor: pass) {
            var a = alpha
            enc.setRenderPipelineState(fadePSO)
            enc.setFragmentBytes(&a, length: 4, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            if quads > 0 {
                var vp = size
                enc.setRenderPipelineState(smokePSO)
                enc.setVertexBuffer(vb, offset: 0, index: 0)
                enc.setVertexBytes(&vp, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
                enc.setFragmentTexture(texture, index: 0)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: quads * 6, indexType: .uint32,
                                          indexBuffer: indices, indexBufferOffset: 0)
            }
            enc.endEncoding()
        }
        // the accumulated frame goes to the screen as is
        if let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: accum, to: drawable.texture)
            blit.endEncoding()
        }
        cb.present(drawable)
        let sem = inFlight
        cb.addCompletedHandler { _ in sem.signal() }
        cb.commit()
    }
}

// MARK: - Desktop windows

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [NSWindow] = []
    private var renderers: [Renderer] = []

    func applicationDidFinishLaunching(_ note: Notification) {
        buildWindows()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screensChanged() { buildWindows() }

    @objc private func occlusionChanged(_ note: Notification) {
        guard let w = note.object as? NSWindow, let view = w.contentView as? MTKView else { return }
        view.isPaused = !w.occlusionState.contains(.visible)
    }

    private func buildWindows() {
        windows.forEach {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: $0)
            $0.orderOut(nil)
        }
        windows = []
        renderers = []
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            w.ignoresMouseEvents = true
            w.isOpaque = true
            w.backgroundColor = .black
            w.hasShadow = false
            w.isReleasedWhenClosed = false

            let view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: device)
            view.colorPixelFormat = .bgra8Unorm
            view.framebufferOnly = false
            view.preferredFramesPerSecond = Settings.fps
            view.autoResizeDrawable = false
            view.drawableSize = CGSize(width: screen.frame.width * Settings.scale, height: screen.frame.height * Settings.scale)
            guard let r = Renderer(view: view) else { continue }
            r.mtkView(view, drawableSizeWillChange: view.drawableSize)
            view.delegate = r

            w.contentView = view
            w.setFrame(screen.frame, display: true)
            w.orderBack(nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(occlusionChanged(_:)),
                name: NSWindow.didChangeOcclusionStateNotification, object: w)
            windows.append(w)
            renderers.append(r)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
