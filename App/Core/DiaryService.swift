import Foundation

/// Something next to the diary that follows it: Health, reminders, shared pictures, the optional food server.
protocol DiaryService: AnyObject {
    /// The diary is open. Long work goes into a task of its own, so the first screen never waits for it.
    func start(in app: AppModel) async
    /// Something was saved or undone, or a setting changed.
    func diaryChanged(in app: AppModel) async
    /// The app came to the front.
    func becameActive(in app: AppModel) async
    /// Deletes everything this service keeps on the phone.
    func erase() async throws
}

extension DiaryService {
    func start(in app: AppModel) async {}
    func diaryChanged(in app: AppModel) async {}
    func becameActive(in app: AppModel) async {}
    func erase() async throws {}
}
