#if os(iOS)
import UIKit

/// The lock's page in a window of its own, over everything the app shows.
@MainActor final class LockWindow: NSObject {
    /// Where it stands, by the lock's two questions (`AppLock.isLocked` and `isCovered`).
    enum Place: Equatable {
        case away, over, inFront

        init(isLocked: Bool, isCovered: Bool) { self = .away }
    }

    final class Window: UIWindow {}
    final class Cover: UIVisualEffectView {}

    private(set) var place = Place.away
    private(set) var window: Window?
    private(set) var cover: Cover?

    init(page: @escaping @MainActor () -> UIViewController, tell: @escaping @MainActor (UIView?) -> Void) { super.init() }

    func go(to place: Place) { self.place = place }
    func stand(over pages: UIWindow?) {}
}
#endif
