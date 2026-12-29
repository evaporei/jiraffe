@preconcurrency import EventKit
import Foundation

/// Lightweight, Sendable snapshot of a timed macOS Calendar event used to generate Tempo suggestions.
public struct TempoCalendarSourceEvent: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let notes: String?
    public let location: String?
    public let startDate: Date
    public let endDate: Date
    public let calendarTitle: String
    public let sourceTitle: String
    public let organizerEmail: String?
    public let attendeeEmails: [String]
    public let isAllDay: Bool
    public let isDeclined: Bool
    public let isCanceled: Bool
    public let isFree: Bool

    public init(
        id: String,
        title: String,
        notes: String? = nil,
        location: String? = nil,
        startDate: Date,
        endDate: Date,
        calendarTitle: String = "",
        sourceTitle: String = "",
        organizerEmail: String? = nil,
        attendeeEmails: [String] = [],
        isAllDay: Bool = false,
        isDeclined: Bool = false,
        isCanceled: Bool = false,
        isFree: Bool = false
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.location = location
        self.startDate = startDate
        self.endDate = endDate
        self.calendarTitle = calendarTitle
        self.sourceTitle = sourceTitle
        self.organizerEmail = organizerEmail
        self.attendeeEmails = attendeeEmails
        self.isAllDay = isAllDay
        self.isDeclined = isDeclined
        self.isCanceled = isCanceled
        self.isFree = isFree
    }
}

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

/// Pure-Swift company-domain calendar filter so domain matching is 100% unit-testable without EventKit.
public enum CompanyCalendarFilter {
    public static func domain(fromEmail email: String) -> String? {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let atIdx = trimmed.lastIndex(of: "@") else { return nil }
        let domain = String(trimmed[trimmed.index(after: atIdx)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !domain.isEmpty, domain.contains(".") else { return nil }
        return domain
    }

    public static func calendarMatchesCompany(
        calendarTitle: String,
        sourceTitle: String,
        userEmail: String,
        companyDomain: String
    ) -> Bool {
        let email = userEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let domain = companyDomain.lowercased()
        let cal = calendarTitle.lowercased()
        let src = sourceTitle.lowercased()
        return (!email.isEmpty && (cal.contains(email) || src.contains(email)))
            || cal.contains(domain)
            || src.contains(domain)
    }

    /// Filters a list of raw calendar events down to valid, timed, non-declined `@company` events.
    /// If any calendar explicitly matches the user's email or `@company` domain (e.g. a Google Workspace
    /// calendar account in macOS Calendar), only events from those company calendars are kept so personal
    /// calendars are excluded completely. Otherwise falls back to events with `@company` organizer/attendees.
    public static func filterCompanyEvents(
        _ events: [TempoCalendarSourceEvent],
        userEmail: String
    ) -> [TempoCalendarSourceEvent] {
        guard let companyDomain = domain(fromEmail: userEmail) else { return [] }
        let domainSuffix = "@\(companyDomain)"

        let eligible = events.filter { event in
            !event.isAllDay
                && !event.isDeclined
                && !event.isCanceled
                && !event.isFree
                && event.endDate > event.startDate
                && !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        let fromCompanyCalendars = eligible.filter {
            calendarMatchesCompany(
                calendarTitle: $0.calendarTitle,
                sourceTitle: $0.sourceTitle,
                userEmail: userEmail,
                companyDomain: companyDomain
            )
        }
        if !fromCompanyCalendars.isEmpty {
            return fromCompanyCalendars
        }

        // Fallback when user renamed their macOS Calendar account/calendar (e.g. "Work")
        return eligible.filter { event in
            if let org = event.organizerEmail?.lowercased(), org.hasSuffix(domainSuffix) {
                return true
            }
            return event.attendeeEmails.contains { $0.lowercased().hasSuffix(domainSuffix) }
        }
    }
}

/// Reads timed events from macOS Calendar (`EventKit`) on a background queue, strictly scoped
/// to calendars matching the user's Jira `@company` email domain.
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
