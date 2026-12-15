import Foundation
import UIKit
import AsyncDisplayKit
import SwiftSignalKit

enum NavigationSplitContainerScrollToTop {
    case master
    case detail
}

/// The width of the master pane. While the fold is active and runs vertically through the whole
/// container (iPhone Duo half-open in landscape), the split sits on the hinge's midline, so the
/// chat list and the chat each get one side of the fold. Otherwise use the saved width or a third.
public func splitMasterWidth(containerSize: CGSize, division: CGRect?) -> CGFloat {
    if let division, division.width < containerSize.width, division.minY <= 0.5, division.maxY >= containerSize.height - 0.5 {
        return floorToScreenPixels(division.midX)
    }
    let percent = UserDefaults.standard.integer(forKey: "sg.extera.tabletLeftFraction")
    if (25 ... 60).contains(percent), containerSize.width >= 680 {
        return min(containerSize.width - 360, max(320, floor(containerSize.width * CGFloat(percent) / 100)))
    }
    return min(max(320.0, floor(containerSize.width / 3.0)), floor(containerSize.width / 2.0))
}

final class NavigationSplitContainer: ASDisplayNode {
    private var theme: NavigationControllerTheme
    
    private let masterContainer: NavigationContainer
    private let detailContainer: NavigationContainer
    private let separator: ASDisplayNode
    private let grip = ASDisplayNode()
    private let gripMark = ASDisplayNode()
    private var dragOrigin: (width: CGFloat, percent: Int)?
    
    private(set) var masterControllers: [ViewController] = []
    private(set) var detailControllers: [ViewController] = []
    // The detail pane's last size and `isBesideBottomTabBar`.
    private var detailLayoutState: (size: CGSize, isBesideBottomTabBar: Bool)?
    
    var canHaveKeyboardFocus: Bool = false {
        didSet {
            self.masterContainer.canHaveKeyboardFocus = self.canHaveKeyboardFocus
            self.detailContainer.canHaveKeyboardFocus = self.canHaveKeyboardFocus
        }
    }
    
    var isInFocus: Bool = false {
        didSet {
            if self.isInFocus != oldValue {
                self.inFocusUpdated(isInFocus: self.isInFocus)
            }
        }
    }
    func inFocusUpdated(isInFocus: Bool) {
        self.masterContainer.isInFocus = isInFocus
        self.detailContainer.isInFocus = isInFocus
    }
    
    init(theme: NavigationControllerTheme, controllerRemoved: @escaping (ViewController) -> Void) {
        self.theme = theme
        
        self.masterContainer = NavigationContainer(isFlat: false, controllerRemoved: controllerRemoved)
        self.masterContainer.clipsToBounds = true
        
        self.detailContainer = NavigationContainer(isFlat: false, controllerRemoved: controllerRemoved)
        self.detailContainer.clipsToBounds = true
        
        self.separator = ASDisplayNode()
        self.separator.backgroundColor = theme.separatorColor
        
        super.init()
        
        self.addSubnode(self.masterContainer)
        self.addSubnode(self.detailContainer)
        self.addSubnode(self.separator)
        self.addSubnode(self.grip)
        self.grip.addSubnode(self.gripMark)
        self.gripMark.cornerRadius = 2
        self.gripMark.backgroundColor = theme.separatorColor
    }

    override func didLoad() {
        super.didLoad()
        self.grip.view.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizePanes(_:))))
    }

    @objc private func resizePanes(_ pan: UIPanGestureRecognizer) {
        let key = "sg.extera.tabletLeftFraction"
        let defaults = UserDefaults.standard
        let width = self.bounds.width
        if pan.state == .began {
            self.dragOrigin = (self.masterContainer.frame.width, defaults.integer(forKey: key))
        }
        guard let origin = self.dragOrigin else { return }
        let percent: Int
        switch pan.state {
        case .began, .changed, .ended:
            guard width > 680 else { return }
            let x = max(320, min(width - 360, origin.width + pan.translation(in: self.view).x))
            percent = max(25, min(60, Int((100 * x / width).rounded())))
            if pan.state == .ended { self.dragOrigin = nil }
        default:
            percent = origin.percent
            self.dragOrigin = nil
        }
        if percent != defaults.integer(forKey: key) {
            defaults.set(percent, forKey: key)
            NotificationCenter.default.post(name: Notification.Name("sg.tabletLayoutChanged"), object: nil)
        }
    }
    
    func hasNonReadyControllers() -> Bool {
        if self.masterContainer.hasNonReadyControllers() {
            return true
        }
        if self.detailContainer.hasNonReadyControllers() {
            return true
        }
        return false
    }
    
    func updateTheme(theme: NavigationControllerTheme) {
        self.separator.backgroundColor = theme.separatorColor
        self.gripMark.backgroundColor = theme.separatorColor
    }
    
    /// The master controllers highlight the chat the detail pane shows (`updateNavigationCustomData`);
    /// when the split goes away (the layout became compact, e.g. folding iPhone Duo) nothing else clears
    /// that highlight, so the container clears it before it is removed.
    func clearDetailSelection() {
        for controller in self.masterControllers {
            controller.updateNavigationCustomData(nil, progress: 0.0, transition: .immediate)
        }
    }

    func scrollToTopProxyFrames(layout: ContainerViewLayout) -> (master: CGRect, detail: CGRect) {
        let masterWidth = splitMasterWidth(containerSize: layout.size, division: layout.division)
        let detailWidth = layout.size.width - masterWidth
        let scrollToTopHeight = max(layout.statusBarHeight ?? layout.safeInsets.top, 1.0)
        
        return (
            master: CGRect(origin: CGPoint(), size: CGSize(width: masterWidth, height: scrollToTopHeight)),
            detail: CGRect(origin: CGPoint(x: masterWidth, y: 0.0), size: CGSize(width: detailWidth, height: scrollToTopHeight))
        )
    }

    func update(layout: ContainerViewLayout, masterControllers: [ViewController], detailControllers: [ViewController], detailsPlaceholderNode: NavigationDetailsPlaceholderNode?, transition: ContainedViewLayoutTransition) {
        let masterWidth = splitMasterWidth(containerSize: layout.size, division: layout.division)
        let detailWidth = layout.size.width - masterWidth
        
        transition.updateFrame(node: self.masterContainer, frame: CGRect(origin: CGPoint(), size: CGSize(width: masterWidth, height: layout.size.height)))
        transition.updateFrame(node: self.detailContainer, frame: CGRect(origin: CGPoint(x: masterWidth, y: 0.0), size: CGSize(width: detailWidth, height: layout.size.height)))
        transition.updateFrame(node: self.separator, frame: CGRect(origin: CGPoint(x: masterWidth, y: 0.0), size: CGSize(width: UIScreenPixel, height: layout.size.height)))
        self.grip.isHidden = layout.division != nil || layout.size.width <= 680
        transition.updateFrame(node: self.grip, frame: CGRect(x: masterWidth - 12, y: floor(layout.size.height / 2) - 36, width: 24, height: 72))
        self.gripMark.frame = CGRect(x: 10, y: 18, width: 4, height: 36)
        
        if let detailsPlaceholderNode {
            let needsTiling = layout.size.width > layout.size.height
            detailsPlaceholderNode.updateLayout(size: CGSize(width: detailWidth, height: layout.size.height), needsTiling: needsTiling, transition: transition)
            transition.updateFrame(node: detailsPlaceholderNode, frame: CGRect(origin: CGPoint(x: masterWidth, y: 0.0), size: CGSize(width: detailWidth, height: layout.size.height)))
        }
        
        // Each pane touches the screen edge on one side only; the split line
        // is not a screen edge, so it must not inherit that side's safe inset.
        var masterSafeInsets = layout.safeInsets
        masterSafeInsets.right = 0.0
        var detailSafeInsets = layout.safeInsets
        detailSafeInsets.left = 0.0
        let masterReserved = reservedAreaForPane(corners: layout.reservedCorners, division: layout.division, paneFrame: CGRect(x: 0.0, y: 0.0, width: masterWidth, height: layout.size.height), containerSize: layout.size)
        let detailReserved = reservedAreaForPane(corners: layout.reservedCorners, division: layout.division, paneFrame: CGRect(x: masterWidth, y: 0.0, width: detailWidth, height: layout.size.height), containerSize: layout.size)
        
        // The master pane is laid out first, so that its top controller reports its tab bar for the layout it now has.
        self.masterContainer.update(layout: ContainerViewLayout(size: CGSize(width: masterWidth, height: layout.size.height), metrics: layout.metrics, deviceMetrics: layout.deviceMetrics, intrinsicInsets: layout.intrinsicInsets, safeInsets: masterSafeInsets, reservedCorners: masterReserved.corners, division: masterReserved.division, additionalInsets: UIEdgeInsets(), statusBarHeight: layout.statusBarHeight, inputHeight: layout.inputHeight, inputHeightIsInteractivellyChanging: layout.inputHeightIsInteractivellyChanging, inVoiceOver: layout.inVoiceOver, presentedInFormSheet: layout.presentedInFormSheet), canBeClosed: false, controllers: masterControllers, transition: transition)
        let detailSize = CGSize(width: detailWidth, height: layout.size.height)
        let isBesideBottomTabBar = masterControllers.last?.showsBottomTabBar ?? false
        var detailTransition = transition
        // A master stack change applied without animation (a swipe back in the master pane, as it commits) would move
        // what in the detail lines up with the master's tab bar in one frame; with nothing else changed (the detail's
        // size and its stack, which an animated transition would animate a push or pop of), animate it.
        if case .immediate = transition, let detailLayoutState = self.detailLayoutState, detailLayoutState.size == detailSize, detailLayoutState.isBesideBottomTabBar != isBesideBottomTabBar, self.detailControllers.elementsEqual(detailControllers, by: ===) {
            detailTransition = .animated(duration: 0.3, curve: .easeInOut)
        }
        self.detailLayoutState = (detailSize, isBesideBottomTabBar)
        self.detailContainer.update(layout: ContainerViewLayout(size: detailSize, metrics: layout.metrics, deviceMetrics: layout.deviceMetrics, intrinsicInsets: layout.intrinsicInsets, safeInsets: detailSafeInsets, reservedCorners: detailReserved.corners, division: detailReserved.division, additionalInsets: layout.additionalInsets, statusBarHeight: layout.statusBarHeight, inputHeight: layout.inputHeight, inputHeightIsInteractivellyChanging: layout.inputHeightIsInteractivellyChanging, inVoiceOver: layout.inVoiceOver, presentedInFormSheet: layout.presentedInFormSheet, isBesideBottomTabBar: isBesideBottomTabBar), canBeClosed: true, controllers: detailControllers, transition: detailTransition)
        
        var controllersUpdated = false
        if self.detailControllers.last !== detailControllers.last {
            controllersUpdated = true
        } else if self.masterControllers.count != masterControllers.count {
            controllersUpdated = true
        } else {
            for i in 0 ..< masterControllers.count {
                if masterControllers[i] !== self.masterControllers[i] {
                    controllersUpdated = true
                    break
                }
            }
        }
        
        self.masterControllers = masterControllers
        self.detailControllers = detailControllers
        
        if controllersUpdated {
            let data = self.detailControllers.last?.customData
            for controller in self.masterControllers {
                controller.updateNavigationCustomData(data, progress: 1.0, transition: transition)
            }
        }
    }
}
