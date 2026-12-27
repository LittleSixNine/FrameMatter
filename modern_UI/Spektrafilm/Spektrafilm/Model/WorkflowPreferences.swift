import Foundation
import Observation

/// Only portable preferences belong here. Permissions and machine-specific paths stay local.
struct WorkflowOptions: Codable, Equatable, Sendable {
    struct Display: Codable, Equatable, Sendable {
        var density = 0
        var gray = 95
        var hud = true
        var exposureHUD = true
        var info = false
        var tooltips = true
        var keepZoom = false
        var keepCenter = false
        var reverseWheel = false
        var thumb = 110
        var remember = true
        var inspector = true
        var strip = true
    }
    struct Import: Codable, Equatable, Sendable {
        var recursive = false
        var warnDuplicate = true
        var selectNew = true
        var warnMissing = true
        var first = false
        var latestCover = false
        var order = 0
        var queue = FilmstripSort.fileName
        var seconds = 0
    }
    struct Edit: Codable, Equatable, Sendable {
        var simulate = false
        var film = FilmParams.default.filmStock
        var paper = ""
        var preset: UUID?
        var rememberPanel = true
        // nil keeps older installations' preferences without rewriting their projects.
        var mapCrop: Bool?
        var blue: Bool?
    }
    struct Output: Codable, Equatable, Sendable {
        var recipe: UUID?
        var location = 0
        var folder = "_prints"
        var conflict = ExistingFilePolicy.addSuffix
        var askConflict = false
        var reveal = false
        var stop = false
        var exif = true
        var date = true
        var gps = true
        var rights = true
    }
    var display = Display()
    var imports = Import()
    var editing = Edit()
    var output = Output(gps: false)
    var largePreviews = false
    var presetItems = PresetItem.style
    var syncItems = PresetItem.full.subtracting([.perspective, .lensCorrection, .rawInput])
    var shortcuts: [String: String] = [:]

    func validated() throws -> Self {
        guard (-1...1).contains(display.density), (0...255).contains(display.gray),
              [80,110,140].contains(display.thumb), [0,5,15,30].contains(imports.seconds),
              (0...2).contains(imports.order), (0...3).contains(output.location),
              Self.validFolder(output.folder), StockCatalog.shared.stock(editing.film)?.isFilm == true,
              editing.paper.isEmpty || (StockCatalog.shared.stock(editing.paper)?.isPaper == true &&
                StockCatalog.shared.canPrint(film: editing.film, on: editing.paper)),
              EditorShortcut.valid(shortcuts) else { throw CocoaError(.fileReadCorruptFile) }
        return self
    }

    static func validFolder(_ text: String) -> Bool {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name != "." && name != ".." && !name.contains("/") &&
            !name.contains(":") && !name.contains("\0") && name.utf8.count <= 255
    }
}

@MainActor @Observable
final class WorkflowPreferences {
    static let shared = WorkflowPreferences()
    static let key = "workflow.preferences.v1"
    let defaults: UserDefaults
    var value: WorkflowOptions {
        didSet {
            guard oldValue != value, let data = try? JSONEncoder().encode(value) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let stored = try? JSONDecoder().decode(WorkflowOptions.self, from: data) {
            value = stored
        } else {
            var initial = WorkflowOptions()
            if let raw = defaults.stringArray(forKey: Session.uiKey + "sync.items") {
                initial.syncItems = Set(raw.compactMap(PresetItem.init(rawValue:)))
            }
            value = initial
        }
    }
}

extension WorkflowOptions.Edit {
    @MainActor func seed(for url: URL, presets: [DevelopPreset]) -> Sidecar {
        var photo = Sidecar.newPhoto
        let stocks = StockCatalog.shared
        photo.params.simulateCapture = simulate
        if let stock = stocks.stock(film), stock.isFilm {
            photo.params.filmStock = film
            if !paper.isEmpty, stocks.canPrint(film: film, on: paper) {
                photo.params.printStock = paper
            } else if film != FilmParams.default.filmStock, let target = stock.targetPrint {
                photo.params.printStock = target
            }
            if stock.isPositive { photo.params.scanFilm = true }
        }
        if let preset, let selected = presets.first(where: { $0.id == preset }) {
            photo = selected.applied(to: photo, perspectiveAllowed: !HalfFramePair.isPair(url),
                                     rawAllowed: ImageDecoder.rawExtensions.contains(url.pathExtension.lowercased()))
            photo.state = .stale
        } else if film != FilmParams.default.filmStock || !paper.isEmpty {
            photo.state = .stale
        }
        if let stock = stocks.stock(photo.params.filmStock) {
            if stock.isPositive {
                photo.params.scanFilm = true
            } else if !stocks.canPrint(film: stock.id, on: photo.params.printStock),
                      let target = stock.targetPrint {
                photo.params.printStock = target
            }
        }
        photo.params.cropScaleOverride = mapCrop
        photo.params.blueOverride = blue
        return photo
    }
}
