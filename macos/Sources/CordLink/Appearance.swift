import SwiftUI
import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum AppearanceMode: String, Codable, CaseIterable, Identifiable {
    case light, dark, custom
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .light: return "sun.max"
        case .dark: return "moon"
        case .custom: return "paintpalette"
        }
    }
}
enum BackdropMode: String, Codable, CaseIterable, Identifiable {
    case gradient, wallpaper
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}
enum GradientDirection: String, Codable, CaseIterable, Identifiable {
    case diagonal, vertical, horizontal, reverse
    var id: String { rawValue }
    var title: String {
        switch self {
        case .diagonal: return "Diagonal"
        case .vertical: return "Vertical"
        case .horizontal: return "Horizontal"
        case .reverse: return "Reverse diagonal"
        }
    }
    var points: (UnitPoint, UnitPoint) {
        switch self {
        case .diagonal: return (.topLeading, .bottomTrailing)
        case .vertical: return (.top, .bottom)
        case .horizontal: return (.leading, .trailing)
        case .reverse: return (.bottomLeading, .topTrailing)
        }
    }
}
struct RGB: Codable, Equatable {
    var r: Double
    var g: Double
    var b: Double
    var color: Color { Color(red: r, green: g, blue: b) }
    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = min(max(r,0),1); self.g = min(max(g,0),1); self.b = min(max(b,0),1)
    }
    init(_ color: Color) {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.gray
        self.init(Double(c.redComponent),Double(c.greenComponent),Double(c.blueComponent))
    }
}
struct GradientPreset: Identifiable {
    let name: String
    let colors: [RGB]
    let dark: Bool
    var id: String { name }
    static let all = [
        GradientPreset(name:"Glacier", colors:[RGB(0.84,0.92,0.97),RGB(0.64,0.79,0.88),RGB(0.90,0.94,0.99)], dark:false),
        GradientPreset(name:"Midnight", colors:[RGB(0.06,0.10,0.19),RGB(0.15,0.18,0.32),RGB(0.24,0.13,0.32)], dark:true),
        GradientPreset(name:"Alpine", colors:[RGB(0.75,0.88,0.82),RGB(0.40,0.70,0.65),RGB(0.85,0.93,0.84)], dark:false),
        GradientPreset(name:"Dusk", colors:[RGB(0.18,0.13,0.32),RGB(0.48,0.24,0.39),RGB(0.86,0.49,0.38)], dark:true),
        GradientPreset(name:"Quartz", colors:[RGB(0.96,0.92,0.93),RGB(0.84,0.81,0.94),RGB(0.92,0.96,0.98)], dark:false)
    ]
}
struct AppearanceSettings: Codable, Equatable {
    var mode: AppearanceMode = .light
    var backdrop: BackdropMode = .gradient
    var colors: [RGB] = GradientPreset.all[0].colors
    var direction: GradientDirection = .diagonal
    var darkTextBackground = false
    // Applied to the background, not to the glass. Clear material stays clear.
    var contrast: Double = 0.35
    var hasWallpaper = false
    var wallpaperName = ""
    var scheme: ColorScheme {
        switch mode {
        case .light: return .light
        case .dark: return .dark
        case .custom: return darkTextBackground ? .dark : .light
        }
    }
    var gradientColors: [Color] {
        switch mode {
        case .light: return [Color(white:0.98),Color(white:0.82),Color(white:0.96)]
        case .dark: return [Color(white:0.075),Color(white:0.22),Color(white:0.065)]
        case .custom: return colors.map(\.color)
        }
    }
    var readability: Color { scheme == .dark ? .black : .white }
    var contrastOpacity: Double { mode == .custom ? min(max(contrast,0.15),0.82) : 0 }
    func normalized() -> AppearanceSettings {
        var copy = self
        if copy.colors.count != 3 { copy.colors = GradientPreset.all[0].colors }
        copy.colors = copy.colors.map { RGB($0.r,$0.g,$0.b) }
        copy.contrast = min(max(copy.contrast,0.15),0.82)
        return copy
    }
}

enum WallpaperStore {
    static func directory() throws -> URL {
        let base = try FileManager.default.url(for:.applicationSupportDirectory, in:.userDomainMask, appropriateFor:nil, create:true)
        let dir = base.appendingPathComponent("Cord Link",isDirectory:true).appendingPathComponent("Appearance",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        return dir
    }
    static func url() throws -> URL { try directory().appendingPathComponent("wallpaper.jpg") }
    // Downsample and correct EXIF orientation once, off the UI thread. A single
    // bounded private copy avoids external-path dependencies and repeated decode.
    static func importImage(_ sourceURL: URL) throws -> URL {
        let resource = try sourceURL.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard resource.isRegularFile == true, (resource.fileSize ?? Int.max) <= 100 * 1024 * 1024 else {
            throw CordError(message:"Choose an image smaller than 100 MB.")
        }
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, [kCGImageSourceShouldCache:false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[
                  kCGImageSourceCreateThumbnailFromImageAlways:true,
                  kCGImageSourceCreateThumbnailWithTransform:true,
                  kCGImageSourceThumbnailMaxPixelSize:2560,
                  kCGImageSourceShouldCacheImmediately:true
              ] as CFDictionary) else {
            throw CordError(message:"This image could not be decoded. Try JPEG, PNG or HEIC.")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData,UTType.jpeg.identifier as CFString,1,nil) else {
            throw CordError(message:"Could not create wallpaper.")
        }
        CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CordError(message:"Could not save wallpaper.") }
        let target = try url()
        try (data as Data).write(to:target,options:.atomic)
        return target
    }
}

@MainActor final class AppearanceModel: ObservableObject {
    private let key = "cordlink.appearance.v1"
    @Published var settings: AppearanceSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data,forKey:key) }
        }
    }
    @Published private(set) var wallpaper: NSImage?
    @Published private(set) var importing = false
    @Published var errorMessage: String?
    init() {
        if let data = UserDefaults.standard.data(forKey:key),
           let stored = try? JSONDecoder().decode(AppearanceSettings.self,from:data) {
            settings = stored.normalized()
        } else { settings = AppearanceSettings() }
        if settings.hasWallpaper {
            // Already downsampled and cached locally. Decode only once.
            if let url = try? WallpaperStore.url(), let image = NSImage(contentsOf:url) {
                wallpaper=image
            } else {
                settings.hasWallpaper=false; settings.backdrop = .gradient
            }
        }
    }
    func apply(_ preset: GradientPreset) {
        settings.colors = preset.colors
        settings.darkTextBackground = preset.dark
        settings.mode = .custom
        settings.backdrop = .gradient
    }
    func selectWallpaper() {
        guard !importing else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a Cord Link wallpaper"
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories=false
        panel.canChooseFiles=true
        panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing=true
        Task {
            defer { importing=false }
            do {
                let stored = try await Task.detached(priority:.utility) {
                    try WallpaperStore.importImage(url)
                }.value
                guard let decoded = NSImage(contentsOf:stored) else {throw CordError(message:"Could not open saved wallpaper.")}
                wallpaper=decoded
                settings.hasWallpaper=true
                settings.wallpaperName=url.lastPathComponent
                settings.mode = .custom
                settings.backdrop = .wallpaper
            } catch { errorMessage=error.localizedDescription }
        }
    }
    func removeWallpaper() {
        guard !importing else {return}
        do {
            let url=try WallpaperStore.url()
            if FileManager.default.fileExists(atPath:url.path) {try FileManager.default.removeItem(at:url)}
            wallpaper=nil; settings.hasWallpaper=false; settings.wallpaperName=""
            settings.backdrop = .gradient
        } catch { errorMessage=error.localizedDescription }
    }
    func resetCustom() {
        let retainedMode = settings.mode
        let hasWallpaper=settings.hasWallpaper, name=settings.wallpaperName
        settings=AppearanceSettings()
        settings.mode=retainedMode
        settings.hasWallpaper=hasWallpaper; settings.wallpaperName=name
    }
}

struct AppearanceBackdrop: View {
    let settings: AppearanceSettings
    let wallpaper: NSImage?
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                let direction = settings.mode == .custom ? settings.direction.points : GradientDirection.diagonal.points
                LinearGradient(colors:settings.gradientColors,startPoint:direction.0,endPoint:direction.1)
                if settings.mode == .custom, settings.backdrop == .wallpaper, let wallpaper {
                    Image(nsImage:wallpaper).resizable().scaledToFill()
                        .frame(width:proxy.size.width,height:proxy.size.height).clipped()
                        .accessibilityHidden(true)
                }
                if settings.mode == .custom {
                    settings.readability.opacity(settings.contrastOpacity)
                }
            }
            .clipped()
            .frame(width:proxy.size.width,height:proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

struct CordGlassButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glass(.clear)).buttonBorderShape(.capsule)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}
extension View { func cordGlassButton() -> some View { modifier(CordGlassButton()) } }
struct CordGlassGroup<Content:View>: View {
    let content: Content
    init(@ViewBuilder content:()->Content){self.content=content()}
    var body: some View {
        if #available(macOS 26.0, *) { GlassEffectContainer(spacing:8){content} }
        else { content }
    }
}
struct AppearanceCard: View {
    let mode: AppearanceMode
    let selected: Bool
    let settings: AppearanceSettings
    let wallpaper: NSImage?
    let action: ()->Void
    private var sample: AppearanceSettings {
        var s=settings; s.mode=mode; return s
    }
    var body: some View {
        Button(action:action) {
            VStack(spacing:9) {
                ZStack(alignment:.topTrailing) {
                    RoundedRectangle(cornerRadius:13).fill(.primary.opacity(0.06))
                    AppearanceBackdrop(settings:sample,wallpaper:wallpaper).clipShape(RoundedRectangle(cornerRadius:13))
                    VStack(alignment:.leading,spacing:7) {
                        HStack(spacing:5) {
                            ForEach(0..<3,id:\.self){_ in Circle().fill(sample.scheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.3)).frame(width:4,height:4)}
                            Spacer()
                        }
                        HStack(spacing:6) {
                            ForEach(0..<2,id:\.self){_ in
                                VStack(alignment:.leading,spacing:5){
                                    Capsule().fill(.primary.opacity(0.58)).frame(width:24,height:3)
                                    Capsule().fill(.primary.opacity(0.27)).frame(width:35,height:3)
                                    Capsule().fill(.primary.opacity(0.22)).frame(width:28,height:3)
                                }.padding(8).frame(maxWidth:.infinity,alignment:.leading).cordGlass(radius:8)
                            }
                        }
                    }.padding(10).environment(\.colorScheme,sample.scheme)
                    if selected {Image(systemName:"checkmark.circle.fill").font(.system(size:16,weight:.medium)).padding(6).foregroundStyle(.primary).environment(\.colorScheme,sample.scheme)}
                }
                .frame(height:82)
                .overlay {RoundedRectangle(cornerRadius:13).strokeBorder(selected ? Color.primary.opacity(0.75) : Color.primary.opacity(0.12),lineWidth:selected ? 2:1)}
                Label(mode.title,systemImage:mode.symbol).font(.system(size:12,weight:selected ? .semibold:.regular))
            }.frame(maxWidth:.infinity)
        }.buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityLabel("\(mode.title) theme")
    }
}

struct AppearanceSettingsView: View {
    @ObservedObject var model: AppearanceModel
    @Environment(\.dismiss) private var dismiss
    private func colorBinding(_ index:Int)->Binding<Color> {
        Binding(get:{model.settings.colors[index].color},set:{model.settings.colors[index]=RGB($0)})
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(alignment:.center){
                VStack(alignment:.leading,spacing:3) {
                    Text("Appearance").font(.system(size:25,weight:.semibold))
                    Text("Make Cord Link yours.").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done"){dismiss()}.cordGlassButton().keyboardShortcut(.defaultAction)
            }
            CordGlassGroup {
                HStack(spacing:12) {
                    ForEach(AppearanceMode.allCases){mode in
                        AppearanceCard(mode:mode,selected:model.settings.mode==mode,settings:model.settings,wallpaper:model.wallpaper){ model.settings.mode=mode }
                    }
                }
            }
            if model.settings.mode == .custom {
                VStack(alignment:.leading,spacing:15) {
                    HStack {
                        Text("Background").font(.headline)
                        Spacer()
                        OpticalSegments(options:BackdropMode.allCases.map{($0,$0.title)},label:"Background",selection:$model.settings.backdrop).frame(width:200)
                    }
                    if model.settings.backdrop == .gradient {
                        HStack(spacing:10) {
                            ForEach(GradientPreset.all){preset in
                                Button {model.apply(preset)} label:{
                                    VStack(spacing:5) {
                                        RoundedRectangle(cornerRadius:9).fill(LinearGradient(colors:preset.colors.map(\.color),startPoint:.topLeading,endPoint:.bottomTrailing))
                                            .frame(height:42).overlay {RoundedRectangle(cornerRadius:9).strokeBorder(.primary.opacity(0.15))}
                                        Text(preset.name).font(.caption2)
                                    }.frame(maxWidth:.infinity)
                                }.buttonStyle(.plain).help("Use \(preset.name) gradient")
                            }
                        }
                        HStack(spacing:15) {
                            ForEach(0..<3,id:\.self){i in
                                ColorPicker("Color \(i+1)",selection:colorBinding(i),supportsOpacity:false)
                            }
                            Spacer()
                            Picker("Direction",selection:$model.settings.direction) {
                                ForEach(GradientDirection.allCases){Text($0.title).tag($0)}
                            }.frame(maxWidth:180)
                        }
                    } else {
                        HStack(spacing:12) {
                            ZStack {
                                RoundedRectangle(cornerRadius:9).fill(.quaternary)
                                if let wallpaper=model.wallpaper {
                                    Image(nsImage:wallpaper).resizable().scaledToFill().frame(width:96,height:60).clipped().clipShape(RoundedRectangle(cornerRadius:9))
                                } else {Image(systemName:"photo").font(.title2).foregroundStyle(.secondary)}
                            }.frame(width:96,height:60)
                            VStack(alignment:.leading,spacing:4) {
                                Text(model.settings.hasWallpaper ? model.settings.wallpaperName : "No wallpaper selected").lineLimit(1).font(.subheadline)
                                Text("JPEG, PNG, HEIC and other image files").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.importing {ProgressView().controlSize(.small)}
                            Button(model.settings.hasWallpaper ? "Replace…" : "Choose…"){model.selectWallpaper()}.cordGlassButton().disabled(model.importing)
                            if model.settings.hasWallpaper {
                                Button {model.removeWallpaper()} label:{Image(systemName:"trash")}.cordGlassButton().help("Remove wallpaper").disabled(model.importing)
                            }
                        }
                    }
                    Divider()
                    HStack{
                        Text("Text appearance")
                        Spacer()
                        OpticalSegments(options:[(false,"Dark text"),(true,"Light text")],label:"Text appearance",selection:$model.settings.darkTextBackground).frame(width:202)
                    }
                    HStack {
                        Text("Background dimming").help("Keeps text readable without tinting Liquid Glass")
                        OpticalSlider(value:$model.settings.contrast,range:0.15...0.82,label:"Background dimming")
                        Text("\(Int(model.settings.contrast*100))%").font(.caption.monospacedDigit()).frame(width:36)
                    }
                    HStack {
                        Text("Background color never tints the glass.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset custom settings"){model.resetCustom()}.cordGlassButton()
                    }
                }.padding(16).cordGlass(radius:18)
            }
            if let error=model.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack(spacing:6){
                Image(systemName:"sparkles")
                Text("Native clear Liquid Glass follows system accessibility settings.")
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width:570)
        .background { AppearanceBackdrop(settings:model.settings,wallpaper:model.wallpaper).opacity(0.80).ignoresSafeArea() }
        .preferredColorScheme(model.settings.scheme)
    }
}
