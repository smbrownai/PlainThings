import CoreText
import Observation
#if os(macOS)
import AppKit
typealias PlatformEditorFont = NSFont
#else
import UIKit
typealias PlatformEditorFont = UIFont
#endif

struct EditorFontChoice: Hashable, Identifiable, Sendable {
    let rawValue: String
    let title: String
    var id: String { rawValue }

    static let jetBrainsMono = Self(rawValue: "JetBrainsMono-Regular", title: "JetBrains Mono")
    static let sourceCodePro = Self(rawValue: "SourceCodePro-Regular", title: "Source Code Pro")
    static let bundled = [jetBrainsMono, sourceCodePro]
    #if os(iOS)
    static let system = Self(rawValue: "System Mono", title: "System Mono")
    #endif

    @MainActor static var choices: [Self] { EditorFontCatalog.shared.choices }

    @MainActor static func matching(_ identifier: String) -> Self? {
        // Earlier iPad builds saved family titles. Mac builds saved PostScript names.
        return choices.first { $0.rawValue == identifier } ??
            choices.first { $0.title == identifier }
    }

    @MainActor static func saved(_ identifier: String?) -> Self {
        guard let identifier else { return .jetBrainsMono }
        return matching(identifier) ?? .jetBrainsMono
    }
}

@MainActor @Observable private final class EditorFontCatalog {
    static let shared = EditorFontCatalog()
    private(set) var choices = discover()

    func refresh() {
        let updated = Self.discover()
        if choices != updated { choices = updated }
    }

    private static func discover() -> [EditorFontChoice] {
        var choices = EditorFontChoice.bundled
        #if os(iOS)
        choices.append(.system)
        #endif
        let reserved = Set(choices.map { $0.title.lowercased() })
        let collection = CTFontCollectionCreateFromAvailableFonts(nil)
        guard let faces = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor]
        else { return choices }

        // Pick one upright, normal-weight face per family, including user-installed fonts.
        var families: [String: (choice: EditorFontChoice, score: Double)] = [:]
        for face in faces {
            guard let attributes = CTFontDescriptorCopyAttribute(face, kCTFontTraitsAttribute) as? [CFString: NSNumber],
                  let flags = attributes[kCTFontSymbolicTrait]?.uint32Value,
                  CTFontSymbolicTraits(rawValue: flags).contains(.traitMonoSpace),
                  let family = CTFontDescriptorCopyAttribute(face, kCTFontFamilyNameAttribute) as? String,
                  let name = CTFontDescriptorCopyAttribute(face, kCTFontNameAttribute) as? String,
                  !family.hasPrefix("."), !name.hasPrefix("."), !reserved.contains(family.lowercased()),
                  PlatformEditorFont(name: name, size: 14) != nil else { continue }
            let weight = abs(attributes[kCTFontWeightTrait]?.doubleValue ?? 0)
            let width = abs(attributes[kCTFontWidthTrait]?.doubleValue ?? 0)
            let italic = CTFontSymbolicTraits(rawValue: flags).contains(.traitItalic)
            let score = weight + width + (italic ? 3 : 0)
            let key = family.lowercased()
            if let current = families[key], current.score <= score { continue }
            families[key] = (EditorFontChoice(rawValue: name, title: family), score)
        }
        return choices + families.values.map(\.choice).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}

@MainActor enum EditorFont {
    static let postScriptName = EditorFontChoice.jetBrainsMono.rawValue
    static func refresh() { EditorFontCatalog.shared.refresh() }

    #if os(macOS)
    static var resourceURL: URL? { resourceURL(for: .jetBrainsMono) }
    static func resourceURL(for choice: EditorFontChoice) -> URL? {
        guard EditorFontChoice.bundled.contains(choice) else { return nil }
        return Bundle.main.url(forResource: choice.rawValue, withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.module.url(forResource: choice.rawValue, withExtension: "ttf", subdirectory: "Fonts")
    }
    private static let registered: Void = {
        for choice in EditorFontChoice.bundled {
            if let url = resourceURL(for: choice) { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
        }
    }()
    static func isAvailable(_ choice: EditorFontChoice) -> Bool {
        _ = registered
        return NSFont(name: choice.rawValue, size: 14) != nil
    }
    #endif

    static func font(size: CGFloat, choice: EditorFontChoice = .jetBrainsMono,
                     lookup: (String, CGFloat) -> PlatformEditorFont? = { PlatformEditorFont(name: $0, size: $1) }) -> PlatformEditorFont {
        #if os(macOS)
        _ = registered
        #else
        if choice == .system { return .monospacedSystemFont(ofSize: size, weight: .regular) }
        #endif
        return lookup(choice.rawValue, size) ?? lookup(postScriptName, size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
