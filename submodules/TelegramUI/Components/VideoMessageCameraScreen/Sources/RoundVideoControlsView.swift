import Camera
import UIKit

struct RoundVideoFlash: Equatable {
    let warmth: Int
    let intensity: Int

    var brightness: CGFloat { CGFloat(self.intensity) / 100.0 }

    // exteraGram's FlashViews interpolates cool blue → white → warm yellow.
    var color: UIColor {
        let amount = CGFloat(self.warmth - 50) / 50.0
        let cool = max(0, -amount)
        let warm = max(0, amount)
        return UIColor(red: 1.0 - (115 * cool + warm) / 255.0,
                       green: 1.0 - (32 * cool + 17 * warm) / 255.0,
                       blue: 1.0 - 115 * warm / 255.0, alpha: self.brightness)
    }
}

/// Keep the original brightness through an interrupted fade back to it.
struct RoundVideoBrightness {
    private(set) var original: CGFloat?
    private var active = false

    mutating func target(flash: RoundVideoFlash?, current: CGFloat) -> CGFloat? {
        guard self.active != (flash != nil) else { return nil }
        self.active = flash != nil
        if let flash {
            if self.original == nil { self.original = current }
            return flash.brightness
        }
        return self.original
    }

    mutating func didFinish() {
        if !self.active { self.original = nil }
    }
}

final class RoundVideoZoomControl: UIView {
    let slider = UISlider()
    // System buttons crossfade every title change, leaving the number invisible during a zoom ramp.
    let resetButton = UIButton(type: .custom)
    var setScale: ((CGFloat) -> Void)?
    var reset: (() -> Void)?
    private var zoom: RoundVideoZoom?

    init(russian: Bool) {
        super.init(frame: .zero)
        self.isHidden = true
        self.backgroundColor = .secondarySystemBackground.withAlphaComponent(0.94)
        self.layer.cornerRadius = 22
        self.slider.accessibilityLabel = russian ? "Масштаб камеры" : "Camera zoom"
        self.slider.addTarget(self, action: #selector(self.sliderChanged), for: .valueChanged)
        self.addSubview(self.slider)
        self.resetButton.accessibilityLabel = russian ? "Сбросить масштаб" : "Reset zoom"
        self.resetButton.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        self.resetButton.titleLabel?.adjustsFontSizeToFitWidth = true
        self.resetButton.setTitleColor(.label, for: .normal)
        self.resetButton.addTarget(self, action: #selector(self.resetPressed), for: .touchUpInside)
        self.addSubview(self.resetButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.slider.frame = CGRect(x: 16, y: 0, width: max(0, self.bounds.width - 80), height: self.bounds.height)
        self.resetButton.frame = CGRect(x: self.bounds.width - 60, y: 0, width: 56, height: self.bounds.height)
    }

    // Leave the bottom row to flip/flash and keep the trailing column clear for view-once.
    // Above tall keyboards use the space beside the flash instead of covering the preview's centre.
    static func placement(preview: CGRect, panelTop: CGFloat, width: CGFloat, safeInsets: UIEdgeInsets) -> CGRect? {
        var left = safeInsets.left + 12
        var right = width - safeInsets.right - 12
        var y = preview.maxY + 12
        if y + 44 > panelTop - 58 {
            left = max(left, 130)
            y = panelTop - 50
        } else if y + 44 > panelTop - 156 {
            right -= 64
        }
        let length = min(232, right - left)
        guard length >= 164, y >= safeInsets.top + 4 else { return nil }
        let x = max(left, min(preview.midX - length * 0.5, right - length))
        return CGRect(x: floor(x), y: floor(y), width: length, height: 44)
    }

    func update(zoom: RoundVideoZoom?) {
        guard let zoom, zoom.canZoom else {
            self.isHidden = true
            self.slider.cancelTracking(with: nil)
            self.zoom = nil
            return
        }
        if self.zoom?.position != zoom.position { self.slider.cancelTracking(with: nil) }
        self.isHidden = false
        self.zoom = zoom
        if !self.slider.isTracking { self.slider.value = Float(zoom.progress) }
        self.display(scale: self.slider.isTracking ? zoom.scale(at: CGFloat(self.slider.value)) : zoom.scale)
    }

    private func display(scale: CGFloat) {
        let value = String(format: "%.1f×", Double(scale))
        guard self.resetButton.currentTitle != value else { return }
        self.resetButton.setTitle(value, for: .normal)
        self.resetButton.accessibilityValue = value
        self.slider.accessibilityValue = value
    }

    @objc private func sliderChanged() {
        guard let zoom = self.zoom else { return }
        let scale = zoom.scale(at: CGFloat(self.slider.value))
        self.display(scale: scale)
        self.setScale?(scale)
    }

    @objc private func resetPressed() {
        if self.zoom != nil { self.reset?() }
    }
}
