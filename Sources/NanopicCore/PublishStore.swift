import Foundation

/// 素の PSD の書き出し設定（docs/publish.md）。2.0 では素の PSD にサイドカーを作らないので、アプリの設定に PSD のパスごとに持つ。
/// 作品（.npic）の書き出し設定は、作品の中のページごとの json に持つ（こちらは使わない）。
/// PSD を動かしたり名前を変えたりすると設定は付いてこない（1.x のサイドカーが残っていれば、そちらから読む）
public struct PublishStore {
    static let key = "publish.byPath.v1"
    let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static func path(_ psd: URL) -> String { psd.standardizedFileURL.resolvingSymlinksInPath().path }

    private var all: [String: Data] { defaults.dictionary(forKey: Self.key) as? [String: Data] ?? [:] }

    public func settings(for psd: URL) -> PublishSettings? {
        all[Self.path(psd)].flatMap { try? JSONDecoder().decode(PublishSettings.self, from: $0) }
    }

    /// nil なら消す
    public func set(_ settings: PublishSettings?, for psd: URL) {
        var a = all
        let k = Self.path(psd)
        if let settings, let d = try? JSONEncoder().encode(settings) { a[k] = d } else { a[k] = nil }
        defaults.set(a, forKey: Self.key)
    }
}

extension Editor {
    /// 開いたときに、アプリの設定にある書き出し設定を当てる（取り消しの履歴に残さず、保存が要る変更にもしない）
    public func adoptStoredPublishSettings(_ store: PublishStore = PublishStore(), for psd: URL) {
        if let s = store.settings(for: psd) { doc.publish = s }
    }
}
