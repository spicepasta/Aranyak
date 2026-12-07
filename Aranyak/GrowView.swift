//
//  GrowView.swift
//  Aranyak
//
//  TODAY mode: the life-manager surface - open tasks, daily habits with
//  streaks, the calendar week, and health documents. Everything loads
//  reactively from SwiftData; mutations go through the respective stores.
//

import SwiftUI
import SwiftData
import PhotosUI

struct GrowView: View {
    @Binding var showAddHabit: Bool

    @Environment(HabitStore.self) private var store
    @Environment(TaskStore.self) private var taskStore
    @Environment(HealthStore.self) private var healthStore
    @Environment(CalendarManager.self) private var calendar
    @Query(sort: \Habit.createdAt) private var allHabits: [Habit]
    @Query(sort: \LifeTask.createdAt) private var allTasks: [LifeTask]
    @Query(sort: \HealthReport.date, order: .reverse) private var reports: [HealthReport]

    @State private var editingHabit: Habit?
    @State private var showAddEvent = false
    @State private var showAddTask = false
    @State private var showAddReport = false

    private var habits: [Habit] { allHabits.filter { !$0.isArchived } }
    private var openTasks: [LifeTask] {
        allTasks.filter { !$0.isDone }
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 24) {
                tasksSection
                habitsSection
                calendarSection
                healthSection
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .sheet(isPresented: $showAddHabit) {
            HabitEditorSheet(habit: nil)
        }
        .sheet(item: $editingHabit) { habit in
            HabitEditorSheet(habit: habit)
        }
        .sheet(isPresented: $showAddEvent) {
            EventEditorSheet()
        }
        .sheet(isPresented: $showAddTask) {
            TaskEditorSheet()
        }
        .sheet(isPresented: $showAddReport) {
            HealthReportSheet()
        }
        .task {
            await calendar.refresh()
        }
    }

    // MARK: - Tasks

    private var tasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: "TASKS")
                Spacer()
                Button {
                    showAddTask = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.pressable)
            }

            if openTasks.isEmpty {
                Text("A clear slate — nothing pending.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else {
                VStack(spacing: 8) {
                    ForEach(openTasks) { task in
                        TaskRow(task: task, onToggle: {
                            Haptics.success()
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                                taskStore.toggleDone(task)
                            }
                        })
                        .contextMenu {
                            Button(role: .destructive) {
                                Haptics.warning()
                                taskStore.delete(task)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Health

    private var healthSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: "HEALTH")
                Spacer()
                Button {
                    showAddReport = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.pressable)
            }

            if reports.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "heart.text.square")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text("Add reports — bloodwork, scans — and reference them by name in ASK.\nThey stay on this device until you ask me to read one.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else {
                VStack(spacing: 8) {
                    ForEach(reports) { report in
                        HealthReportRow(report: report)
                            .contextMenu {
                                Button(role: .destructive) {
                                    Haptics.warning()
                                    healthStore.delete(report)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
    }

    // MARK: - Calendar

    private var calendarSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: "UPCOMING · \(CalendarManager.upcomingWindowDays) DAYS")
                Spacer()
                if calendar.isAuthorized {
                    Button {
                        showAddEvent = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }

            if calendar.isAuthorized {
                if calendar.upcoming.isEmpty {
                    Text("A clear week — nothing scheduled.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                } else {
                    VStack(spacing: 8) {
                        ForEach(calendar.upcoming) { event in
                            EventRow(event: event)
                        }
                    }
                }
            } else {
                ConnectCalendarCard {
                    Task { await calendar.requestAccess() }
                }
            }
        }
    }

    // MARK: - Habits

    private var habitsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: "HABITS · TODAY")
                Spacer()
                Button {
                    showAddHabit = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            if habits.isEmpty {
                EmptyGrowState()
            } else {
                VStack(spacing: 10) {
                    ForEach(habits) { habit in
                        HabitRow(
                            habit: habit,
                            onToggle: { store.toggleToday(habit) }
                        )
                        .contextMenu {
                            Button {
                                editingHabit = habit
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            Button {
                                store.archive(habit)
                            } label: {
                                Label("Archive", systemImage: "archivebox")
                            }
                            Button(role: .destructive) {
                                store.delete(habit)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Section label

struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .fontWeight(.semibold)
            .tracking(1)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Habit row

private struct HabitRow: View {
    let habit: Habit
    var onToggle: () -> Void

    private var done: Bool { habit.isDone() }

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Theme.fern)
                .frame(width: 38, height: 38)
                .overlay(
                    Image(systemName: habit.icon)
                        .font(.system(size: 16))
                        .foregroundStyle(Color.accentColor)
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(habit.name)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    WeekDots(days: habit.lastSevenDays)
                    if habit.streak > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "leaf.fill")
                                .font(.system(size: 9))
                            Text("\(habit.streak)")
                                .font(.caption2)
                                .fontWeight(.semibold)
                        }
                        .foregroundStyle(Theme.moss)
                    }
                }
            }

            Spacer(minLength: 8)

            Button(action: {
                if done { Haptics.tick() } else { Haptics.success() }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                    onToggle()
                }
            }) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(done ? Color.accentColor : Theme.hairline)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: done)
            }
            .buttonStyle(.pressable)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .letterpress()
    }
}

/// Seven small dots for the trailing week - filled moss when done.
private struct WeekDots: View {
    let days: [Bool]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(days.enumerated()), id: \.offset) { _, isDone in
                Circle()
                    .fill(isDone ? Theme.moss : Theme.hairline)
                    .frame(width: 6, height: 6)
            }
        }
    }
}

// MARK: - Empty state

private struct EmptyGrowState: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("Nothing on the books yet.\nAdd a habit and I'll keep the tally.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }
}

// MARK: - Task row

private struct TaskRow: View {
    let task: LifeTask
    var onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(task.isDone ? Color.accentColor : Theme.hairline)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.pressable)

            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if !task.area.isEmpty {
                        Text(task.area.uppercased())
                            .font(.system(size: 9, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.fern))
                    }
                    if let due = task.dueLabel {
                        Text(task.isOverdue ? "Overdue · \(due)" : due)
                            .font(.caption2)
                            .foregroundStyle(task.isOverdue ? Color.red : Color.secondary)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .letterpress()
    }
}

private struct TaskEditorSheet: View {
    @Environment(TaskStore.self) private var taskStore
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var area = ""
    @State private var hasDue = false
    @State private var due = Calendar.current.startOfDay(for: .now.addingTimeInterval(86_400))

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "TASK")
                    TextField("e.g. Book wedding venue call", text: $title)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "AREA (OPTIONAL)")
                    TextField("e.g. work, uni, wedding", text: $area)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Due date", isOn: $hasDue)
                        .font(.subheadline)
                    if hasDue {
                        DatePicker("Due", selection: $due, displayedComponents: .date)
                            .font(.subheadline)
                    }
                }

                Spacer()
            }
            .padding(20)
            .background(Theme.forestFloor)
            .navigationTitle("New Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Haptics.tick()
                        taskStore.create(title: title, area: area, due: hasDue ? due : nil)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Health rows

private struct HealthReportRow: View {
    let report: HealthReport

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Theme.fern)
                .frame(width: 38, height: 38)
                .overlay(
                    Image(systemName: report.iconName)
                        .font(.system(size: 15))
                        .foregroundStyle(Color.accentColor)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(report.name)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(report.kind.capitalized) · \(report.dateLabel)\(report.processedAt != nil ? " · markers saved" : "")")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            if report.processedAt != nil {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.moss)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .letterpress()
    }
}

private struct HealthReportSheet: View {
    @Environment(HealthStore.self) private var healthStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var kind = "bloodwork"
    @State private var date = Date()
    @State private var pickedItem: PhotosPickerItem?
    @State private var imageData: Data?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "NAME")
                    TextField("e.g. Blood report", text: $name)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "TYPE & DATE")
                    Picker("Type", selection: $kind) {
                        ForEach(HealthReport.kinds, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    DatePicker("Report date", selection: $date, displayedComponents: .date)
                        .font(.subheadline)
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "DOCUMENT")
                    PhotosPicker(selection: $pickedItem, matching: .images) {
                        HStack(spacing: 8) {
                            Image(systemName: imageData == nil ? "photo.badge.plus" : "checkmark.circle.fill")
                            Text(imageData == nil ? "Choose image" : "Image attached")
                        }
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Capsule(style: .continuous).fill(Theme.fern))
                    }
                    .buttonStyle(.pressable)
                    Text("Stored on this device. Sent for analysis only when you ask about it by name in ASK.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer()
            }
            .padding(20)
            .background(Theme.forestFloor)
            .navigationTitle("Add Health Report")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: pickedItem) {
                Task {
                    imageData = try? await pickedItem?.loadTransferable(type: Data.self)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let imageData else { return }
                        Haptics.success()
                        healthStore.create(name: name, kind: kind, date: date, imageData: imageData)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || imageData == nil)
                }
            }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Calendar rows

private struct EventRow: View {
    let event: EventItem

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d"
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 1) {
                Text(Self.dayFormatter.string(from: event.start).uppercased())
                    .font(.caption2)
                    .fontWeight(.bold)
                    .foregroundStyle(Color.accentColor)
                Text(event.isAllDay ? "all day" : Self.timeFormatter.string(from: event.start))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 58)

            RoundedRectangle(cornerRadius: 2)
                .fill(Theme.moss)
                .frame(width: 3, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(event.location ?? event.calendarName)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .letterpress()
    }
}

private struct ConnectCalendarCard: View {
    var onConnect: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "calendar.badge.plus")
                .font(.system(size: 28))
                .foregroundStyle(Color.accentColor)
            Text("See your week alongside your journal.\nWorks with iCloud, Google, and Outlook calendars already on this device.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: onConnect) {
                Text("Connect calendar")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Theme.canopy))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }
}

// MARK: - Event editor sheet

private struct EventEditorSheet: View {
    @Environment(CalendarManager.self) private var calendar
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now.addingTimeInterval(86_400)) ?? .now
    @State private var duration: TimeInterval = 3_600

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "EVENT")
                    TextField("e.g. Dentist", text: $title)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Theme.surface)
                        )
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "WHEN")
                    DatePicker("Starts", selection: $start)
                        .font(.subheadline)
                    Picker("Duration", selection: $duration) {
                        Text("30 min").tag(TimeInterval(1_800))
                        Text("1 hour").tag(TimeInterval(3_600))
                        Text("2 hours").tag(TimeInterval(7_200))
                    }
                    .pickerStyle(.segmented)
                }

                Spacer()
            }
            .padding(20)
            .background(Theme.forestFloor)
            .navigationTitle("New Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            if await calendar.addEvent(title: title, start: start, end: start.addingTimeInterval(duration)) != nil {
                                Haptics.success()
                            }
                            dismiss()
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Editor sheet

private struct HabitEditorSheet: View {
    /// nil = creating a new habit.
    let habit: Habit?

    @Environment(HabitStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var icon: String = "leaf.fill"

    private let iconColumns = [GridItem(.adaptive(minimum: 52), spacing: 10)]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "NAME")
                    TextField("e.g. Morning walk", text: $name)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Theme.surface)
                        )
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "ICON")
                    LazyVGrid(columns: iconColumns, spacing: 10) {
                        ForEach(Habit.iconChoices, id: \.self) { choice in
                            Button {
                                Haptics.tick()
                                icon = choice
                            } label: {
                                Circle()
                                    .fill(icon == choice ? Theme.canopy : Theme.fern)
                                    .frame(width: 46, height: 46)
                                    .overlay(
                                        Image(systemName: choice)
                                            .font(.system(size: 17))
                                            .foregroundStyle(icon == choice ? Color.white : Color.accentColor)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Spacer()
            }
            .padding(20)
            .background(Theme.forestFloor)
            .navigationTitle(habit == nil ? "New Habit" : "Edit Habit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let habit {
                            store.update(habit, name: name, icon: icon)
                        } else {
                            store.create(name: name, icon: icon)
                        }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let habit {
                    name = habit.name
                    icon = habit.icon
                }
            }
        }
        .presentationDetents([.medium])
    }
}
