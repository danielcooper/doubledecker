import AppKit
import UserNotifications

/// Posts a notification for each new question, with its options as action
/// buttons and a reply box when it takes text, so many questions can be
/// answered without switching to the app. Clicking opens the question.
final class QuestionNotifications: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private var seen = Set<String>()
    private var primed = false
    private weak var app: AppModel?
    private var center: UNUserNotificationCenter { .current() }

    @MainActor
    func start(app: AppModel) {
        self.app = app
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    @MainActor
    func update(_ questions: [QuestionInfo], app: AppModel) {
        let ids = Set(questions.map(\.id))
        center.setNotificationCategories(Set(questions.map(category)))
        if primed {
            for question in questions where !seen.contains(question.id) {
                post(question, app: app)
            }
        }
        // Questions already waiting at launch aren't news.
        primed = true
        let gone = seen.subtracting(ids)
        if !gone.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: Array(gone))
        }
        seen = ids
    }

    private func category(_ question: QuestionInfo) -> UNNotificationCategory {
        var actions: [UNNotificationAction] = (question.options ?? []).prefix(4).enumerated().map { index, option in
            UNNotificationAction(identifier: "option.\(index)", title: option.label, options: [])
        }
        if question.acceptsText {
            actions.append(UNTextInputNotificationAction(
                identifier: "text", title: "Reply…", options: [],
                textInputButtonTitle: "Send", textInputPlaceholder: question.placeholder ?? "Answer"))
        }
        return UNNotificationCategory(identifier: "question.\(question.id)", actions: actions, intentIdentifiers: [])
    }

    @MainActor
    private func post(_ question: QuestionInfo, app: AppModel) {
        let content = UNMutableNotificationContent()
        content.title = "Waiting on you"
        if let session = question.session {
            content.subtitle = app.daemon.session(session)?.displayTitle ?? session
        } else if let asker = question.asker {
            content.subtitle = asker
        }
        content.body = question.prompt
        content.sound = .default
        content.categoryIdentifier = "question.\(question.id)"
        center.add(UNNotificationRequest(identifier: question.id, content: content, trigger: nil))
    }

    // MARK: UNUserNotificationCenterDelegate

    func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        await MainActor.run {
            guard let app, let question = app.daemon.question(id) else { return }
            if action.hasPrefix("option."), let index = Int(action.dropFirst(7)),
               let option = question.options?[safe: index] {
                Task { await app.answer(question, option.value ?? option.label) }
            } else if action == "text", let text, !text.isEmpty {
                Task { await app.answer(question, text) }
            } else {
                NSApp.activate()
                app.selection = .question(id)
            }
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
