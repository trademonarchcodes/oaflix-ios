import SwiftUI
import UIKit

/// Decorates the real SwiftUI control without replacing or synthesizing its action.
/// A picker or system dialog can still be presented over the current view.
struct SpotlightAnchor: UIViewRepresentable {
    let active: Bool
    let completed: Bool
    let title: String
    let instruction: String
    var skip: (() -> Void)? = nil
    var mandatory = false
    let close: () -> Void

    func makeUIView(context: Context) -> AnchorView { AnchorView() }
    func updateUIView(_ view: AnchorView, context: Context) {
        view.configure(active: active, completed: completed, title: title, instruction: instruction, mandatory: mandatory, skip: skip, close: close)
    }
    static func dismantleUIView(_ uiView: AnchorView, coordinator: ()) { uiView.removeOverlay() }

    final class AnchorView: UIView {
        private var overlay: SpotlightOverlay?
        private var active = false
        private var completed = false
        private var title = ""
        private var instruction = ""
        private var close: () -> Void = {}
        private var mandatory = false
        private var skip: (() -> Void)?
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false; backgroundColor = .clear }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        func configure(active: Bool, completed: Bool, title: String, instruction: String, mandatory: Bool, skip: (() -> Void)?, close: @escaping () -> Void) {
            self.active = active; self.completed = completed; self.title = title; self.instruction = instruction; self.close = close; self.mandatory = mandatory; self.skip = skip
            refreshOverlay()
        }
        override func didMoveToWindow() { super.didMoveToWindow(); refreshOverlay() }
        override func layoutSubviews() { super.layoutSubviews(); refreshOverlay() }
        func removeOverlay() { overlay?.removeFromSuperview(); overlay = nil }
        private func refreshOverlay() {
            guard active, let window, !bounds.isEmpty else { removeOverlay(); return }
            // Attach to the current hosting controller, not the entire application window:
            // UIKit's modal controllers (file importers, permission prompts) remain usable.
            var responder: UIResponder? = self
            while let item = responder, !(item is UIViewController) { responder = item.next }
            guard var controller = responder as? UIViewController else {return}
            while let parent=controller.parent {controller=parent}
            guard let host=controller.view,host.window===window else{return}
            if overlay?.superview !== host {
                removeOverlay()
                let new = SpotlightOverlay(frame: host.bounds)
                new.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                host.addSubview(new)
                overlay = new
            }
            overlay?.update(anchor: self, title: title, instruction: instruction, completed: completed, mandatory: mandatory, skip: skip, close: close)
        }
    }
}

private final class SpotlightOverlay: UIView {
    private weak var anchor: UIView?
    private var hole = CGRect.zero
    private var done = false
    private var close: () -> Void = {}
    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let panel = UIStackView()
    private let heading = UILabel()
    private let message = UILabel()
    private let button = UIButton(type: .system)
    private let skipButton = UIButton(type: .system)
    private var geometryLink:CADisplayLink?
    private var skip: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        dim.fillRule = .evenOdd
        dim.fillColor = UIColor.black.withAlphaComponent(0.85).cgColor
        layer.addSublayer(dim)
        border.fillColor = UIColor.clear.cgColor
        border.strokeColor = UIColor(accent).cgColor
        border.lineWidth = 2
        layer.addSublayer(border)
        panel.axis = .vertical; panel.spacing = 10
        panel.backgroundColor = UIColor(white: 0.11, alpha: 1)
        panel.layer.cornerRadius = 16; panel.layer.borderWidth = 1; panel.layer.borderColor = UIColor(accent).cgColor
        panel.isLayoutMarginsRelativeArrangement = true
        panel.layoutMargins = UIEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        heading.font = .preferredFont(forTextStyle: .headline); heading.textColor = UIColor(accent); heading.numberOfLines = 0
        message.font = .preferredFont(forTextStyle: .body); message.textColor = .white; message.numberOfLines = 0
        button.tintColor = UIColor(accent); button.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        button.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        skipButton.setTitle("Skip walkthrough", for: .normal)
        skipButton.tintColor = .lightGray
        skipButton.addTarget(self, action: #selector(skipTapped), for: .touchUpInside)
        [heading, message, button, skipButton].forEach { panel.addArrangedSubview($0) }
        addSubview(panel)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        geometryLink?.invalidate();geometryLink=nil
        if window != nil {
            let link=CADisplayLink(target:self,selector:#selector(refreshGeometry))
            link.preferredFramesPerSecond=30
            link.add(to:.main,forMode:.common)
            geometryLink=link
        }
    }
    @objc private func refreshGeometry(){setNeedsLayout()}
    @objc private func closeTapped() { close() }
    @objc private func skipTapped() { skip?() }
    func update(anchor: UIView, title: String, instruction: String, completed: Bool, mandatory: Bool, skip: (() -> Void)?, close: @escaping () -> Void) {
        self.anchor = anchor; self.done = completed; self.close = close; self.skip = skip
        heading.text = title
        message.text = completed ? "Action completed. Continue when you're ready." : instruction
        button.setTitle(completed ? "Continue" : "Stop practice", for: .normal)
        button.isHidden = !completed && (mandatory || skip != nil)
        skipButton.isHidden = skip == nil
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let target = anchor.map { view -> CGRect in
            var rect=view.convert(view.bounds,to:self).intersection(bounds)
            var ancestor=view.superview
            while let parent=ancestor {
                if parent.isHidden || parent.alpha<0.01 {return .zero}
                if parent.clipsToBounds {rect=rect.intersection(parent.convert(parent.bounds,to:self))}
                ancestor=parent.superview
            }
            return rect
        } ?? .zero
        hole = target.isNull || target.isEmpty ? .zero : target
        let path = UIBezierPath(rect: bounds)
        if !hole.isEmpty { path.append(UIBezierPath(rect: hole)) }
        dim.frame = bounds; dim.path = path.cgPath
        border.frame = bounds; border.path = hole.isEmpty ? nil : UIBezierPath(roundedRect: hole, cornerRadius: 8).cgPath
        let safe = bounds.inset(by: safeAreaInsets).insetBy(dx: 16, dy: 12)
        let width = max(1, min(safe.width, 420))
        let size = panel.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let height = min(max(size.height, 92), safe.height)
        let below = hole.maxY + 12
        let above = hole.minY - height - 12
        var x=safe.midX-width/2
        let y:CGFloat
        if hole.isEmpty {y=safe.midY-height/2}
        else if below+height<=safe.maxY {y=below}
        else if above>=safe.minY {y=above}
        else if hole.maxX+12+width<=safe.maxX {x=hole.maxX+12;y=safe.midY-height/2}
        else if hole.minX-12-width>=safe.minX {x=hole.minX-12-width;y=safe.midY-height/2}
        else {y=safe.maxY-height}
        panel.frame=CGRect(x:x,y:max(safe.minY,y),width:width,height:height)
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard bounds.contains(point) else { return nil }
        if panel.frame.contains(point) { return panel.hitTest(convert(point, to: panel), with: event) ?? panel }
        if !done && (hole.isEmpty || hole.contains(point)) { return nil }
        return self
    }
}
