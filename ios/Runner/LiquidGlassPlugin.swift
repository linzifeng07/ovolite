import Flutter
import UIKit

/// Native Apple iOS 26 Liquid Glass plugin for ovolite.
///
/// Exposes four genuine UIKit PlatformViews backed by iOS 26's real
/// `UIGlassEffect`, `UIGlassContainerEffect`, `UICornerConfiguration`,
/// `UIButton.Configuration.glass()`, and native `UISegmentedControl`, with
/// graceful native `UIBlurEffect` fallbacks on iOS < 26.
final class LiquidGlassPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let infoChannel = FlutterMethodChannel(
      name: "ovolite/liquid_glass_info",
      binaryMessenger: registrar.messenger()
    )
    let instance = LiquidGlassPlugin()
    registrar.addMethodCallDelegate(instance, channel: infoChannel)

    registrar.register(
      LiquidGlassSurfaceFactory(messenger: registrar.messenger()),
      withId: "ovolite/liquid_glass_surface"
    )
    registrar.register(
      IosGlassDockFactory(messenger: registrar.messenger()),
      withId: "ovolite/ios26_glass_dock"
    )
    registrar.register(
      IosGlassSegmentedFactory(messenger: registrar.messenger()),
      withId: "ovolite/ios26_glass_segmented"
    )
    registrar.register(
      IosGlassButtonFactory(messenger: registrar.messenger()),
      withId: "ovolite/ios26_glass_button"
    )
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "capabilities":
      if #available(iOS 26.0, *) {
        result(["isIos26LiquidGlass": true])
      } else {
        result(["isIos26LiquidGlass": false])
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

private func colorFromArgb(_ argb: Int) -> UIColor {
  let a = CGFloat((argb >> 24) & 0xFF) / 255.0
  let r = CGFloat((argb >> 16) & 0xFF) / 255.0
  let g = CGFloat((argb >> 8) & 0xFF) / 255.0
  let b = CGFloat(argb & 0xFF) / 255.0
  return UIColor(red: r, green: g, blue: b, alpha: a)
}

// MARK: - 1. Native UIGlassEffect Optical Surface ("ovolite/liquid_glass_surface")

final class LiquidGlassSurfaceFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    LiquidGlassSurfaceView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }
}

final class LiquidGlassSurfaceView: NSObject, FlutterPlatformView {
  private let container: UIView
  private let effectView: UIVisualEffectView
  private let channel: FlutterMethodChannel

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    self.container = UIView(frame: frame)
    self.container.backgroundColor = .clear
    self.container.isOpaque = false
    self.container.clipsToBounds = false
    self.container.isUserInteractionEnabled = false

    self.effectView = UIVisualEffectView(frame: container.bounds)
    self.effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    self.effectView.isUserInteractionEnabled = false
    self.container.addSubview(self.effectView)

    self.channel = FlutterMethodChannel(
      name: "ovolite/liquid_glass_surface_\(viewId)",
      binaryMessenger: messenger
    )

    super.init()

    apply(args: args ?? [:])
    self.channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "update", let params = call.arguments as? [String: Any] {
        self.apply(args: params)
        result(true)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func view() -> UIView {
    container
  }

  private func apply(args: [String: Any]) {
    let isDark = (args["isDark"] as? Bool) ?? false
    let isCapsule = (args["isCapsule"] as? Bool) ?? false
    let cornerRadius = (args["cornerRadius"] as? NSNumber)?.doubleValue ?? 24.0
    let styleName = (args["style"] as? String) ?? "regular"
    let interactive = (args["interactive"] as? Bool) ?? false
    let tintArgb = (args["tintColorArgb"] as? NSNumber)?.intValue

    let uiStyle: UIUserInterfaceStyle = isDark ? .dark : .light
    container.overrideUserInterfaceStyle = uiStyle
    effectView.overrideUserInterfaceStyle = uiStyle

    if #available(iOS 26.0, *) {
      let glassStyle: UIGlassEffect.Style = (styleName == "clear") ? .clear : .regular
      let effect = UIGlassEffect(style: glassStyle)
      effect.isInteractive = interactive
      if let tintArgb = tintArgb {
        effect.tintColor = colorFromArgb(tintArgb)
      }
      effectView.effect = effect
      effectView.clipsToBounds = false
      if isCapsule {
        effectView.cornerConfiguration = .capsule()
      } else {
        effectView.cornerConfiguration = .uniformCorners(radius: .fixed(cornerRadius))
      }
    } else {
      let blurStyle: UIBlurEffect.Style = isDark
        ? .systemChromeMaterialDark
        : .systemChromeMaterialLight
      effectView.effect = UIBlurEffect(style: blurStyle)
      effectView.clipsToBounds = true
      effectView.layer.cornerCurve = .continuous
      effectView.layer.cornerRadius = isCapsule
        ? max(16.0, min(container.bounds.height, container.bounds.width) / 2.0)
        : CGFloat(cornerRadius)
      if let tintArgb = tintArgb {
        effectView.contentView.backgroundColor = colorFromArgb(tintArgb)
      } else {
        effectView.contentView.backgroundColor = .clear
      }
    }
  }
}

// MARK: - 2. Native iOS 26 Liquid Glass Floating Dock + Companion '+' Orb ("ovolite/ios26_glass_dock")

final class IosGlassDockFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    IosGlassDockView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }
}

private final class GlassDockRootView: UIView {
  var onLayout: (() -> Void)?

  override func layoutSubviews() {
    super.layoutSubviews()
    onLayout?()
  }
}

final class IosGlassDockView: NSObject, FlutterPlatformView {
  private struct TabSpec {
    let title: String
    let symbol: String
    let selectedSymbol: String
  }

  private let tabs: [TabSpec] = [
    TabSpec(title: "表情库", symbol: "square.grid.2x2", selectedSymbol: "square.grid.2x2.fill"),
    TabSpec(title: "最近", symbol: "clock", selectedSymbol: "clock.fill"),
    TabSpec(title: "设置", symbol: "gearshape", selectedSymbol: "gearshape.fill"),
  ]

  private let rootView: GlassDockRootView
  private let hostContentView: UIView
  private let glassHostView: UIVisualEffectView?
  private let dockPillView: UIVisualEffectView
  private let selectionLensView: UIVisualEffectView
  private let selectionLightTintView: UIView
  private let tabStackView: UIStackView
  private var tabButtons: [UIControl] = []
  private var tabIcons: [UIImageView] = []
  private var tabLabels: [UILabel] = []
  private let addButton: UIButton
  private let channel: FlutterMethodChannel

  private var selectedIndex: Int = 0
  private var showAddButton: Bool = true
  private var isDark: Bool = false
  private var isScrubbing: Bool = false
  private var scrubIndex: Int = 0
  private let selectionHaptic = UISelectionFeedbackGenerator()
  private let impactHaptic = UIImpactFeedbackGenerator(style: .light)

  private var dockTrailingToAdd: NSLayoutConstraint!
  private var dockTrailingToEdge: NSLayoutConstraint!

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    self.rootView = GlassDockRootView(frame: frame)
    self.rootView.backgroundColor = .clear
    self.rootView.isOpaque = false
    self.rootView.clipsToBounds = false

    if #available(iOS 26.0, *) {
      let containerEffect = UIGlassContainerEffect()
      containerEffect.spacing = 12.0
      let host = UIVisualEffectView(effect: containerEffect)
      host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      host.frame = rootView.bounds
      host.clipsToBounds = false
      rootView.addSubview(host)
      self.glassHostView = host
      self.hostContentView = host.contentView
    } else {
      self.glassHostView = nil
      self.hostContentView = rootView
    }

    self.dockPillView = UIVisualEffectView(effect: nil)
    self.dockPillView.translatesAutoresizingMaskIntoConstraints = false
    self.selectionLensView = UIVisualEffectView(effect: nil)
    self.selectionLensView.isUserInteractionEnabled = false
    self.selectionLightTintView = UIView()
    self.selectionLightTintView.isUserInteractionEnabled = false
    self.selectionLightTintView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    self.selectionLightTintView.layer.cornerCurve = .continuous
    self.selectionLensView.contentView.addSubview(self.selectionLightTintView)

    self.tabStackView = UIStackView()
    self.tabStackView.axis = .horizontal
    self.tabStackView.distribution = .fillEqually
    self.tabStackView.alignment = .fill
    self.tabStackView.translatesAutoresizingMaskIntoConstraints = false

    self.addButton = UIButton(type: .system)
    self.addButton.translatesAutoresizingMaskIntoConstraints = false

    self.channel = FlutterMethodChannel(
      name: "ovolite/ios26_glass_dock_\(viewId)",
      binaryMessenger: messenger
    )

    super.init()

    setupHierarchy()
    apply(args: args ?? [:], animated: false)

    self.rootView.onLayout = { [weak self] in
      self?.layoutSelectionLens(animated: false)
    }

    self.channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "update", let params = call.arguments as? [String: Any] {
        self.apply(args: params, animated: true)
        result(true)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func view() -> UIView {
    rootView
  }

  private func setupHierarchy() {
    hostContentView.addSubview(dockPillView)
    hostContentView.addSubview(addButton)

    dockPillView.contentView.addSubview(selectionLensView)
    dockPillView.contentView.addSubview(tabStackView)

    for (index, spec) in tabs.enumerated() {
      let itemControl = UIControl()
      itemControl.tag = index
      itemControl.backgroundColor = .clear
      itemControl.addTarget(self, action: #selector(handleTabTap(_:)), for: .touchUpInside)

      let iconView = UIImageView()
      iconView.contentMode = .scaleAspectFit
      iconView.translatesAutoresizingMaskIntoConstraints = false

      let label = UILabel()
      label.text = spec.title
      label.font = UIFont.systemFont(ofSize: 10.5, weight: .semibold)
      label.textAlignment = .center
      label.translatesAutoresizingMaskIntoConstraints = false

      let vStack = UIStackView(arrangedSubviews: [iconView, label])
      vStack.axis = .vertical
      vStack.alignment = .center
      vStack.spacing = 2
      vStack.isUserInteractionEnabled = false
      vStack.translatesAutoresizingMaskIntoConstraints = false

      itemControl.addSubview(vStack)
      NSLayoutConstraint.activate([
        vStack.centerXAnchor.constraint(equalTo: itemControl.centerXAnchor),
        vStack.centerYAnchor.constraint(equalTo: itemControl.centerYAnchor),
        iconView.heightAnchor.constraint(equalToConstant: 21),
        iconView.widthAnchor.constraint(equalToConstant: 24),
      ])

      tabButtons.append(itemControl)
      tabIcons.append(iconView)
      tabLabels.append(label)
      tabStackView.addArrangedSubview(itemControl)
    }

    let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDockPan(_:)))
    pan.cancelsTouchesInView = false
    dockPillView.addGestureRecognizer(pan)

    addButton.addTarget(self, action: #selector(handleAddTap), for: .touchUpInside)

    dockTrailingToAdd = dockPillView.trailingAnchor.constraint(
      equalTo: addButton.leadingAnchor,
      constant: -12
    )
    dockTrailingToEdge = dockPillView.trailingAnchor.constraint(
      equalTo: hostContentView.trailingAnchor
    )

    NSLayoutConstraint.activate([
      dockPillView.leadingAnchor.constraint(equalTo: hostContentView.leadingAnchor),
      dockPillView.centerYAnchor.constraint(equalTo: hostContentView.centerYAnchor),
      dockPillView.heightAnchor.constraint(equalToConstant: 60),

      tabStackView.leadingAnchor.constraint(equalTo: dockPillView.contentView.leadingAnchor, constant: 6),
      tabStackView.trailingAnchor.constraint(equalTo: dockPillView.contentView.trailingAnchor, constant: -6),
      tabStackView.topAnchor.constraint(equalTo: dockPillView.contentView.topAnchor, constant: 4),
      tabStackView.bottomAnchor.constraint(equalTo: dockPillView.contentView.bottomAnchor, constant: -4),

      addButton.trailingAnchor.constraint(equalTo: hostContentView.trailingAnchor),
      addButton.centerYAnchor.constraint(equalTo: hostContentView.centerYAnchor),
      addButton.widthAnchor.constraint(equalToConstant: 60),
      addButton.heightAnchor.constraint(equalToConstant: 60),
    ])

    dockTrailingToAdd.isActive = true
  }

  private func apply(args: [String: Any], animated: Bool) {
    let nextSelected = (args["selectedIndex"] as? NSNumber)?.intValue ?? selectedIndex
    let nextShowAdd = (args["showAddButton"] as? Bool) ?? showAddButton
    let nextDark = (args["isDark"] as? Bool) ?? isDark

    let clampedIndex = max(0, min(tabs.count - 1, nextSelected))
    selectedIndex = clampedIndex
    showAddButton = nextShowAdd
    isDark = nextDark

    let uiStyle: UIUserInterfaceStyle = isDark ? .dark : .light
    rootView.overrideUserInterfaceStyle = uiStyle
    glassHostView?.overrideUserInterfaceStyle = uiStyle
    dockPillView.overrideUserInterfaceStyle = uiStyle
    selectionLensView.overrideUserInterfaceStyle = uiStyle
    addButton.overrideUserInterfaceStyle = uiStyle

    configureGlassAppearances()
    updateTabVisuals(activeIndex: selectedIndex)
    updateAddButtonVisibility(animated: animated)
    layoutSelectionLens(animated: animated)
  }

  private func configureGlassAppearances() {
    let primaryColor: UIColor = isDark
      ? UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1.0)
      : UIColor(red: 0.11, green: 0.10, blue: 0.09, alpha: 1.0)

    if #available(iOS 26.0, *) {
      let dockGlass = UIGlassEffect(style: .regular)
      dockGlass.isInteractive = true
      dockPillView.effect = dockGlass
      dockPillView.cornerConfiguration = .capsule()
      dockPillView.clipsToBounds = false

      // Subtle inner capsule lens that refracts and illuminates the active tab
      let lensGlass = UIGlassEffect(style: .clear)
      lensGlass.isInteractive = true
      lensGlass.tintColor = isDark
        ? UIColor.white.withAlphaComponent(0.16)
        : UIColor.clear
      selectionLensView.effect = lensGlass
      selectionLensView.cornerConfiguration = .capsule()
      selectionLensView.clipsToBounds = false
      selectionLensView.backgroundColor = .clear
      selectionLightTintView.isHidden = isDark
      selectionLightTintView.backgroundColor = UIColor(red: 0.14, green: 0.12, blue: 0.10, alpha: 0.085)

      var config = UIButton.Configuration.glass()
      let symbolConfig = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
      config.image = UIImage(systemName: "plus", withConfiguration: symbolConfig)
      config.baseForegroundColor = primaryColor
      config.cornerStyle = .capsule
      addButton.configuration = config
      addButton.cornerConfiguration = .capsule()
    } else {
      let blurStyle: UIBlurEffect.Style = isDark
        ? .systemChromeMaterialDark
        : .systemChromeMaterialLight
      dockPillView.effect = UIBlurEffect(style: blurStyle)
      dockPillView.clipsToBounds = true
      dockPillView.layer.cornerCurve = .continuous
      dockPillView.layer.cornerRadius = 30

      selectionLensView.effect = nil
      selectionLensView.backgroundColor = .clear
      selectionLightTintView.isHidden = false
      selectionLightTintView.backgroundColor = isDark
        ? UIColor.white.withAlphaComponent(0.16)
        : UIColor.black.withAlphaComponent(0.09)
      selectionLensView.layer.cornerRadius = 26
      selectionLensView.clipsToBounds = true

      if #available(iOS 15.0, *) {
        var config = UIButton.Configuration.tinted()
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
        config.image = UIImage(systemName: "plus", withConfiguration: symbolConfig)
        config.baseForegroundColor = primaryColor
        config.baseBackgroundColor = isDark
          ? UIColor.white.withAlphaComponent(0.16)
          : UIColor.black.withAlphaComponent(0.09)
        config.cornerStyle = .capsule
        addButton.configuration = config
      }
    }
  }

  private func updateTabVisuals(activeIndex: Int) {
    let activeColor: UIColor = isDark
      ? UIColor(red: 0.98, green: 0.96, blue: 0.92, alpha: 1.0)
      : UIColor(red: 0.09, green: 0.08, blue: 0.07, alpha: 1.0)
    let inactiveColor: UIColor = isDark
      ? UIColor(white: 1.0, alpha: 0.62)
      : UIColor(red: 0.25, green: 0.23, blue: 0.20, alpha: 0.68)

    for i in 0..<tabs.count {
      let isSelected = (i == activeIndex)
      let spec = tabs[i]
      let symConfig = UIImage.SymbolConfiguration(
        pointSize: 18,
        weight: isSelected ? .semibold : .medium
      )
      tabIcons[i].image = UIImage(
        systemName: isSelected ? spec.selectedSymbol : spec.symbol,
        withConfiguration: symConfig
      )
      tabIcons[i].tintColor = isSelected ? activeColor : inactiveColor
      tabLabels[i].textColor = isSelected ? activeColor : inactiveColor
      tabLabels[i].font = UIFont.systemFont(
        ofSize: 10.5,
        weight: isSelected ? .bold : .medium
      )
    }
  }

  private func updateAddButtonVisibility(animated: Bool) {
    dockTrailingToAdd.isActive = showAddButton
    dockTrailingToEdge.isActive = !showAddButton

    let applyState = {
      self.addButton.alpha = self.showAddButton ? 1.0 : 0.0
      self.addButton.transform = self.showAddButton
        ? .identity
        : CGAffineTransform(scaleX: 0.55, y: 0.55)
      self.addButton.isUserInteractionEnabled = self.showAddButton
      self.rootView.layoutIfNeeded()
      self.layoutSelectionLens(animated: false)
    }

    if animated {
      UIView.animate(
        withDuration: 0.36,
        delay: 0,
        usingSpringWithDamping: 0.82,
        initialSpringVelocity: 0.4,
        options: [.allowUserInteraction, .beginFromCurrentState],
        animations: applyState
      )
    } else {
      applyState()
    }
  }

  private func lensFrame(for index: Int) -> CGRect {
    let bounds = dockPillView.contentView.bounds
    guard bounds.width > 12, bounds.height > 8 else { return .zero }
    let insetX: CGFloat = 5
    let insetY: CGFloat = 5
    let innerWidth = bounds.width - insetX * 2
    let itemWidth = innerWidth / CGFloat(tabs.count)
    return CGRect(
      x: insetX + itemWidth * CGFloat(index),
      y: insetY,
      width: itemWidth,
      height: bounds.height - insetY * 2
    )
  }

  private func layoutSelectionLens(animated: Bool) {
    let targetIndex = isScrubbing ? scrubIndex : selectedIndex
    let targetFrame = lensFrame(for: targetIndex)
    guard targetFrame.width > 0 else { return }

    let applyFrame = {
      self.selectionLensView.transform = .identity
      self.selectionLensView.frame = targetFrame
      self.selectionLightTintView.frame = self.selectionLensView.contentView.bounds
      self.selectionLightTintView.layer.cornerRadius = targetFrame.height / 2.0
      if self.isScrubbing {
        self.selectionLensView.transform = CGAffineTransform(scaleX: 1.07, y: 1.12)
      }
    }

    if animated {
      UIView.animate(
        withDuration: 0.34,
        delay: 0,
        usingSpringWithDamping: 0.76,
        initialSpringVelocity: 0.6,
        options: [.allowUserInteraction, .beginFromCurrentState],
        animations: applyFrame
      )
    } else {
      applyFrame()
    }
  }

  @objc private func handleTabTap(_ sender: UIControl) {
    let index = sender.tag
    guard index >= 0, index < tabs.count else { return }
    selectionHaptic.selectionChanged()
    if index != selectedIndex {
      selectedIndex = index
      updateTabVisuals(activeIndex: index)
      layoutSelectionLens(animated: true)
      channel.invokeMethod("onTabSelected", arguments: index)
    } else {
      // Subtle lens pulse feedback even when tapping the active tab
      UIView.animate(
        withDuration: 0.14,
        animations: {
          self.selectionLensView.transform = CGAffineTransform(scaleX: 1.05, y: 1.06)
        },
        completion: { _ in
          UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0.5) {
            self.selectionLensView.transform = .identity
          }
        }
      )
    }
  }

  @objc private func handleDockPan(_ gesture: UIPanGestureRecognizer) {
    let location = gesture.location(in: dockPillView.contentView)
    let bounds = dockPillView.contentView.bounds
    guard bounds.width > 12 else { return }
    let insetX: CGFloat = 5
    let innerWidth = bounds.width - insetX * 2
    let itemWidth = innerWidth / CGFloat(tabs.count)
    let rawIndex = Int(floor((location.x - insetX) / max(1, itemWidth)))
    let clampedIndex = max(0, min(tabs.count - 1, rawIndex))

    switch gesture.state {
    case .began:
      isScrubbing = true
      scrubIndex = clampedIndex
      selectionHaptic.prepare()
      updateTabVisuals(activeIndex: scrubIndex)
      layoutSelectionLens(animated: true)
    case .changed:
      if clampedIndex != scrubIndex {
        scrubIndex = clampedIndex
        selectionHaptic.selectionChanged()
        updateTabVisuals(activeIndex: scrubIndex)
      }
      // Smoothly track finger position with liquid glass lens lift
      let minCenterX = insetX + itemWidth / 2
      let maxCenterX = bounds.width - insetX - itemWidth / 2
      let clampedCenterX = max(minCenterX, min(maxCenterX, location.x))
      UIView.animate(
        withDuration: 0.12,
        delay: 0,
        options: [.allowUserInteraction, .beginFromCurrentState]
      ) {
        self.selectionLensView.center = CGPoint(x: clampedCenterX, y: bounds.midY)
        self.selectionLensView.transform = CGAffineTransform(scaleX: 1.07, y: 1.12)
      }
    case .ended, .cancelled, .failed:
      isScrubbing = false
      let finalIndex = scrubIndex
      let changed = (finalIndex != selectedIndex)
      selectedIndex = finalIndex
      updateTabVisuals(activeIndex: selectedIndex)
      layoutSelectionLens(animated: true)
      if changed {
        channel.invokeMethod("onTabSelected", arguments: selectedIndex)
      }
    default:
      break
    }
  }

  @objc private func handleAddTap() {
    impactHaptic.impactOccurred()
    channel.invokeMethod("onAddPressed", arguments: nil)
  }
}

// MARK: - 3. Native iOS 26 Liquid Glass Segmented Control ("ovolite/ios26_glass_segmented")

final class IosGlassSegmentedFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    IosGlassSegmentedView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }
}

final class IosGlassSegmentedView: NSObject, FlutterPlatformView {
  private let container: UIView
  private let glassBackdrop: UIVisualEffectView
  private let segmented: UISegmentedControl
  private let channel: FlutterMethodChannel
  private var currentItems: [String] = []

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    self.container = UIView(frame: frame)
    self.container.backgroundColor = .clear
    self.container.isOpaque = false
    self.container.clipsToBounds = false

    self.glassBackdrop = UIVisualEffectView(effect: nil)
    self.glassBackdrop.translatesAutoresizingMaskIntoConstraints = false
    self.glassBackdrop.isUserInteractionEnabled = false

    self.segmented = UISegmentedControl()
    self.segmented.translatesAutoresizingMaskIntoConstraints = false

    self.channel = FlutterMethodChannel(
      name: "ovolite/ios26_glass_segmented_\(viewId)",
      binaryMessenger: messenger
    )

    super.init()

    container.addSubview(glassBackdrop)
    container.addSubview(segmented)
    NSLayoutConstraint.activate([
      glassBackdrop.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      glassBackdrop.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      glassBackdrop.topAnchor.constraint(equalTo: container.topAnchor),
      glassBackdrop.bottomAnchor.constraint(equalTo: container.bottomAnchor),

      segmented.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      segmented.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      segmented.topAnchor.constraint(equalTo: container.topAnchor),
      segmented.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])

    segmented.addTarget(self, action: #selector(handleChanged), for: .valueChanged)

    apply(args: args ?? [:])
    self.channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "update", let params = call.arguments as? [String: Any] {
        self.apply(args: params)
        result(true)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func view() -> UIView {
    container
  }

  private func apply(args: [String: Any]) {
    let items = (args["items"] as? [String]) ?? currentItems
    let selectedIndex = (args["selectedIndex"] as? NSNumber)?.intValue ?? segmented.selectedSegmentIndex
    let isDark = (args["isDark"] as? Bool) ?? false

    let uiStyle: UIUserInterfaceStyle = isDark ? .dark : .light
    container.overrideUserInterfaceStyle = uiStyle
    glassBackdrop.overrideUserInterfaceStyle = uiStyle
    segmented.overrideUserInterfaceStyle = uiStyle

    if items != currentItems {
      currentItems = items
      segmented.removeAllSegments()
      for (idx, title) in items.enumerated() {
        segmented.insertSegment(withTitle: title, at: idx, animated: false)
      }
    }

    if selectedIndex >= 0, selectedIndex < segmented.numberOfSegments,
       segmented.selectedSegmentIndex != selectedIndex {
      segmented.selectedSegmentIndex = selectedIndex
    }

    if #available(iOS 26.0, *) {
      // On iOS 26, UISegmentedControl natively renders its own single Liquid Glass
      // capsule track & sliding magnifying lens thumb — hide extra backdrop to
      // avoid double glass shadows.
      glassBackdrop.isHidden = true
      glassBackdrop.effect = nil
      segmented.backgroundColor = .clear
    } else {
      glassBackdrop.isHidden = false
      let blurStyle: UIBlurEffect.Style = isDark
        ? .systemChromeMaterialDark
        : .systemChromeMaterialLight
      glassBackdrop.effect = UIBlurEffect(style: blurStyle)
      glassBackdrop.clipsToBounds = true
      glassBackdrop.layer.cornerRadius = 18
    }

    let normalAttrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: 13.5, weight: .medium),
      .foregroundColor: isDark
        ? UIColor(white: 1.0, alpha: 0.72)
        : UIColor(red: 0.20, green: 0.18, blue: 0.16, alpha: 0.78),
    ]
    let selectedAttrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: 13.5, weight: .bold),
      .foregroundColor: isDark
        ? UIColor(red: 0.98, green: 0.96, blue: 0.92, alpha: 1.0)
        : UIColor(red: 0.08, green: 0.07, blue: 0.06, alpha: 1.0),
    ]
    segmented.setTitleTextAttributes(normalAttrs, for: .normal)
    segmented.setTitleTextAttributes(selectedAttrs, for: .selected)
  }

  @objc private func handleChanged() {
    channel.invokeMethod("onChanged", arguments: segmented.selectedSegmentIndex)
  }
}

// MARK: - 4. Native iOS 26 Liquid Glass Icon/Action Button ("ovolite/ios26_glass_button")

final class IosGlassButtonFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    IosGlassButtonView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }
}

final class IosGlassButtonView: NSObject, FlutterPlatformView {
  private let container: UIView
  private let button: UIButton
  private let channel: FlutterMethodChannel
  private let impactHaptic = UIImpactFeedbackGenerator(style: .light)

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    self.container = UIView(frame: frame)
    self.container.backgroundColor = .clear
    self.container.isOpaque = false
    self.container.clipsToBounds = false

    self.button = UIButton(type: .system)
    self.button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    self.button.frame = container.bounds
    self.container.addSubview(self.button)

    self.channel = FlutterMethodChannel(
      name: "ovolite/ios26_glass_button_\(viewId)",
      binaryMessenger: messenger
    )

    super.init()

    button.addTarget(self, action: #selector(handlePressed), for: .touchUpInside)

    apply(args: args ?? [:])
    self.channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "update", let params = call.arguments as? [String: Any] {
        self.apply(args: params)
        result(true)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func view() -> UIView {
    container
  }

  private func apply(args: [String: Any]) {
    let symbol = (args["sfSymbol"] as? String) ?? "magnifyingglass"
    let title = args["title"] as? String
    let isDark = (args["isDark"] as? Bool) ?? false
    let pointSize = (args["pointSize"] as? NSNumber)?.doubleValue ?? 17.0
    let styleName = (args["style"] as? String) ?? "regular"

    let uiStyle: UIUserInterfaceStyle = isDark ? .dark : .light
    container.overrideUserInterfaceStyle = uiStyle
    button.overrideUserInterfaceStyle = uiStyle

    let fgColor: UIColor = isDark
      ? UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1.0)
      : UIColor(red: 0.11, green: 0.10, blue: 0.09, alpha: 1.0)

    let symbolConfig = UIImage.SymbolConfiguration(pointSize: CGFloat(pointSize), weight: .semibold)
    let image = UIImage(systemName: symbol, withConfiguration: symbolConfig)

    if #available(iOS 26.0, *) {
      var config: UIButton.Configuration
      switch styleName {
      case "clear":
        config = .clearGlass()
      case "prominent":
        config = .prominentGlass()
      default:
        config = .glass()
      }
      config.image = image
      config.title = title
      config.imagePadding = title != nil ? 6 : 0
      config.baseForegroundColor = fgColor
      config.cornerStyle = .capsule
      button.configuration = config
      button.cornerConfiguration = .capsule()
    } else if #available(iOS 15.0, *) {
      var config = UIButton.Configuration.tinted()
      config.image = image
      config.title = title
      config.baseForegroundColor = fgColor
      config.baseBackgroundColor = isDark
        ? UIColor.white.withAlphaComponent(0.14)
        : UIColor.black.withAlphaComponent(0.08)
      config.cornerStyle = .capsule
      button.configuration = config
    } else {
      button.setImage(image, for: .normal)
      button.tintColor = fgColor
    }
  }

  @objc private func handlePressed() {
    impactHaptic.impactOccurred()
    channel.invokeMethod("onPressed", arguments: nil)
  }
}
