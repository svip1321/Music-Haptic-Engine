import CoreGraphics
import SwiftUI

/// Dominant-color extraction for artwork-driven backgrounds
/// (kaset's ColorExtractor approach: tiny bitmap, saturation-weighted averages).
struct ArtworkColors: Equatable {
    var primary: Color
    var secondary: Color
    // Raw normalized artwork RGB for a first-frame fallback graded with the
    // same curve as the fluid shader, not the old dark dominant gradient.
    var fluidTop: SIMD3<Double>? = nil
    var fluidBottom: SIMD3<Double>? = nil

    func fluidFallback(dark:Bool,contrast:Bool)->[Color] {
        guard let top=fluidTop,let bottom=fluidBottom else {return [primary,secondary]}
        func tint(_ sample:SIMD3<Double>,y:Double)->Color {
            let value=FluidFallbackGrade.grade(sample,dark:dark,contrast:contrast,y:y)
            return Color(red:value.x,green:value.y,blue:value.z)
        }
        return [tint(top,y:0),tint(bottom,y:1)]
    }

    static let fallback = ArtworkColors(
        primary: Color(red: 0.16, green: 0.16, blue: 0.20),
        secondary: Color(red: 0.09, green: 0.09, blue: 0.12)
    )
}

enum ArtworkPalette {
    private static var cache: [String: ArtworkColors] = [:]

    @MainActor
    static func extract(from image: PlatformImage, cacheKey: String) -> ArtworkColors {
        if let cached = cache[cacheKey] {
            return cached
        }
        let colors = compute(from: image)
        if cache.count > 200 { cache.removeAll() }
        cache[cacheKey] = colors
        return colors
    }

    private static func compute(from image: PlatformImage) -> ArtworkColors {
        guard let cgImage = image.cgImageRef else { return .fallback }
        let size = 10
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * size
        let bitsPerComponent = 8
        var rawData = [UInt8](repeating: 0, count: size * size * bytesPerPixel)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: &rawData,
            width: size,
            height: size,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return .fallback }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var samples: [(h: CGFloat, s: CGFloat, b: CGFloat, weight: CGFloat)] = []
        var top=SIMD3<Double>(repeating:0), bottom=SIMD3<Double>(repeating:0)
        var topWeight=0.0,bottomWeight=0.0
        for y in 0..<size {
            for x in 0..<size {
                let offset = (y * size + x) * bytesPerPixel
                let r = CGFloat(rawData[offset]) / 255.0
                let g = CGFloat(rawData[offset + 1]) / 255.0
                let b_val = CGFloat(rawData[offset + 2]) / 255.0
                let a = CGFloat(rawData[offset + 3]) / 255.0
                guard a > 0.1 else { continue }
                let rgb=SIMD3(Double(r),Double(g),Double(b_val))
                let fraction=Double(y)/Double(size-1)
                let tw=Double(a)*(1-0.6*fraction),bw=Double(a)*(0.4+0.6*fraction)
                top += rgb*tw;bottom += rgb*bw
                topWeight += tw;bottomWeight += bw

                // Convert RGB to HSB
                let maxC = max(r, max(g, b_val))
                let minC = min(r, min(g, b_val))
                let delta = maxC - minC

                var h: CGFloat = 0
                let s: CGFloat = maxC == 0 ? 0 : delta / maxC
                let b: CGFloat = maxC

                if delta > 0.00001 {
                    if r == maxC {
                        h = (g - b_val) / delta
                    } else if g == maxC {
                        h = 2 + (b_val - r) / delta
                    } else {
                        h = 4 + (r - g) / delta
                    }
                    h /= 6.0
                    if h < 0 { h += 1.0 }
                }

                // Weight vivid mid-brightness pixels highest.
                let weight = s * (1 - abs(b - 0.55))
                samples.append((h, s, b, max(weight, 0.01)))
            }
        }
        guard !samples.isEmpty else { return .fallback }

        // Dominant hue = weighted circular mean.
        var sinSum: CGFloat = 0, cosSum: CGFloat = 0, weightSum: CGFloat = 0
        var satSum: CGFloat = 0, brightSum: CGFloat = 0
        for sample in samples {
            let angle = sample.h * 2 * .pi
            sinSum += sin(angle) * sample.weight
            cosSum += cos(angle) * sample.weight
            satSum += sample.s * sample.weight
            brightSum += sample.b * sample.weight
            weightSum += sample.weight
        }
        var hue = atan2(sinSum, cosSum) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let saturation = min(satSum / weightSum * 1.15, 0.72)
        let brightness = brightSum / weightSum

        let primary = Color(hue: hue, saturation: saturation,
                            brightness: min(max(brightness, 0.32), 0.5))
        let secondary = Color(hue: (hue + 0.06).truncatingRemainder(dividingBy: 1),
                              saturation: min(saturation * 1.1, 0.8),
                              brightness: min(max(brightness * 0.5, 0.12), 0.26))
        return ArtworkColors(primary:primary,secondary:secondary,
                             fluidTop:topWeight>0 ? top/topWeight:nil,
                             fluidBottom:bottomWeight>0 ? bottom/bottomWeight:nil)
    }
}

/// Scalar equivalent of the shader's color grade. Used only until the first
/// actual drawable displays, not as an alternative persistent background.
enum FluidFallbackGrade {
    static func grade(_ sample:SIMD3<Double>,dark:Bool,contrast:Bool,y:Double)->SIMD3<Double> {
        func smooth(_ a:Double,_ b:Double,_ x:Double)->Double {
            let t=min(1,max(0,(x-a)/(b-a)));return t*t*(3-2*t)
        }
        let peak=max(sample.x,sample.y,sample.z),chroma=peak-min(sample.x,sample.y,sample.z)
        let luma=sample.x*0.299+sample.y*0.587+sample.z*0.114
        let vivid=smooth(0.20,0.85,chroma)*smooth(0.45,0.93,peak)
        let saturation=1.08+(0.66-1.08)*vivid
        var c=(SIMD3<Double>(repeating:luma)+(sample-SIMD3<Double>(repeating:luma))*saturation)
        c=SIMD3(min(1,max(0,c.x)),min(1,max(0,c.y)),min(1,max(0,c.z)))*(dark ? 0.77 : 0.98)
        let highlight=max(c.x,c.y,c.z),knee=(dark ? 0.42 : 0.49)-(contrast ? 0.07 : 0)
        let shoulder=0.32-(contrast ? 0.06 : 0),excess=max(highlight-knee,0)
        let softened=min(highlight,knee)+excess/(1+excess/shoulder)
        let bottom=dark ? smooth(0.15,1,y)*0.14 : smooth(0.55,1,y)*0.05
        c *= softened/max(highlight,0.001)*(1-bottom-(contrast ? 0.10 : 0))
        return SIMD3(min(1,max(0.015,c.x)),min(1,max(0.015,c.y)),min(1,max(0.015,c.z)))
    }
}
