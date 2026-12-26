/// Sample data only. Identifiers describe catalog entries, never filesystem paths.
enum CareModule: Int, CaseIterable, Identifiable, Sendable {
    case cleanup, protection, performance, applications, clutter

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .cleanup: "清理"
        case .protection: "保护"
        case .performance: "性能"
        case .applications: "应用程序"
        case .clutter: "我的杂物"
        }
    }

    var catalog: [CareGroup] {
        switch self {
        case .cleanup: Self.junk
        case .protection: Self.threats
        case .performance: Self.tasks
        case .applications: Self.updates
        case .clutter: Self.duplicates
        }
    }
}

enum CareSelection: Sendable { case all, none, recommended }

struct CareGroup: Identifiable, Hashable, Sendable {
    let id: String
    let section: String
    let name: String
    let summary: String
    let symbol: String
    let items: [CareItem]
}

struct CareItem: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let detail: String
    let bytes: Int64
    let symbol: String
    let recommended: Bool
    let children: [CareItem]

    var leaves: [CareItem] {
        children.isEmpty ? [self] : children.flatMap(\.leaves)
    }

    fileprivate init(_ id: String, _ name: String, _ detail: String, mb: Int64 = 0,
                     symbol: String = "doc.fill", recommended: Bool = true,
                     children: [CareItem] = []) {
        self.id = id
        self.name = name
        self.detail = detail
        self.symbol = symbol
        self.children = children
        self.bytes = children.isEmpty ? mb * 1_000_000 : children.reduce(0) { $0 + $1.bytes }
        self.recommended = children.isEmpty ? recommended : children.allSatisfy(\.recommended)
    }
}

private extension CareModule {
    static let junk: [CareGroup] = [
        CareGroup(id: "junk.cache", section: "系统垃圾", name: "用户缓存文件",
                  summary: "应用保存的临时数据。清理后，首次打开应用可能需要更长时间。",
                  symbol: "person.crop.circle.fill", items: [
            CareItem("google", "Google", "浏览器缓存", symbol: "folder.fill", children: [
                CareItem("google.web", "Cache_Data", "网页资源", mb: 1180),
                CareItem("google.video", "Media Cache", "音视频缓冲文件", mb: 640),
                CareItem("google.gpu", "GPUCache", "图形渲染缓存", mb: 380)
            ]),
            CareItem("slack", "Slack.app", "消息预览", symbol: "number", children: [
                CareItem("slack.images", "Image Cache", "图片预览", mb: 950),
                CareItem("slack.media", "Media Cache", "媒体预览", mb: 750)
            ]),
            CareItem("brew", "Homebrew", "软件包缓存", symbol: "folder.fill", children: [
                CareItem("brew.packages", "downloads", "已安装的软件包", mb: 544),
                CareItem("brew.index", "api", "软件索引", mb: 290)
            ]),
            CareItem("safari", "Safari.app", "网站缓存", symbol: "safari.fill", children: [
                CareItem("safari.web", "WebKitCache", "网页资源", mb: 404),
                CareItem("safari.images", "ImageCache", "图片预览", mb: 175)
            ]),
            CareItem("media", "媒体分析", "缩略图和预览图", mb: 319, symbol: "photo.stack.fill"),
            CareItem("editor", "视频编辑器", "预览缓存", symbol: "film.fill", children: [
                CareItem("editor.render", "Render Cache", "渲染预览", mb: 1250),
                CareItem("editor.thumbs", "Thumbnails", "时间轴缩略图", mb: 118)
            ])
        ]),
        CareGroup(id: "junk.universal", section: "系统垃圾", name: "通用二进制文件",
                  summary: "为其他处理器架构编译的应用组件。请确认兼容性后再选择。",
                  symbol: "cpu.fill", items: [
            CareItem("universal.studio", "Studio.app", "Intel 架构组件", mb: 1240,
                     symbol: "app.fill", recommended: false),
            CareItem("universal.player", "Player.app", "Intel 架构组件", mb: 460,
                     symbol: "play.rectangle.fill", recommended: false)
        ]),
        CareGroup(id: "junk.system", section: "系统垃圾", name: "系统缓存文件",
                  summary: "系统服务临时存储的数据，可以按需重新生成。",
                  symbol: "gearshape.fill", items: [
            CareItem("system.preview", "快速查看", "文件预览", mb: 258, symbol: "eye.fill"),
            CareItem("system.icons", "图标服务", "应用图标缓存", mb: 152, symbol: "square.grid.2x2.fill")
        ]),
        CareGroup(id: "junk.xcode", section: "系统垃圾", name: "Xcode 垃圾",
                  summary: "以前构建项目时产生的中间文件。移除后需要重新构建。",
                  symbol: "hammer.fill", items: [
            CareItem("xcode.build", "DerivedData", "项目构建缓存", mb: 73,
                     symbol: "folder.fill", recommended: false)
        ]),
        CareGroup(id: "junk.languages", section: "系统垃圾", name: "语言文件",
                  summary: "应用中未使用的本地化资源。",
                  symbol: "globe", items: [
            CareItem("lang.fr", "法语", "应用翻译资源", mb: 22, symbol: "character.bubble.fill"),
            CareItem("lang.de", "德语", "应用翻译资源", mb: 20, symbol: "character.bubble.fill")
        ]),
        CareGroup(id: "junk.logs", section: "系统垃圾", name: "用户日志文件",
                  summary: "应用记录的历史运行信息。",
                  symbol: "doc.text.fill", items: [
            CareItem("log.studio", "Studio.log", "旧版本运行日志", mb: 28),
            CareItem("log.player", "Player.log", "历史诊断日志", mb: 13)
        ]),
        CareGroup(id: "junk.diagnostics", section: "系统垃圾", name: "系统日志文件",
                  summary: "系统保存的旧诊断报告和安装记录。",
                  symbol: "doc.text.magnifyingglass", items: [
            CareItem("log.diagnostics", "诊断报告", "历史报告", mb: 21),
            CareItem("log.install", "install.log", "安装记录", mb: 11)
        ]),
        CareGroup(id: "mail.files", section: "邮件附件", name: "已下载的附件",
                  summary: "邮件在本地保留的副本。此处的示例附件均保留在邮件中。",
                  symbol: "envelope.fill", items: [
            CareItem("mail.photos", "展览照片.zip", "已下载的照片压缩包", mb: 450, symbol: "doc.zipper"),
            CareItem("mail.video", "演示视频.mov", "已下载的视频", mb: 225, symbol: "film.fill")
        ]),
        CareGroup(id: "trash.files", section: "废纸篓", name: "本机废纸篓",
                  summary: "这些项目没有自动勾选，请逐项确认。",
                  symbol: "trash.fill", items: [
            CareItem("trash.draft", "旧版草图.pdf", "文稿", mb: 18, recommended: false),
            CareItem("trash.archive", "素材备份.zip", "压缩包", mb: 212,
                     symbol: "doc.zipper", recommended: false)
        ])
    ]

    static let threats = [
        CareGroup(id: "protection.adware", section: "恶意软件", name: "广告软件",
                  summary: "这里仅展示模拟的检测结果，不代表这台 Mac 的安全状况。",
                  symbol: "shield.fill", items: [
            CareItem("adware.demo", "示例广告插件（模拟威胁）", "模拟检测到的浏览器扩展",
                     symbol: "exclamationmark.shield.fill")
        ])
    ]

    static let tasks = [
        CareGroup(id: "performance.maintenance", section: "系统维护", name: "维护任务",
                  summary: "选择要在本次智能维护中演示的任务。",
                  symbol: "wrench.and.screwdriver.fill", items: [
            CareItem("task.periodic", "运行维护脚本", "执行定期系统维护", symbol: "terminal.fill"),
            CareItem("task.dns", "刷新 DNS 缓存", "更新本地域名解析记录", symbol: "network")
        ])
    ]

    static let updates = [
        CareGroup(id: "apps.available", section: "更新程序", name: "可用更新",
                  summary: "选择需要更新的示例应用。",
                  symbol: "arrow.down.app.fill", items: [
            CareItem("update.studio", "Studio", "3.2 → 3.3", mb: 186, symbol: "paintpalette.fill"),
            CareItem("update.player", "Player", "1.8 → 1.9", mb: 54, symbol: "play.rectangle.fill")
        ])
    ]

    static let duplicates = [
        CareGroup(id: "clutter.downloads", section: "重复文件", name: "重复下载",
                  summary: "这里只列出多余的副本，每组都保留一份原件。",
                  symbol: "doc.on.doc.fill", items: [
            CareItem("duplicate.photo", "海岸 (1).jpg", "照片副本", mb: 8, symbol: "photo.fill"),
            CareItem("duplicate.notes", "设计手册 (1).pdf", "文稿副本", mb: 12),
            CareItem("duplicate.assets", "图标素材 (1).zip", "压缩包副本", mb: 82, symbol: "doc.zipper"),
            CareItem("duplicate.mov", "短片 (1).mov", "视频副本", mb: 360, symbol: "film.fill"),
            CareItem("duplicate.audio", "片头 (1).wav", "音频副本", mb: 24, symbol: "waveform"),
            CareItem("duplicate.dmg", "Studio (1).dmg", "安装包副本", mb: 186, symbol: "opticaldisc.fill")
        ])
    ]
}
