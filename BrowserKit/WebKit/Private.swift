import Foundation

extension NSObject {
    /// A private method as the C function it is, or nil when this OS has none by that name: an
    /// update that renames one turns that feature off instead of crashing every page.
    func privateMethod<Function>(_ name: String, as _: Function.Type) -> (Function, Selector)? {
        let selector = NSSelectorFromString(name)
        guard responds(to: selector) else {
            NSLog("WebKit has no \(name) on \(type(of: self)); left off")
            return nil
        }
        return (unsafeBitCast(method(for: selector), to: Function.self), selector)
    }
}
