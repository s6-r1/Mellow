import AppKit
import SwiftData
import SwiftUI

enum CourseModuleFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case resources = "Resources"
    case assignments = "Assignments"
    case interactive = "Quizzes & LTI"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .all:
            return "square.grid.2x2"
        case .resources:
            return "doc.richtext"
        case .assignments:
            return "tray.and.arrow.up"
        case .interactive:
            return "safari"
        }
    }

    func matches(_ module: CachedModule) -> Bool {
        switch self {
        case .all:
            return true
        case .resources:
            return ["resource", "folder", "page", "url", "book", "label"].contains(module.moduleType.lowercased())
        case .assignments:
            return module.moduleType.lowercased() == "assign"
        case .interactive:
            return module.requiresWebFallback
        }
    }
}

struct CourseDetailView: View {
    @Environment(\.modelContext) private var modelContext

    let course: CachedCourse
    let account: MoodleAccount?
    let searchText: String
    let activeDownloads: [DownloadTaskItem]
    var syncEngine: SyncEngine? = nil

    @State private var selectedFilter: CourseModuleFilter = .all
    @State private var selectedModule: CachedModule?
    @State private var cachedFileURLByModuleID: [String: URL] = [:]
    @State private var resolvedExternalURLByModuleID: [String: URL] = [:]
    @State private var resolvingModuleIDs: Set<String> = []
    @State private var loadingYouTubeVideoID: String?
    @State private var downloadingModuleIDs: Set<String> = []
    @State private var downloadErrorsByModuleID: [String: String] = [:]
    @State private var activeWebActivity: WebActivityRequest?
    @State private var inlineWebActivity: WebActivityRequest?
    @State private var activeYouTubeVideo: YouTubeVideoInfo?
    @State private var dismissedYouTubeModuleIDs: Set<String> = []
    @State private var webLoadGeneration = 0

    private var sortedSections: [CachedSection] {
        course.sections.sorted { $0.sectionIndex < $1.sectionIndex }
    }

    private var allModules: [CachedModule] {
        sortedSections.flatMap(\.modules)
    }

    private var filterOptions: [GlassFilterOption<CourseModuleFilter>] {
        CourseModuleFilter.allCases.map { filter in
            GlassFilterOption(
                id: filter,
                title: filter.rawValue,
                systemImage: filter.systemImage,
                count: allModules.filter { filter.matches($0) }.count
            )
        }
    }

    var body: some View {
        HSplitView {
            sectionListPane
                .frame(minWidth: 340, idealWidth: 420)
                .overlay(alignment: .bottom) {
                    DownloadProgressOverlay(downloads: activeDownloads)
                        .padding(.bottom, 16)
                }

            moduleInspectorPane
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.background)
        .navigationTitle(course.displayName)
        .sheet(item: $activeWebActivity) { request in
            WebActivitySheet(request: request)
        }
        .environment(\.openURL, OpenURLAction { url in
            openHyperlink(url, title: selectedModule?.name ?? url.host() ?? "Link")
            return .handled
        })
        .task(id: selectedModule?.compositeID) {
            guard let selectedModule else {
                inlineWebActivity = nil
                return
            }
            if let localPath = existingCachedURL(for: selectedModule) {
                cachedFileURLByModuleID[selectedModule.compositeID] = localPath
            }

            if isQuizModule(selectedModule),
               let activityURL = primaryActivityURL(for: selectedModule) {
                await loadInlineWebActivity(
                    for: activityURL,
                    title: selectedModule.name,
                    expectedModuleID: selectedModule.compositeID
                )
                return
            }

            if needsURLResolution(selectedModule),
               let account,
               let syncEngine,
               let activityURL = primaryActivityURL(for: selectedModule) {
                let targetModuleID = selectedModule.compositeID
                resolvingModuleIDs.insert(targetModuleID)
                let resolved = await syncEngine.resolveExternalOrRedirectURL(for: activityURL, account: account)
                if let resolved {
                    resolvedExternalURLByModuleID[targetModuleID] = resolved
                    if self.selectedModule?.compositeID == targetModuleID,
                       let yt = YouTubeURLParser.parse(resolved, title: selectedModule.name) {
                        loadingYouTubeVideoID = yt.videoID
                    }
                }
                resolvingModuleIDs.remove(targetModuleID)
            }
        }
    }

    private var sectionListPane: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                courseHeader

                if filteredSections.isEmpty {
                    ContentUnavailableView(
                        "No Matching Materials",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("Try clearing the search query or switching the filter dropdown above.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    ForEach(filteredSections, id: \.section.compositeID) { entry in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(entry.section.name)
                                .font(.headline)
                                .foregroundStyle(.primary)

                            if !entry.section.summary.isEmpty {
                                Text(RichTextLinkFormatter.attributedString(from: entry.section.summary))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)

                                let summaryLinks = RichTextLinkFormatter.extractLinks(from: entry.section.summary)
                                if !summaryLinks.isEmpty {
                                    sectionLinksWrap(summaryLinks)
                                }
                            }

                            VStack(spacing: 6) {
                                ForEach(entry.modules) { module in
                                    moduleRow(module)
                                }
                            }
                        }
                        .padding(14)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }
            .padding(20)
            .padding(.bottom, activeDownloads.isEmpty ? 20 : 84)
        }
    }

    private func sectionLinksWrap(_ links: [CourseHyperlink]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(links) { link in
                    let isYouTube = YouTubeURLParser.parse(link.url) != nil
                    Button {
                        openHyperlink(link.url, title: link.title)
                    } label: {
                        Label(
                            link.title,
                            systemImage: isYouTube ? "play.rectangle.fill" : "link"
                        )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(isYouTube ? Color.red : Color.accentColor)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            (isYouTube ? Color.red : Color.accentColor).opacity(0.12),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var courseHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(course.shortName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())

                if !course.categoryName.isEmpty {
                    Text(course.categoryName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                GlassFilterDropdown(options: filterOptions, selection: $selectedFilter)
                    .layoutPriority(1)
            }

            Text(course.fullName)
                .font(.title2.weight(.bold))

            if !course.summary.isEmpty {
                Text(RichTextLinkFormatter.attributedString(from: course.summary))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func moduleRow(_ module: CachedModule) -> some View {
        let isSelected = selectedModule?.compositeID == module.compositeID
        let isCached = existingCachedURL(for: module) != nil
        let links = moduleHyperlinks(for: module)
        let hasLinks = !links.isEmpty
        let youtubeVideos = youtubeVideos(from: links)
        let hasYouTube = !youtubeVideos.isEmpty

        return Button {
            webLoadGeneration += 1
            activeYouTubeVideo = nil
            dismissedYouTubeModuleIDs.remove(module.compositeID)
            if isQuizModule(module), let primaryURL = primaryActivityURL(for: module) {
                loadingYouTubeVideoID = nil
                if selectedModule?.compositeID != module.compositeID || inlineWebActivity == nil {
                    inlineWebActivity = WebActivityRequest(
                        title: module.name,
                        targetURL: primaryURL,
                        cookies: nil,
                        isPreparing: true,
                        statusMessage: "Loading \(module.name)…"
                    )
                }
            } else {
                inlineWebActivity = nil
                if needsURLResolution(module, existingVideos: youtubeVideos) {
                    resolvingModuleIDs.insert(module.compositeID)
                    loadingYouTubeVideoID = nil
                } else {
                    loadingYouTubeVideoID = youtubeVideos.first?.videoID
                }
            }
            selectedModule = module
        } label: {
            HStack(spacing: 12) {
                Image(systemName: iconName(for: module, hasYouTube: hasYouTube))
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.white : (hasYouTube && !module.isPDFResource ? Color.red : Color.accentColor))
                    .frame(width: 28, height: 28)
                    .background(
                        isSelected ? Color.accentColor : (hasYouTube && !module.isPDFResource ? Color.red : Color.accentColor).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(module.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(moduleTypeLabel(module.moduleType))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let fileName = module.fileName, !fileName.isEmpty {
                            Text("• \(fileName)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if hasYouTube {
                            Label("YouTube", systemImage: "play.rectangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .lineLimit(1)
                        } else if hasLinks && module.moduleType.lowercased() == "label" {
                            Text("• Contains links")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                if isCached {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Cached for this session")
                }

                if module.isCompleted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
            .padding(10)
            .background(
                isSelected ? Color.accentColor.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var moduleInspectorPane: some View {
        if let selectedModule,
           isQuizModule(selectedModule),
           let primaryURL = primaryActivityURL(for: selectedModule) {
            if let inlineWebActivity {
                WebActivityContentView(
                    request: inlineWebActivity,
                    showsDoneButton: false,
                    onDismiss: {
                        closeInlineWebActivity()
                    }
                )
                .id(inlineWebActivity.id)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Text(selectedModule.name)
                            .font(.headline)
                            .lineLimit(1)

                        Spacer()

                        Button {
                            NSWorkspace.shared.open(primaryURL)
                        } label: {
                            Label("Open in Browser", systemImage: "safari")
                        }
                        .buttonStyle(.glassProminent)

                        Button {
                            closeInlineWebActivity()
                        } label: {
                            Label("Close", systemImage: "xmark")
                        }
                        .buttonStyle(.glass)
                        .help("Close")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.bar)

                    Divider()

                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Loading \(selectedModule.name)…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
                }
            }
        } else if let inlineWebActivity {
            WebActivityContentView(
                request: inlineWebActivity,
                showsDoneButton: false,
                onDismiss: {
                    closeInlineWebActivity()
                }
            )
            .id(inlineWebActivity.id)
        } else if let selectedModule {
            let links = moduleHyperlinks(for: selectedModule)
            let moduleVideos = youtubeVideos(from: links)
            let inlineVideo = activeYouTubeVideo ?? (dismissedYouTubeModuleIDs.contains(selectedModule.compositeID) ? nil : moduleVideos.first)
            let isResolving = resolvingModuleIDs.contains(selectedModule.compositeID)
            let isWaitingForVideo = inlineVideo != nil && loadingYouTubeVideoID == inlineVideo?.videoID
            let isMaterialLoading = isResolving || isWaitingForVideo

            VStack(spacing: 0) {
                inspectorHeader(for: selectedModule)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(.bar)

                Divider()

                ZStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if !selectedModule.moduleDescription.isEmpty {
                                Text(RichTextLinkFormatter.attributedString(from: selectedModule.moduleDescription))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(14)
                                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }

                            inspectorContentSection(for: selectedModule)

                            if let inlineVideo {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Label("YouTube Video", systemImage: "play.rectangle.fill")
                                            .font(.headline)
                                            .foregroundStyle(.primary)

                                        Spacer()

                                        if moduleVideos.count > 1 {
                                            HStack(spacing: 6) {
                                                ForEach(Array(moduleVideos.enumerated()), id: \.element.id) { index, video in
                                                    let isCurrent = inlineVideo.videoID == video.videoID
                                                    Button("Video \(index + 1)") {
                                                        dismissedYouTubeModuleIDs.remove(selectedModule.compositeID)
                                                        loadingYouTubeVideoID = video.videoID
                                                        activeYouTubeVideo = video
                                                    }
                                                    .buttonStyle(.glass)
                                                    .controlSize(.small)
                                                    .tint(isCurrent ? .red : .secondary)
                                                }
                                            }
                                        }
                                    }

                                    YouTubePlayerView(
                                        video: inlineVideo,
                                        showsLoadingOverlay: !isMaterialLoading,
                                        onLoadingChanged: { isLoading in
                                            if !isLoading, loadingYouTubeVideoID == inlineVideo.videoID {
                                                loadingYouTubeVideoID = nil
                                            }
                                        }
                                    ) {
                                        if activeYouTubeVideo != nil {
                                            activeYouTubeVideo = nil
                                        }
                                        if loadingYouTubeVideoID == inlineVideo.videoID {
                                            loadingYouTubeVideoID = nil
                                        }
                                        dismissedYouTubeModuleIDs.insert(selectedModule.compositeID)
                                    }
                                }
                            }

                            if !links.isEmpty {
                                linkButtonsSection(links, module: selectedModule, activeVideoID: inlineVideo?.videoID)
                            }
                        }
                        .padding(24)
                        .padding(.bottom, 84)
                    }
                    .background(.background)

                    if isMaterialLoading {
                        materialLoadingOverlay(title: selectedModule.name)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeInOut(duration: 0.2), value: isMaterialLoading)
            }
        } else if let activeYouTubeVideo {
            let isVideoLoading = loadingYouTubeVideoID == activeYouTubeVideo.videoID

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                        .frame(width: 40, height: 40)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(activeYouTubeVideo.title ?? "YouTube Video")
                            .font(.headline)
                            .lineLimit(1)
                        Text("Inline Video Player")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        self.activeYouTubeVideo = nil
                        if loadingYouTubeVideoID == activeYouTubeVideo.videoID {
                            loadingYouTubeVideoID = nil
                        }
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("Close Video Player")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)

                Divider()

                ZStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            YouTubePlayerView(
                                video: activeYouTubeVideo,
                                showsLoadingOverlay: !isVideoLoading,
                                onLoadingChanged: { isLoading in
                                    if !isLoading, loadingYouTubeVideoID == activeYouTubeVideo.videoID {
                                        loadingYouTubeVideoID = nil
                                    }
                                }
                            ) {
                                self.activeYouTubeVideo = nil
                                if loadingYouTubeVideoID == activeYouTubeVideo.videoID {
                                    loadingYouTubeVideoID = nil
                                }
                            }
                        }
                        .padding(24)
                        .padding(.bottom, 84)
                    }
                    .background(.background)

                    if isVideoLoading {
                        materialLoadingOverlay(title: activeYouTubeVideo.title ?? "Video")
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeInOut(duration: 0.2), value: isVideoLoading)
            }
        } else {
            ContentUnavailableView(
                "Select a Course Item",
                systemImage: "doc.text",
                description: Text("Choose a lecture slide, video, link, assignment, or activity from the section list.")
            )
        }
    }

    private func materialLoadingOverlay(title: String) -> some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .opacity(0.95)

            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("Loading \(title)…")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        }
    }

    private func inspectorHeader(for module: CachedModule) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName(for: module))
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 42, height: 42)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(module.name)
                    .font(.title3.weight(.semibold))
                Text(moduleTypeLabel(module.moduleType))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !module.isPDFResource, let primaryURL = primaryActivityURL(for: module) {
                Button {
                    openInMellowWebView(url: primaryURL, title: module.name)
                } label: {
                    Label("Open in Mellow", systemImage: "safari")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            Button {
                closeOpenedInspector()
            } label: {
                Label("Close", systemImage: "xmark")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help("Close Item")
        }
    }

    @ViewBuilder
    private func inspectorContentSection(for module: CachedModule) -> some View {
        let cachedURL = existingCachedURL(for: module)
        let isDownloading = downloadingModuleIDs.contains(module.compositeID)
        let isResolving = resolvingModuleIDs.contains(module.compositeID)
        let errorMessage = downloadErrorsByModuleID[module.compositeID]
        let isPDF = module.isPDFResource || cachedURL?.pathExtension.lowercased() == "pdf"

        if isResolving {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading \(module.name)…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if isPDF || module.moduleType.lowercased() == "resource" {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(
                        isPDF ? "PDF Document" : "Course File",
                        systemImage: isPDF ? "doc.richtext" : "doc.fill"
                    )
                    .font(.headline)
                    Spacer()
                    if let fileSize = module.fileSize, fileSize > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if let fileName = module.fileName, !fileName.isEmpty {
                    Text(fileName)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                HStack(spacing: 10) {
                    if isPDF {
                        if isDownloading {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Opening PDF in Preview…")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        } else if cachedURL != nil || module.fileURLString != nil || module.webURLString != nil {
                            Button {
                                Task {
                                    await openPDFInPreview(for: module)
                                }
                            } label: {
                                Label("Open in Preview", systemImage: "arrow.up.forward.app")
                            }
                            .buttonStyle(.glassProminent)
                        }
                    } else if let cachedURL {
                        Button {
                            NSWorkspace.shared.open(cachedURL)
                        } label: {
                            Label("Open File", systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(.glassProminent)

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([cachedURL])
                        } label: {
                            Label("Show in Finder", systemImage: "folder")
                        }
                        .buttonStyle(.glass)
                    } else if isDownloading {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Downloading file…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else if module.fileURLString != nil || module.webURLString != nil {
                        Button {
                            Task {
                                await downloadFile(for: module, reportErrors: true)
                            }
                        } label: {
                            Label("Download File", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.glassProminent)
                    }

                    if !module.isPDFResource, let webURL = primaryActivityURL(for: module), errorMessage != nil {
                        Button {
                            openInMellowWebView(url: webURL, title: module.name)
                        } label: {
                            Label("Open in Web View", systemImage: "safari")
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if module.requiresWebFallback || ["assign", "page", "forum", "folder", "book"].contains(module.moduleType.lowercased()) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Moodle Activity", systemImage: "safari")
                    .font(.headline)
                Text("Open this \(moduleTypeLabel(module.moduleType).lowercased()) inside Mellow's authenticated web view or your default browser.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if let webURL = primaryActivityURL(for: module) {
                    HStack(spacing: 10) {
                        Button {
                            openInMellowWebView(url: webURL, title: module.name)
                        } label: {
                            Label("Open in Mellow", systemImage: "safari")
                        }
                        .buttonStyle(.glassProminent)

                        Button {
                            NSWorkspace.shared.open(webURL)
                        } label: {
                            Label("Open in Browser", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func linkButtonsSection(_ links: [CourseHyperlink], module: CachedModule, activeVideoID: String?) -> some View {
        let visibleLinks = actionButtonLinks(from: links, for: module, activeVideoID: activeVideoID)

        return Group {
            if !visibleLinks.isEmpty {
                LinkFlowLayout(spacing: 10) {
                    ForEach(visibleLinks) { link in
                        let ytInfo = YouTubeURLParser.parse(link.url, title: link.title)
                        let isMoodlePage = link.url.absoluteString == module.webURLString
                        let buttonTitle: String = {
                            if ytInfo != nil {
                                return "Play Video"
                            } else if isMoodlePage {
                                return "Open Moodle Page"
                            } else if link.title.isEmpty {
                                return "Open Link"
                            } else {
                                return link.title
                            }
                        }()
                        let systemImage = ytInfo != nil
                            ? "play.rectangle.fill"
                            : (isSameMoodleSite(link.url) ? "graduationcap.fill" : "arrow.up.right.square")

                        Button {
                            openHyperlink(link.url, title: link.title.isEmpty ? module.name : link.title)
                        } label: {
                            Label(buttonTitle, systemImage: systemImage)
                        }
                        .buttonStyle(.glass)
                        .tint(ytInfo != nil ? .red : .accentColor)
                        .contextMenu {
                            Button {
                                copyURL(link.url)
                            } label: {
                                Label("Copy Link", systemImage: "doc.on.doc")
                            }
                        }
                        .help(link.url.absoluteString)
                    }
                }
            }
        }
    }

    private func actionButtonLinks(
        from links: [CourseHyperlink],
        for module: CachedModule,
        activeVideoID: String?
    ) -> [CourseHyperlink] {
        let showsMoodleActivityCard = !module.isPDFResource &&
            module.moduleType.lowercased() != "resource" &&
            (module.requiresWebFallback || ["assign", "page", "forum", "folder", "book"].contains(module.moduleType.lowercased()))

        return links.filter { link in
            if let ytInfo = YouTubeURLParser.parse(link.url, title: link.title),
               ytInfo.videoID == activeVideoID {
                return false
            }
            if showsMoodleActivityCard, link.url.absoluteString == module.webURLString {
                return false
            }
            return true
        }
    }

    private func existingCachedURL(for module: CachedModule) -> URL? {
        if let mapped = cachedFileURLByModuleID[module.compositeID],
           FileManager.default.fileExists(atPath: mapped.path(percentEncoded: false)) {
            return mapped
        }
        if let path = module.localCachedPath,
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private func openPDFInPreview(for module: CachedModule) async {
        if let localURL = existingCachedURL(for: module) {
            PDFPreviewView.openInPreviewApp(localURL)
            return
        }
        await downloadFile(for: module, openInPreviewWhenReady: true, reportErrors: true)
    }

    private func downloadFile(
        for module: CachedModule,
        openInPreviewWhenReady: Bool = false,
        reportErrors: Bool = false
    ) async {
        guard let account, let syncEngine else { return }
        let key = module.compositeID
        guard !downloadingModuleIDs.contains(key) else { return }

        downloadingModuleIDs.insert(key)
        downloadErrorsByModuleID.removeValue(forKey: key)
        defer { downloadingModuleIDs.remove(key) }

        do {
            let localURL = try await syncEngine.downloadModuleFile(
                module,
                for: account,
                modelContext: modelContext
            )
            cachedFileURLByModuleID[key] = localURL
            if openInPreviewWhenReady {
                PDFPreviewView.openInPreviewApp(localURL)
            }
        } catch let error as MoodleFileDownloadError {
            switch error {
            case .unsupportedWebResource(let fallbackURL):
                if openInPreviewWhenReady {
                    openInMellowWebView(url: fallbackURL, title: module.name)
                } else if reportErrors {
                    downloadErrorsByModuleID[key] = error.localizedDescription
                }
            default:
                if reportErrors || !module.isPDFResource {
                    downloadErrorsByModuleID[key] = error.localizedDescription
                }
            }
        } catch {
            if reportErrors || !module.isPDFResource {
                downloadErrorsByModuleID[key] = error.localizedDescription
            }
        }
    }

    private func closeOpenedInspector() {
        webLoadGeneration += 1
        loadingYouTubeVideoID = nil
        selectedModule = nil
        activeYouTubeVideo = nil
        inlineWebActivity = nil
    }

    private func closeInlineWebActivity() {
        webLoadGeneration += 1
        loadingYouTubeVideoID = nil
        inlineWebActivity = nil
        if let selectedModule, isQuizModule(selectedModule) {
            self.selectedModule = nil
        }
    }

    private func openHyperlink(_ url: URL, title: String) {
        if let ytInfo = YouTubeURLParser.parse(url, title: title) {
            if let selectedModule {
                dismissedYouTubeModuleIDs.remove(selectedModule.compositeID)
            }
            loadingYouTubeVideoID = ytInfo.videoID
            activeYouTubeVideo = ytInfo
            return
        }

        if url.path.lowercased().contains("/mod/url/view.php"),
           let account,
           let syncEngine {
            let request = WebActivityRequest(
                title: title,
                targetURL: url,
                cookies: nil,
                isPreparing: true,
                statusMessage: "Opening link…"
            )
            activeWebActivity = request
            let requestID = request.id
            let sourceModuleID = selectedModule?.compositeID

            Task { @MainActor in
                let resolved = await syncEngine.resolveExternalOrRedirectURL(for: url, account: account)
                guard activeWebActivity?.id == requestID else { return }

                let destination = resolved ?? url
                if let ytInfo = YouTubeURLParser.parse(destination, title: title) {
                    if let sourceModuleID {
                        resolvedExternalURLByModuleID[sourceModuleID] = destination
                        dismissedYouTubeModuleIDs.remove(sourceModuleID)
                    }
                    activeWebActivity = nil
                    loadingYouTubeVideoID = ytInfo.videoID
                    activeYouTubeVideo = ytInfo
                    return
                }

                if isQuizURL(destination) {
                    activeWebActivity = nil
                    await loadInlineWebActivity(
                        for: destination,
                        title: title,
                        expectedModuleID: sourceModuleID
                    )
                    return
                }

                if isSameMoodleSite(destination),
                   let prepared = try? await syncEngine.prepareWebActivitySession(for: destination, account: account) {
                    guard activeWebActivity?.id == requestID else { return }
                    activeWebActivity = makePreparedWebActivityRequest(
                        id: requestID,
                        title: title,
                        prepared: prepared,
                        account: account,
                        syncEngine: syncEngine
                    )
                } else {
                    guard activeWebActivity?.id == requestID else { return }
                    activeWebActivity = WebActivityRequest(
                        id: requestID,
                        title: title,
                        targetURL: destination,
                        cookies: nil,
                        isPreparing: false
                    )
                }
            }
            return
        }

        if isSameMoodleSite(url) {
            openInMellowWebView(url: url, title: title)
        } else if let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            activeWebActivity = WebActivityRequest(
                title: title,
                targetURL: url,
                cookies: nil,
                isPreparing: false
            )
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private func openInMellowWebView(url: URL, title: String) {
        if isQuizURL(url) {
            let expectedID = selectedModule?.compositeID
            Task { @MainActor in
                await loadInlineWebActivity(for: url, title: title, expectedModuleID: expectedID)
            }
            return
        }

        let request = WebActivityRequest(
            title: title,
            targetURL: url,
            cookies: nil,
            isPreparing: account != nil && syncEngine != nil,
            statusMessage: "Preparing Moodle session…"
        )
        activeWebActivity = request

        guard let account, let syncEngine else {
            return
        }

        let requestID = request.id
        Task { @MainActor in
            if let prepared = try? await syncEngine.prepareWebActivitySession(for: url, account: account) {
                guard activeWebActivity?.id == requestID else { return }
                activeWebActivity = makePreparedWebActivityRequest(
                    id: requestID,
                    title: title,
                    prepared: prepared,
                    account: account,
                    syncEngine: syncEngine
                )
            } else {
                guard activeWebActivity?.id == requestID else { return }
                activeWebActivity = WebActivityRequest(
                    id: requestID,
                    title: title,
                    targetURL: url,
                    cookies: nil,
                    isPreparing: false
                )
            }
        }
    }

    private func loadInlineWebActivity(
        for url: URL,
        title: String,
        expectedModuleID: String?
    ) async {
        let generation = webLoadGeneration
        let existingID = inlineWebActivity?.isPreparing == true ? inlineWebActivity?.id : nil
        let requestID = existingID ?? UUID()
        inlineWebActivity = WebActivityRequest(
            id: requestID,
            title: title,
            targetURL: url,
            cookies: nil,
            isPreparing: true,
            statusMessage: "Loading \(title)…"
        )

        var preparedSession: PreparedWebActivitySession?
        if let account,
           let syncEngine,
           let prepared = try? await syncEngine.prepareWebActivitySession(for: url, account: account) {
            preparedSession = prepared
        }

        guard !Task.isCancelled, webLoadGeneration == generation else { return }
        if let expectedModuleID, selectedModule?.compositeID != expectedModuleID {
            return
        }
        guard inlineWebActivity?.id == requestID else { return }

        if let preparedSession, let account, let syncEngine {
            inlineWebActivity = makePreparedWebActivityRequest(
                id: requestID,
                title: title,
                prepared: preparedSession,
                account: account,
                syncEngine: syncEngine
            )
        } else {
            inlineWebActivity = WebActivityRequest(
                id: requestID,
                title: title,
                targetURL: url,
                cookies: nil,
                isPreparing: false
            )
        }
    }

    private func makePreparedWebActivityRequest(
        id: UUID,
        title: String,
        prepared: PreparedWebActivitySession,
        account: MoodleAccount,
        syncEngine: SyncEngine
    ) -> WebActivityRequest {
        WebActivityRequest(
            id: id,
            title: title,
            targetURL: prepared.url,
            cookies: prepared.cookies,
            savedLogin: prepared.savedLogin,
            moodleHost: prepared.moodleHost,
            isPreparing: false,
            onCookiesUpdated: { cookies in
                Task { @MainActor in
                    await syncEngine.updateStoredWebCookies(cookies, for: account)
                }
            }
        )
    }

    private func isQuizModule(_ module: CachedModule) -> Bool {
        module.moduleType.lowercased() == "quiz"
    }

    private func isQuizURL(_ url: URL) -> Bool {
        url.path.lowercased().contains("/mod/quiz/")
    }

    private func copyURL(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    private func isSameMoodleSite(_ url: URL) -> Bool {
        guard let siteHost = account?.siteHost.lowercased(),
              let targetHost = url.host()?.lowercased() else {
            return false
        }
        return targetHost == siteHost
    }

    private func primaryActivityURL(for module: CachedModule) -> URL? {
        if let webString = module.webURLString, let url = URL(string: webString) {
            return url
        }
        if let fileString = module.fileURLString, let url = URL(string: fileString) {
            return url
        }
        return nil
    }

    private func moduleHyperlinks(for module: CachedModule) -> [CourseHyperlink] {
        var links: [CourseHyperlink] = []
        var seen: Set<String> = []

        if let resolvedURL = resolvedExternalURLByModuleID[module.compositeID],
           !seen.contains(resolvedURL.absoluteString) {
            seen.insert(resolvedURL.absoluteString)
            links.append(CourseHyperlink(title: module.name, url: resolvedURL))
        }

        if let fileURLString = module.fileURLString,
           let fileURL = URL(string: fileURLString),
           !seen.contains(fileURL.absoluteString) {
            seen.insert(fileURL.absoluteString)
            let label = module.fileName ?? (module.moduleType.lowercased() == "url" ? module.name : "Direct File Link")
            links.append(CourseHyperlink(title: label, url: fileURL))
        }

        if let webURLString = module.webURLString,
           let webURL = URL(string: webURLString),
           !seen.contains(webURL.absoluteString) {
            seen.insert(webURL.absoluteString)
            links.append(CourseHyperlink(title: "Moodle Page — \(module.name)", url: webURL))
        }

        let embeddedLinks = RichTextLinkFormatter.extractLinks(
            from: module.moduleDescription,
            excluding: seen
        )
        links.append(contentsOf: embeddedLinks)
        return links
    }

    private func needsURLResolution(
        _ module: CachedModule,
        existingVideos: [YouTubeVideoInfo]? = nil
    ) -> Bool {
        guard module.moduleType.lowercased() == "url",
              resolvedExternalURLByModuleID[module.compositeID] == nil,
              account != nil,
              syncEngine != nil,
              let activityURL = primaryActivityURL(for: module),
              activityURL.path.lowercased().contains("/mod/url/view.php") else {
            return false
        }
        let videos = existingVideos ?? moduleYouTubeVideos(for: module)
        return videos.isEmpty
    }

    private func youtubeVideos(from links: [CourseHyperlink]) -> [YouTubeVideoInfo] {
        var videos: [YouTubeVideoInfo] = []
        var seenVideoIDs: Set<String> = []

        for link in links {
            if let yt = YouTubeURLParser.parse(link.url, title: link.title),
               !seenVideoIDs.contains(yt.videoID) {
                seenVideoIDs.insert(yt.videoID)
                videos.append(yt)
            }
        }
        return videos
    }

    private func moduleYouTubeVideos(for module: CachedModule) -> [YouTubeVideoInfo] {
        youtubeVideos(from: moduleHyperlinks(for: module))
    }

    private func moduleTypeLabel(_ modType: String) -> String {
        switch modType.lowercased() {
        case "resource": return "File"
        case "url": return "Link"
        case "label": return "Note & Links"
        case "assign": return "Assignment"
        case "quiz": return "Quiz"
        case "h5pactivity": return "H5P Activity"
        case "lti": return "External Tool"
        case "page": return "Page"
        case "folder": return "Folder"
        case "forum": return "Forum"
        case "book": return "Book"
        default: return modType.capitalized
        }
    }

    private var filteredSections: [(section: CachedSection, modules: [CachedModule])] {
        sortedSections.compactMap { section in
            let modules = section.modules
                .sorted { $0.sortOrder < $1.sortOrder }
                .filter { selectedFilter.matches($0) }
                .filter { module in
                    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return true }
                    return module.name.localizedStandardContains(trimmed) ||
                        module.moduleDescription.localizedStandardContains(trimmed) ||
                        (module.fileName?.localizedStandardContains(trimmed) ?? false)
                }

            guard !modules.isEmpty else { return nil }
            return (section, modules)
        }
    }

    private func iconName(for module: CachedModule, hasYouTube: Bool = false) -> String {
        if hasYouTube && ["label", "url"].contains(module.moduleType.lowercased()) {
            return "play.rectangle.fill"
        }
        switch module.moduleType.lowercased() {
        case "resource":
            return module.isPDFResource ? "doc.richtext.fill" : "doc.fill"
        case "assign":
            return "tray.and.arrow.up.fill"
        case "quiz":
            return "checklist"
        case "url":
            return "link"
        case "label":
            return "text.bubble.fill"
        case "folder":
            return "folder.fill"
        case "forum":
            return "bubble.left.and.bubble.right.fill"
        case "page":
            return "doc.plaintext.fill"
        default:
            return "cube.box.fill"
        }
    }
}

private struct LinkFlowLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = computeRows(proposal: proposal, subviews: subviews)
        let width = rows.map { row in
            row.reduce(CGFloat.zero) { $0 + $1.size.width } + max(0, CGFloat(row.count - 1)) * spacing
        }.max() ?? 0
        let height = rows.map { row in
            row.map(\.size.height).max() ?? 0
        }.reduce(CGFloat.zero, +) + max(0, CGFloat(rows.count - 1)) * spacing
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(proposal: ProposedViewSize(width: bounds.width, height: bounds.height), subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            let rowHeight = row.map(\.size.height).max() ?? 0
            for item in row {
                item.subview.place(
                    at: CGPoint(x: x, y: y + (rowHeight - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += rowHeight + spacing
        }
    }

    private func computeRows(
        proposal: ProposedViewSize,
        subviews: Subviews
    ) -> [[(subview: LayoutSubview, size: CGSize)]] {
        let maxWidth = proposal.width ?? .infinity
        var rows: [[(subview: LayoutSubview, size: CGSize)]] = []
        var currentRow: [(subview: LayoutSubview, size: CGSize)] = []
        var currentWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let needed = currentRow.isEmpty ? size.width : currentWidth + spacing + size.width
            if !currentRow.isEmpty && needed > maxWidth {
                rows.append(currentRow)
                currentRow = [(subview, size)]
                currentWidth = size.width
            } else {
                currentRow.append((subview, size))
                currentWidth = needed
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }
}

#if DEBUG
#Preview {
    let container = PreviewFixtures.populatedContainer()
    let descriptor = FetchDescriptor<CachedCourse>(sortBy: [SortDescriptor(\.courseID)])
    let courses = (try? container.mainContext.fetch(descriptor)) ?? []
    return Group {
        if let first = courses.first {
            CourseDetailView(
                course: first,
                account: PreviewFixtures.primaryAccount,
                searchText: "",
                activeDownloads: [
                    DownloadTaskItem(id: "dl-1", title: "Lecture01.pdf", progress: 0.45, totalBytes: 1_840_000)
                ]
            )
        }
    }
    .modelContainer(container)
    .frame(width: 900, height: 620)
}
#endif
