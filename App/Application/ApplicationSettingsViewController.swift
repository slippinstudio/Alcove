import AlcoveCore
import AppKit

@MainActor
final class ApplicationSettingsViewController: NSViewController {
    enum Category: Int, CaseIterable {
        case general
        case style
        case advanced
        case about

        var title: String {
            switch self {
            case .general:
                NSLocalizedString("application.settings.general", comment: "General settings category")
            case .style:
                NSLocalizedString("application.settings.style", comment: "Style settings category")
            case .advanced:
                NSLocalizedString("application.settings.advanced", comment: "Advanced settings category")
            case .about:
                NSLocalizedString("application.settings.about", comment: "About settings category")
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .style: "paintpalette"
            case .advanced: "slider.horizontal.3"
            case .about: "info.circle"
            }
        }

        var toolbarItemIdentifier: NSToolbarItem.Identifier {
            NSToolbarItem.Identifier("application-settings.\(rawValue)")
        }

        init?(toolbarItemIdentifier: NSToolbarItem.Identifier) {
            guard let category = Self.allCases.first(where: {
                $0.toolbarItemIdentifier == toolbarItemIdentifier
            }) else {
                return nil
            }
            self = category
        }
    }

    private let launchAtLoginController: any LaunchAtLoginControlling
    private let languageController: any ApplicationLanguageControlling
    private let applicationRelauncher: any ApplicationRelaunching
    private let preferencesController: any ApplicationPreferencesControlling
    private let layoutBackupController: any ApplicationLayoutBackupControlling
    private let panelPositionRepairer: any PanelPositionRepairing
    private let metadata: ApplicationMetadata
    private let applicationIcon: NSImage
    private let canCheckForUpdates: () -> Bool
    private let onCheckForUpdates: () -> Void
    private(set) var selectedCategory = Category.general
    private(set) var contentSeparator = NSBox()
    private(set) var contentStack = NSStackView()
    private weak var transparencyControl: NSSlider?
    private weak var checkForUpdatesButton: NSButton?
    private weak var launchAtLoginSwitch: NSSwitch?

    init(
        launchAtLoginController: any LaunchAtLoginControlling,
        languageController: any ApplicationLanguageControlling,
        applicationRelauncher: any ApplicationRelaunching,
        preferencesController: any ApplicationPreferencesControlling,
        layoutBackupController: any ApplicationLayoutBackupControlling,
        panelPositionRepairer: any PanelPositionRepairing,
        metadata: ApplicationMetadata,
        applicationIcon: NSImage,
        canCheckForUpdates: @escaping () -> Bool,
        onCheckForUpdates: @escaping () -> Void
    ) {
        self.launchAtLoginController = launchAtLoginController
        self.languageController = languageController
        self.applicationRelauncher = applicationRelauncher
        self.preferencesController = preferencesController
        self.layoutBackupController = layoutBackupController
        self.panelPositionRepairer = panelPositionRepairer
        self.metadata = metadata
        self.applicationIcon = applicationIcon
        self.canCheckForUpdates = canCheckForUpdates
        self.onCheckForUpdates = onCheckForUpdates
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func loadView() {
        let root = NSView()
        root.userInterfaceLayoutDirection = .leftToRight

        contentSeparator.boxType = .separator
        contentSeparator.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(contentSeparator)

        contentStack.orientation = .vertical
        contentStack.alignment = .width
        contentStack.distribution = .fill
        contentStack.spacing = 12
        contentStack.setContentHuggingPriority(.required, for: .vertical)
        contentStack.setContentCompressionResistancePriority(.required, for: .vertical)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentSeparator.topAnchor.constraint(equalTo: root.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            contentStack.topAnchor.constraint(equalTo: contentSeparator.bottomAnchor, constant: 18),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -18),
        ])
        view = root
        showCategory(selectedCategory)
    }

    func selectCategory(_ category: Category) {
        guard category != selectedCategory else { return }
        selectedCategory = category
        showCategory(category)
    }

    func refreshCurrentCategory() {
        launchAtLoginSwitch?.state = launchAtLoginController.isEnabled ? .on : .off
        checkForUpdatesButton?.isEnabled = canCheckForUpdates()
    }

    private func showCategory(_ category: Category) {
        contentStack.arrangedSubviews.forEach { arrangedView in
            contentStack.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }
        switch category {
        case .general:
            showGeneralSettings()
        case .style:
            showStyleSettings()
        case .advanced:
            showAdvancedSettings()
        case .about:
            showAbout()
        }
    }

    private func showGeneralSettings() {
        let launchAtLoginSwitch = NSSwitch()
        launchAtLoginSwitch.target = self
        launchAtLoginSwitch.action = #selector(changeLaunchAtLogin(_:))
        launchAtLoginSwitch.identifier = NSUserInterfaceItemIdentifier(
            "application-settings.launch-at-login"
        )
        launchAtLoginSwitch.state = launchAtLoginController.isEnabled ? .on : .off
        self.launchAtLoginSwitch = launchAtLoginSwitch
        launchAtLoginSwitch.setAccessibilityLabel(NSLocalizedString(
            "application.settings.launch_at_login",
            comment: "Launch at login setting"
        ))

        let row = settingRow(
            title: NSLocalizedString(
                "application.settings.launch_at_login",
                comment: "Launch at login setting"
            ),
            control: launchAtLoginSwitch
        )
        addSection(
            title: NSLocalizedString(
                "application.settings.startup",
                comment: "Startup settings section"
            ),
            card: ApplicationSettingsCardView(rows: [row])
        )
        addSection(
            title: NSLocalizedString(
                "application.settings.language.section",
                comment: "Language settings section"
            ),
            card: ApplicationSettingsCardView(rows: [
                settingRow(
                    title: NSLocalizedString(
                        "application.settings.language",
                        comment: "Application language setting"
                    ),
                    control: languagePopUpButton()
                ),
            ])
        )
    }

    private func languagePopUpButton() -> NSPopUpButton {
        let popUpButton = NSPopUpButton(frame: .zero, pullsDown: false)
        popUpButton.identifier = NSUserInterfaceItemIdentifier("application-settings.language")
        popUpButton.target = self
        popUpButton.action = #selector(changeLanguage(_:))
        for language in ApplicationLanguage.allCases {
            popUpButton.addItem(withTitle: languageTitle(language))
            popUpButton.lastItem?.representedObject = language.rawValue
        }
        if let selectedIndex = ApplicationLanguage.allCases.firstIndex(
            of: languageController.selectedLanguage
        ) {
            popUpButton.selectItem(at: selectedIndex)
        }
        popUpButton.setAccessibilityLabel(NSLocalizedString(
            "application.settings.language",
            comment: "Application language setting"
        ))
        return popUpButton
    }

    private func showStyleSettings() {
        addSection(
            title: NSLocalizedString(
                "application.settings.background",
                comment: "Portal background settings section"
            ),
            card: ApplicationSettingsCardView(rows: [
                settingRow(
                    title: NSLocalizedString(
                        "application.settings.surface_style",
                        comment: "Portal background surface style setting"
                    ),
                    control: surfaceStylePopUpButton()
                ),
                settingRow(
                    title: NSLocalizedString(
                        "application.settings.transparency",
                        comment: "Portal background transparency setting"
                    ),
                    control: backgroundStyleSlider()
                ),
            ])
        )
        addSection(
            title: NSLocalizedString(
                "application.settings.portal_appearance",
                comment: "Portal appearance settings section"
            ),
            card: ApplicationSettingsCardView(rows: [
                settingRow(
                    title: NSLocalizedString(
                        "application.settings.content_size",
                        comment: "Portal content size setting"
                    ),
                    control: iconSizeSlider()
                ),
                settingRow(
                    title: NSLocalizedString(
                        "application.settings.corner_radius",
                        comment: "Portal corner radius setting"
                    ),
                    control: cornerRadiusSlider()
                ),
                settingRow(
                    title: NSLocalizedString(
                        "application.settings.spacing",
                        comment: "Portal spacing setting"
                    ),
                    control: spacingSlider()
                ),
                settingRow(
                    title: NSLocalizedString(
                        "application.settings.shadow",
                        comment: "Portal shadow setting"
                    ),
                    control: shadowSwitch()
                ),
            ])
        )
    }

    private func showAdvancedSettings() {
        let repairTitle = NSTextField(labelWithString: NSLocalizedString(
            "application.settings.position_repair.title",
            comment: "Panel position repair card title"
        ))
        repairTitle.font = .systemFont(ofSize: 13, weight: .semibold)

        let repairDetail = NSTextField(wrappingLabelWithString: NSLocalizedString(
            "application.settings.position_repair.description",
            comment: "Panel position repair card description"
        ))
        repairDetail.font = .systemFont(ofSize: 12)
        repairDetail.textColor = .secondaryLabelColor
        repairDetail.maximumNumberOfLines = 2

        let repairLabels = NSStackView(views: [repairTitle, repairDetail])
        repairLabels.orientation = .vertical
        repairLabels.alignment = .leading
        repairLabels.spacing = 3
        repairLabels.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)

        let repairButton = backupButton(
            titleKey: "application.settings.position_repair.action",
            identifier: "application-settings.position-repair.action",
            action: #selector(repairPanelPositions(_:))
        )
        let repairSpacer = NSView()
        let repairActions = NSStackView(views: [repairSpacer, repairButton])
        repairActions.orientation = .horizontal
        repairActions.alignment = .centerY
        repairActions.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)

        let repairCard = ApplicationSettingsCardView(rows: [repairLabels, repairActions])
        repairCard.identifier = NSUserInterfaceItemIdentifier(
            "application-settings.position-repair.card"
        )
        addSection(
            title: NSLocalizedString(
                "application.settings.position_repair.section",
                comment: "Panel position repair settings section"
            ),
            card: repairCard
        )

        let title = NSTextField(labelWithString: NSLocalizedString(
            "application.settings.backup.title",
            comment: "Layout backup card title"
        ))
        title.font = .systemFont(ofSize: 13, weight: .semibold)

        let detail = NSTextField(wrappingLabelWithString: NSLocalizedString(
            "application.settings.backup.description",
            comment: "Layout backup card description"
        ))
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.maximumNumberOfLines = 2

        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        labels.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)

        let importButton = backupButton(
            titleKey: "application.settings.backup.import",
            identifier: "application-settings.backup.import",
            action: #selector(importLayout(_:))
        )
        let exportButton = backupButton(
            titleKey: "application.settings.backup.export",
            identifier: "application-settings.backup.export",
            action: #selector(exportLayout(_:))
        )
        let spacer = NSView()
        let actions = NSStackView(views: [spacer, importButton, exportButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 10
        actions.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)

        let card = ApplicationSettingsCardView(rows: [labels, actions])
        card.identifier = NSUserInterfaceItemIdentifier("application-settings.backup.card")
        addSection(
            title: NSLocalizedString(
                "application.settings.backup.section",
                comment: "Layout backup settings section"
            ),
            card: card
        )
    }

    private func backupButton(titleKey: String, identifier: String, action: Selector) -> NSButton {
        let button = NSButton(
            title: NSLocalizedString(titleKey, comment: "Layout backup action"),
            target: self,
            action: action
        )
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.controlSize = .large
        button.bezelStyle = .glass
        return button
    }

    private func iconSizeSlider() -> NSSlider {
        let values: [IconSize] = [.small, .medium, .large]
        let selectedIndex = values.firstIndex(of: preferencesController.portalAppearance.iconSize) ?? 1
        let slider = discreteSlider(
            identifier: "application-settings.content-size",
            value: selectedIndex,
            maximum: values.count - 1,
            neutralValue: 1,
            action: #selector(changeIconSize(_:))
        )
        slider.setAccessibilityLabel(NSLocalizedString(
            "application.settings.content_size",
            comment: "Portal content size setting"
        ))
        slider.setAccessibilityValue(iconSizeTitle(values[selectedIndex]))
        return slider
    }

    private func surfaceStylePopUpButton() -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.identifier = NSUserInterfaceItemIdentifier("application-settings.surface-style")
        button.target = self
        button.action = #selector(changeSurfaceStyle(_:))
        for style in PortalSurfaceStyle.allCases {
            button.addItem(withTitle: style.title)
            button.lastItem?.representedObject = style.rawValue
        }
        button.selectItem(withTitle: preferencesController.portalAppearance.surfaceStyle.title)
        button.setAccessibilityLabel(NSLocalizedString(
            "application.settings.surface_style",
            comment: "Portal background surface style setting"
        ))
        return button
    }

    private func backgroundStyleSlider() -> NSSlider {
        let values = PortalBackgroundStyle.selectableCases
        let selectedIndex = values.firstIndex(
            of: preferencesController.portalAppearance.backgroundStyle
        ) ?? values.count - 1
        let defaultIndex = values.firstIndex(
            of: PortalAppearancePreferences.defaults.backgroundStyle
        ) ?? 3
        let slider = discreteSlider(
            identifier: "application-settings.transparency",
            value: selectedIndex,
            maximum: values.count - 1,
            neutralValue: defaultIndex,
            action: #selector(changeBackgroundStyle(_:))
        )
        slider.setAccessibilityLabel(NSLocalizedString(
            "application.settings.transparency",
            comment: "Portal background transparency setting"
        ))
        slider.setAccessibilityValue(backgroundStyleTitle(values[selectedIndex]))
        transparencyControl = slider
        updateTransparencyControl()
        return slider
    }

    private func updateTransparencyControl() {
        let enabled = preferencesController.portalAppearance.surfaceStyle.supportsTransparency
        transparencyControl?.isEnabled = enabled
        transparencyControl?.toolTip = enabled ? nil : NSLocalizedString(
            "application.settings.transparency.opaque_hint",
            comment: "Why transparency is unavailable for an opaque surface"
        )
    }

    private func discreteSlider(
        identifier: String,
        value: Int,
        maximum: Int,
        neutralValue: Int,
        action: Selector
    ) -> NSSlider {
        let slider = NSSlider(
            value: Double(value),
            minValue: 0,
            maxValue: Double(maximum),
            target: self,
            action: action
        )
        slider.identifier = NSUserInterfaceItemIdentifier(identifier)
        slider.numberOfTickMarks = maximum + 1
        slider.allowsTickMarkValuesOnly = true
        slider.tickMarkPosition = .below
        slider.neutralValue = Double(neutralValue)
        slider.tintProminence = .secondary
        slider.widthAnchor.constraint(equalToConstant: 180).isActive = true
        return slider
    }

    private func spacingSlider() -> NSSlider {
        let values = PortalSpacing.selectableCases
        let selectedIndex = values.firstIndex(
            of: preferencesController.portalAppearance.spacing
        ) ?? PortalSpacing.medium.rawValue
        let slider = discreteSlider(
            identifier: "application-settings.spacing",
            value: selectedIndex,
            maximum: values.count - 1,
            neutralValue: PortalAppearancePreferences.defaults.spacing.rawValue,
            action: #selector(changeSpacing(_:))
        )
        slider.setAccessibilityLabel(NSLocalizedString(
            "application.settings.spacing",
            comment: "Portal spacing setting"
        ))
        slider.setAccessibilityValue(spacingTitle(values[selectedIndex]))
        return slider
    }

    private func cornerRadiusSlider() -> NSSlider {
        let values = PortalCornerRadius.allCases
        let selectedIndex = values.firstIndex(
            of: preferencesController.portalAppearance.cornerRadius
        ) ?? values.count - 1
        let slider = discreteSlider(
            identifier: "application-settings.corner-radius",
            value: selectedIndex,
            maximum: values.count - 1,
            neutralValue: PortalCornerRadius.medium.rawValue,
            action: #selector(changeCornerRadius(_:))
        )
        slider.setAccessibilityLabel(NSLocalizedString(
            "application.settings.corner_radius",
            comment: "Portal corner radius setting"
        ))
        slider.setAccessibilityValue(cornerRadiusTitle(values[selectedIndex]))
        return slider
    }

    private func shadowSwitch() -> NSSwitch {
        let control = NSSwitch()
        control.identifier = NSUserInterfaceItemIdentifier("application-settings.shadow")
        control.controlSize = .small
        control.state = preferencesController.portalAppearance.shadowEnabled ? .on : .off
        control.target = self
        control.action = #selector(changeShadow(_:))
        control.setAccessibilityLabel(NSLocalizedString(
            "application.settings.shadow",
            comment: "Portal shadow setting"
        ))
        return control
    }

    private func showAbout() {
        let iconView = NSImageView(image: applicationIcon)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityLabel(metadata.name)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 112),
            iconView.heightAnchor.constraint(equalToConstant: 112),
        ])

        let nameLabel = NSTextField(labelWithString: metadata.name)
        nameLabel.font = .systemFont(ofSize: 30, weight: .bold)
        nameLabel.alignment = .center

        let versionBadge = VersionBadgeView(text: metadata.versionAndBuild)

        let checkForUpdatesButton = NSButton(
            title: NSLocalizedString(
                "application.settings.check_for_updates",
                comment: "Check for application updates"
            ),
            target: self,
            action: #selector(checkForUpdates(_:))
        )
        checkForUpdatesButton.identifier = NSUserInterfaceItemIdentifier(
            "application-settings.check-for-updates"
        )
        checkForUpdatesButton.bezelStyle = .rounded
        checkForUpdatesButton.isEnabled = canCheckForUpdates()
        self.checkForUpdatesButton = checkForUpdatesButton

        let copyrightLabel = NSTextField(wrappingLabelWithString: metadata.copyright)
        copyrightLabel.font = .systemFont(ofSize: 12)
        copyrightLabel.textColor = .tertiaryLabelColor
        copyrightLabel.alignment = .center
        copyrightLabel.maximumNumberOfLines = 2

        let aboutStack = NSStackView(views: [
            iconView,
            nameLabel,
            versionBadge,
            checkForUpdatesButton,
            copyrightLabel,
        ])
        aboutStack.orientation = .vertical
        aboutStack.alignment = .centerX
        aboutStack.spacing = 10
        aboutStack.setCustomSpacing(16, after: versionBadge)
        aboutStack.setCustomSpacing(20, after: checkForUpdatesButton)

        let container = NSView()
        container.addSubview(aboutStack)
        aboutStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(container)
        NSLayoutConstraint.activate([
            aboutStack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            aboutStack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            aboutStack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor),
            aboutStack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            container.heightAnchor.constraint(equalTo: view.heightAnchor, constant: -37),
        ])
        container.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    func updateCanCheckForUpdates(_ canCheck: Bool) {
        checkForUpdatesButton?.isEnabled = canCheck
    }

    @objc
    private func checkForUpdates(_ sender: NSButton) {
        guard canCheckForUpdates() else { return }
        onCheckForUpdates()
    }

    private func settingRow(title: String, control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.alignment = .left
        label.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label, spacer, control])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        return row
    }

    private func addSection(title: String, card: ApplicationSettingsCardView) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        label.alignment = .left

        let header = NSView()
        header.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            header.heightAnchor.constraint(equalToConstant: 24),
        ])
        contentStack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        contentStack.setCustomSpacing(6, after: header)
        contentStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    @objc private func changeLaunchAtLogin(_ sender: NSSwitch) {
        do {
            try launchAtLoginController.setEnabled(sender.state == .on)
            sender.state = launchAtLoginController.isEnabled ? .on : .off
        } catch {
            sender.state = launchAtLoginController.isEnabled ? .on : .off
            presentLaunchAtLoginError(error)
        }
    }

    @objc private func changeLanguage(_ sender: NSPopUpButton) {
        guard
            let rawValue = sender.selectedItem?.representedObject as? String,
            let language = ApplicationLanguage(rawValue: rawValue),
            languageController.setSelectedLanguage(language)
        else {
            return
        }
        presentLanguageRestartPrompt()
    }

    private func presentLanguageRestartPrompt() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString(
            "application.settings.language.restart_title",
            comment: "Relaunch prompt after an application language change"
        )
        alert.informativeText = NSLocalizedString(
            "application.settings.language.restart_message",
            comment: "Application language relaunch explanation"
        )
        alert.addButton(withTitle: NSLocalizedString(
            "application.settings.language.done",
            comment: "Confirm relaunch after changing the application language"
        ))
        alert.addButton(withTitle: NSLocalizedString(
            "application.settings.language.later",
            comment: "Keep the application running after changing its language"
        ))
        guard let window = view.window else { return }
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            self.applicationRelauncher.requestRelaunch()
        }
    }

    private func languageTitle(_ language: ApplicationLanguage) -> String {
        switch language {
        case .system:
            NSLocalizedString(
                "application.settings.language.system",
                comment: "Follow the system application language"
            )
        case .english:
            "English"
        case .simplifiedChinese:
            "简体中文"
        case .traditionalChinese:
            "繁體中文"
        }
    }

    @objc private func importLayout(_ sender: NSButton) {
        guard let window = view.window else { return }
        layoutBackupController.beginImport(from: window)
    }

    @objc private func exportLayout(_ sender: NSButton) {
        guard let window = view.window else { return }
        layoutBackupController.beginExport(from: window)
    }

    @objc private func repairPanelPositions(_ sender: NSButton) {
        guard let window = view.window else { return }
        sender.isEnabled = false
        Task { [weak self, weak sender, weak window] in
            guard let self else { return }
            defer { sender?.isEnabled = true }
            do {
                let count = try await panelPositionRepairer.repairPanelPositions()
                presentPositionRepairResult(count: count, from: window)
            } catch {
                presentPositionRepairError(error, from: window)
            }
        }
    }

    private func presentPositionRepairResult(count: Int, from window: NSWindow?) {
        guard let window, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = count == 0
            ? NSLocalizedString(
                "application.settings.position_repair.no_changes",
                comment: "No panel positions needed repair"
            )
            : NSLocalizedString(
                "application.settings.position_repair.completed",
                comment: "Panel position repair completed"
            )
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "Dismiss alert"))
        alert.beginSheetModal(for: window)
    }

    private func presentPositionRepairError(_ error: Error, from window: NSWindow?) {
        let alert = NSAlert(error: error)
        alert.messageText = NSLocalizedString(
            "application.settings.position_repair.error",
            comment: "Panel position repair error title"
        )
        if let window, window.isVisible {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @objc private func changeIconSize(_ sender: NSSlider) {
        let values: [IconSize] = [.small, .medium, .large]
        let index = Int(sender.doubleValue.rounded())
        guard values.indices.contains(index) else { return }
        let iconSize = values[index]
        if preferencesController.setPortalIconSize(iconSize) {
            sender.setAccessibilityValue(iconSizeTitle(iconSize))
        } else {
            sender.doubleValue = Double(
                values.firstIndex(of: preferencesController.portalAppearance.iconSize) ?? 1
            )
        }
    }

    @objc private func changeSurfaceStyle(_ sender: NSPopUpButton) {
        guard let value = sender.selectedItem?.representedObject as? String,
              let style = PortalSurfaceStyle(rawValue: value) else { return }
        if !preferencesController.setPortalSurfaceStyle(style) {
            sender.selectItem(withTitle: preferencesController.portalAppearance.surfaceStyle.title)
        }
        updateTransparencyControl()
    }

    @objc private func changeBackgroundStyle(_ sender: NSSlider) {
        let values = PortalBackgroundStyle.selectableCases
        let index = Int(sender.doubleValue.rounded())
        guard values.indices.contains(index) else { return }
        let backgroundStyle = values[index]
        if preferencesController.setPortalBackgroundStyle(backgroundStyle) {
            sender.setAccessibilityValue(backgroundStyleTitle(backgroundStyle))
        } else {
            sender.doubleValue = Double(
                values.firstIndex(of: preferencesController.portalAppearance.backgroundStyle)
                    ?? values.count - 1
            )
        }
    }

    @objc private func changeCornerRadius(_ sender: NSSlider) {
        let values = PortalCornerRadius.allCases
        let index = Int(sender.doubleValue.rounded())
        guard values.indices.contains(index) else { return }
        let cornerRadius = values[index]
        if preferencesController.setPortalCornerRadius(cornerRadius) {
            sender.setAccessibilityValue(cornerRadiusTitle(cornerRadius))
        } else {
            sender.doubleValue = Double(preferencesController.portalAppearance.cornerRadius.rawValue)
        }
    }

    @objc private func changeShadow(_ sender: NSSwitch) {
        if !preferencesController.setPortalShadowEnabled(sender.state == .on) {
            sender.state = preferencesController.portalAppearance.shadowEnabled ? .on : .off
        }
    }

    @objc private func changeSpacing(_ sender: NSSlider) {
        let values = PortalSpacing.selectableCases
        let index = Int(sender.doubleValue.rounded())
        guard values.indices.contains(index) else { return }
        let spacing = values[index]
        if preferencesController.setPortalSpacing(spacing) {
            sender.setAccessibilityValue(spacingTitle(spacing))
        } else {
            sender.doubleValue = Double(preferencesController.portalAppearance.spacing.rawValue)
        }
    }

    private func cornerRadiusTitle(_ cornerRadius: PortalCornerRadius) -> String {
        String(
            format: NSLocalizedString(
                "application.settings.corner_radius_value",
                comment: "Portal corner radius accessibility value"
            ),
            Int(cornerRadius.points)
        )
    }

    private func spacingTitle(_ spacing: PortalSpacing) -> String {
        String(
            format: NSLocalizedString(
                "application.settings.spacing_value",
                comment: "Portal spacing accessibility value"
            ),
            Int(spacing.points)
        )
    }

    private func iconSizeTitle(_ iconSize: IconSize) -> String {
        switch iconSize {
        case .small:
            NSLocalizedString("application.settings.content_size.small", comment: "Small content size")
        case .medium:
            NSLocalizedString("application.settings.content_size.medium", comment: "Medium content size")
        case .large:
            NSLocalizedString("application.settings.content_size.large", comment: "Large content size")
        default:
            NSLocalizedString("application.settings.content_size.medium", comment: "Medium content size")
        }
    }

    private func backgroundStyleTitle(_ style: PortalBackgroundStyle) -> String {
        switch style {
        case .highestTransparency:
            NSLocalizedString("application.settings.transparency.highest", comment: "Highest transparency")
        case .maximumTransparency:
            NSLocalizedString("application.settings.transparency.maximum", comment: "Maximum transparency")
        case .highTransparency:
            NSLocalizedString("application.settings.transparency.high", comment: "High transparency")
        case .standard:
            NSLocalizedString("application.settings.transparency.standard", comment: "Standard transparency")
        case .lowTransparency:
            NSLocalizedString("application.settings.transparency.low", comment: "Low transparency")
        case .minimumTransparency:
            NSLocalizedString("application.settings.transparency.minimum", comment: "Minimum transparency")
        }
    }

    private func presentLaunchAtLoginError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString(
            "application.settings.launch_at_login_error",
            comment: "Launch at login error title"
        )
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "OK button"))
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
