import CoreGraphics

extension CGSize {
    /// The same shape, its longer side at most `longest`.
    nonisolated func fitting(_ longest: CGFloat) -> CGSize {
        let scale = min(1, longest / max(width, height, 1))
        return CGSize(width: width * scale, height: height * scale)
    }
}
