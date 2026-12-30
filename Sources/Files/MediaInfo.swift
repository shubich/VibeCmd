import AVFoundation
import ImageIO
import UniformTypeIdentifiers

public struct MediaInfo: Sendable {
    public let title: String
    public private(set) var resolution: String?
    public private(set) var camera: String?
    public private(set) var lens: String?
    public private(set) var exposure: String?
    public private(set) var captured: String?
    public private(set) var duration: String?
    public private(set) var frameRate: String?
    public private(set) var videoCodec: String?
    public private(set) var audioCodec: String?

    public static func read(_ url: URL) async throws -> MediaInfo? {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .image) { return try photo(url) }
        if type.conforms(to: .movie) { return try await video(url) }
        return nil
    }

    private static func clean(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func cameraName(make: String?, model: String?) -> String? {
        guard let model = clean(model) else { return clean(make) }
        guard let make = clean(make), !model.localizedCaseInsensitiveContains(make) else { return model }
        return "\(make) \(model)"
    }

    private static func photo(_ url: URL) throws -> MediaInfo {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { throw CocoaError(.fileReadCorruptFile) }
        var info = MediaInfo(title: "Фото")
        if let w = properties[kCGImagePropertyPixelWidth as String] as? Int,
           let h = properties[kCGImagePropertyPixelHeight as String] as? Int {
            let orientation = properties[kCGImagePropertyOrientation as String] as? Int ?? 1
            info.resolution = (5...8).contains(orientation) ? "\(h) × \(w)" : "\(w) × \(h)"
        }
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        info.camera = cameraName(make: tiff?[kCGImagePropertyTIFFMake as String] as? String,
                                 model: tiff?[kCGImagePropertyTIFFModel as String] as? String)
        if let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            info.lens = clean(exif[kCGImagePropertyExifLensModel as String] as? String)
            info.captured = clean(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String)
            var settings: [String] = []
            if let mm = exif[kCGImagePropertyExifFocalLength as String] as? Double, mm > 0 {
                settings.append("\(mm.formatted(.number.precision(.fractionLength(0...1)))) мм")
            }
            if let aperture = exif[kCGImagePropertyExifFNumber as String] as? Double, aperture > 0 {
                settings.append("ƒ/\(aperture.formatted(.number.precision(.fractionLength(0...1))))")
            }
            if let seconds = exif[kCGImagePropertyExifExposureTime as String] as? Double, seconds > 0 {
                settings.append(seconds < 0.25 ? "1/\((1 / seconds).rounded().formatted()) с" : "\(seconds.formatted()) с")
            }
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first, iso > 0 {
                settings.append("ISO \(iso)")
            }
            info.exposure = clean(settings.joined(separator: " · "))
        }
        return info
    }

    private static func video(_ url: URL) async throws -> MediaInfo? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        var info = MediaInfo(title: "Видео")
        let (size, transform, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let frame = CGRect(origin: .zero, size: size).applying(transform)
        if frame.width > 0, frame.height > 0 {
            info.resolution = "\(Int(frame.width.rounded())) × \(Int(frame.height.rounded()))"
        }
        if fps > 0 { info.frameRate = "\(fps.formatted(.number.precision(.fractionLength(0...2)))) кадр/с" }
        let seconds = try await asset.load(.duration).seconds
        if seconds.isFinite, seconds > 0 {
            info.duration = Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
        }
        info.videoCodec = try await codec(track)
        if let audio = try await asset.loadTracks(withMediaType: .audio).first {
            info.audioCodec = try await codec(audio)
        }
        let metadata = try await asset.load(.commonMetadata)
        func text(_ key: AVMetadataKey) async throws -> String? {
            try await metadata.first { $0.commonKey == key }?.load(.stringValue)
        }
        info.camera = try await cameraName(make: text(.commonKeyMake), model: text(.commonKeyModel))
        return info
    }

    private static func codec(_ track: AVAssetTrack) async throws -> String? {
        guard let format = try await track.load(.formatDescriptions).first else { return nil }
        var code = CMFormatDescriptionGetMediaSubType(format).bigEndian
        let tag = withUnsafeBytes(of: &code) { String(bytes: $0, encoding: .ascii) }
        guard let name = clean(tag), name.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        switch name {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC (H.265)"
        case "av01": return "AV1"
        case "vp09": return "VP9"
        case "apcn": return "ProRes 422"
        case "apch": return "ProRes 422 HQ"
        case "ap4h": return "ProRes 4444"
        case "aac", "mp4a": return "AAC"
        case "alac": return "Apple Lossless"
        case "lpcm": return "PCM"
        case ".mp3": return "MP3"
        default: return name
        }
    }
}
