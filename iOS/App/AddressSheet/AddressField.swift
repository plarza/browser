import SwiftUI
import UIKit

/// The address sheet's field: a real UITextField, focused from the start
/// with everything selected. As the last character typed lengthens what's
/// there, the rest of the most frecent site stands after the cursor,
/// highlighted; Return or the arrow goes there, a tap takes it in, typing on
/// types over it and Delete takes it away.
///
/// The rest is drawn beside the text and never put in it: the keyboard is
/// another process, and changing the text under it loses a letter typed at
/// the same moment.
struct AddressField: UIViewRepresentable {
    /// What it holds to begin with, selected.
    let address: String
    /// What was actually typed.
    @Binding var typed: String
    /// The whole of what to fill in, if any.
    let fill: String?
    let go: (String) -> Void

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.text = address
        // The system's hint is too faint on glass over a page.
        field.attributedPlaceholder = NSAttributedString(string: Look.placeholder, attributes: [.foregroundColor: UIColor.label.withAlphaComponent(0.7)])
        field.font = .preferredFont(forTextStyle: .title3)
        field.adjustsFontForContentSizeCategory = true
        field.keyboardType = .webSearch
        field.returnKeyType = .go
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.inlinePredictionType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.enablesReturnKeyAutomatically = true
        field.clearButtonMode = .whileEditing
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        return field
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.field = self
        context.coordinator.complete(field)
    }

    final class Field: UITextField {
        private let rest = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            rest.isHidden = true
            rest.isUserInteractionEnabled = false
            rest.lineBreakMode = .byTruncatingTail
            addSubview(rest)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        /// What stands after the cursor.
        var completion = "" {
            didSet {
                guard completion != oldValue else { return }
                rest.isHidden = completion.isEmpty
                rest.text = completion
                setNeedsLayout()
                layoutIfNeeded()
            }
        }

        /// Takes the keyboard as soon as it is on screen.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { becomeFirstResponder() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !rest.isHidden else { return }
            rest.font = font
            rest.textColor = textColor
            rest.backgroundColor = tintColor.withAlphaComponent(0.25)
            let end = caretRect(for: endOfDocument), room = textRect(forBounds: bounds).maxX - end.maxX
            // No room for it to say anything: the text has filled the field.
            let size = rest.intrinsicContentSize
            rest.frame = CGRect(x: end.midX, y: end.minY, width: max(0, min(size.width, room)), height: end.height)
        }

        /// A tap on what's filled in takes it in, as a tap on a selection
        /// puts it away.
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            accept()
            super.touchesEnded(touches, with: event)
        }

        func accept() {
            guard !completion.isEmpty else { return }
            let filled = (text ?? "") + completion
            completion = ""
            text = filled
            sendActions(for: .editingChanged)
        }

        override func deleteBackward() {
            // The first Delete takes away what was filled in, as it would a selection.
            if completion.isEmpty { super.deleteBackward() } else { completion = "" }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var field: AddressField
        /// The last change added to the end of what's typed: only then is
        /// the rest filled in.
        private var grew = false

        init(_ field: AddressField) {
            self.field = field
        }

        func textFieldDidBeginEditing(_ text: UITextField) {
            // Once the field has settled: focusing puts the cursor at the
            // end, over any selection made before.
            Task { text.selectAll(nil) }
        }

        func textField(_ text: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            let length = (text.text ?? "").utf16.count
            grew = !string.isEmpty && range.location + range.length == length
            // What stood there was for the text before this. If it still
            // fits, it stays, a letter shorter, so it never blinks.
            if let text = text as? Field {
                let left = text.completion
                text.completion = grew && left.lowercased().hasPrefix(string.lowercased()) ? String(left.dropFirst(string.count)) : ""
            }
            return true
        }

        func textFieldShouldClear(_ text: UITextField) -> Bool {
            grew = false
            (text as? Field)?.completion = ""
            return true
        }

        @objc func changed(_ text: UITextField) {
            // Mid-composition (an input method's marked text) isn't typed yet.
            guard text.markedTextRange == nil else { return }
            field.typed = text.text ?? ""
        }

        func textFieldDidChangeSelection(_ text: UITextField) {
            // The cursor moved into what's typed: nothing stands after its end any more.
            guard let text = text as? Field, !text.completion.isEmpty, let selected = text.selectedTextRange else { return }
            if text.compare(selected.end, to: text.endOfDocument) != .orderedSame { text.completion = "" }
        }

        func complete(_ text: Field) {
            let typed = field.typed
            guard text.text == typed else { return }
            guard grew, !typed.isEmpty, text.markedTextRange == nil,
                  let fill = field.fill, fill.count > typed.count, fill.lowercased().hasPrefix(typed.lowercased())
            else { return text.completion = "" }
            text.completion = String(fill.dropFirst(typed.count))
        }

        func textFieldShouldReturn(_ text: UITextField) -> Bool {
            field.go((text.text ?? "") + ((text as? Field)?.completion ?? ""))
            return false
        }
    }
}
