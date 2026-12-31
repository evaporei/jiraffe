@preconcurrency import EventKit
import Foundation

public protocol CalendarEventsProviding: Sendable {
    func fetchCompanyEvents(
        from startDate: Date,
        to endDate: Date,
        userEmail: String
    ) async -> [TempoCalendarSourceEvent]
}

public struct DisabledCalendarEventProvider: CalendarEventsProviding {
    public init() {}

    public func fetchCompanyEvents(
        from startDate: Date,
        to endDate: Date,
        userEmail: String
    ) async -> [TempoCalendarSourceEvent] {
        []
    }
}

/// Reads timed events from macOS Calendar (`EventKit`) on a background queue, strictly scoped
/// to calendars matching the user's Jira `@company` email domain via Rust's `CompanyCalendarFilter`.
public final class SystemCalendarEventProvider: CalendarEventsProviding, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.evaporei.jiraffe.eventkit", qos: .userInitiated)
    private let store = EKEventStore()
    private let lock = NSLock()
    private var didAttemptAuthorization = false

    public init() {}

    public func fetchCompanyEvents(
        from startDate: Date,
        to endDate: Date,
        userEmail: String
    ) async -> [TempoCalendarSourceEvent] {
        guard Self.hasCalendarUsageDescription else { return [] }
        guard let companyDomain = CompanyCalendarFilter.domain(fromEmail: userEmail) else { return [] }

        let authorized = await ensureAuthorized()
        guard authorized else { return [] }

        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                let allCalendars = self.store.calendars(for: .event).filter { cal in
                    cal.type != .birthday && cal.type != .subscription
                }
                guard !allCalendars.isEmpty else {
                    continuation.resume(returning: [])
                    return
                }

                let companyCalendars = allCalendars.filter { cal in
                    CompanyCalendarFilter.calendarMatchesCompany(
                        calendarTitle: cal.title,
                        sourceTitle: cal.source?.title ?? "",
                        userEmail: userEmail,
                        companyDomain: companyDomain
                    )
                }
                let targetCalendars = companyCalendars.isEmpty ? allCalendars : companyCalendars
                let predicate = self.store.predicateForEvents(
                    withStart: startDate,
                    end: endDate,
                    calendars: targetCalendars
                )
                let rawEvents = self.store.events(matching: predicate).map { Self.mapEvent($0) }
                let filtered = CompanyCalendarFilter.filterCompanyEvents(rawEvents, userEmail: userEmail)
                continuation.resume(returning: filtered)
            }
        }
    }

    private static var hasCalendarUsageDescription: Bool {
        // Avoid macOS TCC SIGABRT when running unbundled (`swift test` / `swift run`) without Info.plist keys.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return false
        }
        return Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil
            || Bundle.main.object(forInfoDictionaryKey: "NSCalendarsUsageDescription") != nil
    }

    private func ensureAuthorized() async -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .fullAccess, .authorized:
            return true
        case .notDetermined:
            let shouldRequest: Bool = lock.withLock {
                if didAttemptAuthorization { return false }
                didAttemptAuthorization = true
                return true
            }
            guard shouldRequest else { return false }
            return (try? await store.requestFullAccessToEvents()) ?? false
        default:
            return false
        }
    }

    private static func mapEvent(_ event: EKEvent) -> TempoCalendarSourceEvent {
        let isDeclined = event.attendees?.first(where: { $0.isCurrentUser })?.participantStatus == .declined
        let organizerEmail = extractEmail(from: event.organizer?.url)
        let attendeeEmails = (event.attendees ?? []).compactMap { extractEmail(from: $0.url) }
        let startStamp = Int(event.startDate.timeIntervalSince1970)
        let identifier = "\(event.eventIdentifier ?? UUID().uuidString)-\(startStamp)"

        return TempoCalendarSourceEvent(
            id: identifier,
            title: event.title ?? "",
            notes: event.notes,
            location: event.location,
            startDate: event.startDate,
            endDate: event.endDate,
            calendarTitle: event.calendar?.title ?? "",
            sourceTitle: event.calendar?.source?.title ?? "",
            organizerEmail: organizerEmail,
            attendeeEmails: attendeeEmails,
            isAllDay: event.isAllDay,
            isDeclined: isDeclined,
            isCanceled: event.status == .canceled,
            isFree: event.availability == .free
        )
    }

    private static func extractEmail(from url: URL?) -> String? {
        guard let raw = url?.absoluteString, !raw.isEmpty else { return nil }
        if raw.lowercased().hasPrefix("mailto:") {
            let email = String(raw.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            return email.contains("@") ? email : nil
        }
        return raw.contains("@") ? raw : nil
    }
}
