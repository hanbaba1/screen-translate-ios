import ActivityKit
import Foundation

struct TranslationActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var translation: String
    }
    var title: String
}
