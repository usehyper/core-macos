import CoreIslandKit
import EventKit
import Foundation

@MainActor
final class CalendarObserver {
    var onChange: ((CalendarObservation?) -> Void)?
    var onAuthorizationFailure: ((String) -> Void)?

    private let eventStore = EKEventStore()
    private var timer: Timer?
    private var storeObserver: NSObjectProtocol?
    private var lastProjectionFingerprint: String?
    private var lastProjectionPublishedAt: Date?

    func start() {
        stop()
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            beginObserving()
        case .notDetermined:
            Task { [weak self] in
                guard let self else { return }
                do {
                    if try await eventStore.requestFullAccessToEvents() {
                        beginObserving()
                    } else {
                        onAuthorizationFailure?("Calendar access was not granted.")
                    }
                } catch {
                    onAuthorizationFailure?(error.localizedDescription)
                }
            }
        case .denied, .restricted, .writeOnly:
            onAuthorizationFailure?("Calendar read access is unavailable.")
        @unknown default:
            onAuthorizationFailure?("Calendar returned an unknown authorization state.")
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let storeObserver {
            NotificationCenter.default.removeObserver(storeObserver)
            self.storeObserver = nil
        }
        lastProjectionFingerprint = nil
        lastProjectionPublishedAt = nil
    }

    func createEvent(from action: CoreDeviceActionRequested) -> (success: Bool, message: String, eventID: String?) {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            return (false, "Calendar full access is not authorized.", nil)
        }
        guard
            let title = action.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            let start = Self.parseDate(action.startAt),
            let end = Self.parseDate(action.endAt),
            end > start
        else {
            return (false, "The Calendar title or time range was invalid.", nil)
        }

        let event = EKEvent(eventStore: eventStore)
        event.title = title
        event.startDate = start
        event.endDate = end
        event.isAllDay = action.isAllDay ?? false
        event.location = action.location
        event.notes = action.notes
        if let calendarID = action.calendarID {
            guard let calendar = eventStore.calendar(withIdentifier: calendarID) else {
                return (false, "The requested Calendar was not found.", nil)
            }
            event.calendar = calendar
        } else {
            event.calendar = eventStore.defaultCalendarForNewEvents
        }
        guard event.calendar != nil else {
            return (false, "No writable Calendar is available.", nil)
        }

        do {
            try eventStore.save(event, span: .thisEvent, commit: true)
            refresh()
            let eventID = event.eventIdentifier ?? event.calendarItemIdentifier
            return (true, "Created \(title) in Calendar.", eventID)
        } catch {
            return (false, error.localizedDescription, nil)
        }
    }

    func updateEvent(from action: CoreDeviceActionRequested) -> (success: Bool, message: String, eventID: String?) {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            return (false, "Calendar full access is not authorized.", nil)
        }
        guard
            let eventID = action.eventID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            let event = eventStore.event(withIdentifier: eventID)
        else {
            return (false, "The requested Calendar event was not found.", nil)
        }

        if let title = action.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            event.title = title
        }
        if let startAt = action.startAt {
            guard let start = Self.parseDate(startAt) else {
                return (false, "The Calendar start time was invalid.", nil)
            }
            event.startDate = start
        }
        if let endAt = action.endAt {
            guard let end = Self.parseDate(endAt) else {
                return (false, "The Calendar end time was invalid.", nil)
            }
            event.endDate = end
        }
        guard event.endDate > event.startDate else {
            return (false, "The Calendar event must end after it starts.", nil)
        }
        if let isAllDay = action.isAllDay { event.isAllDay = isAllDay }
        if action.clearLocation == true {
            event.location = nil
        } else if let location = action.location {
            event.location = location
        }
        if action.clearNotes == true {
            event.notes = nil
        } else if let notes = action.notes {
            event.notes = notes
        }

        do {
            try eventStore.save(event, span: .thisEvent, commit: true)
            refresh()
            let stableID = event.eventIdentifier ?? event.calendarItemIdentifier
            return (true, "Updated \(event.title ?? "Calendar event").", stableID)
        } catch {
            return (false, error.localizedDescription, nil)
        }
    }

    private static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }

    private func beginObserving() {
        storeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        timer?.tolerance = 3
    }

    private func refresh() {
        let now = Date()
        let predicate = eventStore.predicateForEvents(
            withStart: now.addingTimeInterval(-24 * 60 * 60),
            end: now.addingTimeInterval(24 * 60 * 60),
            calendars: nil
        )
        let observations = eventStore.events(matching: predicate)
            .filter { $0.endDate > now && $0.status != .canceled }
            .map {
                CalendarObservation(
                eventID: $0.eventIdentifier ?? $0.calendarItemIdentifier,
                title: $0.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Untitled event",
                start: $0.startDate,
                end: $0.endDate,
                isAllDay: $0.isAllDay,
                location: $0.location?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                calendarTitle: $0.calendar.title,
                observedAt: now
            )
        }
        let observation = CalendarObservation.next(from: observations, now: now)
        let fingerprint = observation?.projectionFingerprint(now: now) ?? "calendar.empty"
        guard ExpiringProjectionPublicationPolicy.shouldPublish(
            fingerprint: fingerprint,
            previousFingerprint: lastProjectionFingerprint,
            now: now,
            lastPublishedAt: lastProjectionPublishedAt,
            maximumSilence: 2 * 60
        ) else { return }
        lastProjectionFingerprint = fingerprint
        lastProjectionPublishedAt = now
        onChange?(observation)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
