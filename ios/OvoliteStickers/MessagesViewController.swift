import Messages
import UIKit

@objc(MessagesViewController)
final class MessagesViewController: MSMessagesAppViewController {

    enum SendMode: Int {
        case sticker = 0  // Native peelable MSSticker (<= 500 KB)
        case lossless = 1 // Unmodified original GIF via insertAttachment
    }

    // MARK: - State

    private var allItems: [StickerMemeItem] = []
    private var filteredItems: [StickerMemeItem] = []
    private var categories: [String] = ["全部", "收藏", "GIF", "颜文字"]
    private var selectedCategory: String = "全部"
    private var searchQuery: String = ""
    private var sendMode: SendMode = .sticker
    private var isSyncing: Bool = false

    // MARK: - Browser UI

    private let browserContainer = UIView()
    private let headerStack = UIStackView()
    private let searchField = UITextField()
    private let modeButton = UIButton(type: .system)
    private let syncButton = UIButton(type: .system)
    private let moreButton = UIButton(type: .system)
    private let categoryScroll = UIScrollView()
    private let categoryStack = UIStackView()
    private var collectionView: UICollectionView!
    private let emptyLabel = UILabel()
    private let toastPill = UILabel()

    // MARK: - Setup / Sign-in UI

    private let setupScroll = UIScrollView()
    private let setupContent = UIStackView()
    private let setupBadgeLabel = UILabel()
    private let pasteConfigButton = UIButton(type: .system)
    private let urlField = UITextField()
    private let anonKeyField = UITextField()
    private let emailField = UITextField()
    private let passwordField = UITextField()
    private let signInButton = UIButton(type: .system)
    private let setupErrorLabel = UILabel()

    private var toastTimer: Timer?
    private var imageLoadTasks: [IndexPath: Task<Void, Never>] = [:]

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        sendMode = ExtensionVault.shared.loadPreferredSendMode() == "lossless"
            ? .lossless
            : .sticker
        buildBrowserUI()
        buildSetupUI()
        applyTheme()
        refreshAuthPresentation(autoSync: false)
    }

    override func willBecomeActive(with conversation: MSConversation) {
        super.willBecomeActive(with: conversation)
        refreshAuthPresentation(autoSync: true)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applyTheme()
            rebuildCategoryPills()
            collectionView.reloadData()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateGridLayout()
    }

    // MARK: - Auth Routing

    private func refreshAuthPresentation(autoSync: Bool) {
        let hasSession = ExtensionVault.shared.loadSession() != nil &&
            ExtensionVault.shared.loadConfig() != nil

        browserContainer.isHidden = !hasSession
        setupScroll.isHidden = hasSession

        if hasSession {
            if allItems.isEmpty {
                allItems = ExtensionVault.shared.loadCachedItems()
                rebuildCategoriesAndFilter()
            }
            updateAccountMenu()
            if autoSync {
                syncFromCloud(showToast: false)
            }
        } else {
            if let existing = ExtensionVault.shared.loadConfig() {
                urlField.text = existing.url
                anonKeyField.text = existing.anonKey
                if let hint = existing.emailHint, (emailField.text ?? "").isEmpty {
                    emailField.text = hint
                }
            }
        }
    }

    // MARK: - Cloud Sync

    private func syncFromCloud(showToast: Bool) {
        guard !isSyncing else { return }
        isSyncing = true
        updateSyncButtonSpinning(true)

        Task { [weak self] in
            defer {
                Task { @MainActor in
                    self?.isSyncing = false
                    self?.updateSyncButtonSpinning(false)
                }
            }
            do {
                let items = try await SupabaseStickerClient.shared.fetchActiveMemes()
                await MainActor.run {
                    guard let self else { return }
                    self.allItems = items
                    self.rebuildCategoriesAndFilter()
                    self.updateAccountMenu()
                    if showToast {
                        self.showToast("已同步 \(items.count) 个表情", isError: false)
                    }
                }
            } catch StickerClientError.sessionRevoked {
                await MainActor.run {
                    guard let self else { return }
                    self.refreshAuthPresentation(autoSync: false)
                    self.setupErrorLabel.text = "云端登录凭证已失效，请重新登录。"
                    self.setupErrorLabel.isHidden = false
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    if showToast || self.allItems.isEmpty {
                        self.showToast(error.localizedDescription, isError: true)
                    }
                }
            }
        }
    }

    // MARK: - Filtering

    private func rebuildCategoriesAndFilter() {
        var counts: [String: Int] = [:]
        for item in allItems {
            let cat = item.category.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cat.isEmpty {
                counts[cat, default: 0] += 1
            }
        }
        let dynamicCats = counts.keys.sorted { (counts[$0] ?? 0) > (counts[$1] ?? 0) }
        categories = ["全部", "收藏", "GIF", "颜文字"] + dynamicCats
        if !categories.contains(selectedCategory) {
            selectedCategory = "全部"
        }
        rebuildCategoryPills()
        applyFilter()
    }

    private func applyFilter() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        filteredItems = allItems.filter { item in
            switch selectedCategory {
            case "全部":
                break
            case "收藏":
                if !item.isFavorite { return false }
            case "GIF":
                if !item.isGif { return false }
            case "颜文字":
                if !item.isKaomoji { return false }
            default:
                if item.category.trimmingCharacters(in: .whitespacesAndNewlines) != selectedCategory {
                    return false
                }
            }
            if q.isEmpty { return true }
            if item.title.lowercased().contains(q) { return true }
            if item.category.lowercased().contains(q) { return true }
            if (item.textContent ?? "").lowercased().contains(q) { return true }
            return item.tags.contains { $0.lowercased().contains(q) }
        }

        emptyLabel.isHidden = !filteredItems.isEmpty
        if filteredItems.isEmpty {
            emptyLabel.text = allItems.isEmpty
                ? "正在同步你的云端表情库...\n如果为空，请先在 ovolite 主 App 中同步上传"
                : "当前筛选条件下没有表情包"
        }
        cancelAllCellTasks()
        collectionView.reloadData()
    }

    private func cancelAllCellTasks() {
        for task in imageLoadTasks.values {
            task.cancel()
        }
        imageLoadTasks.removeAll()
    }

    // MARK: - Build Browser UI

    private func buildBrowserUI() {
        browserContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(browserContainer)

        // Header bar
        headerStack.axis = .horizontal
        headerStack.spacing = 6
        headerStack.alignment = .center
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        browserContainer.addSubview(headerStack)

        searchField.placeholder = "搜索表情 / 标签"
        searchField.font = .systemFont(ofSize: 13.5, weight: .medium)
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .search
        searchField.layer.cornerRadius = 17
        searchField.layer.borderWidth = 1
        searchField.leftViewMode = .always
        let searchIconWrap = UIView(frame: CGRect(x: 0, y: 0, width: 30, height: 34))
        let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
        searchIcon.contentMode = .scaleAspectFit
        searchIcon.frame = CGRect(x: 10, y: 9, width: 15, height: 15)
        searchIconWrap.addSubview(searchIcon)
        searchField.leftView = searchIconWrap
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(onSearchChanged), for: .editingChanged)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.heightAnchor.constraint(equalToConstant: 34).isActive = true

        modeButton.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
        modeButton.layer.cornerRadius = 17
        modeButton.layer.borderWidth = 1
        modeButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 11, bottom: 0, right: 11)
        modeButton.addTarget(self, action: #selector(onToggleSendMode), for: .touchUpInside)
        modeButton.translatesAutoresizingMaskIntoConstraints = false
        modeButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
        modeButton.setContentHuggingPriority(.required, for: .horizontal)
        modeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        updateModeButtonTitle()

        syncButton.setImage(UIImage(systemName: "arrow.clockwise"), for: .normal)
        syncButton.layer.cornerRadius = 17
        syncButton.layer.borderWidth = 1
        syncButton.addTarget(self, action: #selector(onTapRefresh), for: .touchUpInside)
        syncButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            syncButton.widthAnchor.constraint(equalToConstant: 34),
            syncButton.heightAnchor.constraint(equalToConstant: 34),
        ])

        moreButton.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        moreButton.layer.cornerRadius = 17
        moreButton.layer.borderWidth = 1
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            moreButton.widthAnchor.constraint(equalToConstant: 34),
            moreButton.heightAnchor.constraint(equalToConstant: 34),
        ])

        headerStack.addArrangedSubview(searchField)
        headerStack.addArrangedSubview(modeButton)
        headerStack.addArrangedSubview(syncButton)
        headerStack.addArrangedSubview(moreButton)

        // Horizontal category pill strip
        categoryScroll.showsHorizontalScrollIndicator = false
        categoryScroll.alwaysBounceHorizontal = true
        categoryScroll.translatesAutoresizingMaskIntoConstraints = false
        browserContainer.addSubview(categoryScroll)

        categoryStack.axis = .horizontal
        categoryStack.spacing = 6
        categoryStack.alignment = .center
        categoryStack.translatesAutoresizingMaskIntoConstraints = false
        categoryScroll.addSubview(categoryStack)

        // Collection grid
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = UIEdgeInsets(top: 6, left: 10, bottom: 16, right: 10)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(GifStickerCell.self, forCellWithReuseIdentifier: GifStickerCell.reuseId)
        collectionView.register(KaomojiCell.self, forCellWithReuseIdentifier: KaomojiCell.reuseId)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        browserContainer.addSubview(collectionView)

        // Empty label
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        browserContainer.addSubview(emptyLabel)

        // Floating toast pill
        toastPill.font = .systemFont(ofSize: 12.5, weight: .semibold)
        toastPill.textAlignment = .center
        toastPill.layer.cornerRadius = 16
        toastPill.clipsToBounds = true
        toastPill.alpha = 0
        toastPill.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toastPill)

        NSLayoutConstraint.activate([
            browserContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            browserContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            browserContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            browserContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            headerStack.topAnchor.constraint(equalTo: browserContainer.topAnchor, constant: 8),
            headerStack.leadingAnchor.constraint(equalTo: browserContainer.leadingAnchor, constant: 10),
            headerStack.trailingAnchor.constraint(equalTo: browserContainer.trailingAnchor, constant: -10),

            categoryScroll.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 7),
            categoryScroll.leadingAnchor.constraint(equalTo: browserContainer.leadingAnchor),
            categoryScroll.trailingAnchor.constraint(equalTo: browserContainer.trailingAnchor),
            categoryScroll.heightAnchor.constraint(equalToConstant: 32),

            categoryStack.topAnchor.constraint(equalTo: categoryScroll.topAnchor),
            categoryStack.bottomAnchor.constraint(equalTo: categoryScroll.bottomAnchor),
            categoryStack.leadingAnchor.constraint(equalTo: categoryScroll.leadingAnchor, constant: 10),
            categoryStack.trailingAnchor.constraint(equalTo: categoryScroll.trailingAnchor, constant: -10),
            categoryStack.heightAnchor.constraint(equalTo: categoryScroll.heightAnchor),

            collectionView.topAnchor.constraint(equalTo: categoryScroll.bottomAnchor, constant: 4),
            collectionView.leadingAnchor.constraint(equalTo: browserContainer.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: browserContainer.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: browserContainer.bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: collectionView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: collectionView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: browserContainer.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: browserContainer.trailingAnchor, constant: -24),

            toastPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            toastPill.heightAnchor.constraint(equalToConstant: 32),
            toastPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            toastPill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.85),
        ])
    }

    private func rebuildCategoryPills() {
        for v in categoryStack.arrangedSubviews {
            categoryStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let traits = traitCollection
        for cat in categories {
            let btn = UIButton(type: .system)
            let isSelected = (cat == selectedCategory)
            btn.setTitle(cat, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: isSelected ? .bold : .medium)
            btn.setTitleColor(isSelected ? OvoliteTheme.accentFg(traits) : OvoliteTheme.ink(traits), for: .normal)
            btn.backgroundColor = isSelected ? OvoliteTheme.accentBg(traits) : OvoliteTheme.pillFill(traits)
            btn.layer.cornerRadius = 14
            btn.layer.borderWidth = isSelected ? 0 : 1
            btn.layer.borderColor = OvoliteTheme.border(traits).cgColor
            btn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
            btn.accessibilityIdentifier = cat
            btn.addTarget(self, action: #selector(onTapCategory(_:)), for: .touchUpInside)
            categoryStack.addArrangedSubview(btn)
        }
    }

    private func updateGridLayout() {
        guard let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let width = collectionView.bounds.width
        guard width > 0 else { return }
        let columns: CGFloat = width >= 560 ? 6 : (width >= 390 ? 4 : 3)
        let insets = layout.sectionInset.left + layout.sectionInset.right
        let spacing = layout.minimumInteritemSpacing * (columns - 1)
        let cellSide = floor((width - insets - spacing) / columns)
        if cellSide > 20 && layout.itemSize.width != cellSide {
            layout.itemSize = CGSize(width: cellSide, height: cellSide)
        }
    }

    // MARK: - Build First-Time Setup UI (Zero App Group!)

    private func buildSetupUI() {
        setupScroll.alwaysBounceVertical = true
        setupScroll.keyboardDismissMode = .interactive
        setupScroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(setupScroll)

        setupContent.axis = .vertical
        setupContent.spacing = 10
        setupContent.translatesAutoresizingMaskIntoConstraints = false
        setupScroll.addSubview(setupContent)

        let titleLabel = UILabel()
        titleLabel.text = "ovolite · iMessage 贴纸"
        titleLabel.font = .systemFont(ofSize: 18, weight: .bold)
        titleLabel.tag = 901

        let subtitleLabel = UILabel()
        subtitleLabel.text = "在 ovolite 主 App「设置 → iMessage 贴纸」点「复制配置」，回到这里粘贴并登一次即可（零 App Group 限制，本地缓存离线秒开）。"
        subtitleLabel.font = .systemFont(ofSize: 12.5)
        subtitleLabel.numberOfLines = 0
        subtitleLabel.tag = 902

        pasteConfigButton.setTitle("从剪贴板一键粘贴配置", for: .normal)
        pasteConfigButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        pasteConfigButton.layer.cornerRadius = 12
        pasteConfigButton.layer.borderWidth = 1
        pasteConfigButton.heightAnchor.constraint(equalToConstant: 42).isActive = true
        pasteConfigButton.addTarget(self, action: #selector(onTapPasteConfig), for: .touchUpInside)

        setupBadgeLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        setupBadgeLabel.textColor = OvoliteTheme.syncGreen
        setupBadgeLabel.isHidden = true

        configureInputField(urlField, placeholder: "Supabase URL（https://xxx.supabase.co）", keyboard: .URL)
        configureInputField(anonKeyField, placeholder: "Supabase Publishable / Anon Key", keyboard: .asciiCapable)
        configureInputField(emailField, placeholder: "云同步邮箱", keyboard: .emailAddress)
        configureInputField(passwordField, placeholder: "云同步密码", keyboard: .default, secure: true)

        signInButton.setTitle("登录并同步贴纸库", for: .normal)
        signInButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .bold)
        signInButton.layer.cornerRadius = 13
        signInButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        signInButton.addTarget(self, action: #selector(onTapSignIn), for: .touchUpInside)

        setupErrorLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        setupErrorLabel.textColor = .systemRed
        setupErrorLabel.numberOfLines = 0
        setupErrorLabel.isHidden = true

        setupContent.addArrangedSubview(titleLabel)
        setupContent.addArrangedSubview(subtitleLabel)
        setupContent.addArrangedSubview(pasteConfigButton)
        setupContent.addArrangedSubview(setupBadgeLabel)
        setupContent.addArrangedSubview(urlField)
        setupContent.addArrangedSubview(anonKeyField)
        setupContent.addArrangedSubview(emailField)
        setupContent.addArrangedSubview(passwordField)
        setupContent.addArrangedSubview(signInButton)
        setupContent.addArrangedSubview(setupErrorLabel)

        NSLayoutConstraint.activate([
            setupScroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            setupScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            setupScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            setupScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            setupContent.topAnchor.constraint(equalTo: setupScroll.topAnchor, constant: 14),
            setupContent.bottomAnchor.constraint(equalTo: setupScroll.bottomAnchor, constant: -24),
            setupContent.leadingAnchor.constraint(equalTo: setupScroll.frameLayoutGuide.leadingAnchor, constant: 16),
            setupContent.trailingAnchor.constraint(equalTo: setupScroll.frameLayoutGuide.trailingAnchor, constant: -16),
        ])
    }

    private func configureInputField(
        _ field: UITextField,
        placeholder: String,
        keyboard: UIKeyboardType,
        secure: Bool = false
    ) {
        field.placeholder = placeholder
        field.font = .systemFont(ofSize: 13.5)
        field.keyboardType = keyboard
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.isSecureTextEntry = secure
        field.layer.cornerRadius = 11
        field.layer.borderWidth = 1
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 40))
        field.leftViewMode = .always
        field.heightAnchor.constraint(equalToConstant: 40).isActive = true
        field.delegate = self
    }

    // MARK: - Theme

    private func applyTheme() {
        let t = traitCollection
        view.backgroundColor = OvoliteTheme.canvas(t)
        browserContainer.backgroundColor = OvoliteTheme.canvas(t)
        setupScroll.backgroundColor = OvoliteTheme.canvas(t)

        searchField.backgroundColor = OvoliteTheme.pillFill(t)
        searchField.textColor = OvoliteTheme.ink(t)
        searchField.tintColor = OvoliteTheme.ink(t)
        searchField.layer.borderColor = OvoliteTheme.border(t).cgColor
        if let iv = searchField.leftView?.subviews.first as? UIImageView {
            iv.tintColor = OvoliteTheme.inkSecondary(t)
        }

        modeButton.backgroundColor = sendMode == .sticker ? OvoliteTheme.accentBg(t) : OvoliteTheme.pillFill(t)
        modeButton.setTitleColor(sendMode == .sticker ? OvoliteTheme.accentFg(t) : OvoliteTheme.ink(t), for: .normal)
        modeButton.layer.borderColor = OvoliteTheme.border(t).cgColor

        for btn in [syncButton, moreButton] {
            btn.backgroundColor = OvoliteTheme.pillFill(t)
            btn.tintColor = OvoliteTheme.ink(t)
            btn.layer.borderColor = OvoliteTheme.border(t).cgColor
        }

        emptyLabel.textColor = OvoliteTheme.inkSecondary(t)
        toastPill.backgroundColor = OvoliteTheme.accentBg(t)
        toastPill.textColor = OvoliteTheme.accentFg(t)

        if let titleLbl = setupContent.viewWithTag(901) as? UILabel {
            titleLbl.textColor = OvoliteTheme.ink(t)
        }
        if let subLbl = setupContent.viewWithTag(902) as? UILabel {
            subLbl.textColor = OvoliteTheme.inkSecondary(t)
        }
        pasteConfigButton.backgroundColor = OvoliteTheme.pillFill(t)
        pasteConfigButton.setTitleColor(OvoliteTheme.ink(t), for: .normal)
        pasteConfigButton.layer.borderColor = OvoliteTheme.border(t).cgColor

        signInButton.backgroundColor = OvoliteTheme.accentBg(t)
        signInButton.setTitleColor(OvoliteTheme.accentFg(t), for: .normal)

        for field in [urlField, anonKeyField, emailField, passwordField] {
            field.backgroundColor = OvoliteTheme.cardSurface(t)
            field.textColor = OvoliteTheme.ink(t)
            field.layer.borderColor = OvoliteTheme.border(t).cgColor
        }
    }

    private func updateModeButtonTitle() {
        let title = sendMode == .sticker ? "贴纸 ⇄" : "原图 ⇄"
        modeButton.setTitle(title, for: .normal)
        applyTheme()
    }

    private func updateSyncButtonSpinning(_ spinning: Bool) {
        syncButton.isEnabled = !spinning
        syncButton.alpha = spinning ? 0.45 : 1.0
    }

    private func updateAccountMenu() {
        let email = ExtensionVault.shared.loadSession()?.email ?? "已登录"
        let infoAction = UIAction(
            title: "\(email)（\(allItems.count) 项）",
            image: UIImage(systemName: "person.crop.circle"),
            attributes: .disabled
        ) { _ in }

        let modeHint = UIAction(
            title: sendMode == .sticker ? "切换为：无损原图直发模式" : "切换为：iMessage 拖贴贴纸模式",
            image: UIImage(systemName: sendMode == .sticker ? "photo" : "face.smiling")
        ) { [weak self] _ in
            self?.onToggleSendMode()
        }

        let syncConfigAction = UIAction(
            title: "从剪贴板同步主 App 模式/配置",
            image: UIImage(systemName: "doc.on.clipboard")
        ) { [weak self] _ in
            self?.syncModeAndConfigFromClipboard()
        }

        let clearCacheAction = UIAction(
            title: "清理贴纸本地缓存",
            image: UIImage(systemName: "trash")
        ) { [weak self] _ in
            ExtensionVault.shared.clearAllMediaCache()
            self?.collectionView.reloadData()
            self?.showToast("已清理本地贴纸缓存", isError: false)
        }

        let signOutAction = UIAction(
            title: "退出贴纸扩展登录",
            image: UIImage(systemName: "rectangle.portrait.and.arrow.right"),
            attributes: .destructive
        ) { [weak self] _ in
            ExtensionVault.shared.clearSession()
            self?.allItems = []
            self?.filteredItems = []
            self?.refreshAuthPresentation(autoSync: false)
        }

        moreButton.menu = UIMenu(title: "ovolite iMessage 贴纸", children: [
            infoAction,
            modeHint,
            syncConfigAction,
            clearCacheAction,
            signOutAction,
        ])
    }

    // MARK: - Actions

    @objc private func onSearchChanged() {
        searchQuery = searchField.text ?? ""
        applyFilter()
    }

    @objc private func onTapCategory(_ sender: UIButton) {
        guard let cat = sender.accessibilityIdentifier else { return }
        selectedCategory = cat
        rebuildCategoryPills()
        applyFilter()
    }

    @objc private func onToggleSendMode() {
        sendMode = (sendMode == .sticker) ? .lossless : .sticker
        ExtensionVault.shared.savePreferredSendMode(sendMode == .sticker ? "sticker" : "lossless")
        updateModeButtonTitle()
        updateAccountMenu()
        collectionView.reloadData()
        showToast(
            sendMode == .sticker ? "贴纸模式：高清大尺寸撕贴气泡" : "原图模式：单击发送 100% 无损 GIF",
            isError: false
        )
    }

    private func syncModeAndConfigFromClipboard() {
        guard let raw = UIPasteboard.general.string,
              let parsed = StickerSupabaseConfig.parseFromClipboard(raw) else {
            showToast("剪贴板里没有主 App 配置，请先在主 App 设置页复制", isError: true)
            return
        }
        ExtensionVault.shared.saveConfig(parsed)
        if let dm = parsed.defaultMode {
            let next: SendMode = (dm == "lossless") ? .lossless : .sticker
            sendMode = next
            ExtensionVault.shared.savePreferredSendMode(dm)
            updateModeButtonTitle()
            updateAccountMenu()
            collectionView.reloadData()
            showToast(
                next == .sticker ? "已同步主 App：默认贴纸模式" : "已同步主 App：默认原图模式",
                isError: false
            )
        } else {
            showToast("已同步主 App 公开配置", isError: false)
        }
    }

    @objc private func onTapRefresh() {
        syncFromCloud(showToast: true)
    }

    @objc private func onTapPasteConfig() {
        setupErrorLabel.isHidden = true
        guard let raw = UIPasteboard.general.string,
              let parsed = StickerSupabaseConfig.parseFromClipboard(raw) else {
            setupErrorLabel.text = "剪贴板里未检测到 ovolite 贴纸配置，请先到主 App「设置 → iMessage 贴纸」点复制。"
            setupErrorLabel.isHidden = false
            return
        }
        urlField.text = parsed.url
        anonKeyField.text = parsed.anonKey
        if let email = parsed.emailHint, !email.isEmpty {
            emailField.text = email
        }
        if let dm = parsed.defaultMode {
            sendMode = (dm == "lossless") ? .lossless : .sticker
            ExtensionVault.shared.savePreferredSendMode(dm)
            updateModeButtonTitle()
        }
        setupBadgeLabel.text = "✓ 已识别配置，输入密码即可登录同步"
        setupBadgeLabel.isHidden = false
        requestPresentationStyle(.expanded)
        passwordField.becomeFirstResponder()
    }

    @objc private func onTapSignIn() {
        view.endEditing(true)
        setupErrorLabel.isHidden = true

        let config = StickerSupabaseConfig(
            url: urlField.text ?? "",
            anonKey: anonKeyField.text ?? "",
            emailHint: emailField.text
        )
        guard config.isValid else {
            setupErrorLabel.text = "请先粘贴或填写合法的 Supabase URL 与 Anon Key。"
            setupErrorLabel.isHidden = false
            return
        }
        let email = (emailField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let password = passwordField.text ?? ""
        guard !email.isEmpty, !password.isEmpty else {
            setupErrorLabel.text = "请输入云同步邮箱和密码。"
            setupErrorLabel.isHidden = false
            return
        }

        signInButton.isEnabled = false
        signInButton.setTitle("正在登录并同步...", for: .normal)

        Task { [weak self] in
            do {
                _ = try await SupabaseStickerClient.shared.signIn(
                    config: config,
                    email: email,
                    password: password
                )
                await MainActor.run {
                    guard let self else { return }
                    self.passwordField.text = ""
                    self.signInButton.isEnabled = true
                    self.signInButton.setTitle("登录并同步贴纸库", for: .normal)
                    self.refreshAuthPresentation(autoSync: true)
                    self.showToast("绑定成功，正在同步贴纸", isError: false)
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.signInButton.isEnabled = true
                    self.signInButton.setTitle("登录并同步贴纸库", for: .normal)
                    self.setupErrorLabel.text = error.localizedDescription
                    self.setupErrorLabel.isHidden = false
                }
            }
        }
    }

    // MARK: - Toast Helper

    private func showToast(_ text: String, isError: Bool) {
        toastTimer?.invalidate()
        toastPill.text = "   \(text)   "
        toastPill.backgroundColor = isError ? UIColor.systemRed.withAlphaComponent(0.92) : OvoliteTheme.accentBg(traitCollection)
        toastPill.textColor = isError ? .white : OvoliteTheme.accentFg(traitCollection)
        UIView.animate(withDuration: 0.2) {
            self.toastPill.alpha = 1
        }
        toastTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            UIView.animate(withDuration: 0.25) {
                self?.toastPill.alpha = 0
            }
        }
    }
}

// MARK: - UITextFieldDelegate

extension MessagesViewController: UITextFieldDelegate {
    func textFieldDidBeginEditing(_ textField: UITextField) {
        if presentationStyle != .expanded {
            requestPresentationStyle(.expanded)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        if textField == passwordField {
            onTapSignIn()
        }
        return true
    }
}

// MARK: - UICollectionViewDataSource & Delegate

extension MessagesViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        filteredItems.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let item = filteredItems[indexPath.item]
        if item.isKaomoji {
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: KaomojiCell.reuseId,
                for: indexPath
            ) as! KaomojiCell
            cell.configure(item: item, traits: traitCollection)
            return cell
        }

        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: GifStickerCell.reuseId,
            for: indexPath
        ) as! GifStickerCell
        cell.configure(
            item: item,
            sendMode: sendMode,
            traits: traitCollection
        )
        loadGifCellMedia(cell: cell, item: item, at: indexPath)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.item < filteredItems.count else { return }
        let item = filteredItems[indexPath.item]
        guard let conversation = activeConversation else {
            showToast("请在对话窗口中使用", isError: true)
            return
        }

        if item.isKaomoji {
            let text = item.textContent ?? item.title
            guard !text.isEmpty else { return }
            conversation.insertText(text) { [weak self] error in
                DispatchQueue.main.async {
                    if let error {
                        self?.showToast("插入失败：\(error.localizedDescription)", isError: true)
                    } else {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        self?.showToast("已插入颜文字", isError: false)
                    }
                }
            }
            return
        }

        // Lossless original GIF mode (or tap while sticker is still preparing)
        if sendMode == .sticker {
            showToast("正在准备动图贴纸...", isError: false)
            Task { [weak self] in
                do {
                    let stickerURL = try await StickerMediaProcessor.shared.prepareStickerURL(for: item)
                    let sticker = try MSSticker(
                        contentsOfFileURL: stickerURL,
                        localizedDescription: item.title.isEmpty ? "ovolite sticker" : item.title
                    )
                    await MainActor.run {
                        conversation.insert(sticker) { [weak self] err in
                            DispatchQueue.main.async {
                                if let err {
                                    self?.showToast("插入贴纸失败：\(err.localizedDescription)", isError: true)
                                } else {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    self?.showToast("已插入动图贴纸", isError: false)
                                }
                            }
                        }
                    }
                } catch {
                    await MainActor.run {
                        self?.showToast(error.localizedDescription, isError: true)
                    }
                }
            }
            return
        }

        if sendMode == .lossless {
            showToast("正在准备无损原图...", isError: false)
            Task { [weak self] in
                do {
                    let origURL = try await SupabaseStickerClient.shared.ensureOriginalGif(for: item)
                    await MainActor.run {
                        let altName = item.title.isEmpty ? "ovolite.gif" : "\(item.title).gif"
                        conversation.insertAttachment(
                            origURL,
                            withAlternateFilename: altName,
                            completionHandler: { [weak self] err in
                                DispatchQueue.main.async {
                                    if let err {
                                        self?.showToast("插入失败：\(err.localizedDescription)", isError: true)
                                    } else {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        self?.showToast("已插入无损 GIF", isError: false)
                                    }
                                }
                            }
                        )
                    }
                } catch {
                    await MainActor.run {
                        self?.showToast(error.localizedDescription, isError: true)
                    }
                }
            }
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        imageLoadTasks[indexPath]?.cancel()
        imageLoadTasks.removeValue(forKey: indexPath)
        if let gifCell = cell as? GifStickerCell {
            gifCell.stopStickerAnimation()
        }
    }

    private func loadGifCellMedia(
        cell: GifStickerCell,
        item: StickerMemeItem,
        at indexPath: IndexPath
    ) {
        imageLoadTasks[indexPath]?.cancel()
        let expectedId = item.id
        let currentMode = sendMode

        // Fast synchronous hit if already cached on disk
        if currentMode == .sticker,
           let cachedStickerURL = StickerMediaProcessor.shared.cachedStickerFileURL(for: item),
           let sticker = try? MSSticker(
               contentsOfFileURL: cachedStickerURL,
               localizedDescription: item.title.isEmpty ? "ovolite sticker" : item.title
           ) {
            cell.applySticker(sticker, itemId: expectedId)
            return
        }

        let task = Task { [weak self, weak cell] in
            // 1. Load lightweight thumbnail first for immediate visual response
            if let thumbURL = try? await SupabaseStickerClient.shared.ensureThumbnail(for: item),
               !Task.isCancelled,
               let data = try? Data(contentsOf: thumbURL),
               let img = UIImage(data: data) {
                await MainActor.run {
                    cell?.applyThumbnail(img, itemId: expectedId)
                }
            }

            // 2. In sticker mode, asynchronously prepare peelable <=500KB MSSticker
            if currentMode == .sticker && !Task.isCancelled {
                if let stickerURL = try? await StickerMediaProcessor.shared.prepareStickerURL(for: item),
                   !Task.isCancelled,
                   let sticker = try? MSSticker(
                       contentsOfFileURL: stickerURL,
                       localizedDescription: item.title.isEmpty ? "ovolite sticker" : item.title
                   ) {
                    await MainActor.run {
                        cell?.applySticker(sticker, itemId: expectedId)
                    }
                }
            }
            await MainActor.run {
                self?.imageLoadTasks.removeValue(forKey: indexPath)
            }
        }
        imageLoadTasks[indexPath] = task
    }
}

// MARK: - Cells

private final class GifStickerCell: UICollectionViewCell {
    static let reuseId = "GifStickerCell"

    private let thumbView = UIImageView()
    private let stickerView = MSStickerView()
    private let badgeLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var currentItemId: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 14
        contentView.layer.borderWidth = 1
        contentView.clipsToBounds = true

        thumbView.contentMode = .scaleAspectFill
        thumbView.clipsToBounds = true
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(thumbView)

        stickerView.translatesAutoresizingMaskIntoConstraints = false
        stickerView.isHidden = true
        contentView.addSubview(stickerView)

        badgeLabel.font = .systemFont(ofSize: 9.5, weight: .bold)
        badgeLabel.textColor = .white
        badgeLabel.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        badgeLabel.textAlignment = .center
        badgeLabel.layer.cornerRadius = 7
        badgeLabel.clipsToBounds = true
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(badgeLabel)

        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(spinner)

        NSLayoutConstraint.activate([
            thumbView.topAnchor.constraint(equalTo: contentView.topAnchor),
            thumbView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            thumbView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            thumbView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            stickerView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            stickerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            stickerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
            stickerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),

            badgeLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -5),
            badgeLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            badgeLabel.heightAnchor.constraint(equalToConstant: 15),
            badgeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 26),

            spinner.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentItemId = nil
        thumbView.image = nil
        stickerView.stopAnimating()
        stickerView.sticker = nil
        stickerView.isHidden = true
        spinner.stopAnimating()
    }

    func configure(item: StickerMemeItem, sendMode: MessagesViewController.SendMode, traits: UITraitCollection) {
        currentItemId = item.id
        contentView.backgroundColor = OvoliteTheme.cardSurface(traits)
        contentView.layer.borderColor = OvoliteTheme.border(traits).cgColor
        badgeLabel.text = sendMode == .sticker ? " 贴纸 " : " 原图 "
        stickerView.isUserInteractionEnabled = (sendMode == .sticker)
        stickerView.isHidden = true
        spinner.startAnimating()
    }

    func applyThumbnail(_ image: UIImage, itemId: String) {
        guard currentItemId == itemId else { return }
        thumbView.image = image
        spinner.stopAnimating()
    }

    func applySticker(_ sticker: MSSticker, itemId: String) {
        guard currentItemId == itemId else { return }
        spinner.stopAnimating()
        stickerView.sticker = sticker
        stickerView.isHidden = false
        stickerView.startAnimating()
        thumbView.image = nil
    }

    func stopStickerAnimation() {
        stickerView.stopAnimating()
    }
}

private final class KaomojiCell: UICollectionViewCell {
    static let reuseId = "KaomojiCell"

    private let kaomojiLabel = UILabel()
    private let captionLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 14
        contentView.layer.borderWidth = 1
        contentView.clipsToBounds = true

        kaomojiLabel.textAlignment = .center
        kaomojiLabel.numberOfLines = 2
        kaomojiLabel.adjustsFontSizeToFitWidth = true
        kaomojiLabel.minimumScaleFactor = 0.45
        kaomojiLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(kaomojiLabel)

        captionLabel.textAlignment = .center
        captionLabel.font = .systemFont(ofSize: 10, weight: .medium)
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(captionLabel)

        NSLayoutConstraint.activate([
            kaomojiLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            kaomojiLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            kaomojiLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            kaomojiLabel.bottomAnchor.constraint(equalTo: captionLabel.topAnchor, constant: -2),

            captionLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            captionLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            captionLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            captionLabel.heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(item: StickerMemeItem, traits: UITraitCollection) {
        contentView.backgroundColor = OvoliteTheme.cardSurface(traits)
        contentView.layer.borderColor = OvoliteTheme.border(traits).cgColor
        kaomojiLabel.font = OvoliteTheme.kaomojiFont(size: 18)
        kaomojiLabel.textColor = OvoliteTheme.ink(traits)
        kaomojiLabel.text = item.textContent ?? item.title
        captionLabel.textColor = OvoliteTheme.inkSecondary(traits)
        captionLabel.text = item.title
    }
}
