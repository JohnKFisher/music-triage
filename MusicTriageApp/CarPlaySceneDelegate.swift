import CarPlay
import Combine
import OSLog
import UIKit

@MainActor
final class MusicTriageApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if connectingSceneSession.role == .carTemplateApplication {
            let configuration = UISceneConfiguration(
                name: "Music Triage CarPlay",
                sessionRole: connectingSceneSession.role
            )
            configuration.sceneClass = CPTemplateApplicationScene.self
            configuration.delegateClass = CarPlaySceneDelegate.self
            return configuration
        }

        return UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    }
}

@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPInterfaceControllerDelegate {
    private let model = AppModel.shared
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "MusicTriage",
        category: "CarPlay"
    )
    private var interfaceController: CPInterfaceController?
    private var gridTemplate: CPGridTemplate?
    private var detailsTemplate: CPListTemplate?
    private var optionsTemplate: CPListTemplate?
    private var artworkCache: (reference: TrackReference, image: UIImage)?
    private var modelObservation: AnyCancellable?
    private var lastScreenState: CarPlayScreenState?
    private var connectionToken: UUID?
    private var rootTemplatePresented = false
    private var isSceneActive = false
    private var carContentStyle: UIUserInterfaceStyle = .unspecified

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        modelObservation?.cancel()
        modelObservation = nil
        gridTemplate = nil
        detailsTemplate = nil
        optionsTemplate = nil
        artworkCache = nil
        lastScreenState = nil
        rootTemplatePresented = false
        let token = UUID()
        connectionToken = token
        self.interfaceController = interfaceController
        carContentStyle = templateApplicationScene.contentStyle
        interfaceController.delegate = self

        let initialState = model.carPlayScreenState
        let template = makeGridTemplate(for: initialState)
        let initialStateSummary = "Scene connected; requesting root template (track observed: \(initialState.reference != nil), playback controls: \(initialState.hasPlaybackControls))."
        model.recordCarPlayDiagnostic(initialStateSummary)
        logger.info(
            "CarPlay scene connected; submitting root template (trackObserved: \(initialState.reference != nil, privacy: .public), playbackControls: \(initialState.hasPlaybackControls, privacy: .public))"
        )
        interfaceController.setRootTemplate(template, animated: false) { [weak self] success, error in
            guard let self,
                  self.connectionToken == token,
                  self.interfaceController === interfaceController else {
                return
            }
            guard success else {
                if let error {
                    let presentationError = error as NSError
                    let errorSummary = "Root template failed: \(presentationError.domain) (\(presentationError.code)): \(presentationError.localizedDescription)"
                    self.model.recordCarPlayDiagnostic(errorSummary)
                    self.logger.error(
                        "CarPlay root template failed: \(presentationError.domain, privacy: .public) (\(presentationError.code, privacy: .public)): \(presentationError.localizedDescription, privacy: .private)"
                    )
                } else {
                    self.model.recordCarPlayDiagnostic("Root template failed without error details.")
                    self.logger.error("CarPlay root template failed without error details")
                }
                return
            }

            self.rootTemplatePresented = true
            self.model.recordCarPlayDiagnostic("Root template presented successfully.")
            self.logger.info("CarPlay root template presented successfully")
            self.gridTemplate = template
            self.lastScreenState = initialState
            self.modelObservation = self.model.objectWillChange.sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshTemplateIfNeeded()
                }
            }
            self.model.recordCarPlayDiagnostic("Starting playback observation.")
            self.logger.info("Starting playback observation after root presentation")
            let didStartModel = self.model.start()
            if self.isSceneActive {
                self.model.handleCarPlaySceneActive(true, refreshPlayback: !didStartModel)
            }
            self.model.recordCarPlayDiagnostic("Playback observation startup returned.")
            self.logger.info("Playback observation startup returned")
            self.refreshTemplateIfNeeded()
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        guard self.interfaceController === interfaceController else { return }
        disconnect()
    }

    func templateDidAppear(_ template: CPTemplate, animated: Bool) {
        guard template === interfaceController?.rootTemplate else { return }
        model.recordCarPlayDiagnostic("Root template appeared on the CarPlay display.")
        logger.info("CarPlay root template appeared")
    }

    func templateDidDisappear(_ template: CPTemplate, animated: Bool) {
        guard let interfaceController, !interfaceController.templates.contains(where: { $0 === template }) else { return }
        if template === detailsTemplate { detailsTemplate = nil }
        if template === optionsTemplate { optionsTemplate = nil }
    }

    func contentStyleDidChange(_ contentStyle: UIUserInterfaceStyle) {
        carContentStyle = contentStyle
        // Every tile is a pre-rendered image, so redraw all of them for the new style.
        lastScreenState = nil
        refreshTemplateIfNeeded()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        isSceneActive = true
        model.recordCarPlayDiagnostic("Scene became active.")
        logger.info("CarPlay scene became active")
        model.handleCarPlaySceneActive(true, refreshPlayback: rootTemplatePresented)
    }

    func sceneWillResignActive(_ scene: UIScene) {
        isSceneActive = false
        model.recordCarPlayDiagnostic("Scene will resign active.")
        logger.info("CarPlay scene will resign active")
        model.handleCarPlaySceneActive(false)
    }

    private func disconnect() {
        connectionToken = nil
        rootTemplatePresented = false
        isSceneActive = false
        carContentStyle = .unspecified
        model.handleCarPlaySceneActive(false)
        modelObservation?.cancel()
        modelObservation = nil
        gridTemplate = nil
        detailsTemplate = nil
        optionsTemplate = nil
        artworkCache = nil
        lastScreenState = nil
        interfaceController = nil
    }

    private func refreshTemplateIfNeeded() {
        guard let gridTemplate else { return }
        let state = model.carPlayScreenState
        guard state != lastScreenState else { return }

        lastScreenState = state
        gridTemplate.updateTitle(gridTitle(for: state))
        gridTemplate.updateGridButtons(makeGridButtons(for: state))
        detailsTemplate?.updateSections(makeDetailsSections(for: state))
        optionsTemplate?.updateSections(makeOptionsSections(for: state))
        model.recordCarPlayDiagnostic(
            "List updated (track observed: \(state.reference != nil), playback controls: \(state.hasPlaybackControls), primary action enabled: \(state.canTriggerPrimaryAction), triage action enabled: \(state.canTriggerTriageAction))."
        )
        logger.info(
            "CarPlay list updated (trackObserved: \(state.reference != nil, privacy: .public), playbackControls: \(state.hasPlaybackControls, privacy: .public), primaryActionEnabled: \(state.canTriggerPrimaryAction, privacy: .public), triageActionEnabled: \(state.canTriggerTriageAction, privacy: .public))"
        )
    }

    private func gridTitle(for state: CarPlayScreenState) -> String {
        state.reference == nil ? "Music Triage" : "\(state.title) — \(state.artist)"
    }

    private func makeGridTemplate(for state: CarPlayScreenState) -> CPGridTemplate {
        let template = CPGridTemplate(title: gridTitle(for: state), gridButtons: makeGridButtons(for: state))
        template.trailingNavigationBarButtons = [
            CPBarButton(title: "Options") { [weak self] _ in
                self?.showOptions()
            }
        ]
        return template
    }

    // MARK: Grid

    /// Song, KEEP/ADD, TRIAGE on top; transport below. Preferences live behind the Options bar button.
    private func makeGridButtons(for state: CarPlayScreenState) -> [CPGridButton] {
        let renderer = tileRenderer
        let size = gridImageSize
        let palette = renderer.palette

        let song = CPGridButton(
            titleVariants: songTitleVariants(for: state),
            image: songTileImage(for: state, size: size)
        ) { [weak self] _ in
            self?.showDetails()
        }

        let primaryKind = state.primaryAction ?? .keep
        let isKept = primaryKind == .keep && state.songStatus == .keeper
        let primary = actionButton(
            titleVariants: [isKept ? "KEPT" : state.primaryActionTitle],
            image: renderer.actionTile(
                symbol: primaryKind == .add ? "plus" : "checkmark",
                tint: primaryKind == .add ? palette.add : palette.keep,
                filled: isKept,
                size: size
            ),
            action: state.primaryAction,
            reference: state.reference,
            enabled: state.canTriggerPrimaryAction
        )

        let isTriaged = state.songStatus == .triaged
        let triage = actionButton(
            titleVariants: [isTriaged ? "TRIAGED" : "TRIAGE"],
            image: renderer.actionTile(symbol: "minus", tint: palette.triage, filled: isTriaged, size: size),
            action: .delete,
            reference: state.reference,
            enabled: state.canTriggerTriageAction
        )

        func transport(_ title: String, symbol: String, perform: @escaping @MainActor (AppModel) -> Void) -> CPGridButton {
            let button = CPGridButton(
                titleVariants: [title],
                image: renderer.transportTile(symbol: symbol, size: size)
            ) { [weak self] _ in
                guard let self else { return }
                perform(self.model)
            }
            button.isEnabled = state.hasPlaybackControls
            return button
        }

        return [
            song, primary, triage,
            transport("Previous", symbol: "backward.end.fill") { $0.skipPrevious() },
            transport(state.isPlaying ? "Pause" : "Play", symbol: state.isPlaying ? "pause.fill" : "play.fill") { $0.playPause() },
            transport("Next", symbol: "forward.end.fill") { $0.skipNext() }
        ]
    }

    private func actionButton(
        titleVariants: [String], image: UIImage, action: TrackActionKind?,
        reference: TrackReference?, enabled: Bool
    ) -> CPGridButton {
        let button = CPGridButton(titleVariants: titleVariants, image: image) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let action, let reference else {
                    return
                }
                let accepted = self.model.handlePrimaryAction(
                    action,
                    source: .carPlay,
                    expectedReference: reference
                )
                self.model.recordCarPlayDiagnostic(
                    accepted ? "CarPlay tag action started." : "CarPlay tag action rejected by current-track verification."
                )
                self.refreshTemplateIfNeeded()
            }
        }
        button.isEnabled = enabled && action != nil && reference != nil
        return button
    }

    private func songTitleVariants(for state: CarPlayScreenState) -> [String] {
        switch state.feedbackStyle {
        case .keepSuccess:
            return ["Saved to Keepers", "Saved"]
        case .deleteSuccess:
            return ["Sent to Triage", "Sent"]
        case .addSuccess:
            return ["Added to Library", "Added"]
        case .failure:
            return [state.feedback ?? "Didn’t save", "Failed"]
        case .neutral, nil:
            break
        }

        switch state.songStatus {
        case .nothingPlaying: return ["Play in Music", "No song"]
        case .accessNeeded: return ["Set up on iPhone", "Set up"]
        case .accessRestricted: return ["Access restricted", "Restricted"]
        case .checking: return ["Checking song…", "Checking…"]
        case .saving: return ["Saving…"]
        case .unverifiable: return ["Can’t verify song", "Can’t verify"]
        case .notInLibrary: return ["Not in Library", "Not in library"]
        case .unsorted: return ["Unsorted"]
        case .keeper: return ["In Keepers", "Keeper"]
        case .triaged: return ["In Music Triage", "Triaged"]
        case .membershipPending: return ["Checking lists…", "Checking…"]
        }
    }

    private func songTileImage(for state: CarPlayScreenState, size: CGSize) -> UIImage {
        let renderer = tileRenderer
        let palette = renderer.palette
        switch state.songStatus {
        case .accessNeeded:
            return renderer.noticeTile(symbol: "iphone", tint: palette.add, size: size)
        case .accessRestricted:
            return renderer.noticeTile(symbol: "lock", tint: palette.add, size: size)
        case .unverifiable:
            return renderer.noticeTile(symbol: "exclamationmark.triangle", tint: palette.add, size: size)
        case .nothingPlaying:
            return renderer.songTile(artwork: nil, badge: nil, dimmed: false, size: size)
        case .checking, .saving, .membershipPending:
            return renderer.songTile(artwork: artwork(for: state.reference), badge: .working, dimmed: true, size: size)
        case .notInLibrary:
            return renderer.songTile(artwork: artwork(for: state.reference), badge: .add, dimmed: false, size: size)
        case .unsorted:
            return renderer.songTile(artwork: artwork(for: state.reference), badge: nil, dimmed: false, size: size)
        case .keeper:
            return renderer.songTile(artwork: artwork(for: state.reference), badge: .keeper, dimmed: false, size: size)
        case .triaged:
            return renderer.songTile(artwork: artwork(for: state.reference), badge: .triaged, dimmed: false, size: size)
        }
    }

    /// Artwork is only ever fetched for the verified reference, so the Song tile can't show
    /// another song's cover. A missing cover is retried on the next refresh.
    private func artwork(for reference: TrackReference?) -> UIImage? {
        guard let reference else { return nil }
        if let cached = artworkCache, cached.reference == reference {
            return cached.image
        }
        let side = max(gridImageSize.width, CPListItem.maximumImageSize.width)
        guard let image = model.carPlayArtworkImage(for: reference, size: CGSize(width: side, height: side)) else {
            return nil
        }
        artworkCache = (reference, image)
        return image
    }

    // MARK: Pushed lists

    private func showDetails() {
        guard let interfaceController, interfaceController.topTemplate !== detailsTemplate else { return }
        let details = CPListTemplate(title: "Song", sections: makeDetailsSections(for: model.carPlayScreenState))
        detailsTemplate = details
        interfaceController.pushTemplate(details, animated: true) { [weak self, weak details] success, error in
            guard let self, self.detailsTemplate === details else { return }
            if !success {
                self.detailsTemplate = nil
                self.model.recordCarPlayDiagnostic("Details presentation failed: \(error?.localizedDescription ?? "unknown error").")
            }
        }
    }

    private func showOptions() {
        guard let interfaceController, interfaceController.topTemplate !== optionsTemplate else { return }
        let options = CPListTemplate(title: "Options", sections: makeOptionsSections(for: model.carPlayScreenState))
        optionsTemplate = options
        interfaceController.pushTemplate(options, animated: true) { [weak self, weak options] success, error in
            guard let self, self.optionsTemplate === options else { return }
            if !success {
                self.optionsTemplate = nil
                self.model.recordCarPlayDiagnostic("Options presentation failed: \(error?.localizedDescription ?? "unknown error").")
            }
        }
    }

    private func makeDetailsSections(for state: CarPlayScreenState) -> [CPListSection] {
        let renderer = tileRenderer
        let palette = renderer.palette
        let imageSize = CPListItem.maximumImageSize

        func row(_ title: String, _ detail: String?, image: UIImage?) -> CPListItem {
            let item = CPListItem(text: title, detailText: detail, image: image)
            item.isEnabled = false
            return item
        }

        let songImage = renderer.songTile(artwork: artwork(for: state.reference), badge: nil, dimmed: false, size: imageSize)
        var items = [row(state.title, state.artist, image: songImage)]

        let statusTitle = songTitleVariants(for: state).first ?? state.status
        let membershipDetail: String?
        let statusIcon: UIImage
        switch state.songStatus {
        case .unsorted:
            membershipDetail = "Not in Keepers or Music Triage"
            statusIcon = renderer.listIcon(symbol: "circle.dashed", tint: palette.muted, size: imageSize)
        case .keeper:
            membershipDetail = "In your Keepers playlist"
            statusIcon = renderer.listIcon(symbol: "checkmark", tint: palette.keep, size: imageSize)
        case .triaged:
            membershipDetail = "In your Music Triage playlist"
            statusIcon = renderer.listIcon(symbol: "minus", tint: palette.triage, size: imageSize)
        case .notInLibrary:
            membershipDetail = "ADD puts it in your library"
            statusIcon = renderer.listIcon(symbol: "plus", tint: palette.add, size: imageSize)
        case .membershipPending:
            membershipDetail = state.membership ?? "Checking your playlists"
            statusIcon = renderer.listIcon(symbol: "ellipsis", tint: palette.info, size: imageSize)
        case .nothingPlaying, .accessNeeded, .accessRestricted, .checking, .saving, .unverifiable:
            membershipDetail = nil
            statusIcon = renderer.listIcon(symbol: "info", tint: palette.info, size: imageSize)
        }
        if let membershipDetail {
            items.append(row(statusTitle, membershipDetail, image: statusIcon))
            items.append(row(state.status, nil, image: renderer.listIcon(symbol: "checkmark.shield", tint: palette.info, size: imageSize)))
        } else {
            items.append(row(statusTitle, state.status, image: statusIcon))
        }

        if let feedback = state.feedback {
            let failed = state.feedbackStyle == .failure
            items.append(row(
                feedback,
                state.feedbackDetail,
                image: renderer.listIcon(
                    symbol: failed ? "exclamationmark" : "clock.arrow.circlepath",
                    tint: failed ? palette.triage : palette.muted,
                    size: imageSize
                )
            ))
        }
        return [CPListSection(items: items)]
    }

    private func makeOptionsSections(for state: CarPlayScreenState) -> [CPListSection] {
        let renderer = tileRenderer
        let imageSize = CPListItem.maximumImageSize

        func toggleRow(
            _ title: String, detail: String, symbol: String, isOn: Bool,
            toggle: @escaping @MainActor (AppModel) -> Void
        ) -> CPListItem {
            let item = CPListItem(
                text: title,
                detailText: "\(isOn ? "On" : "Off") · \(detail)",
                image: renderer.listIcon(symbol: symbol, tint: isOn ? renderer.palette.toggleOn : renderer.palette.muted, size: imageSize),
                accessoryImage: renderer.toggle(isOn: isOn),
                accessoryType: .none
            )
            item.handler = { [weak self] _, completion in
                if let self {
                    toggle(self.model)
                }
                completion()
            }
            return item
        }

        let afterTag = toggleRow(
            "Skip to the next song",
            detail: "After KEEP, TRIAGE or ADD",
            symbol: "forward.end.fill",
            isOn: state.autoSkipEnabled
        ) { model in
            model.setAutoSkipEnabled(!model.autoSkipEnabled)
        }
        let skipTagged = toggleRow(
            "Skip already-tagged songs",
            detail: "Already in Keepers or Music Triage",
            symbol: "tag",
            isOn: state.skipAlreadyTaggedEnabled
        ) { model in
            model.setSkipAlreadyTaggedEnabled(!model.skipAlreadyTaggedEnabled)
        }
        return [
            CPListSection(items: [afterTag], header: "After you tag a song", sectionIndexTitle: nil),
            CPListSection(items: [skipTagged], header: "While listening", sectionIndexTitle: nil)
        ]
    }

    // MARK: Drawing

    private var tileRenderer: CarPlayTileRenderer {
        let carTraits = interfaceController?.carTraitCollection
        let style = carContentStyle == .unspecified ? (carTraits?.userInterfaceStyle ?? .dark) : carContentStyle
        let scale = carTraits?.displayScale ?? 0
        return CarPlayTileRenderer(
            palette: CarPlayPalette(isDark: style != .light),
            scale: scale > 0 ? scale : 2
        )
    }

    private var gridImageSize: CGSize {
        if #available(iOS 26.0, *) {
            let size = CPGridTemplate.maximumGridButtonImageSize
            if size.width > 0, size.height > 0 { return size }
        }
        return CGSize(width: 54, height: 54)
    }
}

/// Colors match the iPhone's Neon Horizon palette, with darker variants for a light car display.
private struct CarPlayPalette {
    let isDark: Bool

    var keep: UIColor { color(dark: (0.26, 0.94, 0.55), light: (0.0, 0.39, 0.18)) }
    var triage: UIColor { color(dark: (1.0, 0.32, 0.36), light: (0.65, 0.07, 0.12)) }
    var add: UIColor { color(dark: (1.0, 0.76, 0.28), light: (0.52, 0.30, 0.0)) }
    var info: UIColor { color(dark: (0.19, 0.84, 1.0), light: (0.0, 0.35, 0.50)) }
    var toggleOn: UIColor { color(dark: (0.25, 0.72, 1.0), light: (0.0, 0.39, 0.78)) }
    var muted: UIColor { color(dark: (0.56, 0.56, 0.58), light: (0.39, 0.39, 0.41)) }
    var background: UIColor { isDark ? .black : .white }
    var neutralFill: UIColor { color(dark: (0.11, 0.11, 0.12), light: (0.95, 0.95, 0.97)) }
    var toggleOff: UIColor { color(dark: (0.23, 0.23, 0.24), light: (0.90, 0.90, 0.92)) }
    var glyph: UIColor { isDark ? .white : .black }
    /// Glyph color on a solid tint fill.
    var filledInk: UIColor { isDark ? UIColor(red: 0.02, green: 0.08, blue: 0.04, alpha: 1) : .white }
    var tintFillAlpha: CGFloat { isDark ? 0.16 : 0.12 }

    private func color(dark: (CGFloat, CGFloat, CGFloat), light: (CGFloat, CGFloat, CGFloat)) -> UIColor {
        let c = isDark ? dark : light
        return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
    }
}

/// Draws the CarPlay button and list images. CarPlay only accepts images for these, so the
/// tile shapes, tints and badges are rendered here at the car display's scale.
private struct CarPlayTileRenderer {
    enum Badge {
        case keeper
        case triaged
        case add
        case working
    }

    let palette: CarPlayPalette
    let scale: CGFloat

    func actionTile(symbol: String, tint: UIColor, filled: Bool, size: CGSize) -> UIImage {
        render(size) { tile in
            let side = tile.width
            let line = max(1.5, side / 56)
            let path = UIBezierPath(roundedRect: tile.insetBy(dx: line / 2, dy: line / 2), cornerRadius: side * 0.25)
            (filled ? tint : tint.withAlphaComponent(palette.tintFillAlpha)).setFill()
            path.fill()
            tint.setStroke()
            path.lineWidth = line
            path.stroke()
            drawSymbol(symbol, in: tile, pointSize: side * 0.4, weight: .bold, color: filled ? palette.filledInk : tint)
        }
    }

    func transportTile(symbol: String, size: CGSize) -> UIImage {
        render(size) { tile in
            palette.neutralFill.setFill()
            UIBezierPath(roundedRect: tile, cornerRadius: tile.width * 0.25).fill()
            drawSymbol(symbol, in: tile, pointSize: tile.width * 0.3, weight: .semibold, color: palette.glyph)
        }
    }

    func noticeTile(symbol: String, tint: UIColor, size: CGSize) -> UIImage {
        render(size) { tile in
            let side = tile.width
            let line = max(1.5, side / 56)
            let path = UIBezierPath(roundedRect: tile.insetBy(dx: line / 2, dy: line / 2), cornerRadius: side * 0.22)
            palette.neutralFill.setFill()
            path.fill()
            path.lineWidth = line
            path.setLineDash([side * 0.06, side * 0.045], count: 2, phase: 0)
            tint.setStroke()
            path.stroke()
            drawSymbol(symbol, in: tile, pointSize: side * 0.36, weight: .medium, color: tint)
        }
    }

    func songTile(artwork: UIImage?, badge: Badge?, dimmed: Bool, size: CGSize) -> UIImage {
        render(size) { tile in
            let side = tile.width
            let context = UIGraphicsGetCurrentContext()
            context?.saveGState()
            UIBezierPath(roundedRect: tile, cornerRadius: side * 0.22).addClip()
            if let artwork, artwork.size.width > 0, artwork.size.height > 0 {
                let fill = max(side / artwork.size.width, side / artwork.size.height)
                let drawn = CGSize(width: artwork.size.width * fill, height: artwork.size.height * fill)
                artwork.draw(in: CGRect(
                    x: tile.midX - drawn.width / 2, y: tile.midY - drawn.height / 2,
                    width: drawn.width, height: drawn.height
                ))
            } else {
                palette.neutralFill.setFill()
                UIRectFill(tile)
                drawSymbol("music.note", in: tile, pointSize: side * 0.34, weight: .medium, color: palette.muted)
            }
            if dimmed {
                palette.background.withAlphaComponent(0.55).setFill()
                UIRectFillUsingBlendMode(tile, .normal)
            }
            context?.restoreGState()

            guard let badge else { return }
            // CarPlay grid images can be as small as 40 pt, so the badge grows on small tiles to stay legible.
            let diameter = side * (side < 64 ? 0.44 : 0.34)
            let ring = max(1.5, side * 0.035)
            let outer = CGRect(x: tile.maxX - diameter, y: tile.maxY - diameter, width: diameter, height: diameter)
            palette.background.setFill()
            UIBezierPath(ovalIn: outer).fill()
            let (tint, symbol): (UIColor, String) = switch badge {
            case .keeper: (palette.keep, "checkmark")
            case .triaged: (palette.triage, "minus")
            case .add: (palette.add, "plus")
            case .working: (palette.info, "ellipsis")
            }
            let inner = outer.insetBy(dx: ring, dy: ring)
            tint.setFill()
            UIBezierPath(ovalIn: inner).fill()
            drawSymbol(symbol, in: inner, pointSize: inner.width * 0.46, weight: .heavy, color: palette.filledInk)
        }
    }

    func listIcon(symbol: String, tint: UIColor, size: CGSize) -> UIImage {
        render(size) { tile in
            tint.withAlphaComponent(palette.tintFillAlpha + 0.06).setFill()
            UIBezierPath(roundedRect: tile, cornerRadius: tile.width * 0.26).fill()
            drawSymbol(symbol, in: tile, pointSize: tile.width * 0.42, weight: .semibold, color: tint)
        }
    }

    func toggle(isOn: Bool) -> UIImage {
        let size = CGSize(width: 44, height: 26)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let track = CGRect(origin: .zero, size: size)
            (isOn ? palette.toggleOn : palette.toggleOff).setFill()
            UIBezierPath(roundedRect: track, cornerRadius: size.height / 2).fill()
            let knobSide = size.height - 4
            let knob = CGRect(
                x: isOn ? size.width - knobSide - 2 : 2, y: 2,
                width: knobSide, height: knobSide
            )
            UIColor.white.setFill()
            UIBezierPath(ovalIn: knob).fill()
            if !isOn && !palette.isDark {
                UIColor(white: 0, alpha: 0.12).setStroke()
                let outline = UIBezierPath(ovalIn: knob.insetBy(dx: 0.25, dy: 0.25))
                outline.lineWidth = 0.5
                outline.stroke()
            }
        }
    }

    /// Renders into a transparent canvas of `size`, centering a square tile in it.
    private func render(_ size: CGSize, draw: (CGRect) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let side = min(size.width, size.height)
            draw(CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side))
        }
    }

    private func drawSymbol(_ name: String, in rect: CGRect, pointSize: CGFloat, weight: UIImage.SymbolWeight, color: UIColor) {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let symbol = UIImage(systemName: name, withConfiguration: configuration)?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        let symbolSize = symbol.size
        symbol.draw(in: CGRect(
            x: rect.midX - symbolSize.width / 2, y: rect.midY - symbolSize.height / 2,
            width: symbolSize.width, height: symbolSize.height
        ))
    }
}
