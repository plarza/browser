import BrowserKit
import SwiftUI

extension SearchEngine {
    /// Its picture, from the app's `engines` folder; read once.
    var picture: Image? { SearchEngine.pictures[name] }

    private static let pictures: [String: Image] = Dictionary(uniqueKeysWithValues: all.compactMap { engine in
        guard let file = Bundle.main.url(forResource: engine.icon, withExtension: nil, subdirectory: "engines") else { return nil }
        #if os(macOS)
        return NSImage(contentsOf: file).map { (engine.name, Image(nsImage: $0)) }
        #else
        return (file.pathExtension == "svg" ? vector(file) : UIImage(contentsOfFile: file.path)).map { (engine.name, Image(uiImage: $0)) }
        #endif
    })

    #if os(iOS)
    /// UIKit reads an SVG only out of an asset catalog. A loose file goes
    /// through CoreSVG, the framework the catalogs' own SVGs are drawn with.
    private static func vector(_ file: URL) -> UIImage? {
        typealias Open = @convention(c) (CFData, CFDictionary?) -> Unmanaged<AnyObject>?
        typealias Make = @convention(c) (AnyObject, Selector, AnyObject) -> UIImage?
        let make = NSSelectorFromString("_imageWithCGSVGDocument:")
        guard let data = try? Data(contentsOf: file),
              let framework = dlopen("/System/Library/PrivateFrameworks/CoreSVG.framework/CoreSVG", RTLD_NOW),
              let open = dlsym(framework, "CGSVGDocumentCreateFromData"),
              let method = class_getClassMethod(UIImage.self, make),
              let document = unsafeBitCast(open, to: Open.self)(data as CFData, nil)?.takeRetainedValue()
        else { return nil }
        guard let drawing = unsafeBitCast(method_getImplementation(method), to: Make.self)(UIImage.self, make, document),
              drawing.size.width > 0, drawing.size.height > 0 else { return nil }
        // Drawn once into a bitmap, as large as the icon ever shows.
        let scale = 48 / max(drawing.size.width, drawing.size.height)
        let size = CGSize(width: drawing.size.width * scale, height: drawing.size.height * scale)
        return UIGraphicsImageRenderer(size: size).image { _ in drawing.draw(in: CGRect(origin: .zero, size: size)) }
    }
    #endif
}
