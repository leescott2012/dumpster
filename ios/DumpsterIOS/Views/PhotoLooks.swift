import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - Looks (photo filters)
//
// Lightroom-style sliders on top of Core Image, plus a reader for Lightroom preset files (.xmp).
// Nothing here is Adobe's: the built-in looks are our own recipes, and imported presets are the
// user's own files. Curves, HSL colour and colour grading in an imported preset are skipped.

struct LookSettings: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    var name = "Original"
    var exposure = 0.0      // stops, -5...5
    var contrast = 0.0      // the rest: -100...100
    var highlights = 0.0
    var shadows = 0.0
    var whites = 0.0
    var blacks = 0.0
    var temperature = 0.0   // warm (+) / cool (-)
    var tint = 0.0          // magenta (+) / green (-)
    var vibrance = 0.0
    var saturation = 0.0
    var clarity = 0.0
    var fade = 0.0          // 0...100, lifts the darkest tones
    var vignette = 0.0      // 0...100, darkens the corners
    var grain = 0.0         // 0...100
    var mono = false

    var isNeutral: Bool {
        var plain = self
        plain.id = ""; plain.name = ""
        var blank = LookSettings()
        blank.id = ""; blank.name = ""
        return plain == blank
    }
}

enum LookEngine {
    /// Work in the picture's own (gamma) colour space, like a photo editor: contrast and tone
    /// curves then behave the way people expect instead of crushing the shadows.
    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    /// `strength` 0...1 blends every slider toward neutral (how much of the look to apply).
    static func apply(_ look: LookSettings, strength: Double = 1, to input: CIImage) -> CIImage {
        let k = strength
        let extent = input.extent
        var img = input

        if look.exposure != 0 {
            let f = CIFilter.exposureAdjust()
            f.inputImage = img
            f.ev = Float(look.exposure * k)
            img = f.outputImage ?? img
        }
        if look.temperature != 0 || look.tint != 0 {
            let f = CIFilter.temperatureAndTint()
            f.inputImage = img
            f.neutral = CIVector(x: 6500 + look.temperature * k * 35, y: look.tint * k * 0.8)
            f.targetNeutral = CIVector(x: 6500, y: 0)
            img = f.outputImage ?? img
        }
        if look.highlights < 0 || look.shadows != 0 {
            let f = CIFilter.highlightShadowAdjust()
            f.inputImage = img
            f.highlightAmount = Float(1 + min(0, look.highlights * k) / 100)
            f.shadowAmount = Float(look.shadows * k / 100 * 0.8)
            img = f.outputImage ?? img
        }
        if look.whites != 0 || look.blacks != 0 || look.fade != 0 || look.highlights > 0 {
            let f = CIFilter.toneCurve()
            f.inputImage = img
            let lift = max(0, look.blacks * k * 0.0010 + look.fade * k * 0.0015)
            f.point0 = CGPoint(x: 0, y: lift)
            f.point1 = CGPoint(x: 0.25, y: 0.25 + min(0, look.blacks * k) * 0.0006)
            f.point2 = CGPoint(x: 0.5, y: 0.5)
            f.point3 = CGPoint(x: 0.75, y: min(0.98, 0.75 + look.whites * k * 0.0008 + max(0, look.highlights * k) * 0.0005))
            f.point4 = CGPoint(x: 1, y: 1)
            img = f.outputImage ?? img
        }
        if look.contrast != 0 || look.saturation != 0 || look.mono {
            let f = CIFilter.colorControls()
            f.inputImage = img
            f.contrast = Float(1 + look.contrast * k / 100 * 0.5)
            f.saturation = look.mono ? 0 : Float(max(0, 1 + look.saturation * k / 100))
            img = f.outputImage ?? img
        }
        if look.vibrance != 0 && !look.mono {
            let f = CIFilter.vibrance()
            f.inputImage = img
            f.amount = Float(look.vibrance * k / 100)
            img = f.outputImage ?? img
        }
        if look.clarity > 0 {
            let f = CIFilter.unsharpMask()
            f.inputImage = img
            f.radius = Float(max(extent.width, extent.height) * 0.012)
            f.intensity = Float(look.clarity * k / 100 * 0.9)
            img = f.outputImage ?? img
        } else if look.clarity < 0 {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = img
            blur.radius = Float(max(extent.width, extent.height) * 0.004)
            let mix = CIFilter.dissolveTransition()
            mix.inputImage = img
            mix.targetImage = blur.outputImage?.cropped(to: extent)
            mix.time = Float(min(1, abs(look.clarity) * k / 100 * 0.7))
            img = mix.outputImage ?? img
        }
        if look.vignette > 0 {
            let f = CIFilter.vignette()
            f.inputImage = img
            f.intensity = Float(look.vignette * k / 100 * 1.4)
            f.radius = Float(max(extent.width, extent.height) * 0.9 / 100 * 1.8)
            img = f.outputImage ?? img
        }
        if look.grain > 0, let noise = CIFilter.randomGenerator().outputImage {
            // Grain the same size relative to the picture, whether it's a preview or the full photo.
            let size = max(1, max(extent.width, extent.height) / 1000)
            let gray = CIFilter.colorMatrix()
            gray.inputImage = noise.transformed(by: CGAffineTransform(scaleX: size, y: size))
            gray.rVector = CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0)
            gray.gVector = CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0)
            gray.bVector = CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0)
            gray.aVector = CIVector(x: 0, y: 0, z: 0, w: look.grain * k / 100 * 0.5)
            if let grainLayer = gray.outputImage?.cropped(to: extent) {
                let blend = CIFilter.softLightBlendMode()
                blend.inputImage = grainLayer
                blend.backgroundImage = img
                img = blend.outputImage ?? img
            }
        }
        return img.cropped(to: extent)
    }

    static func render(_ look: LookSettings, strength: Double, input: CIImage) -> CGImage? {
        context.createCGImage(apply(look, strength: strength, to: input), from: input.extent)
    }
}

// MARK: - Built-in looks (our own recipes)

enum LookPresets {
    private static func make(_ name: String, _ edit: (inout LookSettings) -> Void) -> LookSettings {
        var s = LookSettings()
        s.id = "builtin-" + name
        s.name = name
        edit(&s)
        return s
    }

    static let all: [LookSettings] = [
        make("Clean") { $0.exposure = 0.1; $0.contrast = 8; $0.vibrance = 15; $0.shadows = 10 },
        make("Warm Glow") { $0.temperature = 25; $0.tint = 5; $0.exposure = 0.15; $0.highlights = -15; $0.vibrance = 12; $0.fade = 6 },
        make("Golden Hour") { $0.temperature = 38; $0.tint = 8; $0.exposure = 0.2; $0.highlights = -25; $0.shadows = 18; $0.vibrance = 20; $0.vignette = 10 },
        make("Cool Blue") { $0.temperature = -22; $0.tint = -4; $0.contrast = 10; $0.saturation = -6; $0.shadows = 8 },
        make("Film") { $0.contrast = -8; $0.fade = 14; $0.temperature = 8; $0.saturation = -10; $0.grain = 22; $0.vignette = 18; $0.highlights = -12 },
        make("Fade") { $0.fade = 22; $0.contrast = -12; $0.saturation = -18; $0.blacks = 25 },
        make("Vivid") { $0.contrast = 14; $0.vibrance = 35; $0.saturation = 12; $0.clarity = 18 },
        make("Moody") { $0.exposure = -0.25; $0.contrast = 18; $0.shadows = -10; $0.saturation = -12; $0.temperature = -6; $0.vignette = 35; $0.highlights = -20 },
        make("Soft") { $0.clarity = -25; $0.exposure = 0.2; $0.contrast = -6; $0.highlights = -10; $0.vibrance = 8 },
        make("Noir") { $0.mono = true; $0.contrast = 30; $0.clarity = 25; $0.vignette = 30; $0.grain = 20 },
    ]
}

// MARK: - Lightroom preset files (.xmp)

enum LookXMP {
    /// nil when the file has none of the settings we understand.
    static func parse(_ data: Data, fallbackName: String) -> LookSettings? {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() else { return nil }
        var s = LookSettings()
        s.name = reader.name ?? fallbackName
        var found = 0
        func number(_ keys: String...) -> Double? {
            for k in keys { if let t = reader.values[k], let d = Double(t.replacingOccurrences(of: "+", with: "")) { found += 1; return d } }
            return nil
        }
        s.exposure = number("Exposure2012", "Exposure") ?? 0
        s.contrast = number("Contrast2012", "Contrast") ?? 0
        s.highlights = number("Highlights2012", "Highlights") ?? 0
        s.shadows = number("Shadows2012", "Shadows") ?? 0
        s.whites = number("Whites2012", "Whites") ?? 0
        s.blacks = number("Blacks2012", "Blacks") ?? 0
        s.temperature = number("IncrementalTemperature") ?? 0
        s.tint = number("IncrementalTint") ?? 0
        s.vibrance = number("Vibrance") ?? 0
        s.saturation = number("Saturation") ?? 0
        s.clarity = number("Clarity2012", "Clarity") ?? 0
        s.vignette = -(number("PostCropVignetteAmount") ?? 0)   // Lightroom: negative darkens
        s.grain = number("GrainAmount") ?? 0
        s.vignette = max(0, s.vignette)
        if let g = reader.values["ConvertToGrayscale"]?.lowercased(), g == "true" { s.mono = true; found += 1 }
        return found > 0 ? s : nil
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var values: [String: String] = [:]
        var name: String?
        private var stack: [String] = []
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            stack.append(element)
            text = ""
            for (key, value) in attributes where key.hasPrefix("crs:") { values[String(key.dropFirst(4))] = value }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if element.hasPrefix("crs:"), !trimmed.isEmpty { values[String(element.dropFirst(4))] = trimmed }
            if element == "rdf:li", stack.contains("crs:Name"), name == nil, !trimmed.isEmpty { name = trimmed }
            _ = stack.popLast()
            text = ""
        }
    }
}
